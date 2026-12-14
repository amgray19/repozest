import Foundation
import Synchronization
#if os(Windows)
import WinSDK
#endif

/// One dated backup of a repository in the backup folder.
public struct BackupInfo: Sendable, Identifiable, Equatable {
    public let name: String, path: String
    public var id: String { path }
    public var isArchive: Bool { name.hasSuffix(".tar") }
    public var date: Date? { Self.date(named: name) }
    /// New stamps are UTC and end in "Z" so a timezone change never shifts them. Older stamps have no "Z" and were local time.
    /// A formatter per call: DateFormatter is not Sendable, and these run from several threads.
    static func formatter(utc: Bool, timeZone: TimeZone = .current) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc ? TimeZone(identifier: "UTC") : timeZone
        f.dateFormat = utc ? "yyyyMMddHHmmss'Z'" : "yyyyMMddHHmmss"
        return f
    }
    public static func date(named name: String, legacyTimeZone: TimeZone = .current) -> Date? {
        let rest = name.dropFirst("backup-".count)
        if rest.dropFirst(14).first == "Z" { return formatter(utc: true).date(from: String(rest.prefix(15))) }
        let legacy = formatter(utc: false, timeZone: legacyTimeZone)
        return legacy.date(from: String(rest.prefix(14)))
    }
}

public struct LargeFile: Sendable, Equatable {
    public let path: String, bytes: Int
}

public struct BackupUsage: Sendable, Equatable, Identifiable {
    public let repo: String, count: Int, bytes: Int64
    public var id: String { repo }
}

extension Engine {
    /// How long a local undo point is kept for Undo.
    public static let undoDays = 7
    /// The longest an undo point is kept as proof that an unpushed clean is ours (see `retainedUndoPoints`), and how many old ones at most.
    static let proofDays = 180, proofMaxOld = 8

    static func stamp(_ date: Date = Date()) -> String {
        BackupInfo.formatter(utc: true).string(from: date)
    }

    // MARK: Local undo

    func undoFolder(_ repo: String) async throws -> String {
        try await git(repo, ["rev-parse", "--path-format=absolute", "--git-dir"]) + "/repocleaner"
    }

    /// Every branch and tag, with the history they reach, in one verified bundle inside `.git`. The rewrite deletes
    /// the old objects, so this file is what "Undo Last Clean" restores from. Older than 7 days, it is deleted, unless the clean
    /// has not been pushed yet (see `retainedUndoPoints`; then at most `proofDays`).
    @discardableResult
    public func saveUndo(_ repo: String) async throws -> String {
        let dir = try await undoFolder(repo)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await expireUndo(repo, in: dir)
        let stamp = Self.stamp()
        var n = 0, path = "\(dir)/undo-\(stamp).bundle"
        while FileManager.default.fileExists(atPath: path) { n += 1; path = "\(dir)/undo-\(stamp)-\(n).bundle" }
        try await must("git", ["bundle", "create", "--quiet", path, "--branches", "--tags"], in: repo, shown: "git bundle create (local undo point)")
        guard try await Tool.run("git", ["bundle", "verify", "--quiet", path], in: repo).code == 0 else {
            try? FileManager.default.removeItem(atPath: path)
            throw Failure(String(localized: "The undo point could not be verified, so history was not rewritten."))
        }
        // The newest point is chosen by modification time: after a clock that moved back, the one just saved must still be it.
        let fm = FileManager.default
        let others = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("undo-") && $0.hasSuffix(".bundle") }
            .map { "\(dir)/\($0)" }.filter { $0 != path }
        if let newest = others.compactMap({ (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }).max(), newest >= Date() {
            try fm.setAttributes([.modificationDate: newest.addingTimeInterval(1)], ofItemAtPath: path)
        }
        await recordContained(repo, path)
        return path
    }

    /// Notes, beside an undo point, which remote tips each branch held ("sha ref" lines). `ownRewrites` needs that after the
    /// rewrite has deleted the branch's old commits, when git can no longer answer it.
    private func recordContained(_ repo: String, _ point: String) async {
        let remote = (try? await git(repo, ["for-each-ref", "--format=%(refname:lstrip=3) %(objectname)", "refs/remotes/origin"])) ?? ""
        var pairs = Set(((try? await seenTips(repo)) ?? [:]).map { "\($0.key) \($0.value)" })
        pairs.formUnion(remote.split(separator: "\n").map(String.init))
        var lines: [String] = []
        for pair in pairs {
            let f = pair.split(separator: " ").map(String.init)
            guard f.count == 2, f[0] != "HEAD", !f[0].hasPrefix("refs/"),
                  (try? await Tool.run("git", Tool.gitHardening + ["merge-base", "--is-ancestor", f[1], "refs/heads/\(f[0])"], in: repo))?.code == 0 else { continue }
            lines.append("\(f[1]) refs/heads/\(f[0])")
        }
        // A missing record only means a later push refuses, so a failed write is not an error.
        try? Tool.exclusive { try lines.joined(separator: "\n").write(toFile: point + ".has", atomically: true, encoding: .utf8) }
    }

