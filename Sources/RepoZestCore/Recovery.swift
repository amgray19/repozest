import Foundation

extension Engine {
    /// Changes a clean set aside and never put back (crash, force-quit, restart). On a tree with no tracked edits they come
    /// back and this returns true; with newer edits they stay saved, since applying over those could leave conflict markers.
    /// Returns false when nothing is waiting, or another process is rewriting this repository: what is set aside is that
    /// run's. Call only while no run of this process is underway, or a live run's changes come back mid-clean.
    public func recoverAside(_ repo: String) async throws -> Bool {
        await logLeftoverKeeps(repo)
        guard let dir = try? await undoFolder(repo) else { return false }
        func waiting() async -> Bool { !((try? await git(repo, ["rev-parse", "--verify", "--quiet", Self.asideRef])) ?? "").isEmpty }
        // Looked at first, so a repository with nothing to recover gets no folder or lock file.
        var something = FileManager.default.fileExists(atPath: "\(dir)/origin-settings.json")
        if !something { something = await waiting() }
        guard something, let lock = try await lockRewrite(repo, wait: 0) else { return false }
        defer { lock.release() }
        // A failure here is reported at the end: it must not leave the set-aside changes where they are.
        var originFailure: Error?
        do { try await recoverOrigin(repo) } catch {
            originFailure = error
            log("The remote settings a clean that was cut short removed could not be restored.\n")
        }
        var back = false
        if await waiting(), !(await asideIsElsewheres(repo)) {
            guard try await git(repo, Self.trackedChanges).isEmpty else {
                throw Failure(String(localized: "Uncommitted changes from a clean that was cut short are saved under \(Self.asideRef). Commit or discard your newer edits and check again to get them back, or run \("git stash apply \(Self.asideRef)") in the repository."))
            }
            try await putBack(repo)
            back = true
        }
        if let originFailure {
            if back { log("Your uncommitted changes from a clean that was cut short are back.\n") }
            throw originFailure
        }
        return back
    }

    /// This repository's rewrite lock, or nil when another process still holds it after `wait` seconds.
    func lockRewrite(_ repo: String, wait: TimeInterval) async throws -> RewriteLock? {
        // The common git folder: linked worktrees share the set-aside ref, so they share the lock.
        let dir = try await sharedFolder(repo)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return try RewriteLock("\(dir)/rewrite.lock", wait: wait)
    }

    /// The same, for a run: it waits a few seconds (another process's check holds it briefly), then says why it can't go on.
    public func holdRewrite(_ repo: String) async throws -> RewriteLock {
        guard let lock = try await lockRewrite(repo, wait: 5) else {
            throw Failure(String(localized: "Another copy of RepoZest is working on this repository. Try again when it finishes."))
        }
        return lock
    }

    func sharedFolder(_ repo: String) async throws -> String {
        try await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) + "/repocleaner"
    }

    /// Notes which worktree the set-aside changes came from, so a check of another one never applies them there.
    func noteAsideOwner(_ repo: String) async throws {
        let dir = try await sharedFolder(repo), top = try await git(repo, ["rev-parse", "--show-toplevel"])
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Tool.exclusive { try top.write(toFile: "\(dir)/aside-owner", atomically: true, encoding: .utf8) }
    }

    private func asideIsElsewheres(_ repo: String) async -> Bool {
        guard let dir = try? await sharedFolder(repo), let owner = try? String(contentsOfFile: "\(dir)/aside-owner", encoding: .utf8),
              let top = try? await git(repo, ["rev-parse", "--show-toplevel"]) else { return false }
        return owner != top && FileManager.default.fileExists(atPath: owner)
    }

    private struct SavedSetting: Codable { let key: String, value: String? }

    /// Writes origin and branch tracking settings beside the undo points, readable by you alone (a URL can hold a token).
    /// The caller holds the rewrite lock, so no other process takes them for a cut-short run's.
    func saveOrigin(_ repo: String, _ settings: [(key: String, value: String?)]) async throws {
        guard !settings.isEmpty else { return }
        let dir = try await undoFolder(repo)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(settings.map { SavedSetting(key: $0.key, value: $0.value) })
        let file = "\(dir)/origin-settings.json"
        guard Tool.exclusive({ FileManager.default.createFile(atPath: file, contents: data, attributes: [.posixPermissions: 0o600]) }) else {
            throw Failure(String(localized: "The remote's settings could not be saved, so history was not rewritten."))
        }
    }

    func forgetSavedOrigin(_ repo: String) async {
        guard let dir = try? await undoFolder(repo) else { return }
        try? FileManager.default.removeItem(atPath: "\(dir)/origin-settings.json")
    }

    /// Adds back what a killed rewrite took. It only fills settings that have no value now, and an origin you have since
    /// pointed elsewhere drops the saved copy untouched. The caller holds the rewrite lock.
    func recoverOrigin(_ repo: String) async throws {
        guard let dir = try? await undoFolder(repo), Self.undoFolderIsPlain(repo, dir),
              FileManager.default.fileExists(atPath: "\(dir)/origin-settings.json") else { return }
        let file = "\(dir)/origin-settings.json"
        // Unreadable: the write was cut short, so filter-repo never started.
        let saved = (try? JSONDecoder().decode([SavedSetting].self, from: Data(contentsOf: URL(fileURLWithPath: file)))) ?? []
        let written = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date ?? .distantPast
        let now = await originSettings(repo)
        let url = now.first { $0.key == "remote.origin.url" }?.value
        let old = saved.first { $0.key == "remote.origin.url" }?.value
        if url == nil || url == old {
            let present = Set(now.map(\.key))
            let missing = saved.filter { !present.contains($0.key) && ($0.key.hasPrefix("remote.origin.") || $0.key.hasPrefix("branch.")) }
            let what = missing.map(\.key).joined(separator: ", ") + (old.map { " (origin was \(redact($0)))" } ?? "")
            if missing.isEmpty {
            } else if Date().timeIntervalSince(written) > Self.freshFor {
                // shortcut: a rewrite that ran over an hour before it was killed is not restored, only reported.
                // Kept: it holds the only copy of the push address and tracking settings.
                let kept = "\(dir)/origin-settings.stale.json"
                try? FileManager.default.removeItem(atPath: kept)
                try? FileManager.default.moveItem(atPath: file, toPath: kept)
                log("Saved remote settings are over an hour old, so they were not restored; you may have removed them yourself. Not set now: \(what). They are kept in \(kept).\n")
            } else {
                try await restoreOriginSettings(repo, missing.map { (key: $0.key, value: $0.value) })
                log("Restored the remote settings a clean that was cut short removed: \(what).\n")
            }
        }
        try? FileManager.default.removeItem(atPath: file)
    }

    /// How long something a run just saved is taken to be that run's.
    static let freshFor: TimeInterval = 3600
}
