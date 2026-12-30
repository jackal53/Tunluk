@main
struct PreviewBudget {
    final class Access: PermissionProviding {
        var screenCaptureGranted = true
    }

    static func testBounds() {
        let width = 4, height = 3
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for mask in 0..<(1 << (width * height)) {
            var xs = [Int](), ys = [Int]()
            for i in 0..<(width * height) {
                let visible = mask & (1 << i) != 0
                pixels[i * 4 + 3] = visible ? 9 : 8
                if visible { xs.append(i % width); ys.append(i / width) }
            }
            let bounds = pixels.withUnsafeBytes { PreviewAlphaBounds.find(in: $0, width: width, height: height) }
            if xs.isEmpty {
                precondition(bounds == nil)
            } else {
                precondition(bounds?.x == xs.min()! && bounds?.y == ys.min()!)
                precondition(bounds?.width == xs.max()! - xs.min()! + 1)
                precondition(bounds?.height == ys.max()! - ys.min()! + 1)
            }
        }
        pixels.withUnsafeBytes {
            precondition(PreviewAlphaBounds.find(in: $0, width: Int.max, height: Int.max) == nil)
            precondition(PreviewAlphaBounds.find(in: $0, width: width, height: height + 1) == nil)
        }
        print("PASS 4096 synthetic alpha masks and invalid dimensions")
    }

    static func main() {
        testBounds()
        typealias Gate = PreviewGate<Int, Int>
        let access = Access()
        let gate = Gate(permission: access, byteLimit: 10)
        let stale = gate.generation
        precondition(gate.store(7, for: 7, generation: stale, bytes: 1))
        gate.cancel()
        gate.retainOnly([])
        precondition(!gate.store(8, for: 7, generation: stale, bytes: 1))
        precondition(gate.image(for: 7) == nil && gate.storedBytes == 0)
        let token = gate.generation
        var removed = [Int]()
        func evict(_ key: Int) { removed.append(key) }
        precondition(Gate.bitmapBytes(bytesPerRow: 2560, height: 640) == 1_638_400)
        precondition(Gate.bitmapBytes(bytesPerRow: Int.max, height: 2) == nil)
        precondition(Gate.bitmapBytes(bytesPerRow: 0, height: 2) == nil)
        precondition(gate.store(1, for: 1, generation: token, bytes: 4))
        precondition(gate.store(2, for: 2, generation: token, bytes: 6))
        precondition(gate.storedBytes == 10)
        for cost: Int? in [nil, -1, 0, 11, Int.max] {
            precondition(!gate.store(99, for: 1, generation: token, bytes: cost))
        }
        precondition(gate.image(for: 1) == 1 && gate.storedBytes == 10)
        precondition(gate.store(3, for: 1, generation: token, bytes: 3))
        precondition(gate.storedBytes == 9)
        precondition(gate.store(4, for: 4, generation: token, bytes: 7, onEvict: evict))
        precondition(removed == [2] && gate.storedBytes == 10)
        gate.retainOnly([1], onEvict: evict)
        precondition(removed == [2, 4] && gate.storedBytes == 3)
        precondition(gate.store(5, for: 5, generation: token, bytes: 1))
        precondition(gate.store(6, for: 6, generation: token, bytes: 10, onEvict: evict))
        precondition(removed == [2, 4, 1, 5] && gate.storedBytes == 10)
        access.screenCaptureGranted = false
        precondition(gate.image(for: 6) == nil && gate.storedBytes == 0)
        access.screenCaptureGranted = true
        precondition(!gate.store(7, for: 7, generation: token, bytes: 1))

        let limit = 48 * 1024 * 1024
        var panel = [Int: Int]()
        let stress = Gate(permission: access, byteLimit: limit) { panel.removeAll() }
        var peak = 0, evictions = 0
        for i in 0..<100_000 {
            let cost = (2560 + 64 * (i % 3)) * (320 + i % 321)
            let id = (i * 17) % 211
            let generation = stress.generation
            precondition(stress.store(cost, for: id, generation: generation, bytes: cost, onEvict: {
                precondition(panel.removeValue(forKey: $0) != nil)
                evictions += 1
            }))
            panel[id] = cost
            peak = max(peak, stress.storedBytes)
            precondition(stress.storedBytes <= limit && stress.storedBytes == panel.values.reduce(0, +))
            if i % 1000 == 999 {
                access.screenCaptureGranted = false
                precondition(!stress.hasAccess() && panel.isEmpty && stress.storedBytes == 0)
                access.screenCaptureGranted = true
                precondition(!stress.store(1, for: id, generation: generation, bytes: 1))
            }
        }
        print("PASS synthetic 100000 inserts, 100 revocations, evictions", evictions, "peak accounted bytes", peak, "limit", limit)
    }
}