    /// Deletes undo points past their time: after `undoDays`, unless the clean they hold is still unpushed (then up to `proofDays`).
    func expireUndo(_ repo: String, in dir: String) async {
        let fm = FileManager.default
        guard Self.undoFolderIsPlain(repo, dir) else { return }
        let keep = await retainedUndoPoints(repo, in: dir)
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("undo-") {
            let p = "\(dir)/\(name)"
            let bundle = name.hasSuffix(".tips") ? String(p.dropLast(5)) : name.hasSuffix(".has") ? String(p.dropLast(4)) : name.hasSuffix(".pushed") ? String(p.dropLast(7)) : p
            // A bundle's .tips and .has records go with it, by the bundle's age.
            if bundle != p, !fm.fileExists(atPath: bundle) { try? fm.removeItem(atPath: p); continue }   // its bundle is gone
            guard let d = (try? fm.attributesOfItem(atPath: bundle))?[.modificationDate] as? Date else { continue }
            if Self.undoPointExpired(d), !keep.contains(bundle) { try? fm.removeItem(atPath: p) }
        }
    }

    /// Runs the expiry for a repository that has an undo folder, without making one. Cheap when nothing is old. Called after a push
    /// and when a repository is read, so a point doesn't outlive its time just because nothing was cleaned again.
    /// False when the undo folder, the git directory above it, or the repository's `.git` is a link: deleting or writing through it
    /// could reach files outside the repository, so nothing is touched.
    static func undoFolderIsPlain(_ repo: String, _ dir: String) -> Bool {
        ![dir, (dir as NSString).deletingLastPathComponent, "\(repo)/.git"].contains { isLink($0) }
    }

    func trimUndo(_ repo: String) async {
        guard let dir = try? await undoFolder(repo), FileManager.default.fileExists(atPath: dir) else { return }
        await expireUndo(repo, in: dir)
    }

