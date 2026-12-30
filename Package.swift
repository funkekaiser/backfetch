// swift-tools-version: 6.0
import PackageDescription

// The targets and what each may depend on are described in docs/architecture.md.
let package = Package(
    name: "Backfetch",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2")
    ],
    targets: [
        .target(name: "BackfetchCore"),
        .target(name: "BackfetchEngine", dependencies: ["BackfetchCore"]),
        .executableTarget(
            name: "Backfetch",
            dependencies: [
                "BackfetchCore", "BackfetchEngine",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // Only for scripts/try-share.sh, never part of the app.
        .executableTarget(name: "TryShare", dependencies: ["BackfetchCore", "BackfetchEngine"]),
        // What several test targets share.
        .target(
            name: "BackfetchTestSupport", dependencies: ["BackfetchEngine"],
            path: "Tests/BackfetchTestSupport"
        ),
        .testTarget(
            name: "BackfetchCoreTests",
            dependencies: ["BackfetchCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "BackfetchEngineTests",
            dependencies: [
                "BackfetchCore", "BackfetchEngine", "BackfetchTestSupport", "TryShare",
            ],
            exclude: ["Fixtures"]
        ),
        .testTarget(name: "BackfetchTests", dependencies: ["Backfetch", "BackfetchTestSupport"]),
    ]
)
