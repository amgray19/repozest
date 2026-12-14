import Foundation

/// An extra checkout of a repository (git worktree). Backups refuse a repository that has any.
public struct Worktree: Sendable, Equatable {
    public let path: String
    /// Why removing it could lose something, or nil when it can go.
    public let keep: String?
}

extension Engine {
    public static let extraWorktreesProblem = String(localized: "This repository has extra worktrees (git worktree list), so it can't be backed up. Remove them first.")

    /// Every worktree but the main folder.
    public func extraWorktrees(_ repo: String) async throws -> [Worktree] {
        let blocks = try await git(repo, ["worktree", "list", "--porcelain"]).components(separatedBy: "\n\n")
        var found: [Worktree] = []
        // Where this repository keeps its worktree records; also the proof that a folder is one of its worktrees.
        let common = Self.real(try await git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"]))
        for block in blocks.dropFirst() {   // git lists the main folder first
            let lines = block.split(separator: "\n").map(String.init)
            func value(_ key: String) -> String? { lines.first { $0 == key || $0.hasPrefix(key + " ") }.map { String($0.dropFirst(key.count + 1)) } }
            // Added as a linked worktree itself, this repository's own folder is in the list too: never offered.
            guard let path = value("worktree"), Self.real(path) != Self.real(repo) else { continue }
            let keep = await keepReason(repo, common: common, path: path, head: value("HEAD"), locked: value("locked"),
                                        detached: value("detached") != nil)
            found.append(Worktree(path: path, keep: keep))
        }
        return found
    }

    private static func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// A worktree's submodule repositories live in its record under .git/worktrees, which removal deletes for good.
    private static func holdsSubmodules(_ common: String, _ path: String) -> Bool {
        let records = "\(common)/worktrees"
        return ((try? FileManager.default.contentsOfDirectory(atPath: records)) ?? []).contains { name in
            guard let link = try? String(contentsOfFile: "\(records)/\(name)/gitdir", encoding: .utf8) else { return false }
            let gitFile = link.trimmingCharacters(in: .whitespacesAndNewlines)
            let folder = (gitFile as NSString).deletingLastPathComponent
            let full = gitFile.hasPrefix(".") ? "\(records)/\(name)/\(folder)" : folder
            return real(full) == real(path) && FileManager.default.fileExists(atPath: "\(records)/\(name)/modules")
        }
    }

    #if os(Windows)
    /// The drive ("E:/") or share ("//server/share") of a path when it isn't there: unplugged or unreachable.
    static func missingRoot(of path: String) -> String? {
        let p = path.replacingOccurrences(of: "\\", with: "/")
        let root: String
        if p.hasPrefix("//") { root = "//" + p.split(separator: "/").prefix(2).joined(separator: "/") }
        else if p.dropFirst().first == ":" { root = String(p.prefix(2)) + "/" }
        else { return nil }
        return FileManager.default.fileExists(atPath: root) ? nil : root
    }
    #endif

    private func keepReason(_ repo: String, common: String, path: String, head: String?, locked: String?, detached: Bool) async -> String? {
        if let locked { return locked.isEmpty ? String(localized: "locked") : String(localized: "locked: \(locked)") }
        if detached {
            // Commits only this checkout points at would be lost with it.
            let holders = try? await git(repo, ["for-each-ref", "--count=1", "--contains", head ?? "", "refs/heads", "refs/tags"])
            if holders?.isEmpty != false { return String(localized: "has commits that are on no branch") }
        }
        if Self.holdsSubmodules(common, path) { return String(localized: "has submodules whose commits would be deleted with it") }
        guard FileManager.default.fileExists(atPath: path) else {
            // A folder on a drive that isn't connected is away, not gone.
            let parts = path.split(separator: "/")
            if path.hasPrefix("/Volumes/"), parts.count > 1, !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])") {
                return String(localized: "on a drive that isn't connected")
            }
            #if os(Windows)
            if Self.missingRoot(of: path) != nil { return String(localized: "on a drive that isn't connected") }
            #endif
            return nil
        }
        // The path comes from a file inside .git, which a damaged or hostile repository controls, and the folder may have been
        // reused since: it goes to the Trash only if Git, asked there, says it is a worktree of this repository.
        let here = (try? await git(path, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"]))?
            .split(separator: "\n").map { Self.real(String($0)) }
        guard here == [Self.real(path), common] else { return String(localized: "is no longer a worktree of this repository") }
        // Not `git(_:_:)`: it trims, which would eat the leading space of " D".
        guard let status = try? await Tool.run("git", Tool.gitHardening + ["status", "--porcelain", "-z", "--untracked-files=normal"], in: path), status.code == 0 else {
            return String(localized: "couldn't be checked")
        }
        let loses = status.out.split(separator: "\0").contains { entry in
            // A deleted tracked file is still in git, and an untracked link is only a pointer.
            if entry.hasPrefix(" D ") || entry.hasPrefix("D  ") { return false }
            if entry.hasPrefix("?? ") {
                let file = "\(path)/\(entry.dropFirst(3))".trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
                return (try? FileManager.default.destinationOfSymbolicLink(atPath: file.hasSuffix("/") ? String(file.dropLast()) : file)) == nil
            }
            return true
        }
        return loses ? String(localized: "has uncommitted or untracked files") : nil
    }

    /// Moves every worktree that can safely go to the Trash (Recycle Bin on Windows), ignored files included, and forgets it.
    /// Branches and their commits stay. Each one is checked again here, not trusted from an earlier list.
    @discardableResult
    public func removeExtraWorktrees(_ repo: String) async throws -> (removed: [Worktree], kept: [Worktree]) {
        var removed: [Worktree] = [], kept: [Worktree] = []
        for tree in try await extraWorktrees(repo) {
            if tree.keep != nil { kept.append(tree); log("Kept \(tree.path): \(tree.keep!).\n"); continue }
            if FileManager.default.fileExists(atPath: tree.path) {
                #if os(Windows)
                let code = Self.recycle(tree.path)
                guard code == 0 else {
                    let why = "couldn't go to the Recycle Bin (error \(code))"
                    kept.append(Worktree(path: tree.path, keep: why)); log("Kept \(tree.path): \(why).\n"); continue
                }
                #else
                do { try FileManager.default.trashItem(at: URL(fileURLWithPath: tree.path), resultingItemURL: nil) }
                catch { kept.append(Worktree(path: tree.path, keep: String(localized: "couldn't go to the Trash: \(error.localizedDescription)"))); continue }
                #endif
            }
            try await must("git", ["worktree", "remove", "--force", tree.path], in: repo)   // the folder is gone: this only forgets it
            removed.append(tree)
        }
        return (removed, kept)
    }
}