    /// After a push that went through: notes, beside each undo point, which of its clean's results origin now has, so the point
    /// stops counting as waiting to be pushed even if that remote branch is deleted later. Only what a verified push delivered.
    func recordPushed(_ repo: String) async {
        guard let dir = try? await undoFolder(repo), Self.undoFolderIsPlain(repo, dir) else { return }
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []) where name.hasPrefix("undo-") && name.hasSuffix(".bundle") {
            let path = "\(dir)/\(name)"
            guard let text = try? String(contentsOfFile: path + ".tips", encoding: .utf8) else { continue }
            var reached: [String] = []
            for line in text.split(separator: "\n") {
                let f = line.split(separator: " ", maxSplits: 1).map(String.init)
                guard f.count == 2, f[1].hasPrefix("refs/heads/"),
                      let remote = try? await git(repo, ["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(f[1].dropFirst("refs/heads/".count))"]), !remote.isEmpty else { continue }
                var has = f[0] == remote
                if !has { has = (try? await Tool.run("git", Tool.gitHardening + ["merge-base", "--is-ancestor", f[0], remote], in: repo))?.code == 0 }
                if has { reached.append(String(line)) }
            }
            guard !reached.isEmpty else { continue }
            try? Tool.exclusive { try reached.joined(separator: "\n").write(toFile: path + ".pushed", atomically: true, encoding: .utf8) }
            #if !os(Windows)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path + ".pushed")
            #endif
        }
    }

    /// Undo points older than `undoDays` that are kept because they still prove something: the clean they hold has not reached the
    /// remote, and either a local branch still descends from its result or a point that is itself kept (or under 7 days old) began
    /// from it (a second clean rewrote the first one's result). Without them, a clean left unpushed for a week would later be
    /// refused as someone else's work. Needs an origin (with none, nothing is waiting to be pushed). Never older than `proofDays`,
    /// and only the newest `proofMaxOld` count, so storage stays bounded.
    func retainedUndoPoints(_ repo: String, in dir: String) async -> Set<String> {
        let fm = FileManager.default
        var old: [(path: String, date: Date)] = [], young: [String] = []
        for n in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []) where n.hasPrefix("undo-") && n.hasSuffix(".bundle") {
            let p = "\(dir)/\(n)"
            guard let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date else { continue }
            if !Self.undoPointExpired(d) { young.append(p) }
            else if Date().timeIntervalSince(d) <= Double(Self.proofDays) * 86_400 { old.append((p, d)) }
        }
        guard !old.isEmpty, !(await origin(repo)).isEmpty else { return [] }
        old.sort { $0.date > $1.date }
        // Equal tips need no objects: a later clean deletes the earlier result's commits, so only the bundle still names them.
        func ancestor(_ a: String, _ d: String) async -> Bool {
            if a == d { return true }
            return (try? await Tool.run("git", Tool.gitHardening + ["merge-base", "--is-ancestor", a, d], in: repo))?.code == 0
        }
        func lines(_ text: String?) -> [(sha: String, ref: String)] {
            (text ?? "").split(separator: "\n").compactMap { line in
                let f = line.split(separator: " ", maxSplits: 1).map(String.init)
                return f.count == 2 && f[1].hasPrefix("refs/heads/") ? (f[0], f[1]) : nil
            }
        }
        /// Results this point's clean left that origin does not have yet.
        func unpushed(_ path: String) async -> [(sha: String, ref: String)] {
            var out: [(sha: String, ref: String)] = []
            // A push this app verified is on record: a remote branch deleted since (a merged PR, a pruned fetch) doesn't make it unpushed.
            let pushed = Set((try? String(contentsOfFile: path + ".pushed", encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [])
            for (sha, ref) in lines(try? String(contentsOfFile: path + ".tips", encoding: .utf8)) where !pushed.contains("\(sha) \(ref)") {
                let branch = String(ref.dropFirst("refs/heads/".count))
                if let remote = try? await git(repo, ["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(branch)"]), !remote.isEmpty,
                   await ancestor(sha, remote) { continue }
                out.append((sha, ref))
            }
            return out
        }
        func heads(_ path: String) async -> [String: String] {
            var m: [String: String] = [:]
            for line in ((try? await git(repo, ["bundle", "list-heads", path])) ?? "").split(separator: "\n") {
                let f = line.split(separator: " ", maxSplits: 1).map(String.init)
                if f.count == 2 { m[f[1]] = f[0] }
            }
            return m
        }
        var anchors: [[String: String]] = []   // before-heads of points that keep proof alive
        for p in young { anchors.append(await heads(p)) }
        var kept = Set<String>()
        var candidates = old
        var changed = true
        while changed, kept.count < Self.proofMaxOld {
            changed = false
            for (i, point) in candidates.enumerated() where kept.count < Self.proofMaxOld {
                let results = await unpushed(point.path)
                var live = false
                for (sha, ref) in results {
                    // Derived from the clean's result here, or a kept / recent point began from it.
                    if let now = try? await git(repo, ["rev-parse", "--verify", "--quiet", ref]), await ancestor(sha, now) { live = true; break }
                    for a in anchors { if let before = a[ref], await ancestor(sha, before) { live = true; break } }
                    if live { break }
                }
                guard live else { continue }
                kept.insert(point.path); anchors.append(await heads(point.path))
                candidates.remove(at: i); changed = true; break
            }
        }
        return kept
    }

    /// Every undo point that can still prove a clean is ours: the last 7 days, plus the retained older ones. Newest first.
    func proofPoints(_ repo: String) async -> [(path: String, date: Date)] {
        guard let dir = try? await undoFolder(repo) else { return [] }
        let keep = await retainedUndoPoints(repo, in: dir)
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("undo-") && $0.hasSuffix(".bundle") }
            .compactMap { n -> (path: String, date: Date)? in
                let p = "\(dir)/\(n)"
                guard let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date else { return nil }
                return !Self.undoPointExpired(d) || keep.contains(p) ? (p, d) : nil
            }.sorted { $0.date > $1.date }
    }

    /// The newest undo point from the last 7 days.
    public func undoPoint(_ repo: String) async -> (path: String, date: Date)? { await undoPoints(repo).first }

    /// Every undo point from the last 7 days, newest first.
    func undoPoints(_ repo: String) async -> [(path: String, date: Date)] {
        guard let dir = try? await undoFolder(repo) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasPrefix("undo-") && $0.hasSuffix(".bundle") }
            // By modification time, not name: names carry local time, which repeats or runs backward across DST and travel.
            .map { n -> (path: String, date: Date) in
                let p = "\(dir)/\(n)"
                return (p, ((try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date) ?? .distantPast)
            }
            .filter { !Self.undoPointExpired($0.date) }.sorted { $0.date > $1.date }
    }

    /// True once an undo point is older than `undoDays`.
    public static func undoPointExpired(_ date: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(date) > Double(undoDays) * 86_400
    }

    /// A branch or tag that Undo would delete or move back, with the commits only it holds.
    public struct UndoLoss: Sendable, Equatable {
        public let ref: String, commits: Int, added: Bool
        public var line: String {
            let branch = ref.hasPrefix("refs/heads/"), name = String(ref.dropFirst(branch ? 11 : 10))
            // One key per whole line; the singular is separate so the CLI and tests, which have no stringsdict, read right.
            return switch (branch, added, commits == 1) {
            case (true, true, true): String(localized: "Branch \(name): created since the clean, 1 commit not in the undo point")
            case (true, true, false): String(localized: "Branch \(name): created since the clean, \(commits) commits not in the undo point")
            case (true, false, true): String(localized: "Branch \(name): moved since the clean, 1 commit not in the undo point")
            case (true, false, false): String(localized: "Branch \(name): moved since the clean, \(commits) commits not in the undo point")
            case (false, true, true): String(localized: "Tag \(name): created since the clean, 1 commit not in the undo point")
            case (false, true, false): String(localized: "Tag \(name): created since the clean, \(commits) commits not in the undo point")
            case (false, false, true): String(localized: "Tag \(name): moved since the clean, 1 commit not in the undo point")
            case (false, false, false): String(localized: "Tag \(name): moved since the clean, \(commits) commits not in the undo point")
            }
        }
    }

    /// The newest undo point was made within the hour, has no tip record, and holds exactly the branches and tags there are
    /// now: it is the safety copy just taken. An older one is left alone, so its age never cuts short this run's Undo.
    func hasUnusedUndoPoint(_ repo: String) async -> Bool {
        guard let point = await undoPoint(repo), Date().timeIntervalSince(point.date) < Self.freshFor,
              !FileManager.default.fileExists(atPath: point.path + ".tips"),
              let held = try? await git(repo, ["bundle", "list-heads", point.path]),
              let now = try? await git(repo, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/tags"]) else { return false }
        return Set(held.split(separator: "\n")) == Set(now.split(separator: "\n"))
    }

    /// Every branch and tag tip as it stands now, written next to the newest undo bundle. Called when a rewrite finishes.
    func recordUndoTips(_ repo: String) async {
        guard let point = await undoPoint(repo) else { return }
        do {
            let tips = try await git(repo, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/tags"])
            try Tool.exclusive { try tips.write(toFile: point.path + ".tips", atomically: true, encoding: .utf8) }
        } catch {
            log("The undo tip record was not saved, so Undo will list every branch and tag not in the undo point: \(error.localizedDescription)\n")
        }
    }

    /// What Undo would throw away: branches and tags made, or moved, after the clean. Empty when nothing changed.
    /// Without a tip record (its write failed, or the app quit first), every branch and tag that differs from the undo point is
    /// listed: nothing tells a clean's changes from yours, so Undo asks first.
    public func undoLosses(_ repo: String) async throws -> [UndoLoss] {
        guard let point = await undoPoint(repo) else { return [] }
        let tips = try? String(contentsOfFile: point.path + ".tips", encoding: .utf8)
        // Same "sha ref" lines as the tip record; refs in the bundle are skipped below, since a clean moves them all.
        var text = tips ?? ""
        if tips == nil { text = (try? await git(repo, ["bundle", "list-heads", point.path])) ?? "" }
        var recorded: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1).map(String.init)
            if f.count == 2 { recorded[f[1]] = f[0] }
        }
        var known: [String] = []
        for sha in Set(recorded.values) where (try? await Tool.run("git", ["cat-file", "-e", sha + "^{commit}"], in: repo))?.code == 0 { known.append(sha) }
        var losses: [UndoLoss] = []
        for line in try await git(repo, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/tags"]).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard f.count == 2, recorded[f[1]] != f[0] else { continue }
            let n = Int(try await git(repo, ["rev-list", "--count", f[1]] + (known.isEmpty ? [] : ["--not"] + known))) ?? 0
            losses.append(UndoLoss(ref: f[1], commits: n, added: recorded[f[1]] == nil))
        }
        return losses
    }

    /// Puts every branch and tag back where they were before the last clean. Local only: a pushed clean stays on the remote.
    /// Refuses, listing what would be lost, when branches or tags changed after the clean, unless `force` is set.
    public func undo(_ repo: String, force: Bool = false) async throws {
        guard let point = await undoPoint(repo) else { throw Failure(String(localized: "There's no undo point from the last \(Self.undoDays) days.")) }
        let losses = try await undoLosses(repo)
        if !force, !losses.isEmpty {
            throw Failure(String(localized: "Undo would lose work done since the clean, so nothing was undone: \(losses.map(\.line).joined(separator: "; "))."))
        }
        // Untracked files still count: the restored history can hold a file at the same path (a .env that a clean
        // removed from history but kept on disk) and would overwrite it. Finder's .DS_Store is the one exception.
        guard try await git(repo, ["--no-optional-locks", "status", "--porcelain", "--", ".", ":(glob,exclude)**/.DS_Store"]).isEmpty else {
            throw Failure(String(localized: "Uncommitted or untracked files, so nothing was undone. Commit them, or set them aside with \("git stash -u"), first."))
        }
        // status hides ignored files too, and secret removal ignores the copy it keeps: reset --hard would write the old committed file over it.
        let heads = try await git(repo, ["bundle", "unbundle", point.path]).split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
        if let current = try? await git(repo, ["symbolic-ref", "--quiet", "HEAD"]), let sha = heads.first(where: { $0.count == 2 && $0[1] == current })?[0] {
            let ignored = Set(try await git(repo, ["ls-files", "-z", "--others", "--ignored", "--exclude-standard"]).split(separator: "\0").map(String.init))
            let inTheWay = try await git(repo, ["ls-tree", "-r", "-z", "--name-only", sha]).split(separator: "\0").map(String.init).filter { ignored.contains($0) }
            guard inTheWay.isEmpty else {
                throw Failure(String(localized: "Files on this Mac that the restored history would overwrite, so nothing was undone: \(inTheWay.prefix(5).joined(separator: ", ")). Move them aside, then undo."))
            }
        }
        let saved = Set(try await git(repo, ["bundle", "list-heads", point.path]).split(separator: "\n")
            .compactMap { $0.split(separator: " ").last.map(String.init) })
        try await must("git", ["fetch", "--quiet", "--update-head-ok", "--force", "--no-tags", point.path,
                               "+refs/heads/*:refs/heads/*", "+refs/tags/*:refs/tags/*"], in: repo, shown: "git fetch (from the undo point)")
        let head = try await Tool.run("git", ["symbolic-ref", "--quiet", "HEAD"], in: repo).out.trimmingCharacters(in: .whitespacesAndNewlines)
        // Branches the clean created (from remote-only branches) did not exist before it.
        for ref in try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/heads", "refs/tags"]).split(separator: "\n").map(String.init)
        where !saved.contains(ref) && ref != head {
            try await must("git", ["update-ref", "-d", ref], in: repo)
        }
        try await must("git", ["reset", "--hard", "--quiet", "HEAD"], in: repo)
        try FileManager.default.removeItem(atPath: point.path)
        try? FileManager.default.removeItem(atPath: point.path + ".tips")
        try? FileManager.default.removeItem(atPath: point.path + ".has")
        log("Undone: branches and tags are back where they were before the clean.\n")
    }

    // MARK: Backup checks and cleanup

    /// Opens the backup as Git would and compares its commit count with the original. An archive's `.git` is
    /// unpacked to a scratch folder on this Mac for the check, then deleted.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    public func verifyBackup(_ dest: String, of repo: String) async throws {
        let expected = try await git(repo, ["rev-list", "--all", "--count"])
        let refList = ["for-each-ref", "--format=%(objectname) %(refname)"]
        let refs = try await git(repo, refList)
        func check(_ copy: String) async throws -> Bool {
            guard !Self.isLink("\(copy)/.git") else {
                throw Failure(String(localized: "\(".git") is a link to another place, so a backup would not hold your history. Move the real data there, or clean a separate clone."))
            }
            let (problem, excused) = try await fsck(copy)
            if let problem {
                throw Failure(String(localized: "The backup at \(dest) didn't pass git fsck (\(problem)), so history was not rewritten."))
            }
            let n = try? await git(copy, ["rev-list", "--all", "--count"])
            guard n == expected else {
                throw Failure(n.map { String(localized: "The backup at \(dest) has \($0) commits and the repository has \(String(describing: expected)), so history was not rewritten.") }
                          ?? String(localized: "The backup at \(dest) has no readable commits and the repository has \(String(describing: expected)), so history was not rewritten."))
            }
            guard try await git(copy, refList) == refs else {
                throw Failure(String(localized: "The backup at \(dest) doesn't have the same branches and tags as the repository, so history was not rewritten."))
            }
            return excused
        }
        var emptyTreeOnly = false
        if dest.hasSuffix(".tar") {
            let name = (repo as NSString).lastPathComponent
            try await scratch { dir in
                try await extract(dest, "./\(Self.tarLiteral(name))/.git", into: dir, shown: "tar -x (checking the backup)")
                emptyTreeOnly = try await check("\(dir)/\(name)")
            }
        } else {
            emptyTreeOnly = try await check(dest)
        }
        log("Backup checked: \(expected) commits, git fsck passed\(emptyTreeOnly ? " (git's empty tree isn't stored, which is harmless)" : "").\n")
    }

    /// `problem` is fsck's first finding, or nil when the copy passes; `emptyTreeOnly` when it passed on the excuse below.
    private func fsck(_ copy: String) async throws -> (problem: String?, emptyTreeOnly: Bool) {
        // Errors and findings together: fsck reports some damage only on stderr.
        let said = Mutex("")
        // --git-dir: a damaged copy inside another repository must not be answered for by that one.
        let code = try await Tool.run("git", ["--git-dir", "\(copy)/.git", "fsck", "--no-dangling", "--no-progress"], in: copy, env: Self.englishEnv,
                                      log: { t in said.withLock { $0 += t } }).code
        // Git treats the empty tree as always present and often never stores it, so fsck reports it missing
        // (an old reflog entry is enough) in a repository that is whole. Any other finding still fails.
        let lines = said.withLock { $0 }.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let found = lines.filter { $0 != "missing tree \(Self.emptyTree)" }
        // A failure is excused only when the exit code is 2 (a reachable object is missing; damaged packs, refs,
        // and objects set other bits) and fsck named the empty tree and said nothing else at all.
        let excused = code == 2 && found.isEmpty && !lines.isEmpty
        return (code == 0 || excused ? nil : found.first ?? "exit \(code)", excused)
    }

    /// The same list, read off the main thread: a network backup folder can take seconds to answer while it's busy.
    @concurrent public func listBackups(_ repo: String) async -> [BackupInfo] { backups(repo) }

    /// This repo's backup folder: its name plus a short hash of its full path, so two repos with the same folder
    /// name never share one.
    func backupFolder(_ repo: String) -> String? {
        guard let base = backupBase, !base.isEmpty else { return nil }
        var h: UInt64 = 0xcbf29ce484222325   // FNV-1a: stable across launches, unlike Hashable
        for b in URL(fileURLWithPath: repo).resolvingSymlinksInPath().path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return "\(base)/\((repo as NSString).lastPathComponent)-\(String(format: "%08x", UInt32(truncatingIfNeeded: h)))"
    }

    private func backupEntries(in folder: String) -> [BackupInfo] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { $0.hasPrefix("backup-") && !$0.hasSuffix(".partial") }
            .map { BackupInfo(name: $0, path: "\(folder)/\($0)") }
    }

    /// Newest first, by modification time: names carry local time, which repeats or runs backward across DST and travel.
    private func newestFirst(_ list: [BackupInfo]) -> [BackupInfo] {
        // One stat per backup, not per comparison: the folder is often a network share.
        list.map { b in (b, ((try? FileManager.default.attributesOfItem(atPath: b.path))?[.modificationDate] as? Date) ?? .distantPast) }
            .sorted { ($0.1, $0.0.name) > ($1.1, $1.0.name) }.map(\.0)
    }

    /// Also lists the old name-only folder, so backups made before folders were keyed by path are still found.
    /// shortcut: that old folder may hold another same-named repo's backups (they were never told apart); it is
    /// never pruned, and the risk fades as old backups age out.
    public func backups(_ repo: String) -> [BackupInfo] {
        guard let folder = backupFolder(repo), let base = backupBase else { return [] }
        return newestFirst(backupEntries(in: folder) + backupEntries(in: "\(base)/\((repo as NSString).lastPathComponent)"))
    }

    /// Deletes all but the newest `keep` backups of this repo. Zero keeps everything.
    /// `sparing` names the backup just made and checked: it stays, and counts toward `keep`, even when a clock that moved
    /// back makes older ones look newer.
    public func pruneBackups(_ repo: String, keep: Int, sparing: String? = nil) {
        guard keep > 0 else { return }
        // Only this repo's own folder: the old name-only folder may hold another repo's backups.
        guard let folder = backupFolder(repo) else { return }
        for old in newestFirst(backupEntries(in: folder)).filter({ $0.name != sparing }).dropFirst(sparing == nil ? keep : keep - 1) {
            do { try FileManager.default.removeItem(atPath: old.path); log("Removed old backup \(old.name)\n") }
            catch { log("Could not remove old backup \(old.path): \(error.localizedDescription)\n") }
        }
    }

    /// Replaces the repository folder with a backup. The current folder goes to the Trash first and comes back if the restore fails.
    /// On Windows it moves aside to a sibling folder instead, and goes to the Recycle Bin once the restore succeeds.
    @discardableResult
    public func restore(_ repo: String, from backup: BackupInfo) async throws -> URL? {
        let fm = FileManager.default
        let original = URL(fileURLWithPath: repo)
        var trashed: NSURL?
        #if os(Windows)
        // FileManager.trashItem is unimplemented on Windows, and the Recycle Bin gives no reliable way back: the current folder
        // moves aside to a sibling, which comes back if the restore fails and goes to the Recycle Bin once it succeeds.
        if backup.isArchive { try Self.checkArchivable(repo) }   // before anything moves
        // The backup unpacks beside the repository and the two swap only once it is all there, so a killed engine or a
        // power cut leaves the current folder where it was. shortcut: a cut between the two renames still needs a hand.
        let staging = original.deletingLastPathComponent().appendingPathComponent(".rz-restore-\(Self.stamp())")   // short, for long paths inside
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let unpacked = staging.appendingPathComponent(original.lastPathComponent)
        #else
        do { try fm.trashItem(at: original, resultingItemURL: &trashed) }
        catch { throw Failure(String(localized: "Couldn't move the current folder to the Trash, so nothing was restored: \(error.localizedDescription)")) }
        let staging = original.deletingLastPathComponent(), unpacked = original
        #endif
        do {
            if backup.isArchive {
                try await extract(backup.path, "./\(Self.tarLiteral(original.lastPathComponent))", into: staging.path,
                                  shown: "tar -x \(backup.name)")
            } else {
                try fm.createDirectory(at: unpacked, withIntermediateDirectories: false)
                #if os(Windows)
                log("$ copy \(backup.name)\n")
                try Self.copyFolder(backup.path, to: unpacked.path)
                #else
                try await must("rsync", ["-a", backup.path + "/", repo + "/"], shown: "rsync \(backup.name)")
                #endif
            }
            guard fm.fileExists(atPath: "\(unpacked.path)/.git") else { throw Failure(String(localized: "The backup didn't contain \(original.lastPathComponent)/.git.")) }
            // A backup can lose files after it was checked. Browsing one in Finder leaves .DS_Store files, which fsck refuses.
            let refs = "\(unpacked.path)/.git/refs"
            for name in fm.enumerator(atPath: refs)?.allObjects as? [String] ?? [] where (name as NSString).lastPathComponent == ".DS_Store" {
                try? fm.removeItem(atPath: "\(refs)/\(name)")
            }
            if let problem = try await fsck(unpacked.path).problem {
                throw Failure(String(localized: "The backup \(backup.name) didn't pass git fsck (\(problem)), so nothing was restored."))
            }
            #if os(Windows)
            var aside = original.deletingLastPathComponent().appendingPathComponent("\(original.lastPathComponent) (replaced \(Self.stamp()))")
            while fm.fileExists(atPath: aside.path) { aside = URL(fileURLWithPath: aside.path + "-1") }
            do { try fm.moveItem(at: original, to: aside); trashed = aside as NSURL }
            catch { throw Failure("Couldn't move the current folder aside, so nothing was restored: \(error.localizedDescription)") }
            try fm.moveItem(at: unpacked, to: original)
            #endif
        } catch {
            #if os(Windows)
            if trashed != nil { try? fm.removeItem(at: original) }   // otherwise the current folder never moved
            #else
            try? fm.removeItem(at: original)
            #endif
            if let t = trashed as URL? {
                do { try fm.moveItem(at: t, to: original) }
                catch let back {
                    #if os(Windows)
                    log("Could not put \(original.lastPathComponent) back from \(t.path): \(back.localizedDescription)\n")
                    throw Failure("\(error.localizedDescription) Your original folder is still at \(t.path); "
                                  + "it could not be moved back: \(back.localizedDescription)")
                    #else
                    log("Could not put \(original.lastPathComponent) back from the Trash: \(back.localizedDescription)\n")
                    throw Failure(String(localized: "\(error.localizedDescription)\nYour original folder is still in the Trash at \(t.path); it could not be moved back: \(back.localizedDescription)"))
                    #endif
                }
            }
            throw error
        }
        #if os(Windows)
        // Not left beside the repository: a full copy there would show up in scans as a second repository.
        let code = (trashed as URL?).map { Self.recycle($0.path) } ?? -1
        if code == 0 {
            log("Restored \(original.lastPathComponent) from \(backup.name). The replaced folder is in the Recycle Bin.\n")
            return nil
        }
        log("Restored \(original.lastPathComponent) from \(backup.name). The replaced folder couldn't go to the Recycle Bin (error \(code)) "
            + "and is at \((trashed as URL?)?.path ?? "").\n")
        #else
        log("Restored \(original.lastPathComponent) from \(backup.name). The replaced folder is in the Trash.\n")
        #endif
        return trashed as URL?
    }

    #if os(Windows)
    /// Sends an item to the Recycle Bin: 0 once it is gone from `path`, else SHFileOperationW's error (-1 if it reported
    /// success but the item is still there). Windows asks first if the item is too big for the Recycle Bin, rather than
    /// deleting it outright.
    static func recycle(_ path: String) -> Int32 {
        // Git for Windows makes its object files read-only, and the shell refuses to recycle those without asking.
        walk(URL(fileURLWithPath: path)) { url, _, isFolder in
            if !isFolder, reparseTag(url.path) == nil {
                url.path.withCString(encodedAs: UTF16.self) { p in
                    let a = GetFileAttributesW(p)
                    if a != INVALID_FILE_ATTRIBUTES, a & DWORD(FILE_ATTRIBUTE_READONLY) != 0 { _ = SetFileAttributesW(p, a & ~DWORD(FILE_ATTRIBUTE_READONLY)) }
                }
            }
            return isFolder
        }
        var from = Array(path.replacingOccurrences(of: "/", with: "\\").utf16) + [0, 0]   // a list ending in two nulls
        let code = from.withUnsafeMutableBufferPointer { f in
            var op = SHFILEOPSTRUCTW()
            op.wFunc = UINT(FO_DELETE)
            op.pFrom = UnsafePointer(f.baseAddress)
            op.fFlags = FILEOP_FLAGS(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_WANTNUKEWARNING | FOF_SILENT | FOF_NOERRORUI)
            return SHFileOperationW(&op)
        }
        return code != 0 ? code : FileManager.default.fileExists(atPath: path) ? -1 : 0
    }

    /// Git for Windows marks .git hidden; a copied folder keeps that.
    static func keepHidden(from src: String, to dst: String) {
        let hidden = DWORD(FILE_ATTRIBUTE_HIDDEN)
        let a = src.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard a != INVALID_FILE_ATTRIBUTES, a & hidden != 0 else { return }
        dst.withCString(encodedAs: UTF16.self) { d in _ = SetFileAttributesW(d, GetFileAttributesW(d) | hidden) }
    }
    #endif

    /// `rsync -a src/ dst/` in Swift, for Windows: copies what is in `src` into the existing folder `dst`. Items named in
    /// `names` are skipped at any depth and `rootPaths` ("/"-separated, relative to `src`) only there, like rsync's
    /// --exclude=name and --exclude=/path. Links are copied as links. Any item that can't be read or copied stops the copy
    /// with an error, so a backup is never silently incomplete. On Windows a symbolic link is recreated and a junction or
    /// other link stops the copy: following one could pull data from outside the repository into a backup.
    /// Not gated to Windows, so its tests also run on the Mac.
    static func copyFolder(_ src: String, to dst: String, skipping names: Set<String> = [], skippingFromRoot rootPaths: Set<String> = []) throws {
        let fm = FileManager.default
        func copy(_ rel: String) throws {
            for name in try fm.contentsOfDirectory(atPath: rel.isEmpty ? src : "\(src)/\(rel)") {
                let item = rel.isEmpty ? name : "\(rel)/\(name)"
                guard !names.contains(name), !rootPaths.contains(item) else { continue }
                #if os(Windows)
                if let tag = Engine.reparseTag("\(src)/\(item)") {
                    guard tag == 0xA000_000C, let target = try? fm.destinationOfSymbolicLink(atPath: "\(src)/\(item)") else {   // IO_REPARSE_TAG_SYMLINK
                        throw Failure("\(src)/\(item) is a junction or another kind of link RepoZest won't follow, so the copy stopped. "
                                      + "Remove it, or replace it with a symbolic link, then try again.")
                    }
                    do { try fm.createSymbolicLink(atPath: "\(dst)/\(item)", withDestinationPath: target) }
                    catch {
                        throw Failure("Couldn't recreate the symbolic link \(item), so the copy stopped: Windows lets only administrators, "
                                      + "or anyone with Developer Mode on, create one. \(error.localizedDescription)")
                    }
                    continue
                }
                #endif
                // attributesOfItem doesn't follow links, so a linked folder is copied as the link.
                if try fm.attributesOfItem(atPath: "\(src)/\(item)")[.type] as? FileAttributeType == .typeDirectory {
                    try fm.createDirectory(atPath: "\(dst)/\(item)", withIntermediateDirectories: false)
                    #if os(Windows)
                    keepHidden(from: "\(src)/\(item)", to: "\(dst)/\(item)")
                    #endif
                    try copy(item)
                } else {
                    try fm.copyItem(atPath: "\(src)/\(item)", toPath: "\(dst)/\(item)")
                }
            }
        }
        try copy("")
    }

    // MARK: Large files

    /// Files in the history in scope that are bigger than GitHub accepts, found before a push instead of after it fails.
    public func largeFiles(_ repo: String, over limit: Int = 100 * 1024 * 1024) async throws -> [LargeFile] {
        // Parsed as it streams (whole lines per call), so only the big blobs are kept, not a split of every object.
        let kept = Mutex([String: Int]())
        let r = try await Tool.run("git", ["cat-file", "--batch-all-objects", "--batch-check=%(objecttype) %(objectsize) %(objectname)"],
                                   in: repo, log: { chunk in
            for line in chunk.split(separator: "\n") {
                let f = line.split(separator: " ")
                if f.count == 3, f[0] == "blob", let size = Int(f[1]), size > limit { kept.withLock { $0[String(f[2])] = size } }
            }
        }, collect: false)
        guard r.code == 0 else { throw Failure(String(localized: "git cat-file failed (exit \(String(r.code))) in \((repo as NSString).lastPathComponent)")) }
        var big = kept.withLock { $0 }
        guard !big.isEmpty else { return [] }
        // Only blobs the pushed refs reach count; leftovers from before a rewrite never leave this Mac.
        var found: [LargeFile] = []
        for line in try await git(repo, ["rev-list", "--objects"] + scope.revisions).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1)
            if f.count == 2, let size = big.removeValue(forKey: String(f[0])) { found.append(LargeFile(path: String(f[1]), bytes: size)) }
        }
        return found.sorted { $0.bytes > $1.bytes }
    }
}

