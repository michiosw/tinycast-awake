// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Awake",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "awake-daemon", targets: ["AwakeDaemon"]),
    ],
    targets: [
        .target(
            name: "AwakePolicy",
            path: "Sources/AwakePolicy"
        ),
        .executableTarget(
            name: "AwakeDaemon",
            dependencies: ["AwakePolicy"],
            path: "Sources/AwakeDaemon",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit"),
            ]
        ),
        .executableTarget(
            name: "AwakePolicyTests",
            dependencies: ["AwakePolicy"],
            path: "Tests/AwakePolicyTests"
        ),
    ]
)
