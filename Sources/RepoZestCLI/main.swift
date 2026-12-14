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
  serve                    JSON lines on stdin and stdout, for the Windows app (docs/design/serve-protocol.md)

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

// The variable lets a test process keep its settings away from the real app's. Debug builds only: a shipped copy always uses its own store.
#if DEBUG
let suite = ProcessInfo.processInfo.environment["REPOZEST_DEFAULTS_SUITE"] ?? "com.leftwardlabs.repozest"
#else
let suite = "com.leftwardlabs.repozest"
#endif
let defaults = UserDefaults(suiteName: suite) ?? .standard
// Earlier versions cached GitHub requests, token included. A test process leaves the real caches alone.
if suite == "com.leftwardlabs.repozest" { GitHub.purgeOldCaches() }
let filterRepo: String = {
    // The executable's real path, never argv[0]: run from PATH that is a bare name, which would resolve against the
    // current folder and could pick up a Resources/git-filter-repo inside the repository being cleaned.
    let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: "/nonexistent")).resolvingSymlinksInPath()
    let bundled = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/git-filter-repo").path
    if FileManager.default.fileExists(atPath: bundled) { return bundled }
    // A shipped copy runs only the script beside it: never a path from the environment or the machine that built it.
    #if DEBUG
    if let env = ProcessInfo.processInfo.environment["RC_FILTER_REPO"] { return env }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/git-filter-repo").path
    #else
    return bundled
    #endif
}()

let errorLog: Log = { s in FileHandle.standardError.write(Data(s.utf8)) }
let ws = Workspace(dataFolder: dataFolder, defaults: defaults, filterRepo: filterRepo, warn: errorLog)

func engine(for path: String) async -> (Engine, Profile) { await ws.engine(for: path, backups: !noBackup, log: errorLog) }

func root(_ path: String) async throws -> String { try await ws.root(path, log: errorLog) }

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

func target() async throws -> String {
    guard let p = args.first else { fail("\(command) needs a repository path\n\n\(usage)") }
    return try await root(p)
}

do {
    switch command {
    case "status":
        let paths = args.isEmpty ? ws.repos.map(\.path) : args
        if paths.isEmpty { fail("No repositories given, and the app's list is empty.") }
        for p in paths {
            // Not root(): one saved repository on a disconnected drive must not stop the rest from being reported.
            let full = URL(fileURLWithPath: p).standardizedFileURL.path
            guard let r = try? await ws.root(full, log: errorLog) else { say("\(p): not available"); continue }
            let (e, _) = await engine(for: r)
            say(describe(r, try await e.inspect(r)))
        }

    case "preview":
        let r = try await target()
        let (e, _) = await engine(for: r)
        let plan = e.rules.plan(try await e.commits(r), finderCommits: try await e.finderCommits(r))
        say("\(plural(plan.count, "commit changes", "commits change")):")
        for c in plan {
            say("\(c.sha.prefix(8))  \(c.subject)")
            if let to = c.newAuthor { say("          author \(c.author) -> \(to)") }
            for l in c.removedTrailers + c.removedFooters { say("          - \(l)") }
            if c.removesFinderFiles { say("          - .DS_Store files") }
        }

    case "share":
        let r = try await target()
        let (e, _) = await engine(for: r)
        let s = e.rules.aiShare(try await e.commits(r))
        say("\(s.percent)% of \(plural(s.commits, "commit", "commits")) had an AI tool as author, co-author, or footer.")
        for (tool, n) in s.byTool.sorted(by: { $0.value > $1.value }) { say("  \(tool): \(n)") }

    case "clean":
        guard let path = args.first else { fail("clean needs a repository path\n\n\(usage)") }
        _ = try await ws.clean(path, push: push, backups: !noBackup,
                               confirmPush: { name in await confirm("Force-push every branch and tag of \(name)?") },
                               log: errorLog, events: CleanEvents(say: { print($0) }))

    case "undo":
        guard let path = args.first else { fail("undo needs a repository path\n\n\(usage)") }
        try await ws.undo(path, confirm: { date in await confirm("Put every branch and tag back as they were on \(date.formatted())?") }, log: errorLog)

    case "secrets":
        let r = try await target()
        let (e, _) = await engine(for: r)
        let found = try await e.scanSecrets(r)
        say(found.isEmpty ? "No keys, tokens, or credential files found. Files over 1 MB and binary files aren't searched for keys." : "\(plural(found.count, "possible secret", "possible secrets")):")
        for s in found { say("  \(s.label): \(s.kind == .file ? s.path : "\(s.preview) in \(s.path)")") }
        if !found.isEmpty { say("Remove them from the RepoZest app (Safety > Secrets), then revoke or rotate each key.") }

    case "hook":
        guard args.count >= 2, ["install", "remove"].contains(args[0]) else { fail("usage: repozest hook install|remove <path>") }
        let action = args.removeFirst()
        let r = try await target()
        let (e, _) = await engine(for: r)
        if action == "install" { try await e.installHook(r) } else { try await e.removeHook(r) }

    case "scan":
        guard let folder = args.first else { fail("scan needs a folder") }
        for path in Engine.findRepos(under: URL(fileURLWithPath: folder).standardizedFileURL) {
            let (e, p) = await engine(for: path)
            let i: Inspection
            do { i = try await e.inspect(path, withStatus: false) }
            catch { errorLog("\(path): \(Workspace.message(error))\n"); continue }
            if i.isClean { continue }
            if p.identity.isSet, !i.analysis.hasYours { continue }
            say(describe(path, i))
        }

    case "serve":
        await Server(workspace: ws, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev").runStandardIO()

    default:
        fail("unknown command \(command)\n\n\(usage)")
    }
} catch {
    fail(Workspace.message(error))
}
