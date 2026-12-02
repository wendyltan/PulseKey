// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PulseKey",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PulseKeyCore", targets: ["PulseKeyCore"]),
        .executable(name: "PulseKeyApp", targets: ["PulseKeyApp"]),
        .executable(name: "pulsekey-gate", targets: ["pulsekey-gate"])
    ],
    targets: [
        .target(
            name: "PulseKeyCore",
            path: "Sources/PulseKeyCore"
        ),
        .executableTarget(
            name: "PulseKeyApp",
            dependencies: ["PulseKeyCore"],
            path: "Sources/PulseKeyApp"
        ),
        .executableTarget(
            name: "pulsekey-gate",
            dependencies: ["PulseKeyCore"],
            path: "Sources/PulseKeyGateCLI"
        ),
        .testTarget(
            name: "PulseKeyCoreTests",
            dependencies: ["PulseKeyCore"],
            path: "Tests/PulseKeyCoreTests"
        )
    ]
)
