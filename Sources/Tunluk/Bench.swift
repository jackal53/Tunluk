#if tunluk_dev
import AppKit
import TunlukCore

enum Bench {
    static var target: NSRunningApplication?
    static var helperStartMS = 0.0
    static var helperExtraArgs: [String] = []
    private enum Failure: Error { case sourceUnavailable, readiness, windows, memory, targetExited }
    private static let tickMS: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e6
    }()

    private struct Usage {
        let cpu: Double
        let footprint, resident: Int64

        init() throws {
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure.memory }
            func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
            cpu = ms(usage.ru_utime) + ms(usage.ru_stime)
            var vm = task_vm_info_data_t()
            let capacity = MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride
            var count = mach_msg_type_number_t(capacity)
            let status = withUnsafeMutablePointer(to: &vm) {
                $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard status == KERN_SUCCESS else { throw Failure.memory }
            footprint = Int64(vm.phys_footprint)
            resident = Int64(vm.resident_size)
        }
    }

    private struct Link {
        let window: AXWindow
        let initial: CGRect
        var last: CGRect
    }

    private static func links(_ pid: pid_t, count: Int) throws -> [Link] {
        let windows = WindowServer.onScreenNormalWindows(excludingPID: getpid()).filter { $0.pid == pid }
        guard windows.count == count else { throw Failure.windows }
        return try windows.map {
            let f = $0.bounds
            let center = CGPoint(x: f.midX, y: f.midY)
            guard let w = AXWindow.find(pid: pid, at: center, matching: f), w.isResizable,
                  let actual = w.frame, Geometry.isNear(actual, f, tolerance: 2) else { throw Failure.windows }
            return Link(window: w, initial: actual, last: actual)
        }
    }

    private struct Retries {
        var bounds = 0, position = 0, size = 0
    }

    // Account for every retry inside the timed interval, including backoff.
    private static func attempt<T>(_ retries: inout Int, _ operation: () -> T?) -> T? {
        if let result = operation() { return result }
        for delay in [1, 2, 4, 8, 16] {
            retries += 1
            Thread.sleep(forTimeInterval: Double(delay) / 1000)
            if let result = operation() { return result }
        }
        return nil
    }

    private static func resize(_ links: inout [Link], id: CGWindowID, initial: CGRect, delta: CGFloat, retries: inout Retries) -> Bool {
        guard var a = attempt(&retries.bounds, { WindowServer.info(id)?.bounds }) else { return false }
        a.size.width += delta
        var ok = true
        for i in links.indices {
            let f = Neighbors.linkedFrame(neighbor: links[i].initial, edge: .right,
                                          initialA: initial, currentA: a, gap: 0)
            if Geometry.isNear(f, links[i].last, tolerance: 0.5) { ok = false }
            let w = links[i].window
            let positioned = attempt(&retries.position) { w.setPosition(f.origin) ? true : nil } ?? false
            let sized = attempt(&retries.size) { w.setSize(f.size) ? true : nil } ?? false
            links[i].last = LinkWrite.updated(last: links[i].last, target: f, positioned: positioned, sized: sized)
            if !positioned || !sized { ok = false }
        }
        return ok
    }

    private static let quick = ProcessInfo.processInfo.environment["TUNLUK_BENCH_QUICK"] == "1"
    private static let sampleEvery = Int(ProcessInfo.processInfo.environment["TUNLUK_BENCH_SAMPLE"] ?? "") ?? 0
    private static var series: [(Int, Int64)] = []
    private static let isolate = ProcessInfo.processInfo.environment["TUNLUK_BENCH_ISOLATE"] == "1"

    private static func measure(count: Int, switcher: Bool, slow: Bool, batches: Int, status: inout Int32) throws -> String {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TunlukBenchTarget")
        process.arguments = ["--windows", String(count), "--lifetime", "3600"] +
            (slow ? ["--stall-ms", "30", "--stall-every-ms", "100"] : [])
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        defer {
            target = nil
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let pid = process.processIdentifier
        let reader = pipe.fileHandleForReading
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 10000) > 0,
              reader.availableData == Data("READY \(pid)\n".utf8),
              let app = NSRunningApplication(processIdentifier: pid) else { throw Failure.readiness }
        target = app
        var neighbors: [Link] = []
        if !switcher {
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            while true {
                do {
                    neighbors = try links(pid, count: count)
                    break
                } catch Failure.windows where ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }
        // Publish once. Repeated setFrame queues AppKit work while the main loop is busy.
        // Apply the drag delta to each fresh WindowServer sample instead.
        let initial = CGRect(x: (neighbors.map { $0.initial.minX }.min() ?? 200) - 150,
                             y: 100, width: 150, height: 140)
        let source = NSWindow(contentRect: initial, styleMask: .borderless, backing: .buffered, defer: false)
        source.isOpaque = false
        source.backgroundColor = .clear
        source.hasShadow = false
        source.ignoresMouseEvents = true
        source.alphaValue = 0.01
        if !switcher {
            source.orderFrontRegardless()
            source.display()
            CATransaction.flush()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        } else {
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            while SwitchWindowCatalog.visibleOnly().filter({ $0.pid == pid }).count != count ||
                    SwitchWindowCatalog.collect().filter({ $0.pid == pid }).count != count {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.windows }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        defer { source.orderOut(nil) }
        let id = CGWindowID(source.windowNumber)
        if isolate, let link = neighbors.first {
            var output = "| Call | Footprint delta (bytes) | Successful calls |\n|---|---:|---:|\n"
            func probe(_ name: String, _ body: (CGFloat) -> Bool) throws {
                let before = try Usage()
                var hits = 0
                for i in 0..<20000 {
                    autoreleasepool { if body(i.isMultiple(of: 2) ? 2 : 6) { hits += 1 } }
                }
                let delta = try Usage().footprint - before.footprint
                output += "| \(name) | \(delta) | \(hits) |\n"
            }
            try probe("Process.isRunning") { _ in process.isRunning }
            try probe("WindowServer.info") { _ in WindowServer.info(id) != nil }
            source.alphaValue = 0
            try probe("WindowServer.info alpha zero") { _ in WindowServer.info(id) != nil }
            try probe("NSWindow.setFrame alpha zero") { d in
                var f = initial
                f.size.width += d
                source.setFrame(f, display: false)
                return true
            }
            source.alphaValue = 0.01
            try probe("NSWindow.setFrame") { d in
                var f = initial
                f.size.width += d
                source.setFrame(f, display: false)
                return true
            }
            let f = link.initial
            try probe("AXWindow.find") { _ in
                AXWindow.find(pid: pid, at: CGPoint(x: f.midX, y: f.midY), matching: f) != nil
            }
            try probe("AXWindow.setPosition") { d in link.window.setPosition(CGPoint(x: f.minX + d, y: f.minY)) }
            try probe("AXWindow.setSize") { d in link.window.setSize(CGSize(width: f.width - d, height: f.height)) }
            return output
        }
        var baseline = initial
        if !switcher {
            guard let bounds = WindowServer.info(id)?.bounds else { throw Failure.sourceUnavailable }
            baseline = bounds
        }
        let batchSize = quick ? 50 : (switcher ? 30 : 2000)
        let limit = quick ? 1 : batches
        var n = batchSize * limit
        // Finish whole batches and leave time for the final catalog measurement.
        let budget: Double = Double(ProcessInfo.processInfo.environment["TUNLUK_BENCH_BUDGET"] ?? "") ?? (switcher ? 35 : 215)
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        // Touch timing storage before the baseline so its pages do not count as drift.
        var times = [Double](repeating: -1, count: n)
        var retries = Retries()
        var failures = 0
        let scale = tickMS
        let before = try Usage()
        series = []
        for i in 0..<n {
            if i > 0, i.isMultiple(of: batchSize), ProcessInfo.processInfo.systemUptime >= deadline {
                n = i
                break
            }
            if sampleEvery > 0, i.isMultiple(of: sampleEvery) { series.append((i, try Usage().footprint)) }
            try autoreleasepool {
                guard process.isRunning else { throw Failure.targetExited }
                if switcher {
                    let start = mach_absolute_time()
                    let visible = SwitchWindowCatalog.visibleOnly()
                    let all = SwitchWindowCatalog.collect()
                    times[i] = Double(mach_absolute_time() - start) * scale
                    if visible.filter({ $0.pid == pid }).count != count ||
                        all.filter({ $0.pid == pid }).count != count { failures += 1 }
                } else {
                    let delta: CGFloat = i.isMultiple(of: 2) ? 2 : 6
                    let start = mach_absolute_time()
                    let ok = resize(&neighbors, id: id, initial: baseline, delta: delta, retries: &retries)
                    times[i] = Double(mach_absolute_time() - start) * scale
                    if !ok { failures += 1 }
                }
            }
        }
        let after = try Usage()
        if sampleEvery > 0 { series.append((n, after.footprint)) }
        var moved = 0
        for link in neighbors {
            if let frame = link.window.frame,
               !Geometry.isNear(frame, link.initial, tolerance: 0.5),
               Geometry.isNear(frame, link.last, tolerance: 0.5) { moved += 1 }
        }
        let verified = switcher ? "—" : "\(moved)/\(count)"
        if moved != neighbors.count || failures != 0 { status = EXIT_FAILURE }
        times.removeLast(times.count - n)
        times.sort()
        func percentile(_ p: Int) -> Double { times[(n * p + 99) / 100 - 1] }
        func format(_ x: Double) -> String { String(format: "%.3f", x) }
        func memory(_ a: Int64, _ b: Int64) -> String { "\(a) / \(b) / \(b - a)" }
        let stats = [percentile(50), percentile(95), percentile(99), times[n-1], times.reduce(0,+) / Double(n)]
        let label = slow ? "SYNTHETIC (target with injected stall)" : "REAL (cross-process Accessibility, cooperative target)"
        let name = (batches > 1 ? "Drift ×\(n / batchSize) " : "") + (switcher ? "Switcher" : "Resize")
        let cpu = [before.cpu, after.cpu, after.cpu - before.cpu].map(format).joined(separator: " / ")
        return "| \(label) | \(name) \(count) | \(n) | " + stats.map(format).joined(separator: " | ") +
            " | \(failures) | \(verified) | \(retries.bounds) / \(retries.position) / \(retries.size) | \(cpu) | \(memory(before.footprint, after.footprint)) | \(memory(before.resident, after.resident)) |\n"
    }


    // MARK: - Cause analysis and long-run memory (TUNLUK_BENCH_MODE=cause|memory)

    private struct Sample {
        let index: Int
        let at, visible, collect, cpu: Double
        let ok: Bool
        var total: Double { visible + collect }
    }

    private static func nowMS() -> Double { Double(mach_absolute_time()) * tickMS }
    private static func threadCPUMS() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
    private static func f3(_ x: Double) -> String { String(format: "%.3f", x) }
    private static func f1(_ x: Double) -> String { String(format: "%.1f", x) }

    private static func startHelper(count: Int) throws -> Process {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TunlukBenchTarget")
        process.arguments = ["--windows", String(count), "--lifetime", "3600"] + helperExtraArgs
        let pipe = Pipe()
        process.standardOutput = pipe
        helperStartMS = Double(mach_absolute_time()) * tickMS
        try process.run()
        let pid = process.processIdentifier
        let reader = pipe.fileHandleForReading
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 10000) > 0,
              reader.availableData == Data("READY \(pid)\n".utf8),
              let app = NSRunningApplication(processIdentifier: pid) else {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw Failure.readiness
        }
        target = app
        return process
    }

    private static func stopHelper(_ process: Process) {
        target = nil
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    private static func timedCall(index: Int, pid: pid_t, count: Int, origin: Double) -> Sample {
        var sample: Sample?
        autoreleasepool {
            let c0 = threadCPUMS()
            let t0 = mach_absolute_time()
            let visible = SwitchWindowCatalog.visibleOnly()
            let t1 = mach_absolute_time()
            let all = SwitchWindowCatalog.collect()
            let t2 = mach_absolute_time()
            let cpu = threadCPUMS() - c0
            let ok = visible.filter { $0.pid == pid }.count == count && all.filter { $0.pid == pid }.count == count
            sample = Sample(index: index, at: Double(t0) * tickMS - origin,
                            visible: Double(t1 - t0) * tickMS, collect: Double(t2 - t1) * tickMS, cpu: cpu, ok: ok)
        }
        return sample!
    }

    private static func stats(_ xs: [Double]) -> [Double] {
        let s = xs.sorted(), n = s.count
        guard n > 0 else { return [0, 0, 0, 0, 0] }
        func p(_ q: Int) -> Double { s[(n * q + 99) / 100 - 1] }
        return [p(50), p(95), p(99), s[n - 1], s.reduce(0, +) / Double(n)]
    }

    private static func statRow(_ label: String, _ xs: [Double]) -> String {
        "| \(label) | \(xs.count) | " + stats(xs).map(f3).joined(separator: " | ") + " |\n"
    }

    private static let statHeader = "| Series | n | p50 | p95 | p99 | max | mean |\n|---|---:|---:|---:|---:|---:|---:|\n"

    private static func causeSize(_ count: Int, coldReps: Int, warmN: Int, raw: inout String, tag: String) throws -> String {
        var out = "\n### \(tag) — \(count) windows\n\n"
        // COLD: fresh helper each time, no catalog polling before the first call.
        var first: [Sample] = [], second: [Sample] = [], bad = 0
        for rep in 0..<coldReps {
            let process = try startHelper(count: count)
            Thread.sleep(forTimeInterval: 0.4)
            let origin = nowMS()
            let pid = process.processIdentifier
            let a = timedCall(index: 0, pid: pid, count: count, origin: origin)
            let b = timedCall(index: 1, pid: pid, count: count, origin: origin)
            if !a.ok { bad += 1 }
            first.append(a); second.append(b)
            raw += "cold,\(tag),\(count),\(rep),\(f3(a.visible)),\(f3(a.collect)),\(f3(a.cpu)),\(f3(b.visible)),\(f3(b.collect)),\(a.ok)\n"
            stopHelper(process)
        }
        out += "REAL cross-process helper. COLD = first call after helper start + 0.4 s (no catalog poll), \(coldReps) fresh helpers. First-call count mismatches: \(bad).\n\n" + statHeader
        out += statRow("REAL cold 1st total", first.map(\.total))
        out += statRow("REAL cold 1st visibleOnly", first.map(\.visible))
        out += statRow("REAL cold 1st collect", first.map(\.collect))
        out += statRow("REAL cold 2nd total", second.map(\.total))
        out += "\nCold 1st totals in rep order (ms): " + first.map { f1($0.total) }.joined(separator: ", ") + "\n"

        // WARM: one helper, catalog polled until stable, then warmN timed iterations.
        let process = try startHelper(count: count)
        defer { stopHelper(process) }
        let pid = process.processIdentifier
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var polls = 0
        while true {
            polls += 1
            if timedCall(index: -1, pid: pid, count: count, origin: 0).ok { break }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.windows }
            Thread.sleep(forTimeInterval: 0.02)
        }
        Thread.sleep(forTimeInterval: 0.3)
        let fp0 = try Usage()
        let origin = nowMS()
        var warm: [Sample] = []
        for i in 0..<warmN { warm.append(timedCall(index: i, pid: pid, count: count, origin: origin)) }
        let fp1 = try Usage()
        for s in warm { raw += "warm,\(tag),\(count),\(s.index),\(f3(s.at)),\(f3(s.visible)),\(f3(s.collect)),\(f3(s.cpu)),\(s.ok)\n" }
        let totals = warm.map(\.total)
        out += "\nWARM: \(warmN) iterations after \(polls) poll call(s) + 0.3 s. Mismatches: \(warm.filter { !$0.ok }.count). Footprint delta \(fp1.footprint - fp0.footprint) B.\n\n" + statHeader
        out += statRow("REAL warm total", totals)
        out += statRow("REAL warm visibleOnly", warm.map(\.visible))
        out += statRow("REAL warm collect", warm.map(\.collect))
        out += statRow("REAL warm thread CPU", warm.map(\.cpu))
        var running = 0.0, means: [String] = [], runMean = [Double]()
        for (i, t) in totals.enumerated() {
            running += t
            runMean.append(running / Double(i + 1))
            if [0, 9, 49, 99, warmN - 1].contains(i) { means.append("\(i):\(f3(runMean[i]))") }
        }
        out += "\nRunning mean at idx: " + means.joined(separator: ", ") + "\n"
        let p50 = stats(totals)[0], threshold = max(3 * p50, p50 + 5)
        let slow = warm.sorted { $0.total > $1.total }.prefix(5)
        out += "\nSlowest 5 warm (idx, total ms = visible + collect, thread cpu ms, t since start ms, running mean at idx):\n"
        for s in slow {
            out += "- idx \(s.index): \(f3(s.total)) = \(f3(s.visible)) + \(f3(s.collect)), cpu \(f3(s.cpu)), t=\(f1(s.at)), runmean \(f3(runMean[s.index]))\n"
        }
        let outliers = warm.filter { $0.total > threshold }
        out += "\nOutliers (> \(f3(threshold)) ms = max(3*p50, p50+5)): \(outliers.count). idx: " +
            outliers.map { String($0.index) }.joined(separator: ", ") + "\n"
        if outliers.count > 1 {
            let gaps = zip(outliers.dropFirst(), outliers).map { f1($0.at - $1.at) }
            out += "Inter-arrival of outlier start times (ms): " + gaps.joined(separator: ", ") + "\n"
        }
        if !outliers.isEmpty {
            let ratio = outliers.map { $0.cpu / $0.total }.reduce(0, +) / Double(outliers.count)
            let rest = warm.filter { $0.total <= threshold }
            let ratio2 = rest.isEmpty ? 0 : rest.map { $0.cpu / $0.total }.reduce(0, +) / Double(rest.count)
            let visShare = outliers.filter { $0.visible > $0.collect }.count
            out += "Mean thread-CPU/wall: outliers \(f3(ratio)), others \(f3(ratio2)). Outliers dominated by visibleOnly: \(visShare)/\(outliers.count), by collect: \(outliers.count - visShare)/\(outliers.count).\n"
        }
        // IDLE: sleep 5 s, then call; followed by an immediate call.
        out += "\nIDLE (first call after 5 s sleep; then the next call), ms total (visible/collect):\n"
        for k in 0..<3 {
            Thread.sleep(forTimeInterval: 5)
            let a = timedCall(index: k, pid: pid, count: count, origin: origin)
            let b = timedCall(index: k, pid: pid, count: count, origin: origin)
            out += "- probe \(k): after-idle \(f3(a.total)) (\(f3(a.visible))/\(f3(a.collect))); next \(f3(b.total))\n"
            raw += "idle,\(tag),\(count),\(k),\(f3(a.visible)),\(f3(a.collect)),\(f3(b.total))\n"
        }
        return out
    }

    private static func slope(_ pts: [(Int, Int64)]) -> Double {
        let n = Double(pts.count)
        guard n > 1 else { return 0 }
        let mx = pts.map { Double($0.0) }.reduce(0, +) / n, my = pts.map { Double($0.1) }.reduce(0, +) / n
        let sxy = pts.map { (Double($0.0) - mx) * (Double($0.1) - my) }.reduce(0, +)
        let sxx = pts.map { (Double($0.0) - mx) * (Double($0.0) - mx) }.reduce(0, +)
        return sxx == 0 ? 0 : sxy / sxx * 1000 / 1024   // KB per 1000 iterations
    }

    private static func seriesSummary(_ name: String, _ pts: [(Int, Int64)]) -> String {
        guard let first = pts.first, let last = pts.last else { return "" }
        let ys = pts.map(\.1)
        var s = "\n### \(name) footprint series (every \(sampleEvery) iterations)\n\n"
        s += "points \(pts.count); start \(first.1) B; end \(last.1) B; min \(ys.min()!) B; max \(ys.max()!) B; end-start \(last.1 - first.1) B.\n"
        s += "Least-squares slope, all points: \(f1(slope(pts))) KB per 1000 iterations.\n"
        let warmIdx = pts.firstIndex { $0.0 >= pts.last!.0 / 5 } ?? 0
        let tail = Array(pts[warmIdx...])
        s += "Least-squares slope, after first 20% (warm-up excluded): \(f1(slope(tail))) KB per 1000 iterations (\(tail.count) points).\n"
        s += "Series (iteration:KB): " + pts.map { "\($0.0):\($0.1 / 1024)" }.joined(separator: " ") + "\n"
        return s
    }

    private static func modeReport(_ mode: String, path: String, status: inout Int32) throws -> String {
        let env = ProcessInfo.processInfo.environment
        var out = "# Tunluk benchmark 2 — \(mode)\n\nMain-thread wall times in ms (mach_absolute_time). Rows labelled REAL use a cross-process cooperative helper.\n"
        switch mode {
        case "cause":
            let order = (env["TUNLUK_BENCH_ORDER"] ?? "10,30,50").split(separator: ",").compactMap { Int($0) }
            let cold = Int(env["TUNLUK_BENCH_COLD"] ?? "") ?? 20, warm = Int(env["TUNLUK_BENCH_WARM"] ?? "") ?? 200
            out += "\nOrder: \(order.map(String.init).joined(separator: ","))\n"
            var raw = ""
            for size in order { out += try causeSize(size, coldReps: cold, warmN: warm, raw: &raw, tag: "order-" + order.map(String.init).joined(separator: "-")) }
            try raw.write(toFile: path + ".raw.csv", atomically: true, encoding: .utf8)
        case "memory":
            let sw = try measure(count: 30, switcher: true, slow: false, batches: 100, status: &status)
            let swSeries = series
            let rs = try measure(count: 4, switcher: false, slow: false, batches: 50, status: &status)
            let rsSeries = series
            out += "\n" + "| Target | Scenario / windows | n | p50 | p95 | p99 | max | mean | Failures | Verified | Retries | CPU | Footprint | Resident |\n|---|---|---:|---:|---:|---:|---:|---:|---:|---|---|---|---|---|\n" + sw + rs
            out += seriesSummary("Switcher 30", swSeries) + seriesSummary("Resize 4 (linked)", rsSeries)
        case "mismatch": out += try mismatchMode(path: path, env: env)
        case "stages": out += try stagesMode(path: path, env: env)
        default: throw Failure.windows
        }
        return out + "\n## Not measured\n\nThird-party app performance, GPU, battery, thumbnail capture.\n"
    }

    static func run(_ path: String) -> Never {
        var report = """
        # Tunluk benchmark

        Main-thread wall times in ms. CPU (user + system, ms) and memory (bytes) are for Tunluk only, before / after / delta.
        Resize adds alternating 2/6 pt offsets to live WindowServer bounds and writes position and size via AX. Stall is 30 ms every 100 ms.
        Switcher runs visibleOnly + collect serially, including the accessory helper and current desktop.
        Failures count iterations with unresolved writes or missing bounds after up to five timed retries, unchanged targets or unexpected helper counts.
        AX timeouts are included where surfaced. Internal catalog timeouts are opaque.
        Verified moved counts AX frames changed from the initial frame and matching the last target. Invalid rows cause a nonzero exit.
        Drift uses one helper per row, up to 100 batches within the time budget. Quick mode uses one batch of 50.

        | Target | Scenario / windows | n | p50 | p95 | p99 | max | mean | Failures incl. timeouts | Verified moved | Retries (bounds / position / size) | CPU | Footprint | Resident |
        |---|---|---:|---:|---:|---:|---:|---:|---:|---|---|---|---|---|

        """
        var status = EXIT_SUCCESS
        do {
            if !AXIsProcessTrusted() {
                report = "# Tunluk benchmark unavailable\n\nAXIsProcessTrusted() is false. Grant Accessibility access to Tunluk-bench.app and relaunch.\n"
                status = EXIT_FAILURE
            } else if let mode = ProcessInfo.processInfo.environment["TUNLUK_BENCH_MODE"] {
                report = try modeReport(mode, path: path, status: &status)
            } else if isolate {
                report = "# Isolated footprint probes (20,000 iterations each)\n\n"
                report += try measure(count: 4, switcher: false, slow: false, batches: 1, status: &status)
            } else {
                for slow in [false, true] {
                    for count in [1, 4, 8] {
                        report += try measure(count: count, switcher: false, slow: slow, batches: 1, status: &status)
                    }
                }
                for count in [10, 30, 50] {
                    report += try measure(count: count, switcher: true, slow: false, batches: 1, status: &status)
                }
                report += try measure(count: 4, switcher: false, slow: false, batches: 100, status: &status)
                report += try measure(count: 30, switcher: true, slow: false, batches: 100, status: &status)
            }
        } catch {
            report += "\nBenchmark interrupted: \(error)\n"
            status = EXIT_FAILURE
        }
        report += "\n## Not measured\n\nThird-party app performance, GPU, battery, thumbnail capture.\n"
        do { try report.write(toFile: path, atomically: true, encoding: .utf8) }
        catch { fputs("Benchmark report: \(error)\n", stderr); exit(EXIT_FAILURE) }
        exit(status)
    }
}

