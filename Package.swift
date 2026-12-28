// swift-tools-version: 6.0
import PackageDescription

// The targets and what each may depend on are described in docs/architecture.md.
let package = Package(
    name: "Backfetch",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "BackfetchCore"),
        .target(name: "BackfetchEngine", dependencies: ["BackfetchCore"]),
        .testTarget(
            name: "BackfetchCoreTests",
            dependencies: ["BackfetchCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "BackfetchEngineTests",
            dependencies: ["BackfetchCore", "BackfetchEngine"],
            exclude: ["Fixtures"]
        ),
    ]
)
