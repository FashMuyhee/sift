// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Sift", targets: ["Sift"]),
        .executable(name: "sift-scan", targets: ["sift-scan"]),
        .library(name: "SiftCore", targets: ["SiftCore"]),
    ],
    targets: [
        // Scanner engine, categories and cleanup rules. No UI, fully testable.
        .target(name: "SiftCore"),
        // The macOS app (SwiftUI).
        .executableTarget(name: "Sift", dependencies: ["SiftCore"]),
        // Command-line scanner for benchmarking the engine against `du`.
        .executableTarget(name: "sift-scan", dependencies: ["SiftCore"]),
        .testTarget(name: "SiftCoreTests", dependencies: ["SiftCore"]),
    ]
)
