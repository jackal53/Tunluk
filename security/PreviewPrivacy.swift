@main
struct PreviewPrivacy {
    final class Access: PermissionProviding {
        var screenCaptureGranted = true
    }
    static func main() {
        let access = Access()
        var cleanups = 0
        let gate = PreviewGate<Int, String>(permission: access) { cleanups += 1 }
        let old = gate.generation
        precondition(gate.store("first", for: 1, generation: old))
        gate.purge()
        precondition(cleanups == 1 && gate.image(for: 1) == nil)
        precondition(!gate.store("stale", for: 1, generation: old))
        precondition(gate.store("next", for: 1, generation: gate.generation))
        access.screenCaptureGranted = false
        precondition(gate.image(for: 1) == nil && cleanups == 2)
        access.screenCaptureGranted = true
        precondition(gate.image(for: 1) == nil)
        print("PASS preview purge, stale writes, reopen and permission loss")
    }
}
