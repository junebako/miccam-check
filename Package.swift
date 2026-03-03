// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "miccam-check",
    platforms: [
        .macOS(.v14),
    ],
    targets: [
        .executableTarget(
            name: "miccam-check",
            path: "Sources/miccam-check"
        ),
    ]
)
