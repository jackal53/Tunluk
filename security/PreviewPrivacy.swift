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
        let beforeLoss = gate.generation
        precondition(gate.store("next", for: 1, generation: beforeLoss))
        access.screenCaptureGranted = false
        precondition(gate.image(for: 1) == nil && cleanups == 2)
        access.screenCaptureGranted = true
        precondition(gate.image(for: 1) == nil)
        // A capture started before revocation must stay invalid after regrant.
        let reopened = gate.generation
        precondition(gate.store("new", for: 1, generation: reopened))
        precondition(!gate.store("late", for: 1, generation: beforeLoss))
        precondition(gate.image(for: 1) == "new")
        precondition(gate.store("other", for: 2, generation: reopened))
        precondition(gate.images(for: [1, 2]) == [1: "new", 2: "other"])

        // A completion can be the first operation to see permission loss.
        access.screenCaptureGranted = false
        precondition(!gate.store("denied", for: 3, generation: reopened))
        precondition(cleanups == 3)
        access.screenCaptureGranted = true
        precondition(gate.images(for: [1, 2, 3]).isEmpty)
        precondition(!gate.store("late", for: 2, generation: reopened))

        // Batch reads must purge even entries outside the requested subset.
        let batch = gate.generation
        precondition(gate.store("visible", for: 1, generation: batch))
        precondition(gate.store("hidden", for: 2, generation: batch))
        access.screenCaptureGranted = false
        precondition(gate.images(for: [1]).isEmpty && cleanups == 4)
        access.screenCaptureGranted = true
        precondition(gate.images(for: [1, 2]).isEmpty)
        precondition(!gate.store("late", for: 2, generation: batch))
        precondition(gate.store("fresh", for: 1, generation: gate.generation))
        precondition(gate.image(for: 1) == "fresh")
        print("PASS synthetic preview purge, read/write revocation, batch purge and stale completions after regrant")
    }
}
