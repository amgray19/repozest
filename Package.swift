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
        .testTarget(name: "RepoCleanerCoreTests", dependencies: ["RepoCleanerCore"]),
    ]
)
