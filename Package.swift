// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ClearSpace",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ClearSpaceCore",
            targets: ["ClearSpaceCore"]
        ),
        .executable(
            name: "ClearSpaceApp",
            targets: ["ClearSpaceApp"]
        ),
        .executable(
            name: "ClearSpaceMCP",
            targets: ["ClearSpaceMCP"]
        ),
    ],
    targets: [
        .target(
            name: "ClearSpaceCore"
        ),
        .executableTarget(
            name: "ClearSpaceApp",
            dependencies: ["ClearSpaceCore"]
        ),
        .executableTarget(
            name: "ClearSpaceMCP",
            dependencies: ["ClearSpaceCore"]
        ),
        .executableTarget(
            name: "ClearSpaceTestRunner",
            dependencies: ["ClearSpaceCore"],
            path: "tests/ClearSpaceCoreTests"
        ),
    ]
)