// MARK: - Benchmark 3: count-mismatch root cause (mode=mismatch) and cold-path stages (mode=stages)

extension Bench {
    fileprivate struct RawCG {
        var onAny = 0, onBig = 0, allAny = 0, allBig = 0, named = 0
        var onIDs: [CGWindowID] = []
    }

    /// Independent ground truth: plain CGWindowList (no catalog code), all layers.
    fileprivate static func rawCG(_ pid: pid_t) -> RawCG {
        func pick(_ opt: CGWindowListOption) -> [[String: Any]] {
            (CGWindowListCopyWindowInfo(opt, kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
        }
        var r = RawCG()
        for item in pick(.optionOnScreenOnly) {
            r.onAny += 1
            if let n = item[kCGWindowName as String] as? String, !n.isEmpty { r.named += 1 }
            if let info = WindowInfo(item), info.layer == 0, info.bounds.width >= 80, info.bounds.height >= 60 {
                r.onBig += 1; r.onIDs.append(info.id)
            }
        }
        for item in pick(.optionAll) {
            r.allAny += 1
            if let info = WindowInfo(item), info.layer == 0, info.bounds.width >= 80, info.bounds.height >= 60 { r.allBig += 1 }
        }
        return r
    }

    fileprivate static func rawAX(_ pid: pid_t) -> (status: Int32, n: Int, titles: [String]) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var v: CFTypeRef?
        let s = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
        guard s == .success, let ws = v as? [AXUIElement] else { return (s.rawValue, 0, []) }
        let titles = ws.map { w -> String in
            var t: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return (t as? String) ?? ""
        }
        return (s.rawValue, ws.count, titles)
    }

    fileprivate struct HelperReport { var n = -1, visible = -1, occ = -1, space = -1, titles: [String] = [] }

    /// Ask the helper (SIGUSR1, --report-windows) for its own NSWindow state.
    fileprivate static func helperReport(_ p: Process) -> HelperReport {
        guard let pipe = p.standardOutput as? Pipe else { return HelperReport() }
        let fd = pipe.fileHandleForReading.fileDescriptor
        kill(p.processIdentifier, SIGUSR1)
        var buf = Data()
        let deadline = nowMS() + 1500
        while nowMS() < deadline {
            var d = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&d, 1, 100) > 0 else { continue }
            var tmp = [UInt8](repeating: 0, count: 16384)
            let n = read(fd, &tmp, tmp.count)
            if n <= 0 { break }
            buf.append(contentsOf: tmp[0..<n])
            if buf.last == 10 { break }
        }
        guard let text = String(data: buf, encoding: .utf8),
              let line = text.split(separator: "\n").last(where: { $0.hasPrefix("WINDOWS ") }) else { return HelperReport() }
        var r = HelperReport()
        for part in line.dropFirst(8).split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "n": r.n = Int(kv[1]) ?? -1
            case "visible": r.visible = Int(kv[1]) ?? -1
            case "occ": r.occ = Int(kv[1]) ?? -1
            case "space": r.space = Int(kv[1]) ?? -1
            case "titles": r.titles = kv[1].split(separator: ",").map(String.init)
            default: break
            }
        }
        return r
    }

    fileprivate struct Diff { var missing: [String], extra: [String], dup: [String], names: Bool }
    fileprivate static func diffTitles(_ titles: [String], n: Int) -> Diff {
        let expected = Set((n >= 1 ? Array(1...n) : []).map { "bench-\($0)" })
        let have = Set(titles)
        let counts = Dictionary(titles.map { ($0, 1) }, uniquingKeysWith: +)
        let names = titles.contains { expected.contains($0) }
        return Diff(missing: names ? expected.subtracting(have).sorted() : [],
                    extra: titles.filter { !expected.contains($0) }.sorted(),
                    dup: counts.filter { $0.value > 1 }.map(\.key).sorted(), names: names)
    }

    fileprivate enum Warm: String { case none, poll, sleep2 }

    fileprivate struct Miss {
        var idx: Int, t: Double, side: String, cls: String, csv: String, summary: String
    }

    fileprivate static func catalogCounts(_ pid: pid_t) -> (v: [SwitchWindow], c: [SwitchWindow]) {
        var out: ([SwitchWindow], [SwitchWindow]) = ([], [])
        autoreleasepool {
            out.0 = SwitchWindowCatalog.visibleOnly().filter { $0.pid == pid }
            out.1 = SwitchWindowCatalog.collect().filter { $0.pid == pid }
        }
        return out
    }

    private static func mismatchConfig(_ name: String, warm: Warm, paceMS: Double, iters: Int, bracket: Bool,
                                       count N: Int, csv: inout String) throws -> String {
        helperExtraArgs = ["--report-windows"]
        let process = try startHelper(count: N)
        defer { helperExtraArgs = []; stopHelper(process) }
        let pid = process.processIdentifier
        switch warm {
        case .none: break
        case .poll:
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while true {
                let (v, c) = catalogCounts(pid)
                if v.count == N && c.count == N { break }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.windows }
                Thread.sleep(forTimeInterval: 0.02)
            }
        case .sleep2: Thread.sleep(forTimeInterval: 2)
        }
        struct Pending { var idx: Int; var t: Double; var v: [SwitchWindow]; var c: [SwitchWindow]; var gt: RawCG; var ax: (status: Int32, n: Int, titles: [String])
            var hr: HelperReport; var r0: (Int, Int); var r50: (Int, Int); var pre: Int; var post: Int; var dur: Double }
        var pending: [Pending] = []
        var durations: [Double] = []
        let tStart = nowMS()
        for i in 0..<iters {
            let t = nowMS() - helperStartMS
            let pre = bracket ? rawCG(pid).onBig : -1
            let t0 = nowMS()
            let (v, c) = catalogCounts(pid)
            let dur = nowMS() - t0
            durations.append(dur)
            let post = bracket ? rawCG(pid).onBig : -1
            if v.count != N || c.count != N {
                let gt = rawCG(pid)
                let ax = rawAX(pid)
                let hr = helperReport(process)
                let a = catalogCounts(pid)
                Thread.sleep(forTimeInterval: 0.05)
                let b = catalogCounts(pid)
                pending.append(Pending(idx: i, t: t, v: v, c: c, gt: gt, ax: ax, hr: hr, r0: (a.v.count, a.c.count),
                                       r50: (b.v.count, b.c.count), pre: pre, post: post, dur: dur))
            }
            if paceMS > 0 { Thread.sleep(forTimeInterval: paceMS / 1000) }
        }
        let wall = nowMS() - tStart
        // Settled baseline (what "normal" looks like for this helper) taken after the loop.
        let base = rawCG(pid), baseAX = rawAX(pid), baseHR = helperReport(process)
        var misses: [Miss] = []
        for m in pending {
            let vd = diffTitles(m.v.map(\.title), n: N), cd = diffTitles(m.c.map(\.title), n: N)
            let vIDs = m.v.map(\.id), cIDs = m.c.map(\.id)
            let gtIDs = Set(m.gt.onIDs)
            let vIDmiss = gtIDs.subtracting(vIDs).sorted(), vIDextra = Set(vIDs).subtracting(gtIDs).sorted()
            let vIDdup = vIDs.count - Set(vIDs).count, cIDdup = cIDs.count - Set(cIDs).count
            let cSynthetic = cIDs.filter { $0 >= 0xF0000000 }.count
            let side = (m.v.count != N ? "V" : "") + (m.c.count != N ? "C" : "")
            // Classification (first matching rule wins).
            var cls: String
            let helperOK = m.hr.n == N && m.hr.visible == N
            let cgOK = m.gt.onBig == N && m.gt.onAny == base.onAny && m.gt.allAny == base.allAny
            let axOK = m.ax.n == N
            let reproduces = (m.r0.0 != N || m.r0.1 != N) && (m.r50.0 != N || m.r50.1 != N)
            if m.hr.occ == 0 { cls = m.hr.space == 0 ? "b:windows-not-on-screen(other Space)" : "b:windows-not-on-screen(helper not on active Space? sp\(m.hr.space): lock/sleep)" }
            else if !helperOK { cls = "b:helper-state" }
            else if warm == .none && m.t < 2000 { cls = "b:startup(no warm-up)" }
            else if !cgOK { cls = "c:CGWindowList" }
            else if !axOK { cls = "c:AX" }
            else if reproduces { cls = "a:catalog-bug(reproducible,GT ok)" }
            else if bracket && (m.pre != N || m.post != N) { cls = "c:CGWindowList(bracket)" }
            else { cls = "c:transient-unattributed(GT ok, not reproducible)" }
            func j(_ x: [String]) -> String { x.isEmpty ? "-" : x.joined(separator: "|") }
            let row = [name, "\(m.idx)", f1(m.t), "\(m.v.count)", "\(m.c.count)", side,
                       vd.names ? j(vd.missing) : "n/a(no CG names)", j(vd.extra.map { $0.isEmpty ? "<empty>" : $0 }), j(vd.dup), "\(vIDdup)",
                       "\(vIDmiss.count)", "\(vIDextra.count)",
                       j(cd.missing), j(cd.extra.map { $0.isEmpty ? "<empty>" : $0 }), j(cd.dup), "\(cIDdup)", "\(cSynthetic)",
                       "\(m.gt.onAny)/\(m.gt.onBig)", "\(m.gt.allAny)/\(m.gt.allBig)", "\(m.ax.n)(st\(m.ax.status))",
                       "\(m.hr.n)/\(m.hr.visible)/\(m.hr.occ)/sp\(m.hr.space)", "\(m.r0.0)/\(m.r0.1)", "\(m.r50.0)/\(m.r50.1)",
                       "\(m.pre)/\(m.post)", f1(m.dur), cls]
            csv += row.joined(separator: ",") + "\n"
            misses.append(Miss(idx: m.idx, t: m.t, side: side, cls: cls, csv: row.joined(separator: ","),
                               summary: "idx \(m.idx) t=\(f1(m.t))ms V=\(m.v.count) C=\(m.c.count) vMissing=\(vd.names ? j(vd.missing) : "n/a") cMissing=\(j(cd.missing)) cExtra=\(j(cd.extra)) cDup=\(j(cd.dup)) GT on/all=\(m.gt.onBig)/\(m.gt.allBig) AX=\(m.ax.n) helper=\(m.hr.n)/\(m.hr.visible) retry0=\(m.r0.0)/\(m.r0.1) retry50=\(m.r50.0)/\(m.r50.1) -> \(cls)"))
        }
        // Aggregates.
        var out = "\n#### \(name): warm-up=\(warm.rawValue), pace=\(Int(paceMS)) ms, bracket=\(bracket), \(iters) iterations, \(N) windows\n\n"
        out += "Wall \(f1(wall)) ms; call time p50 \(f3(stats(durations)[0])) ms, p95 \(f3(stats(durations)[1])) ms, max \(f3(stats(durations)[3])) ms. "
        out += "Settled baseline: CG on-screen any/big \(base.onAny)/\(base.onBig), CG all any/big \(base.allAny)/\(base.allBig), CG names visible \(base.named), AX \(baseAX.n), helper NSWindows n/visible/occ/onActiveSpace \(baseHR.n)/\(baseHR.visible)/\(baseHR.occ)/\(baseHR.space).\n\n"
        let rate = String(format: "%.2f", 100 * Double(misses.count) / Double(max(1, iters)))
        out += "Mismatches: **\(misses.count)/\(iters) (\(rate) %)**. By side: " +
            ["V", "C", "VC"].map { s in "\(s)=\(misses.filter { $0.side == s }.count)" }.joined(separator: ", ") + "\n\n"
        let classes = Dictionary(grouping: misses, by: \.cls).mapValues(\.count).sorted { $0.key < $1.key }
        out += "Classes: " + (classes.isEmpty ? "-" : classes.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")) + "\n\n"
        if !misses.isEmpty {
            let idx = misses.map(\.idx)
            var runs = 1, longest = 1, cur = 1
            for k in 1..<max(1, idx.count) { if idx[k] == idx[k - 1] + 1 { cur += 1; longest = max(longest, cur) } else { runs += 1; cur = 1 } }
            let gaps = zip(idx.dropFirst(), idx).map { Double($0 - $1) }
            let st = stats(gaps)
            let bins = 10, span = max(1, wall)
            var hist = [Int](repeating: 0, count: bins)
            for m in misses { hist[min(bins - 1, max(0, Int((m.t - (tStart - helperStartMS)) / span * Double(bins))))] += 1 }
            out += "Clustering: \(runs) runs of consecutive failing iterations (longest \(longest)); index gap between mismatches p50 \(f1(st[0])), p95 \(f1(st[1])), max \(f1(st[3])). "
            out += "First mismatch at t=\(f1(misses.first!.t)) ms, last at t=\(f1(misses.last!.t)) ms. Count per tenth of the loop duration: \(hist.map(String.init).joined(separator: " ")). "
            out += "Mismatches with t < 2000 ms since helper start: \(misses.filter { $0.t < 2000 }.count).\n\n"
            out += "First 12 mismatches:\n\n" + misses.prefix(12).map { "- " + $0.summary }.joined(separator: "\n") + "\n"
        }
        return out
    }

    fileprivate static func mismatchMode(path: String, env: [String: String]) throws -> String {
        let N = max(1, Int(env["TUNLUK_BENCH_N"] ?? "") ?? 30)   // 0 would make 1...N invalid
        let iters0 = Int(env["TUNLUK_BENCH_ITERS"] ?? "") ?? 3000
        let iters20 = Int(env["TUNLUK_BENCH_ITERS20"] ?? "") ?? 1500
        let only = env["TUNLUK_BENCH_CFG"]
        var csv = "cfg,idx,t_ms,visCount,colCount,side,visMissingTitles,visExtraTitles,visDupTitles,visDupIDs,visIDsMissingVsGT,visIDsExtraVsGT,colMissingTitles,colExtraTitles,colDupTitles,colDupIDs,colSyntheticIDs,CGon_any/big,CGall_any/big,AXcount,helper_n/vis/occ/space,retry0_v/c,retry50_v/c,bracket_pre/post,call_ms,class\n"
        var out = "\n### Count-mismatch investigation (\(N) helper windows)\n"
        // (name, warm, pace ms, iterations, bracket)
        let cfgs: [(String, Warm, Double, Int, Bool)] = [
            ("A none/0ms", .none, 0, iters0, false), ("B poll/0ms (as bench 2)", .poll, 0, iters0, false),
            ("C sleep2s/0ms", .sleep2, 0, iters0, false), ("D poll/20ms", .poll, 20, iters20, false),
            ("E sleep2s/20ms", .sleep2, 20, iters20, false), ("F poll/0ms bracket", .poll, 0, iters0, true),
        ]
        for c in cfgs where only == nil || c.0.hasPrefix(only!) {
            out += try mismatchConfig(c.0, warm: c.1, paceMS: c.2, iters: c.3, bracket: c.4, count: N, csv: &csv)
            try csv.write(toFile: path + ".mismatch.csv", atomically: true, encoding: .utf8)
        }
        return out
    }

    // MARK: cold-path stage attribution

    static let coldDelay: Double = Double(ProcessInfo.processInfo.environment["TUNLUK_BENCH_DELAY"] ?? "") ?? 0.4

    fileprivate enum Stage: Int, CaseIterable {
        case visibleOnly, cgAll, parseAll, cgOn, parseOn, apps, rank, axListHelper, axListOthers,
             axRoleH, axSubroleH, axFrameH, axTitleH, axMinH, axWinOthers, match, build, fallback, own, local
        var label: String {
            switch self {
            case .visibleOnly: return "visibleOnly (whole call, real)"
            case .cgAll: return "collect: CGWindowList optionAll (WindowServer IPC)"
            case .parseAll: return "collect: parse optionAll list (local)"
            case .cgOn: return "collect: CGWindowList onScreenOnly (WindowServer IPC)"
            case .parseOn: return "collect: parse onScreen ids (local)"
            case .apps: return "collect: NSWorkspace.runningApplications + filter (local/LS)"
            case .rank: return "collect: front-rank + app sort (local)"
            case .axListHelper: return "AX kAXWindows list, helper (IPC)"
            case .axListOthers: return "AX kAXWindows list, other apps (IPC)"
            case .axRoleH: return "AX role, helper windows (IPC)"
            case .axSubroleH: return "AX subrole, helper windows (IPC)"
            case .axFrameH: return "AX frame = position+size, helper windows (IPC)"
            case .axTitleH: return "AX title, helper windows (IPC)"
            case .axMinH: return "AX minimized, helper windows (IPC)"
            case .axWinOthers: return "AX per-window reads, other apps (IPC)"
            case .match: return "CG<->AX window matching (local)"
            case .build: return "SwitchWindow build incl. app.icon/localizedName (local)"
            case .fallback: return "CG-only fallback loop (local)"
            case .own: return "own windows + applyFilters (local)"
            case .local: return "loop glue / other local"
            }
        }
        var ipcKind: String {
            switch self {
            case .axListHelper, .axRoleH, .axSubroleH, .axFrameH, .axTitleH, .axMinH: return "AX-helper"
            case .axListOthers, .axWinOthers: return "AX-others"
            case .cgAll, .cgOn: return "WindowServer"
            case .visibleOnly: return "visible"
            default: return "local"
            }
        }
    }

    private static func cpuHelper(_ pid: pid_t) -> Double {
        var ri = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return rc == 0 ? Double(ri.ri_user_time + ri.ri_system_time) * tickMS : 0
    }

    /// Faithful, timed copy of SwitchWindowCatalog.collect() (copied logic, no cancellation checks).
    fileprivate static func stagedCollect(helperPID: pid_t, acc: inout [UInt64], extra: inout [Double]) -> Int {
        var t = mach_absolute_time()
        func lap(_ s: Stage) { let n = mach_absolute_time(); acc[s.rawValue] += n - t; t = n }
        func fm(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height) < 60
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        lap(.local)
        let rawAll = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        lap(.cgAll)
        let visible = rawAll.enumerated().compactMap { index, item -> (WindowInfo, Int, String)? in
            guard let info = WindowInfo(item), info.pid != ownPID, info.layer == 0,
                  info.bounds.width >= 80, info.bounds.height >= 60,
                  (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return (info, index, item[kCGWindowName as String] as? String ?? "")
        }
        lap(.parseAll)
        let rawOn = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        lap(.cgOn)
        let onScreenIDs = Set(rawOn.compactMap { WindowInfo($0)?.id })
        lap(.parseOn)
        let running = NSWorkspace.shared.runningApplications
        let all = Bench.target.map { t in running.contains(t) ? running : running + [t] } ?? running
        let apps = all.filter {
            ($0.processIdentifier == Bench.target?.processIdentifier || $0.activationPolicy == .regular)
                && $0.processIdentifier > 0 && $0.processIdentifier != ownPID
        }
        let appByPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        lap(.apps)
        var result: [SwitchWindow] = []
        var usedIDs = Set<CGWindowID>()
        var frontRank: [pid_t: Int] = [:]
        for (info, index, _) in visible where onScreenIDs.contains(info.id) {
            frontRank[info.pid] = min(frontRank[info.pid] ?? .max, index)
        }
        let prioritized = apps.sorted { (frontRank[$0.processIdentifier] ?? .max) < (frontRank[$1.processIdentifier] ?? .max) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        var axCompletePIDs = Set<pid_t>()
        var axCardFrames: [pid_t: [CGRect]] = [:]
        var axNonStandardFrames: [pid_t: [CGRect]] = [:]
        lap(.rank)
        extra[0] = Double(apps.count)
        for app in prioritized {
            if ProcessInfo.processInfo.systemUptime >= deadline { extra[2] += 1; break }
            let pid = app.processIdentifier
            let isH = pid == helperPID
            lap(.local)
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            var value: CFTypeRef?
            let st = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value)
            lap(isH ? .axListHelper : .axListOthers)
            if isH { extra[3] = Double(st.rawValue); if st != .success { extra[4] += 1 } }
            guard st == .success, let windows = value as? [AXUIElement] else { continue }
            if !isH { extra[1] += Double(windows.count) }
            var complete = true
            defer { if complete { axCompletePIDs.insert(pid) } }
            for element in windows {
                if ProcessInfo.processInfo.systemUptime >= deadline { complete = false; break }
                AXUIElementSetMessagingTimeout(element, 0.15)
                lap(.local)
                var role: CFTypeRef?
                let rs = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
                lap(isH ? .axRoleH : .axWinOthers)
                guard rs == .success, let roleName = role as? String else { complete = false; continue }
                guard roleName == (kAXWindowRole as String) else { continue }
                var subrole: CFTypeRef?
                let ss = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
                lap(isH ? .axSubroleH : .axWinOthers)
                guard ss == .success, let subroleName = subrole as? String else { complete = false; continue }
                let ax = AXWindow(element: element, pid: pid)
                let fr = ax.frame
                lap(isH ? .axFrameH : .axWinOthers)
                guard let frame = fr else { complete = false; continue }
                if subroleName != (kAXStandardWindowSubrole as String) && subroleName != "AXDialog" {
                    axNonStandardFrames[pid, default: []].append(frame)
                    continue
                }
                guard frame.width >= 80, frame.height >= 60 else { continue }
                axCardFrames[pid, default: []].append(frame)
                lap(.local)
                var titleValue: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleValue)
                lap(isH ? .axTitleH : .axWinOthers)
                let title = (titleValue as? String) ?? ""
                var minValue: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minValue)
                lap(isH ? .axMinH : .axWinOthers)
                let minimized = (minValue as? Bool) ?? false
                let allCandidates = visible.filter { $0.0.pid == pid && !usedIDs.contains($0.0.id) }
                let onScreenCandidates = allCandidates.filter { onScreenIDs.contains($0.0.id) }
                let candidates = onScreenCandidates.contains(where: { c in fm(c.0.bounds, frame) }) ? onScreenCandidates : allCandidates
                let match = candidates.map { candidate -> ((WindowInfo, Int, String), CGFloat) in
                    let cg = candidate.0.bounds
                    var score = abs(cg.minX - frame.minX) + abs(cg.minY - frame.minY)
                        + abs(cg.width - frame.width) + abs(cg.height - frame.height)
                    if !title.isEmpty && !candidate.2.isEmpty && title != candidate.2 { score += 50 }
                    return (candidate, score)
                }.min { $0.1 < $1.1 }
                let matched = (match?.1 ?? .infinity) < 60 &&
                    candidates.filter({ candidate in
                        let cg = candidate.0.bounds
                        let distance = abs(cg.minX - frame.minX) + abs(cg.minY - frame.minY)
                            + abs(cg.width - frame.width) + abs(cg.height - frame.height)
                            + (!title.isEmpty && !candidate.2.isEmpty && title != candidate.2 ? 50 : 0)
                        return abs(distance - (match?.1 ?? .infinity)) < 1
                    }).count == 1 ? match?.0 : nil
                if let matched { usedIDs.insert(matched.0.id) }
                lap(.match)
                let id = matched?.0.id ?? (0xF0000000 | CGWindowID(result.count + 1))
                result.append(SwitchWindow(id: id, pid: pid,
                                           title: title.isEmpty ? (app.localizedName ?? "Window") : title,
                                           appName: app.localizedName ?? "App", frame: frame,
                                           minimized: minimized, hidden: app.isHidden,
                                           otherSpace: !minimized && !app.isHidden && matched != nil && !onScreenIDs.contains(id),
                                           zOrder: onScreenIDs.contains(id) ? matched?.1 : nil,
                                           element: element, icon: app.icon))
                lap(.build)
            }
        }
        lap(.local)
        var seen = Set(result.map { WindowSwitchLogic.dedupeKey(pid: $0.pid, title: $0.title, x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width, height: $0.frame.height) })
        for (info, index, title) in visible where !usedIDs.contains(info.id) {
            guard let app = appByPID[info.pid] else { continue }
            if axNonStandardFrames[info.pid]?.contains(where: { fm($0, info.bounds) }) == true { usedIDs.insert(info.id); continue }
            let onScreen = onScreenIDs.contains(info.id)
            if !onScreen {
                guard WindowSwitchLogic.isOtherSpaceCandidate(layer: info.layer, isOnScreen: false, title: title,
                    width: Double(info.bounds.width), height: Double(info.bounds.height), alpha: 1, appHidden: app.isHidden) else { continue }
                if SpacesInfo.singleSpace(at: CGPoint(x: info.bounds.midX, y: info.bounds.midY)) { continue }
            }
            let shownTitle = title.isEmpty ? (app.localizedName ?? "Window") : title
            if onScreen, let i = result.firstIndex(where: { w in
                w.pid == info.pid && w.id >= 0xF0000000 && !w.minimized && fm(w.frame, info.bounds)
            }) {
                let w = result[i]
                result[i] = SwitchWindow(id: info.id, pid: w.pid, title: w.title, appName: w.appName, frame: w.frame,
                                         minimized: false, hidden: w.hidden, otherSpace: false, zOrder: index,
                                         element: w.element, icon: w.icon)
                continue
            }
            if onScreen && axCompletePIDs.contains(info.pid) {
                if axCardFrames[info.pid]?.contains(where: { fm($0, info.bounds) }) == true { usedIDs.insert(info.id) }
                continue
            }
            guard seen.insert(WindowSwitchLogic.dedupeKey(pid: info.pid, title: shownTitle, x: info.bounds.minX, y: info.bounds.minY, width: info.bounds.width, height: info.bounds.height)).inserted else { continue }
            result.append(SwitchWindow(id: info.id, pid: info.pid, title: shownTitle, appName: app.localizedName ?? "App",
                                       frame: info.bounds, minimized: false, hidden: app.isHidden, otherSpace: !onScreen,
                                       zOrder: onScreen ? index : nil, element: nil, icon: app.icon))
        }
        lap(.fallback)
        let filtered = SwitchWindowCatalog.applyFilters(result)
        lap(.own)
        return filtered.count
    }

    /// Diagnostic only: how long does the helper really need for its first kAXWindows reply when the 0.15 s cap is lifted?
    fileprivate static func uncappedProbe(sizes: [Int], reps: Int) throws -> String {
        var out = "\n#### Uncapped probe (AX messaging timeout 3 s; first kAXWindows reply from a cold helper)\n\n| Windows | variant | 1st list ms (mean / p95) | 2nd list ms (mean) | status 1st |\n|---|---|---:|---:|---|\n"
        func ms(_ body: () -> AXError) -> (Double, AXError) { let t = mach_absolute_time(); let e = body(); return (Double(mach_absolute_time() - t) * tickMS, e) }
        for size in sizes {
            for primed in [false, true] {
                var first: [Double] = [], second: [Double] = [], prime: [Double] = [], bad = 0
                for _ in 0..<reps {
                    let p = try startHelper(count: size)
                    Thread.sleep(forTimeInterval: coldDelay)
                    let app = AXUIElementCreateApplication(p.processIdentifier)
                    AXUIElementSetMessagingTimeout(app, 3)
                    if primed {
                        var v: CFTypeRef?
                        prime.append(ms { AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &v) }.0)
                    }
                    var v1: CFTypeRef?, v2: CFTypeRef?
                    let a = ms { AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v1) }
                    let b = ms { AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v2) }
                    if a.1 != .success || (v1 as? [AXUIElement])?.count != size { bad += 1 }
                    first.append(a.0); second.append(b.0)
                    stopHelper(p)
                }
                let s1 = stats(first)
                out += "| \(size) | \(primed ? "primed (app role read first, mean \(f1(stats(prime)[4])) ms)" : "unprimed") | \(f1(s1[4])) / \(f1(s1[1])) | \(f1(stats(second)[4])) | bad \(bad)/\(reps) |\n"
            }
        }
        return out
    }

    fileprivate static func stagesMode(path: String, env: [String: String]) throws -> String {
        var rawCSV = "size,rep,total_ms,axListHelper_ms,axListHelper_status,helperCPU_ms\n"
        let reps = max(1, Int(env["TUNLUK_BENCH_COLD"] ?? "") ?? 20)
        let sizes = (env["TUNLUK_BENCH_ORDER"] ?? "10,30,50").split(separator: ",").compactMap { Int($0) }
        var out = "\n### Cold-path stage attribution (first call after helper start + \(coldDelay) s; \(reps) fresh helpers per size)\n"
        out += "\nOrder per rep: visibleOnly (real) then staged copy of collect (same order as bench 2 timedCall). Times in ms (mach_absolute_time). Stage totals are sums over the call.\n"
        var means: [Int: [Double]] = [:]   // size -> per-stage mean
        for size in sizes {
            var samples = [[Double]](repeating: [], count: Stage.allCases.count)
            var totals: [Double] = [], helperCPU: [Double] = [], realTotals: [Double] = [], extraApps: [Double] = [], extraWins: [Double] = [], timedOut = 0.0
            var counts: [Int] = []
            var listFail = 0.0, lastStatus = 0
            for rep in 0..<reps {
                let process = try startHelper(count: size)
                Thread.sleep(forTimeInterval: coldDelay)
                let pid = process.processIdentifier
                var acc = [UInt64](repeating: 0, count: Stage.allCases.count)
                var extra = [0.0, 0.0, 0.0, 0.0, 0.0]
                let cpu0 = cpuHelper(pid)
                let t0 = mach_absolute_time()
                autoreleasepool {
                    let v = SwitchWindowCatalog.visibleOnly()
                    let t1 = mach_absolute_time()
                    acc[Stage.visibleOnly.rawValue] = t1 - t0
                    _ = v
                    let n = stagedCollect(helperPID: pid, acc: &acc, extra: &extra)
                    counts.append(n)
                }
                let t2 = mach_absolute_time()
                helperCPU.append(cpuHelper(pid) - cpu0)
                totals.append(Double(t2 - t0) * tickMS)
                for s in Stage.allCases { samples[s.rawValue].append(Double(acc[s.rawValue]) * tickMS) }
                extraApps.append(extra[0]); extraWins.append(extra[1]); timedOut += extra[2]; listFail += extra[4]; lastStatus = Int(extra[3])
                rawCSV += "\(size),\(rep),\(f3(totals.last!)),\(f3(Double(acc[Stage.axListHelper.rawValue]) * tickMS)),\(Int(extra[3])),\(f1(helperCPU.last!))\n"
                stopHelper(process)
                // Real-call cross-check on a second fresh helper.
                let p2 = try startHelper(count: size)
                Thread.sleep(forTimeInterval: coldDelay)
                let r = timedCall(index: 0, pid: p2.processIdentifier, count: size, origin: 0)
                realTotals.append(r.total)
                stopHelper(p2)
            }
            let tot = stats(totals)
            out += "\n#### \(size) helper windows\n\nStaged total (visibleOnly + staged collect): mean \(f1(tot[4])) ms, p50 \(f1(tot[0])), p95 \(f1(tot[1])). Real call cross-check (visibleOnly + collect, separate fresh helpers): mean \(f1(stats(realTotals)[4])) ms, p95 \(f1(stats(realTotals)[1])). "
            out += "Other regular apps enumerated per call: \(f1(stats(extraApps)[4])), their AX windows: \(f1(stats(extraWins)[4])), 0.4 s AX deadline hit in \(Int(timedOut)) reps. Helper AX windows-list failed (status != success) in \(Int(listFail))/\(reps) reps (last status \(lastStatus); -25204 = cannotComplete/timeout). Staged result counts: \(Set(counts).sorted()). Helper-process CPU during the call: mean \(f1(stats(helperCPU)[4])) ms.\n\n"
            out += "| Stage | kind | mean ms | p95 ms | share of total |\n|---|---|---:|---:|---:|\n"
            var m = [Double]()
            var kindSum: [String: Double] = [:]
            for s in Stage.allCases {
                let st = stats(samples[s.rawValue])
                m.append(st[4])
                kindSum[s.ipcKind, default: 0] += st[4]
                out += "| \(s.label) | \(s.ipcKind) | \(f3(st[4])) | \(f3(st[1])) | \(f1(100 * st[4] / tot[4])) % |\n"
            }
            let unacc = tot[4] - m.reduce(0, +)
            out += "| (unaccounted: autoreleasepool, timer gaps) | - | \(f3(unacc)) | - | \(f1(100 * unacc / tot[4])) % |\n"
            out += "\nGrouped: " + kindSum.sorted { $0.key < $1.key }.map { "\($0.key) \(f1($0.value)) ms (\(f1(100 * $0.value / tot[4])) %)" }.joined(separator: "; ") + "\n"
            means[size] = m
        }
        out += try uncappedProbe(sizes: sizes, reps: max(5, reps / 2))
        try rawCSV.write(toFile: path + ".csv", atomically: true, encoding: .utf8)
        if let a = sizes.min(), let b = sizes.max(), a != b, let ma = means[a], let mb = means[b] {
            out += "\n#### Fixed vs per-window cost (linear from \(a) and \(b) windows, stage means)\n\n| Stage | per window ms | fixed ms |\n|---|---:|---:|\n"
            for s in Stage.allCases {
                let slope = (mb[s.rawValue] - ma[s.rawValue]) / Double(b - a)
                out += "| \(s.label) | \(f3(slope)) | \(f3(ma[s.rawValue] - slope * Double(a))) |\n"
            }
        }
        return out
    }
}
#endif