extension Engine {
    /// Space used in the backup folder, per repository. Walks every file, so it runs off the main actor.
    @concurrent public static func backupUsage(in base: String) async -> [BackupUsage] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: base)) ?? []).filter { !$0.hasPrefix(".") }.compactMap { repo in
            let folder = URL(fileURLWithPath: base).appendingPathComponent(repo)
            let items = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("backup-") }
            guard !items.isEmpty else { return nil }
            var bytes: Int64 = 0
            #if os(Windows)
            Engine.walk(folder) { url, _, isFolder in   // never follows a junction or link
                if !isFolder { bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
                return isFolder
            }
            #else
            if let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) {
                for case let url as URL in e {
                    let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
                    bytes += Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
                }
            }
            #endif
            return BackupUsage(repo: repo, count: items.filter { !$0.hasSuffix(".partial") }.count, bytes: bytes)
        }
        .sorted { $0.bytes > $1.bytes }
    }
}

extension Engine {
    /// Sets the modification time of a file or folder. Best effort: a share may refuse, and the backup is still good.
    static func setModified(_ date: Date, at path: String) {
        #if os(Windows)
        // Windows Foundation can't set a folder's dates, and a file-by-file backup is a folder.
        var p = path.replacingOccurrences(of: "/", with: "\\")
        if Tool.isAbsolute(p), !p.hasPrefix(#"\\"#) { p = #"\\?\"# + p }
        let h = p.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_WRITE_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        guard let h, h != INVALID_HANDLE_VALUE else { return }
        defer { CloseHandle(h) }
        let ticks = UInt64((date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000)   // 100 ns since 1601
        var time = FILETIME(dwLowDateTime: DWORD(truncatingIfNeeded: ticks), dwHighDateTime: DWORD(truncatingIfNeeded: ticks >> 32))
        _ = SetFileTime(h, nil, nil, &time)
        #else
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        #endif
    }
}
