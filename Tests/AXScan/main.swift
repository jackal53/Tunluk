// Standalone test. Compile together with Sources/Tunluk/Windows.swift and link TunlukCore.
// No AX requests or UI actions. The injected clock simulates delayed responses.
import Foundation

var clockTime: TimeInterval = 0
var requests: [Float] = []
func simulate(_ budget: AXScanBudget, delay: TimeInterval) -> Bool? {
    budget.request { timeout in
        requests.append(timeout)
        clockTime += delay
        return true
    }
}

let lookup = AXScanBudget(seconds: 0.25, cap: 0.25, now: { clockTime })
precondition(simulate(lookup, delay: 0.2) == true)
precondition(requests == [0.25])
precondition(simulate(lookup, delay: 0.06) == nil)
precondition(abs(requests[1] - 0.05) < 0.00001)
precondition(simulate(lookup, delay: 0) == nil && requests.count == 2)

let catalog = AXScanBudget(seconds: 0.4, cap: 0.15, now: { clockTime })
precondition(simulate(catalog, delay: 0.15) == true && requests.last == 0.15)
precondition(simulate(catalog, delay: 0.15) == true && requests.last == 0.15)
precondition(simulate(catalog, delay: 0.0995) == nil && abs(requests.last! - 0.1) < 0.00001)
precondition(catalog.expired) // 0.5 ms left, insufficient for another AX call
precondition(simulate(catalog, delay: 0) == nil && requests.count == 5)

let next = AXScanBudget(seconds: 0.25, cap: 0.25, now: { clockTime })
precondition(simulate(next, delay: 0) == true && requests.last == 0.25)
print("AX scan budget 11/11 (simulated)")
