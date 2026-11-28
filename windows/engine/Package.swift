// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "VideroEngine",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Packages/VideroCore"),
    ],
    targets: [
        .target(name: "EngineKit", dependencies: [.product(name: "VideroCore", package: "VideroCore")]),
        .executableTarget(name: "videro-engine", dependencies: ["EngineKit"]),
        .testTarget(name: "EngineKitTests", dependencies: ["EngineKit"]),
    ]
)
