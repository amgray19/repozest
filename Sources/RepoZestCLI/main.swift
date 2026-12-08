import Foundation
import RepoZestCore

// repozest: the RepoZest engine in Terminal, with the app's profiles and backup settings.

let usage = """
usage: repozest <command> [options] [path ...]

  status [path ...]        what each repository needs (default: the app's list)
  preview <path>           every commit the clean would change
  share <path>             how much of the history AI tools touched
  clean <path> [--push] [--yes] [--no-backup]
                           back up, save an undo point, clean, verify, and with --push force-push
  undo <path>              put branches and tags back as they were before the last clean (7 days)
  secrets <path>           list keys, tokens, and credential files in the history
  hook install|remove <path>
                           a commit-msg hook that keeps new commits clean
  scan <folder>            find repositories under a folder that need cleaning

Profiles, the backup folder, and other settings come from the RepoZest app.
--data-folder <dir> reads profiles and the list from another folder.
"""

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data("repozest: \(s)\n".utf8)); exit(1) }
func say(_ s: String) { print(s) }

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ f: String) -> Bool { if let i = args.firstIndex(of: f) { args.remove(at: i); return true }; return false }
func option(_ f: String) -> String? {
    guard let i = args.firstIndex(of: f), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
if args.isEmpty || flag("--help") || flag("-h") { say(usage); exit(0) }
let push = flag("--push"), yes = flag("--yes"), noBackup = flag("--no-backup")
let dataFolder = option("--data-folder").map { URL(fileURLWithPath: $0) }
    ?? Migration.appSupport.appendingPathComponent("RepoZest")
let command = args.removeFirst()

struct SavedProfiles: Decodable { var profiles: [Profile]; var defaultID: UUID? }
struct SavedRepo: Decodable { var path: String; var profile: UUID?; var scope: Scope?; var method: String? }
let defaults = UserDefaults(suiteName: "com.leftwardlabs.repozest") ?? .standard
let profilesURL = dataFolder.appendingPathComponent("profiles.json")
let saved: SavedProfiles? = {
    guard let data = try? Data(contentsOf: profilesURL) else { return nil }
    do { return try JSONDecoder().decode(SavedProfiles.self, from: data) } catch {
        FileHandle.standardError.write(Data("Warning: \(profilesURL.path) is unreadable, so the global Git identity is used instead of your profiles.\n".utf8))
        return nil
    }
}()
let reposURL = dataFolder.appendingPathComponent("repos.json")
let list: [SavedRepo] = {
    guard let data = try? Data(contentsOf: reposURL) else { return [] }
    guard let entries = try? JSONDecoder().decode([Lossy<SavedRepo>].self, from: data) else {
        FileHandle.standardError.write(Data("Warning: \(reposURL.path) is unreadable, so the app's list, profile choices, and scopes are not used.\n".utf8))
        return []
    }
    let kept = entries.compactMap(\.value)
    if kept.count < entries.count {
        FileHandle.standardError.write(Data("Warning: \(plural(entries.count - kept.count, "entry", "entries")) in \(reposURL.path) couldn't be read and \(entries.count - kept.count == 1 ? "is" : "are") skipped.\n".utf8))
    }
    return kept
}()

let filterRepo: String = {
    // The executable's real path, never argv[0]: run from PATH that is a bare name, which would resolve against the
    // current folder and could pick up a Resources/git-filter-repo inside the repository being cleaned.
    let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: "/nonexistent")).resolvingSymlinksInPath()
    let bundled = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/git-filter-repo").path
    if FileManager.default.fileExists(atPath: bundled) { return bundled }
    if let env = ProcessInfo.processInfo.environment["RC_FILTER_REPO"] { return env }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/git-filter-repo").path
}()

func profile(for path: String) async -> Profile {
    let override = list.first { $0.path == path }?.profile
    if let s = saved, let p = Profile.resolve(path, in: s.profiles, defaultID: s.defaultID, override: override) { return p }
    return Profile(label: "Personal", identity: await Engine.identity())
}

