import AppKit
import RepoZestCore
import UserNotifications

extension AppModel {
    // MARK: Notifications

    /// True when the user has turned RepoZest's notifications off in System Settings.
    static func notificationsDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Posts a system notification. The first one asks for permission.
    func notify(_ title: String, _ body: String) {
        guard notificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// "a, b, c, d and more": the names a notification has room for.
    private static func firstFew(_ names: [String]) -> String {
        let list = names.prefix(4).joined(separator: ", ")
        return names.count > 4 ? String(localized: "\(list) and more") : list
    }

    // MARK: Watcher

    /// Re-reads every repository on a schedule, locally only, and notifies when new AI lines or commits to claim appear.
    func startWatcher() {
        watcher?.cancel()
        guard watchHours > 0 else { watcher = nil; return }
        let hours = watchHours
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double(hours) * 3600))
                guard let self, !Task.isCancelled else { return }
                // Its own task: a new interval cancels the sleep, never a git or filter-repo already running.
                await Task { await self.watchOnce() }.value
            }
        }
    }

    func watchOnce() async {
        guard !running else { return }
        await autoCleanNew()
        var newly: [String] = [], failed: [String] = [], failedRepos: [String] = []
        var checked = Set<String>()   // repos read fine this pass; skipped repos keep their notified state
        for r in repos where !r.notYours && r.olderThan == nil {
            let before = r.info.isClean
            guard !running else { break }   // a run started mid-loop; it re-reads each repo when done
            guard repo(r.id)?.status.isWorking != true else { continue }
            let info: Inspection
            do { info = try await engine(for: r.id).inspect(r.id) } catch {
                append("\(r.name): couldn't check: \(message(error))\n")
                failed.append(r.name); failedRepos.append(r.id); continue
            }
            guard !running, repo(r.id)?.status.isWorking != true else { continue }   // a run began during the read; its result is stale
            update(r.id) { $0.info = info }
            checked.insert(r.id)
            if before && !info.isClean { newly.append(r.name) }
        }
        lastWatch = Date()
        let failedIDs = Set(failedRepos)
        if !failedIDs.isSubset(of: notifiedFailures) && !failed.isEmpty {
            notify(String(localized: "Couldn't check \(plural(failed.count, "repository", "repositories"))"), String(localized: "\(Self.firstFew(failed))."))
        }
        notifiedFailures = failedIDs.union(notifiedFailures.subtracting(checked))   // cleared once a repo checks fine again, so a later failure notifies anew
        if !newly.isEmpty {
            notify(plural(newly.count, "repository needs cleaning again", "repositories need cleaning again"),
                   String(localized: "New AI co-author lines or commits to claim in \(Self.firstFew(newly))."))
        }
    }

    /// For repositories set to clean unpushed commits on a schedule: cleans commits that aren't pushed yet, on this Mac only.
    /// A dirty tree is left for next time; nothing is pushed, and nothing already pushed changes.
    func autoCleanNew() async {
        // A .mailmap repository is never rewritten; one still being checked may turn out to be Not Yours.
        let targets = repos.filter { autoCleans($0) && !$0.notYours && $0.olderThan == nil && $0.method != .mailmap && $0.status != .inspecting }
        guard !targets.isEmpty, !running else { return }
        running = true
        defer { running = false }
        var cleaned: [String] = [], failed: [String] = [], failedRepos: [String] = []
        for r in targets {
            let e = engine(for: r.id)
            do {
                guard try await !e.inspect(r.id).dirty, try await e.cleanUnpushed(r.id, dryRun: true) > 0 else { continue }
                append("\n===== \(r.name): cleaning new commits =====\n")
                let status = repo(r.id)?.status
                defer { update(r.id) { if let status { $0.status = status } } }
                try await safetyCopy(r.id, e, backups: backupsEnabled)
                let n = try await e.cleanUnpushed(r.id)
                cleaned.append("\(r.name) (\(n))")
            } catch {
                append("\(r.name): new commits not cleaned: \(message(error))\n")
                failed.append(r.name); failedRepos.append(r.id)
            }
        }
        let failedIDs = Set(failedRepos)
        defer { notifiedCleanFailures = failedIDs }
        if !failed.isEmpty && !failedIDs.isSubset(of: notifiedCleanFailures) {
            notify(String(localized: "New commits not cleaned"), String(localized: "Couldn't clean: \(Self.firstFew(failed)). See the console."))
        }
        if !cleaned.isEmpty {
            notify(String(localized: "New commits cleaned"), String(localized: "Cleaned on this Mac, not pushed: \(Self.firstFew(cleaned))."))
        }
    }

    // MARK: Published AI list

    /// Downloads RepoZest's list of AI identities at most once a day. Keeps the last good list when offline.
    func refreshAIList(force: Bool = false) async {
        let d = UserDefaults.standard
        // Turned off in Settings means no request at all, not just an unused list.
        guard useRemoteAI, force || checkIsDue(last: d.object(forKey: "remoteAIChecked") as? Date),
              let repo = Bundle.main.object(forInfoDictionaryKey: "RCUpdateRepo") as? String else { return }
        var requests = [URLRequest(url: URL(string: "https://raw.githubusercontent.com/\(repo)/main/ai-identities.json")!)]
        if let token = githubToken {
            var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/contents/ai-identities.json")!)
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            r.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
            requests.append(r)
        }
        for req in requests {
            guard let (data, resp) = try? await GitHub.session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            guard let list = Rules.remoteAI(data) else { continue }   // undecodable: keep the last good list, retry next launch
            d.set(Date(), forKey: "remoteAIChecked")
            if list != remoteAI { remoteAI = list; if useRemoteAI { refresh() } }
            return
        }
    }

    var needingClean: [Repo] { repos.filter { !$0.info.isClean && !$0.notYours && $0.olderThan == nil && $0.status != .inspecting } }

    // MARK: Command-line tool

    static var cliSource: URL? {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/repozest")
        return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
    }
    static let cliLink = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/repozest")

    var cliInstalled: Bool {
        guard let source = Self.cliSource?.path else { return false }
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: Self.cliLink.path)) == source
    }

    /// Links ~/.local/bin/repozest to the copy inside the app, so it updates with the app.
    func installCLI() {
        guard let source = Self.cliSource else { alert(String(localized: "The command-line tool isn't in this build"), String(localized: "Install RepoZest with \("scripts/build.sh").")); return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: Self.cliLink.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.attributesOfItem(atPath: Self.cliLink.path)) != nil {
                guard (try? fm.destinationOfSymbolicLink(atPath: Self.cliLink.path)) != nil else {
                    alert(String(localized: "~/.local/bin/repozest already exists"), String(localized: "It isn't a link RepoZest made, so it was left alone.")); return
                }
                try fm.removeItem(at: Self.cliLink)
            }
            try fm.createSymbolicLink(at: Self.cliLink, withDestinationURL: source)
            let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
            alert(String(localized: "Command-line tool installed"), String(localized: "Run \("repozest --help") in Terminal.") + (path.contains("/.local/bin") ? "" : "\n" + String(localized: "If Terminal can't find it, add ~/.local/bin to your PATH.")))
            cliRevision += 1
        } catch { alert(String(localized: "Couldn't install the command-line tool"), error.localizedDescription) }
    }

    func removeCLI() {
        guard cliInstalled else { return }
        try? FileManager.default.removeItem(at: Self.cliLink)
        cliRevision += 1
    }

    // MARK: Updates

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Asks GitHub Releases for a newer version. Quiet unless there is one or the user asked.
    func checkForUpdates(userInitiated: Bool) async {
        guard let repo = Bundle.main.object(forInfoDictionaryKey: "RCUpdateRepo") as? String else { return }
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        do {
            guard let release = try await Updater.latest(repo: repo, token: githubToken), Updater.isNewer(release.version, than: Self.version) else {
                if userInitiated { alert(String(localized: "RepoZest is up to date"), String(localized: "Version \(Self.version) is the newest.")) }
                return
            }
            let a = NSAlert()
            a.messageText = String(localized: "RepoZest \(release.version) is available")
            a.informativeText = String(localized: "You have \(Self.version).\n\n\(String(release.notes.prefix(600)))")
            a.addButton(withTitle: release.asset == nil ? String(localized: "Open Release Page") : String(localized: "Install and Relaunch"))
            a.addButton(withTitle: String(localized: "Later"))
            if release.asset != nil { a.addButton(withTitle: String(localized: "Open Release Page")) }
            switch a.runModal() {
            case .alertFirstButtonReturn:
                if release.asset == nil { NSWorkspace.shared.open(release.page) } else { await installUpdate(release) }
            case .alertThirdButtonReturn: NSWorkspace.shared.open(release.page)
            default: break
            }
        } catch {
            if userInitiated { alert(String(localized: "Couldn't check for updates"), message(error)) } else { append("Update check failed: \(message(error))\n") }
        }
    }

    private func installUpdate(_ release: Updater.Release) async {
        guard !running else { alert(String(localized: "A run is in progress"), String(localized: "Install the update after it finishes.")); return }
        do {
            let app = try await Updater.download(release, token: githubToken)
            try await Updater.checkSignature(of: app, matches: Bundle.main.bundleURL)
            try Updater.checkVersion(of: app, release: release.version, current: Self.version)
            guard !running else { alert(String(localized: "A run is in progress"), String(localized: "Install the update after it finishes.")); return }
            try Updater.replace(Bundle.main.bundleURL, with: app)
            Updater.relaunch(Bundle.main.bundleURL)
        } catch {
            alert(String(localized: "The update wasn't installed"), message(error) + "\n\n" + String(localized: "You can download it from the release page."))
            NSWorkspace.shared.open(release.page)
        }
    }
}

