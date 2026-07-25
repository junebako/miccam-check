// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "miccam-check",
    platforms: [
        .macOS(.v14),
    ],
    targets: [
        .target(
            name: "MiccamCheckCore",
            path: "Sources/MiccamCheckCore"
        ),
        .executableTarget(
            name: "miccam-check",
            dependencies: ["MiccamCheckCore"],
            path: "Sources/miccam-check"
        ),
        .testTarget(
            name: "MiccamCheckCoreTests",
            dependencies: ["MiccamCheckCore"],
            path: "Tests/MiccamCheckCoreTests"
        ),
    ]
)
