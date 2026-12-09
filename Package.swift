// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "Roamer",
    platforms: [
        .macOS("26.6")
    ],
    products: [
        .executable(name: "roamer", targets: ["RoamerCLI"]),
        .executable(name: "roamer-camera-probe", targets: ["RoamerCameraProbe"])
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
            dependencies: ["RoamerCore"]
        ),
        .target(name: "RoamerProbeWire"),
        .executableTarget(name: "RoamerCameraProbe", dependencies: ["RoamerCore", "RoamerProbeWire"]),
        .testTarget(
            name: "RoamerCoreTests",
            dependencies: ["RoamerCore", "RoamerCLI"]
        )
    ]
)