func engine(for path: String) async -> (Engine, Profile) {
    let p = await profile(for: path)
    let backups = !noBackup && (defaults.object(forKey: "backupsEnabled") as? Bool ?? true)
    let folder = defaults.string(forKey: "backupFolder").flatMap { $0.isEmpty ? nil : $0 }
    var e = Engine(backupBase: backups ? folder : nil, filterRepo: filterRepo, rules: p.rules(extraAI: (defaults.stringArray(forKey: "extraAIPatterns") ?? []) + ((defaults.object(forKey: "useRemoteAI") as? Bool ?? true) ? defaults.stringArray(forKey: "remoteAI") ?? [] : [])),
                   backupMode: BackupMode(rawValue: defaults.string(forKey: "backupMode") ?? "") ?? .archive) { s in
        FileHandle.standardError.write(Data(s.utf8))
    }
    e.keepBackups = defaults.integer(forKey: "keepBackups")
    e.scope = list.first { $0.path == path }?.scope ?? Scope()
    return (e, p)
}

func root(_ path: String) async -> String {
    let full = URL(fileURLWithPath: path).standardizedFileURL.path
    let (e, _) = await engine(for: full)
    guard let r = await e.root(of: full) else { fail("\(path) is not a Git repository") }
    return r
}

func describe(_ path: String, _ i: Inspection) -> String {
    let a = i.analysis
    let state = i.isClean ? "clean" : "\(a.trailers) AI co-author lines, \(a.footers) AI footers, \(a.toClaim) commits to claim, \(i.finderFiles) commits with .DS_Store files"
    #if os(Windows)
    let shown = path   // no abbreviatingWithTildeInPath in Windows Foundation
    #else
    let shown = (path as NSString).abbreviatingWithTildeInPath
    #endif
    return "\(shown): \(state)\(i.dirty ? ", uncommitted changes" : "")"
}

func confirm(_ q: String) -> Bool {
    if yes { return true }
    print("\(q) [y/N] ", terminator: "")
    return readLine()?.lowercased().hasPrefix("y") == true
}

func target() async -> String {
    guard let p = args.first else { fail("\(command) needs a repository path\n\n\(usage)") }
    return await root(p)
}

