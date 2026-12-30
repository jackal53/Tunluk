@main
struct ShortcutRegistrationTests {
    static func main() {
        var keys = ShortcutRegistration<Int>()
        var calls = [Bool]()
        var releases = [Int]()
        func acquire(_ reverse: Bool) -> Int? {
            calls.append(reverse)
            return reverse ? 2 : 1
        }
        precondition(keys.retry(handlerReady: false, register: acquire) == .handler && calls.isEmpty)
        precondition(keys.retry(handlerReady: true) { _ in nil } == .both)
        precondition(keys.retry(handlerReady: true) { $0 ? nil : 1 } == .backward)
        precondition(keys.retry(handlerReady: true, register: acquire) == nil && calls == [true])
        precondition(keys.retry(handlerReady: true, register: acquire) == nil && calls == [true])
        keys.clear { releases.append($0) }
        keys.clear { releases.append($0) }
        precondition(releases == [1, 2])
        precondition(keys.retry(handlerReady: true) { $0 ? 2 : nil } == .forward)
        precondition(keys.retry(handlerReady: true, register: acquire) == nil && calls == [true, false])
        print("Shortcut registration: 8 checks passed")
    }
}
