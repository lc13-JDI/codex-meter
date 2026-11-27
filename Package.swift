// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CodexMeter",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CodexMeterCore", targets: ["CodexMeterCore"]),
        .executable(name: "CodexMeter", targets: ["CodexMeter"])
    ],
    targets: [
        .target(
            name: "CodexMeterCore"
        ),
        .executableTarget(
            name: "CodexMeter",
            dependencies: ["CodexMeterCore"]
        ),
        .testTarget(
            name: "CodexMeterCoreTests",
            dependencies: ["CodexMeterCore"]
        )
    ]
)