do {
    switch command {
    case "status":
        let paths = args.isEmpty ? list.map(\.path) : args
        if paths.isEmpty { fail("No repositories given, and the app's list is empty.") }
        for p in paths {
            // Not root(): one saved repository on a disconnected drive must not stop the rest from being reported.
            let full = URL(fileURLWithPath: p).standardizedFileURL.path
            guard let r = await engine(for: full).0.root(of: full) else { say("\(p): not available"); continue }
            let (e, _) = await engine(for: r)
            say(describe(r, try await e.inspect(r)))
        }

    case "preview":
        let r = await target()
        let (e, _) = await engine(for: r)
        let plan = e.rules.plan(try await e.commits(r))
        say("\(plural(plan.count, "commit changes", "commits change")):")
        for c in plan {
            say("\(c.sha.prefix(8))  \(c.subject)")
            if let to = c.newAuthor { say("          author \(c.author) -> \(to)") }
            for l in c.removedTrailers + c.removedFooters { say("          - \(l)") }
        }

    case "share":
        let r = await target()
        let (e, _) = await engine(for: r)
        let s = e.rules.aiShare(try await e.commits(r))
        say("\(s.percent)% of \(plural(s.commits, "commit", "commits")) had an AI tool as author, co-author, or footer.")
        for (tool, n) in s.byTool.sorted(by: { $0.value > $1.value }) { say("  \(tool): \(n)") }

    case "clean":
        let r = await target()
        let (e, p) = await engine(for: r)
        guard p.identity.isSet else { fail("The \(p.label) profile has no name and email. Set them in the RepoZest app.") }
        say("Profile \(p.label): commits become \(p.identity.line)")
        if await e.writeAccess(r) == .no { fail("The remote doesn't accept pushes from you. RepoZest leaves someone else's project alone.") }
        do { try await e.checkRemoteNotAhead(r) } catch let gap as RemoteAhead where gap.gap == .behind {
            say("Catching up with the remote first."); try await e.takeRemote(r); try await e.checkRemoteNotAhead(r)
        }
        // The app's How to Clean choice: a .mailmap and a normal push, never a rewrite or force-push.
        if list.first(where: { $0.path == r })?.method == "mailmap" {
            let n = try await e.writeMailmap(r)
            say(n == 0 ? ".mailmap already credits every address." : "Added \(plural(n, "line", "lines")) to .mailmap and committed it.")
            if p.setRepoEmail { try await e.setLocalIdentity(r) }
            guard push, !(try await e.inspect(r, withStatus: false).origin.isEmpty) else { say("Not pushed."); exit(0) }
            let result = try await e.push(r, force: false)
            guard result == .ok else { fail("Push failed: \(result)") }
            say("Pushed."); exit(0)
        }
        if e.backupBase != nil { try await e.backup(r) } else { say("No backup folder: relying on the 7-day undo point.") }
        try await e.saveUndo(r)
        try await e.rewrite(r)
        if p.signCommits, await e.canSign(r) { try await e.resign(r) }
        let i = try await e.inspect(r)
        guard i.isClean else { fail("Verification failed, so nothing was pushed. Run repozest undo \(r) to put it back.") }
        if p.setRepoEmail { try await e.setLocalIdentity(r) }
        say("Verified clean. \(plural(i.analysis.kept, "other person keeps", "other people keep")) their credit.")
        guard push, !i.origin.isEmpty else { say("Not pushed."); exit(0) }
        let big = try await e.largeFiles(r)
        if !big.isEmpty { fail("Not pushed: \(big.map(\.path).joined(separator: ", ")) exceed GitHub's 100 MB limit.") }
        guard confirm("Force-push every branch and tag of \((r as NSString).lastPathComponent)?") else { say("Not pushed."); exit(0) }
        let result = try await e.push(r)
        guard result == .ok else { fail("Push failed: \(result)") }
        say("Pushed.")

    case "undo":
        let r = await target()
        let (e, _) = await engine(for: r)
        guard let point = await e.undoPoint(r) else { fail("No undo point from the last \(Engine.undoDays) days.") }
        guard confirm("Put every branch and tag back as they were on \(point.date.formatted())?") else { exit(0) }
        try await e.undo(r)

    case "secrets":
        let r = await target()
        let (e, _) = await engine(for: r)
        let found = try await e.scanSecrets(r)
        say(found.isEmpty ? "No keys, tokens, or credential files found." : "\(plural(found.count, "possible secret", "possible secrets")):")
        for s in found { say("  \(s.label): \(s.kind == .file ? s.path : "\(s.preview) in \(s.path)")") }
        if !found.isEmpty { say("Remove them from the RepoZest app (Safety > Secrets), then revoke or rotate each key.") }

    case "hook":
        guard args.count >= 2, ["install", "remove"].contains(args[0]) else { fail("usage: repozest hook install|remove <path>") }
        let action = args.removeFirst()
        let r = await target()
        let (e, _) = await engine(for: r)
        if action == "install" { try await e.installHook(r) } else { try await e.removeHook(r) }

    case "scan":
        guard let folder = args.first else { fail("scan needs a folder") }
        for path in Engine.findRepos(under: URL(fileURLWithPath: folder).standardizedFileURL) {
            let (e, p) = await engine(for: path)
            guard let i = try? await e.inspect(path, withStatus: false), !i.isClean else { continue }
            if p.identity.isSet, !i.analysis.hasYours { continue }
            say(describe(path, i))
        }

    default:
        fail("unknown command \(command)\n\n\(usage)")
    }
} catch {
    fail((error as? Failure)?.message ?? error.localizedDescription)
}
