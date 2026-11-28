// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "VideroCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "VideroCore", targets: ["VideroCore"]),
    ],
    targets: [
        .target(name: "VideroCore"),
        .testTarget(name: "VideroCoreTests", dependencies: ["VideroCore"]),
    ]
)
