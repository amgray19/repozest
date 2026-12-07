import Cocoa
import FinderSync
import os

/// Badges repository folders that need cleaning. Reads the status file the app writes; never runs git or changes anything.
@objc(FinderSync)
final class FinderSync: FIFinderSync {
    struct Status: Decodable { let repos: [String]; let needs: [String] }

    /// The real home folder: inside the sandbox, the usual APIs return the container.
    static let statusURL: URL = {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/RepoZest/finder.json")
    }()

    private var needs: Set<String> = []
    private var repos: [String] = []
    private var stamp: Date?
    private var timer: Timer?

    override init() {
        super.init()
        let badge = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Needs cleaning")?
            .withSymbolConfiguration(.init(pointSize: 256, weight: .bold).applying(.init(paletteColors: [.systemOrange])))
        FIFinderSyncController.default().setBadgeImage(badge ?? NSImage(), label: "Needs cleaning", forBadgeIdentifier: "needs")
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.load() }
    }

    private func load() {
        let date = (try? Self.statusURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard date != stamp else { return }
        stamp = date
        let log = Logger(subsystem: "com.leftwardlabs.repozest", category: "finder")
        var status: Status?
        do {
            status = try JSONDecoder().decode(Status.self, from: Data(contentsOf: Self.statusURL))
        } catch {
            log.error("could not read finder.json: \(String(describing: type(of: error)), privacy: .public) \(error.localizedDescription, privacy: .private)")
        }
        let c = FIFinderSyncController.default()
        // Reset badges for repositories that left the list, or Finder keeps showing the old one.
        let kept = Set(status?.repos ?? [])
        for r in repos where !kept.contains(r) { c.setBadgeIdentifier("", for: URL(fileURLWithPath: r)) }
        repos = status?.repos ?? []
        needs = Set(status?.needs ?? [])
        log.log("watching \(self.repos.count, privacy: .public) repositories, \(self.needs.count, privacy: .public) need cleaning")
        // Watch each repository's parent, where its folder icon is shown, and the repository itself.
        c.directoryURLs = Set(repos.flatMap { [URL(fileURLWithPath: $0), URL(fileURLWithPath: $0).deletingLastPathComponent()] })
        for r in repos { c.setBadgeIdentifier(needs.contains(r) ? "needs" : "", for: URL(fileURLWithPath: r)) }
    }

    override func requestBadgeIdentifier(for url: URL) {
        let path = url.standardizedFileURL.path
        guard repos.contains(path) else { return }
        FIFinderSyncController.default().setBadgeIdentifier(needs.contains(path) ? "needs" : "", for: url)
    }
}
