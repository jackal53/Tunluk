// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Tunluk",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Tunluk", targets: ["Tunluk"])
    ],
    targets: [
        // Pure, AppKit-free logic: geometry, layouts, edge detection, restore, state machine.
        .target(name: "TunlukCore"),
        // AppKit / Accessibility layer.
        // Tiny C shim: bring a single window forward (public Process Manager API).
        .target(name: "TunlukFront", linkerSettings: [.linkedFramework("ApplicationServices")]),
        .executableTarget(name: "Tunluk", dependencies: ["TunlukCore", "TunlukFront"]),
        .executableTarget(name: "TunlukBenchTarget"),
        .testTarget(name: "TunlukCoreTests", dependencies: ["TunlukCore"])
    ]
)
