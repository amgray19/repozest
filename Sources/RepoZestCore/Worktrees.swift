import Foundation

/// An extra checkout of a repository (git worktree). Backups refuse a repository that has any.
public struct Worktree: Sendable, Equatable {
    public let path: String
    /// Why removing it could lose something, or nil when it can go.
    public let keep: String?
}

extension Engine {
    public static let extraWorktreesProblem = "This repository has extra worktrees (git worktree list), so it can't be backed up. Remove them first."

    /// Every worktree but the main folder.
    public func extraWorktrees(_ repo: String) async throws -> [Worktree] {
        let blocks = try await git(repo, ["worktree", "list", "--porcelain"]).components(separatedBy: "\n\n")
        var found: [Worktree] = []
        for block in blocks.dropFirst() {   // git lists the main folder first
            let lines = block.split(separator: "\n").map(String.init)
            func value(_ key: String) -> String? { lines.first { $0 == key || $0.hasPrefix(key + " ") }.map { String($0.dropFirst(key.count + 1)) } }
            guard let path = value("worktree") else { continue }
            found.append(Worktree(path: path, keep: await keepReason(repo, path: path, head: value("HEAD"), locked: value("locked"),
                                                                     detached: value("detached") != nil)))
        }
        return found
    }

    private func keepReason(_ repo: String, path: String, head: String?, locked: String?, detached: Bool) async -> String? {
        if let locked { return locked.isEmpty ? "locked" : "locked: \(locked)" }
        if detached {
            // Commits only this checkout points at would be lost with it.
            let holders = try? await git(repo, ["for-each-ref", "--count=1", "--contains", head ?? "", "refs/heads", "refs/tags"])
            if holders?.isEmpty != false { return "has commits that are on no branch" }
        }
        guard FileManager.default.fileExists(atPath: path) else {
            // A folder on a drive that isn't connected is away, not gone.
            let parts = path.split(separator: "/")
            if path.hasPrefix("/Volumes/"), parts.count > 1, !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])") {
                return "on a drive that isn't connected"
            }
            return nil
        }
        // Not `git(_:_:)`: it trims, which would eat the leading space of " D".
        guard let status = try? await Tool.run("git", ["status", "--porcelain", "-z", "--untracked-files=normal"], in: path), status.code == 0 else {
            return "couldn't be checked"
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
        return loses ? "has uncommitted or untracked files" : nil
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
                guard code == 0 else { kept.append(Worktree(path: tree.path, keep: "couldn't go to the Recycle Bin (error \(code))")); continue }
                #else
                do { try FileManager.default.trashItem(at: URL(fileURLWithPath: tree.path), resultingItemURL: nil) }
                catch { kept.append(Worktree(path: tree.path, keep: "couldn't go to the Trash: \(error.localizedDescription)")); continue }
                #endif
            }
            try await must("git", ["worktree", "remove", "--force", tree.path], in: repo)   // the folder is gone: this only forgets it
            removed.append(tree)
        }
        return (removed, kept)
    }
}
