// swift-tools-version:6.2
import PackageDescription

// Built on every platform: the engine, the CLI, and their tests. The Mac app and Finder extension are added below on macOS.
var targets: [Target] = [
    // Everything that touches git, rsync, and filter-repo. No UI, so it tests without launching the app.
    .target(name: "RepoZestCore"),
    // `repozest` in Terminal: the same engine and profiles, installed from Settings > General.
    .executableTarget(name: "RepoZestCLI", dependencies: ["RepoZestCore"], swiftSettings: [.defaultIsolation(MainActor.self)]),
    .testTarget(name: "RepoZestCoreTests", dependencies: ["RepoZestCore"]),
]
#if os(macOS)
targets += [
    .executableTarget(
        name: "RepoZest",
        dependencies: ["RepoZestCore"],
        swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    // Finder Sync extension that badges repositories needing a clean. Swift 5 mode: FinderSync isn't annotated for Swift 6.
    .executableTarget(
        name: "RepoZestFinder",
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: [.linkedFramework("FinderSync"), .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
    ),
]
#endif

let package = Package(name: "RepoZest", platforms: [.macOS("26.0")], targets: targets)
