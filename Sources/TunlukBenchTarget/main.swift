import AppKit

final class BenchWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

func usage() -> Never {
    fputs("Usage: TunlukBenchTarget --windows N [--report-windows] [--stall-ms M --stall-every-ms E] [--lifetime seconds]\n", stderr)
    exit(EXIT_FAILURE)
}

var arguments = CommandLine.arguments.dropFirst()
var count = 0
var lifetime = 120.0
var stall = 0.0
var interval = 0.0
var reportWindows = false
while let option = arguments.popFirst() {
    if option == "--report-windows" { reportWindows = true; continue }
    guard let value = arguments.popFirst() else { usage() }
    switch option {
    case "--windows":
        guard let n = Int(value), n > 0 else { usage() }
        count = n
    case "--lifetime", "--stall-ms", "--stall-every-ms":
        guard let seconds = Double(value), seconds.isFinite, seconds > 0 else { usage() }
        if option == "--lifetime" { lifetime = seconds }
        else if option == "--stall-ms" { stall = seconds / 1000 }
        else { interval = seconds / 1000 }
    default: usage()
    }
}
guard count > 0, (stall == 0) == (interval == 0) else { usage() }

let app = NSApplication.shared
guard app.setActivationPolicy(.accessory), let screen = NSScreen.main else { exit(EXIT_FAILURE) }
let area = screen.visibleFrame
let windows = (0..<count).map { index in
    let offset = CGFloat(index) * 8
    let frame = NSRect(x: area.maxX - 216 - offset, y: area.minY + 16 + offset,
                       width: 200, height: 140)
    let style: NSWindow.StyleMask = [.titled, .resizable]
    let window = BenchWindow(contentRect: NSWindow.contentRect(forFrameRect: frame, styleMask: style),
                             styleMask: style, backing: .buffered, defer: false)
    window.ignoresMouseEvents = true
    window.tabbingMode = .disallowed
    window.title = "bench-\(index + 1)"
    window.orderFrontRegardless()
    return window
}

if interval > 0 {
    Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
        let end = ProcessInfo.processInfo.systemUptime + stall
        while ProcessInfo.processInfo.systemUptime < end {}
    }
}
Timer.scheduledTimer(withTimeInterval: lifetime, repeats: false) { _ in exit(EXIT_SUCCESS) }
// --report-windows: on SIGUSR1 print one "WINDOWS ..." line (own NSWindow count, visible, occlusion-visible, titles).
var reportSource: DispatchSourceSignal?
if reportWindows {
    signal(SIGUSR1, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    source.setEventHandler {
        let all = app.windows
        let nums = all.map { String($0.windowNumber) }.joined(separator: ",")
        print("WINDOWS n=\(all.count) visible=\(all.filter { $0.isVisible }.count) " +
              "occ=\(all.filter { $0.occlusionState.contains(.visible) }.count) " +
              "space=\(all.filter { $0.isOnActiveSpace }.count) " +
              "titles=\(all.map(\.title).joined(separator: ",")) nums=\(nums)")
        fflush(stdout)
    }
    source.resume()
    reportSource = source
}
DispatchQueue.main.async {
    print("READY \(getpid())")
    fflush(stdout)
}
app.run()
