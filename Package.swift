// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Dysplay",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(
            name: "DysplayCore",
            targets: ["DysplayCore"]
        ),
        .executable(
            name: "DysplayApp",
            targets: ["DysplayApp"]
        ),
    ],
    targets: [
        .target(
            name: "DysplayCore",
            path: "Sources/DysplayCore"
        ),
        .executableTarget(
            name: "DysplayApp",
            dependencies: ["DysplayCore"],
            path: "Sources/DysplayApp"
        ),
        .testTarget(
            name: "DysplayCoreTests",
            dependencies: ["DysplayCore"],
            path: "Tests/DysplayCoreTests"
        ),
    ]
)