/// Installs updates from GitHub Releases. An update is installed only when it is signed by the same developer team as the
/// running copy; an ad hoc signed build (no team) never installs anything on its own.
enum Updater {
    struct Release { let version: String, notes: String, page: URL, asset: URL? }

    /// Nil when the project has no published release yet.
    static func latest(repo: String, token: String?) async throws -> Release? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await GitHub.session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 {
            // GitHub answers 404 for "no release yet" and for a project it can't see (private without a sign-in, or a
            // wrong name). Only the first means up to date, so ask whether the project itself is visible.
            req.url = URL(string: "https://api.github.com/repos/\(repo)")!
            guard ((try await GitHub.session.data(for: req)).1 as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure(String(localized: "GitHub couldn't find RepoZest's releases. If you're signed out of GitHub, sign in under Settings > GitHub and check again."))
            }
            return nil
        }
        guard status == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, let page = (json["html_url"] as? String).flatMap(URL.init) else {
            throw Failure(status.map { String(localized: "GitHub didn't answer the update check (status \(String($0))). Try again later.") }
                          ?? String(localized: "GitHub didn't answer the update check. Try again later."))
        }
        let asset = (json["assets"] as? [[String: Any]] ?? []).first { ($0["name"] as? String)?.hasSuffix(".zip") == true }
        return Release(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV")), notes: json["body"] as? String ?? "",
                       page: page, asset: (asset?[token == nil ? "browser_download_url" : "url"] as? String).flatMap(URL.init))
    }

    static func isNewer(_ a: String, than b: String) -> Bool { isNewerVersion(a, than: b) }

    static func download(_ release: Release, token: String?) async throws -> URL {
        guard let url = release.asset else { throw Failure(String(localized: "The release has no app download.")) }
        var req = URLRequest(url: url)
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization"); req.setValue("application/octet-stream", forHTTPHeaderField: "Accept") }
        let (file, _) = try await GitHub.session.download(for: req)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rc-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard try await Tool.run("/usr/bin/ditto", ["-x", "-k", file.path, dir.path]).code == 0,
              let app = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }) else {
            throw Failure(String(localized: "The download didn't contain an app."))
        }
        return app
    }

    static func team(_ app: URL) async -> String? {
        guard let r = try? await Tool.run("/usr/bin/codesign", ["-dv", app.path], log: { _ in }) else { return nil }
        return r.out.split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }
            .map { String($0.dropFirst("TeamIdentifier=".count)) }.flatMap { $0 == "not set" ? nil : $0 }
    }

    /// The update must satisfy this copy's designated requirement (same team and bundle ID, Apple-anchored) and have the same bundle ID.
    static func checkSignature(of new: URL, matches current: URL) async throws {
        guard await team(current) != nil else {
            throw Failure(String(localized: "This copy of RepoZest isn't signed with a Developer ID, so it can't check who signed the update."))
        }
        let req = (try? await Tool.run("/usr/bin/codesign", ["-d", "-r-", current.path], log: { _ in }))?.out
            .split(separator: "\n").first { $0.hasPrefix("designated => ") }.map { String($0.dropFirst("designated => ".count)) }
        guard let req, !req.isEmpty else { throw Failure(String(localized: "Couldn't read this copy's code signing requirement.")) }
        guard Bundle(url: new)?.bundleIdentifier == Bundle(url: current)?.bundleIdentifier,
              try await Tool.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(req)", new.path], log: { _ in }).code == 0 else {
            throw Failure(String(localized: "The update isn't signed by the same developer."))
        }
    }

    /// The download must be the release it came from, and newer than this copy (no downgrade to an older signed build).
    static func checkVersion(of new: URL, release: String, current: String) throws {
        let v = Bundle(url: new)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard versionMatchesRelease(v, release: release, current: current) else {
            throw Failure(String(localized: "The downloaded app isn't the version this release announced."))
        }
    }

    static func replace(_ current: URL, with new: URL) throws {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: current, resultingItemURL: &trashed)
        do { try FileManager.default.moveItem(at: new, to: current) } catch {
            if let t = trashed as URL? { try? FileManager.default.moveItem(at: t, to: current) }
            throw error
        }
    }

    static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }
}
