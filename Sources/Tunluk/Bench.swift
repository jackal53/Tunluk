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

// MARK: - Benchmark 3: count-mismatch root cause (mode=mismatch)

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
}
#endif
