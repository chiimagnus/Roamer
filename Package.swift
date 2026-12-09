// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "Roamer",
    platforms: [
        .macOS("26.6"),
        .visionOS("27.0")
    ],
    products: [
        .executable(name: "roamer", targets: ["RoamerCLI"]),
        .library(name: "RoamerAutomation", targets: ["RoamerAutomation"])
    ],
    targets: [
        .target(
            name: "RoamerPrivateABI",
            publicHeadersPath: "include"
        ),
        .target(
            name: "RoamerCore",
            dependencies: ["RoamerPrivateABI"]
        ),
        .executableTarget(
            name: "RoamerCLI",
            dependencies: ["RoamerCore", "RoamerAutomation"]
        ),
        .target(name: "RoamerAutomation"),
        .testTarget(
            name: "RoamerCoreTests",
            dependencies: ["RoamerCore", "RoamerCLI", "RoamerAutomation"]
        )
    ]
)
