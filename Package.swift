// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "RepoCleaner",
    platforms: [.macOS("26.0")],
    targets: [
        // Everything that touches git, rsync, and filter-repo. No UI, so it tests without launching the app.
        .target(name: "RepoCleanerCore"),
        .executableTarget(
            name: "RepoCleaner",
            dependencies: ["RepoCleanerCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // `repocleaner` in Terminal: the same engine and profiles, installed from Settings > General.
        .executableTarget(name: "RepoCleanerCLI", dependencies: ["RepoCleanerCore"], swiftSettings: [.defaultIsolation(MainActor.self)]),
        // Finder Sync extension that badges repositories needing a clean. Swift 5 mode: FinderSync isn't annotated for Swift 6.
        .executableTarget(
            name: "RepoCleanerFinder",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("FinderSync"), .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .testTarget(name: "RepoCleanerCoreTests", dependencies: ["RepoCleanerCore"]),
    ]
)
