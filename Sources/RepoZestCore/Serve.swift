import Foundation
import Synchronization
#if os(Windows)
import ucrt
#endif

/// One protocol line, without its newline.
public typealias LineSink = @Sendable (String) -> Void

/// A request id: a number or a string, echoed back unchanged. `null` only in a reply to a line whose id could not be read.
enum RequestID: Codable, Hashable, Sendable {
    case int(Int), string(String), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null } else if let i = try? c.decode(Int.self) { self = .int(i) } else { self = .string(try c.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .int(let i): try c.encode(i); case .string(let s): try c.encode(s); case .null: try c.encodeNil() }
    }
}

/// Every parameter any method takes; each method checks the ones it needs.
struct Params: Decodable {
    var paths: [String]?, folder: String?, path: String?
    var push: Bool?, backup: Bool?
    var target: RequestID?
    var backupFolder: String?, backupsEnabled: Bool?, backupMode: String?, keepBackups: Int?
    var profile: String?, scope: ScopeParams?, method: String?, dirtyAction: String?
    var profiles: [Profile]?, defaultID: UUID?, email: String?
    var on: Bool?, removeSecrets: [String]?
    var extraAI: [String]?, scanHidden: Bool?, useRemoteAI: Bool?, force: Bool?, token: String?, repos: [String]?, autoClean: Bool?, autoCleanAll: Bool?
    var include: Bool?, pushOnly: Bool?
}

struct ScopeParams: Decodable { var branches: [String]?, tags: Bool? }

struct Request: Decodable { var id: RequestID; var method: String; var params: Params? }
/// Just enough of a line to answer it when the rest is wrong.
struct Probe: Decodable {
    var id: RequestID?, method: String?
    private enum Keys: String, CodingKey { case id, method }
    /// Each key on its own, so a wrong-typed `method` still leaves the id readable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try? c.decodeIfPresent(RequestID.self, forKey: .id)
        method = try? c.decodeIfPresent(String.self, forKey: .method)
    }
}

/// A value that encodes as null when absent, so a key never disappears from a documented shape.
struct Null<T: Encodable>: Encodable {
    let value: T?
    init(_ value: T?) { self.value = value }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let value { try c.encode(value) } else { try c.encodeNil() }
    }
}

struct AnyResult: Encodable, @unchecked Sendable {
    let value: any Encodable
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

struct WorktreeJSON: Encodable { let path: String, keep: Null<String> }
struct SetupJSON: Encodable { let id: String, kind: String, title: String, detail: String, ok: Bool }
struct HelloJSON: Encodable { let `protocol`: Int, version: String, platform: String, setup: [SetupJSON] }
struct InspectionJSON: Encodable {
    let origin: String, dirty: Bool, analysis: Analysis, latestBackup: Null<String>, lastCommit: Null<Date>, finderFiles: Int, isClean: Bool
    init(_ i: Inspection) {
        origin = i.origin; dirty = i.dirty; analysis = i.analysis; latestBackup = Null(i.latestBackup)
        lastCommit = Null(i.lastCommit); finderFiles = i.finderFiles; isClean = i.isClean
    }
}
struct ScopeJSON: Encodable { let branches: Null<[String]>, tags: Bool }
/// The app's saved choices for one repository; the defaults when it has none.
struct UsageJSON: Encodable { let name: String, count: Int, bytes: Int64 }
struct CandidateJSON: Encodable { let path: String, kept: Int, trailers: Int, toClaim: Int, backedUp: Bool, olderThan: Null<String> }
struct AutoJSON: Encodable { let path: String, commits: Int }
struct ChoicesJSON: Encodable {
    let profile: Null<String>, scope: ScopeJSON, method: String, dirtyAction: String, autoClean: Null<Bool>, include: Null<Bool>
    init(_ r: StoredRepo?) {
        include = Null(r?.include)
        autoClean = Null(r?.autoClean)
        profile = Null(r?.profile?.uuidString); scope = ScopeJSON(branches: Null(r?.scope?.branches), tags: r?.scope?.tags ?? true)
        method = r?.method == "mailmap" ? "mailmap" : "rewrite"
        dirtyAction = r?.dirtyAction.flatMap { ["stash", "asIs", "commit"].contains($0) ? $0 : nil } ?? "skip"
    }
}
struct BackupJSON: Encodable { let name: String, path: String, date: Null<Date> }
struct SecretJSON: Encodable { let id: String, kind: String, label: String, path: String, preview: String }
struct RepoJSON: Encodable { let path: String, inspection: Null<InspectionJSON>, error: Null<String>, choices: ChoicesJSON; var profileID: Null<String> = Null(nil) }
struct MonthJSON: Encodable { let month: Date, tool: String, commits: Int }
struct PlanJobJSON: Encodable { let path: String, job: String, credit: String, mailmap: Bool }
/// Every documented key is always present: `backupFolder` is null when unset.
struct SettingsJSON: Encodable {
    let backupFolder: Null<String>, backupsEnabled: Bool, backupMode: String, keepBackups: Int, extraAI: [String], scanHidden: Bool, useRemoteAI: Bool, remoteAI: [String], autoCleanAll: Bool, hookAll: Bool, builtInAI: [String]
    init(_ s: StoredSettings) {
        backupFolder = Null(s.backupFolder); backupsEnabled = s.backupsEnabled; backupMode = s.backupMode; keepBackups = s.keepBackups
        extraAI = s.extraAI; scanHidden = s.scanHidden; useRemoteAI = s.useRemoteAI; remoteAI = s.remoteAI; autoCleanAll = s.autoCleanAll; hookAll = s.hookAll; builtInAI = Rules.builtInAI.map { $0.label }
    }
}
struct CancelJSON: Encodable { let canceled: Bool, reason: Null<String> }
struct ChangeJSON: Encodable {
    let sha: String, subject: String, date: Date, author: String, newAuthor: Null<String>, newCommitter: Bool
    let removedTrailers: [String], removedFooters: [String], removesFinderFiles: Bool
    init(_ c: PlannedChange) {
        sha = c.sha; subject = c.subject; date = c.date; author = c.author; newAuthor = Null(c.newAuthor)
        newCommitter = c.newCommitter; removedTrailers = c.removedTrailers; removedFooters = c.removedFooters
        removesFinderFiles = c.removesFinderFiles
    }
}
struct ProfilesJSON: Encodable { let profiles: [Profile], defaultID: Null<UUID> }

struct Success: Encodable { let id: RequestID, result: AnyResult }
/// `code` is there only for failures a client acts on by kind ("diverged": offer Combine with Remote; "worktrees": offer removal).
struct Failed: Encodable { struct Body: Encodable { let message: String; var code: String? = nil }; let id: RequestID, error: Body }
struct TextEvent: Encodable { let id: RequestID, event: String, text: String }
struct ProgressEvent: Encodable { let id: RequestID, event: String, done: Int64, total: Null<Int64> }

/// `repozest serve`: one JSON request per line in, replies and events per line out. See docs/design/serve-protocol.md.
public actor Server {
    var workspace: Workspace
    /// What the last scan of each repository found: a clean removes only secrets named from this list.
    private var found: [String: [SecretFinding]] = [:]
    var signedOut = false
    var device: GitHub.DeviceCode?
    var listed: [GitHubRepo] = []
    var pendingTexts: [String: [(text: GitHubText, cleaned: String)]] = [:]
    let version: String
    /// One lock for everything a cancel and a running request must agree on, so a stop and the point of no return never interleave.
    private struct Flags { var tasks: [RequestID: Task<AnyResult, Error>] = [:], stopped = Set<RequestID>(), past = Set<RequestID>(), finished = Set<RequestID>() }
    private let flags = Mutex(Flags())
    static let backupsOn = "Backups are on in Settings. Turn them off there to clean without one."
    static let tooLate = "Too late to stop: the history is being rewritten."
    /// The longest request line accepted, in bytes.
    static let maxLine = 1_048_576

    public init(workspace: Workspace, version: String) { self.workspace = workspace; self.version = version }

    /// The one place a line is made: every string in it, whatever it is, passes through `redact` first.
    static func encode<T: Encodable>(_ v: T) -> String {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let fallback = #"{"id":null,"error":{"message":"The reply could not be encoded."}}"#
        guard let data = try? e.encode(v), let tree = try? JSONSerialization.jsonObject(with: data),
              let out = try? JSONSerialization.data(withJSONObject: redacted(tree), options: [.sortedKeys, .withoutEscapingSlashes]) else { return fallback }
        return String(decoding: out, as: UTF8.self)
    }

    private static func redacted(_ any: Any) -> Any {
        switch any {
        case let s as String: redact(s)
        case let a as [Any]: a.map(redacted)
        case let d as [String: Any]: d.mapValues(redacted)
        default: any
        }
    }

    static func failure(_ id: RequestID, _ message: String, code: String? = nil) -> String { encode(Failed(id: id, error: .init(message: message, code: code))) }

    /// Honors a stop unless the request has passed its point of no return (`late`). Not isolated: it must run at once.
    @discardableResult
    nonisolated func stop(_ target: RequestID) -> (live: Bool, late: Bool) {
        flags.withLock { f in
            guard let task = f.tasks[target], !f.finished.contains(target) else { return (false, false) }
            if f.past.contains(target) { return (false, true) }
            f.stopped.insert(target); task.cancel()
            return (true, false)
        }
    }

    /// Answers one request line: events go to `emit` while it runs, and the returned line is the reply.
    public func reply(to line: String, emit: @escaping LineSink) async -> String {
        guard line.utf8.count <= Self.maxLine else { return Self.failure(.null, "A request line may be at most 1 MB.") }
        let data = Data(line.utf8)
        guard let req = try? JSONDecoder().decode(Request.self, from: data), req.id != .null else {
            let id = (try? JSONDecoder().decode(Probe.self, from: data))?.id ?? .null
            return Self.failure(id, "Not a valid request. Send one JSON object per line with id, method, and params.")
        }
        let id = req.id, p = req.params ?? Params()
        if req.method == "cancel" {
            guard let target = p.target else { return Self.failure(id, "cancel needs a target.") }
            let (live, late) = stop(target)
            return Self.encode(Success(id: id, result: AnyResult(value: CancelJSON(canceled: live, reason: Null(late ? Self.tooLate : nil)))))
        }
        let log: Log = { emit(Self.encode(TextEvent(id: id, event: "log", text: $0))) }
        let events = CleanEvents(say: { log($0 + "\n") },
                                 status: { emit(Self.encode(TextEvent(id: id, event: "status", text: $0))) },
                                 bytes: { emit(Self.encode(ProgressEvent(id: id, event: "progress", done: $0, total: Null($1)))) },
                                 pointOfNoReturn: {
                                     try self.flags.withLock { f in
                                         if f.stopped.contains(id) { throw CancellationError() }
                                         f.past.insert(id)
                                     }
                                 })
        let task = Task {
            // Finished is set before the result travels, so a cancel that arrives later is refused, not reported as honored.
            defer { self.flags.withLock { _ = $0.finished.insert(id) } }
            return AnyResult(value: try await self.dispatch(req.method, p, log, events))
        }
        flags.withLock { $0.tasks[id] = task }
        defer { flags.withLock { f in f.tasks[id] = nil; f.stopped.remove(id); f.past.remove(id); f.finished.remove(id) } }
        do {
            let result = try await task.value
            // A method that records per-item errors returns normally after a stop, holding what the killed git calls said.
            if flags.withLock({ $0.stopped.contains(id) }) { return Self.failure(id, "Stopped.") }
            return Self.encode(Success(id: id, result: result))
        }
        catch {
            // After an honored stop every git call is killed, so whatever error surfaces is the stop's doing.
            if flags.withLock({ $0.stopped.contains(id) }) { return Self.failure(id, "Stopped.") }
            let gapCode: String? = (error as? RemoteAhead).map { switch $0.gap { case .behind: "behind"; case .alreadyRewritten: "rewritten"; case .diverged: "diverged" } }
            return Self.failure(id, Workspace.message(error), code: gapCode != nil ? gapCode
                                : Workspace.message(error) == Engine.extraWorktreesProblem ? "worktrees"
                                : Workspace.message(error) == Engine.filesChanged ? "dirty"
                                : (error as? PushFailure)?.code)
        }
    }

    private func need(_ value: String?, _ what: String, _ method: String) throws -> String {
        guard let value, !value.isEmpty else { throw Failure("\(method) needs \(what).") }
        return value
    }

    /// The repository root, if the user added it; only those are cleaned, undone, or combined.
    private func chosen(_ path: String, _ ws: Workspace, _ log: @escaping Log) async throws -> String {
        let r = try await ws.root(path, log: log)
        guard ws.repos.contains(where: { $0.path == r }) else { throw Failure("Add this repository first.") }
        return r
    }

    /// `chosen`, and also a listed folder Git can no longer read: its backups must stay reachable.
    private func restorable(_ path: String, _ ws: Workspace, _ log: @escaping Log) async throws -> (root: String, readable: Bool) {
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        // The listed folder first: what Git answers for it may be another repository, or nothing.
        if let saved = ws.repos.first(where: { $0.path == path || $0.path == full }) {
            if (try? await ws.root(saved.path, log: log)) == saved.path { return (saved.path, true) }
            if FileManager.default.fileExists(atPath: "\(saved.path)/.git") { return (saved.path, false) }
        }
        return (try await chosen(path, ws, log), true)
    }

    /// Changes a clean set aside and never put back come back first; one run at a time, so none is live.
    private func recoverAside(_ r: String, _ ws: Workspace, _ log: @escaping Log) async throws {
        // Its own task: a stop must not kill git halfway through putting the changes back.
        let back = Task { try await ws.engine(for: r, log: log).0.recoverAside(r) }
        if try await back.value { log("Your uncommitted changes from a clean that was cut short are back.\n") }
    }

    /// Backups are on but no folder is chosen: the app refuses here too, never cleaning on the undo point alone.
    private func needBackupFolder(_ p: Params, _ ws: Workspace) throws {
        if p.backup == false, ws.settings.backupsEnabled { throw Failure(Self.backupsOn) }
        if ws.settings.backupsEnabled, ws.settings.backupFolder == nil { throw Failure("Choose a backup folder in Settings.") }
    }

    /// Why the backups there are can't be listed: the drive is missing, or the folder can't be read. Nil when they can.
    private static func backupReadProblem(_ e: Engine) -> String? {
        if let problem = e.backupProblem { return problem }
        guard let base = e.backupBase else { return nil }
        do { _ = try FileManager.default.contentsOfDirectory(atPath: base); return nil }
        catch { return "Couldn't read the backup folder \(base): \(error.localizedDescription)" }
    }

    private func dispatch(_ method: String, _ p: Params, _ log: @escaping Log, _ events: CleanEvents) async throws -> any Encodable {
        workspace.reload()
        let ws = workspace
        // These write or promise commits in your name; the fallback identity is not the one you set up.
        if let problem = ws.profilesProblem, ["clean", "autoClean", "run.plan"].contains(method) { throw Failure(problem) }
        switch method {
        case "hello":
            let setup = await ws.engine(for: "", log: { _ in }).0.setup()
            #if os(Windows)
            let platform = "windows"
            #else
            let platform = "macos"
            #endif
            return HelloJSON(protocol: 1, version: version, platform: platform,
                             setup: setup.map { SetupJSON(id: $0.id, kind: "\($0.kind)", title: $0.title, detail: $0.detail, ok: $0.ok) })
        case "list":
            // An empty list would read as "you have no repositories".
            if let problem = ws.reposProblem { throw Failure(problem) }
            var out: [RepoJSON] = []
            for saved in ws.repos {
                let full = URL(fileURLWithPath: saved.path).standardizedFileURL.path
                let r: String
                do { r = try await ws.root(full, log: { _ in }) } catch {
                    let why = FileManager.default.fileExists(atPath: full) ? Workspace.message(error) : "not available"
                    log("ERROR: \((full as NSString).lastPathComponent): \(why)\n")
                    out.append(RepoJSON(path: saved.path, inspection: Null(nil), error: Null(why), choices: ChoicesJSON(saved))); continue
                }
                // Changes a cut-short clean set aside come back on a read, as on the Mac; a refusal is logged, not a failed list.
                // Only the listed repository itself: Git may answer for one around a folder that lost its own.
                var held: String?
                if r == saved.path {
                    do { try await recoverAside(r, ws, log) } catch {
                        held = Workspace.message(error)
                        log("ERROR: \((r as NSString).lastPathComponent): \(Workspace.message(error))\n")
                    }
                }
                do { out.append(RepoJSON(path: saved.path, inspection: Null(InspectionJSON(try await ws.engine(for: r, log: { _ in }).0.inspect(r))), error: Null(held), choices: ChoicesJSON(saved))) }
                catch { out.append(RepoJSON(path: saved.path, inspection: Null(nil), error: Null(Workspace.message(error)), choices: ChoicesJSON(saved))) }
            }
            if ws.profiles != nil {
                for i in out.indices { out[i].profileID = Null(await ws.profile(for: out[i].path).id.uuidString) }
            }
            return ["repos": out]
        case "add", "remove":
            guard let paths = p.paths else { throw Failure("\(method) needs paths.") }
            if method == "add" {
                var roots: [String] = []
                for path in paths { roots.append(try await ws.root(path, log: { _ in })) }   // all or none: one bad path changes nothing
                try workspace.add(roots)
            } else {
                var gone = paths
                for path in paths { if let r = try? await ws.root(path, log: { _ in }) { gone.append(r) } }   // the saved form is the root
                try workspace.remove(gone)
            }
            return ["paths": workspace.repos.map(\.path)]
        case "scan":
            let folder = try need(p.folder, "a folder", method)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { throw Failure("\(folder) is not a folder") }
            let paths = await Engine.findReposInBackground(under: URL(fileURLWithPath: folder).standardizedFileURL, hidden: ws.settings.scanHidden)
            // What a scan offers: something to clean, and not only other people's work. No `git status`: none of these is chosen yet.
            var needing: [String] = [], facts: [String: Analysis] = [:], backedUp: Set<String> = []
            var engines: [String: Engine] = [:], copies: [(id: String, origin: String)] = []
            var failed: [String] = []
            for path in paths {
                let (e, profile) = await ws.engine(for: path, log: { _ in })
                let i: Inspection
                do { i = try await e.inspect(path, withStatus: false) } catch {
                    log("ERROR: \((path as NSString).lastPathComponent): \(Workspace.message(error))\n")
                    failed.append(path); continue
                }
                if i.isClean { continue }
                if profile.identity.isSet, !i.analysis.hasYours { continue }
                needing.append(path)
                facts[path] = i.analysis; if i.latestBackup != nil { backedUp.insert(path) }
            }
            // Which of these is behind another copy of the same remote, from local refs only: none is chosen yet.
            for path in needing + ws.repos.map(\.path) {
                let e = await ws.engine(for: path, log: { _ in }).0
                engines[path] = e
                copies.append((path, await e.origin(path)))
            }
            let found = engines
            let older = await behindCopies(copies) { id in await found[id]?.staleness(id, online: false) != nil }
            let candidates = needing.map { p in CandidateJSON(path: p, kept: facts[p]?.kept ?? 0, trailers: facts[p]?.trailers ?? 0,
                                                              toClaim: facts[p]?.toClaim ?? 0, backedUp: backedUp.contains(p), olderThan: Null(older[p])) }
            return ["paths": AnyResult(value: paths), "needing": AnyResult(value: needing), "candidates": AnyResult(value: candidates), "failed": AnyResult(value: failed)]
        case "inspect":
            let r = try await ws.root(try need(p.path, "a path", method), log: log)
            // Only a repository in the saved list is trusted with git status.
            let chosen = ws.repos.contains { $0.path == r }
            let e = await ws.engine(for: r, log: log).0
            var held: String?
            if chosen { do { try await recoverAside(r, ws, log) } catch { held = Workspace.message(error); log("ERROR: \(Workspace.message(error))\n") } }
            let i = try await e.inspect(r, withStatus: chosen)
            return ["path": AnyResult(value: r), "inspection": AnyResult(value: InspectionJSON(i)),
                    "undoPoint": AnyResult(value: Null(chosen ? await e.undoPoint(r)?.date : nil)),
                    "choices": AnyResult(value: ChoicesJSON(ws.repos.first { $0.path == r })), "error": AnyResult(value: Null(held)),
                    "profileID": AnyResult(value: Null(ws.profiles == nil ? nil : await ws.profile(for: r).id.uuidString))]
        case "preview":
            let r = try await ws.root(try need(p.path, "a path", method), log: log)
            let e = await ws.engine(for: r, log: log).0
            // A .mailmap repository is never rewritten: what it gets instead is the lines.
            let lines: [String]? = ws.repos.first { $0.path == r }?.method == "mailmap" ? try await e.mailmapLines(r) : nil
            return ["path": AnyResult(value: r), "mailmap": AnyResult(value: Null(lines)),
                    "changes": AnyResult(value: e.rules.plan(try await e.commits(r), finderCommits: try await e.finderCommits(r)).map(ChangeJSON.init))]
        case "clean":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            try needBackupFolder(p, ws)
            try await recoverAside(r, ws, log)
            let ticked = Set(p.removeSecrets ?? [])
            let secrets = (found[r] ?? []).filter { ticked.contains($0.id) }
            guard secrets.count == ticked.count else { throw Failure("Scan the history again before removing secrets.") }
            let o: CleanOutcome
            do { o = try await ws.clean(r, push: p.push ?? false, backups: p.backup ?? true, useDirtyChoice: true, secrets: secrets, log: log, events: events) }
            catch let failure as PushFailure { try? workspace.setInclude(r, nil); throw failure }   // the clean itself ran
            try? workspace.setInclude(r, nil)
            if !secrets.isEmpty, o.cleaned { found[r] = nil }
            return ["path": AnyResult(value: o.path), "inspection": AnyResult(value: InspectionJSON(o.inspection)), "pushed": AnyResult(value: o.pushed),
                    "cleaned": AnyResult(value: o.cleaned)]
        case "push", "largeFiles.strip":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            if method == "largeFiles.strip" { try needBackupFolder(p, ws) }
            try await recoverAside(r, ws, log)
            let o = method == "push" ? try await ws.push(r, log: log, events: events)
                                     : try await ws.stripLargeFiles(r, backups: p.backup ?? true, log: log, events: events)
            try? workspace.setInclude(r, nil)
            return ["path": AnyResult(value: o.path), "inspection": AnyResult(value: InspectionJSON(o.inspection)), "pushed": AnyResult(value: o.pushed)]
        case "safety.get", "hook.set":
            let path = try need(p.path, "a path", method)
            let r = method == "hook.set" ? try await chosen(path, ws, log) : try await restorable(path, ws, log).root
            let e = await ws.engine(for: r, log: log).0
            if method == "hook.set" {
                guard let on = p.on else { throw Failure("hook.set needs on.") }
                if on { try await e.installHook(r) } else { try await e.removeHook(r) }
                try workspace.setHookChoice(r, on)
            }
            var hook = "none", reason: String?
            // In a folder Git can't read, it would answer for whatever repository is around it.
            let readable = (try? await ws.root(r, log: log)) != nil
            switch readable ? await e.hookState(r) : .none {
            case .none: break
            case .installed: hook = "installed"
            case .blocked(let why): hook = "blocked"; reason = why
            }
            let branches = readable ? (try? await e.git(r, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]))?.split(separator: "\n").map(String.init) ?? [] : []
            return ["path": AnyResult(value: r), "hook": AnyResult(value: hook), "hookReason": AnyResult(value: Null(reason)),
                    "branches": AnyResult(value: branches),
                    "backupProblem": AnyResult(value: Null(ws.settings.backupFolder == nil ? nil : Self.backupReadProblem(e))),
                    "backups": AnyResult(value: e.backups(r).map { BackupJSON(name: $0.name, path: $0.path, date: Null($0.date)) })]
        case "restore":
            let (r, readable) = try await restorable(try need(p.path, "a path", method), ws, log)
            let e = await ws.engine(for: r, log: log).0
            let wanted = try need(p.folder, "a backup", method)
            // Only a backup the engine itself lists for this repository: never an arbitrary folder.
            guard let backup = e.backups(r).first(where: { $0.path == wanted }) else { throw Failure("That backup isn't one of this repository's.") }
            try events.pointOfNoReturn()   // a restore killed halfway leaves no folder in place
            let replaced = try await e.restore(r, from: backup)
            // A backup taken while changes were set aside holds them under the aside ref. The restore has already happened,
            // so a problem putting them back is reported in the log, not as a failed restore.
            do { try await recoverAside(r, ws, log) } catch { log("\(Workspace.message(error))\n") }
            if !readable { log("The replaced folder couldn't be read by Git, so it was restored over as it was.\n") }
            return ["path": AnyResult(value: r), "replaced": AnyResult(value: Null(replaced?.path)),
                    "inspection": AnyResult(value: InspectionJSON(try await e.inspect(r)))]
        case "secrets.scan":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            let list = try await ws.engine(for: r, log: log).0.scanSecrets(r)
            found[r] = list
            return ["path": AnyResult(value: r), "findings": AnyResult(value: list.map {
                SecretJSON(id: $0.id, kind: $0.kind == .file ? "file" : "token", label: $0.label, path: $0.path, preview: $0.preview) })]
        case "trial":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            let t = try await ws.engine(for: r, log: log).0.trialRun(r)
            return ["planned": AnyResult(value: t.planned), "ok": AnyResult(value: t.ok), "mismatches": AnyResult(value: t.mismatches),
                    "aiLinesLeft": AnyResult(value: t.left.trailers + t.left.footers), "toClaimLeft": AnyResult(value: t.left.toClaim)]
        case "share":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            let e = await ws.engine(for: r, log: log).0
            let s = e.rules.aiShare(try await e.commits(r))
            return ["commits": AnyResult(value: s.commits), "aiCommits": AnyResult(value: s.aiCommits), "percent": AnyResult(value: s.percent),
                    "byTool": AnyResult(value: s.byTool),
                    "months": AnyResult(value: s.months.map { MonthJSON(month: $0.month, tool: $0.tool, commits: $0.commits) })]
        case "undo":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            try await recoverAside(r, ws, log)
            try events.pointOfNoReturn()   // a restore killed halfway leaves branches moved and the files stale
            try await ws.undo(r, force: p.force ?? false, log: log)
            return ["path": AnyResult(value: r), "inspection": AnyResult(value: InspectionJSON(try await ws.engine(for: r, log: log).0.inspect(r)))]
        case "undo.losses":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            let e = await ws.engine(for: r, log: log).0
            let point = await e.undoPoint(r)
            return ["path": AnyResult(value: r), "date": AnyResult(value: Null(point?.date)),
                    "losses": AnyResult(value: try await e.undoLosses(r).map(\.line))]
        case "run.plan":
            guard let paths = p.paths else { throw Failure("run.plan needs paths.") }
            var jobs: [PlanJobJSON] = [], entries: [RunSafety.Entry] = []
            for path in paths {
                let r = try await chosen(path, ws, log)
                let (e, profile) = await ws.engine(for: r, log: log)
                let saved = ws.repos.first { $0.path == r }
                let mailmap = saved?.method == "mailmap"
                var job = "push"
                if p.pushOnly != true {
                    job = "clean"
                    if try await !e.git(r, Engine.trackedChanges).isEmpty {
                        switch saved?.dirtyAction {
                        case "stash": break
                        case "asIs": job = "asIs"
                        case "commit": job = "commitClean"
                        default: continue   // Skip this repository
                        }
                    }
                }
                let step: RunSafety.Step = job == "push" ? .push : job == "asIs" ? .asIs : .clean
                entries.append(.init(step: step, mailmap: mailmap, remote: !(await e.origin(r)).isEmpty))
                jobs.append(PlanJobJSON(path: r, job: job, credit: profile.identity.isSet ? profile.identity.line : "", mailmap: mailmap))
            }
            let safety = RunSafety(entries)
            return ["jobs": AnyResult(value: jobs), "summary": AnyResult(value: "\(safety.summary)"),
                    "safetyCopies": AnyResult(value: safety.safetyCopies), "rewrites": AnyResult(value: safety.rewrites),
                    "forcePushes": AnyResult(value: safety.forcePushes), "plainPushes": AnyResult(value: safety.plainPushes),
                    "mailmapCleans": AnyResult(value: safety.mailmapCleans), "cleans": AnyResult(value: safety.cleans),
                    "backupsEnabled": AnyResult(value: ws.settings.backupsEnabled)]
        case "hooks.apply":
            var changed = workspace
            let failed = await changed.applyHooks(everywhere: p.on, log: log)
            workspace = changed
            return ["failed": failed]
        case "combine":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            try needBackupFolder(p, ws)
            try await recoverAside(r, ws, log)
            let branches = try await ws.combine(r, backups: p.backup ?? true, log: log, events: events)
            try? workspace.setInclude(r, nil)
            return ["path": AnyResult(value: r), "branches": AnyResult(value: branches),
                    "inspection": AnyResult(value: InspectionJSON(try await ws.engine(for: r, log: log).0.inspect(r)))]
        case "takeRemote":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            try needBackupFolder(p, ws)
            try await recoverAside(r, ws, log)
            try await ws.takeRemote(r, backups: p.backup ?? true, log: log, events: events)
            try? workspace.setInclude(r, nil)
            return ["path": AnyResult(value: r), "inspection": AnyResult(value: InspectionJSON(try await ws.engine(for: r, log: log).0.inspect(r)))]
        case "autoClean":
            try needBackupFolder(p, ws)
            let o = try await ws.autoCleanUnpushed(backups: p.backup ?? true, log: log, events: events)
            return ["cleaned": AnyResult(value: o.cleaned.map { AutoJSON(path: $0.path, commits: $0.commits) }), "failed": AnyResult(value: o.failed)]
        case "recycle.check":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            return ["path": AnyResult(value: r), "reason": AnyResult(value: Null(try await ws.engine(for: r, log: log).0.onlyHere(r)))]
        case "worktrees.list", "worktrees.remove":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            let e = await ws.engine(for: r, log: log).0
            // After a removal, the ones kept carry why: a fresh listing would not know that the Recycle Bin refused one.
            let done = method == "worktrees.remove" ? try await e.removeExtraWorktrees(r) : (removed: [], kept: try await e.extraWorktrees(r))
            return ["path": AnyResult(value: r), "removed": AnyResult(value: done.removed.map(\.path)),
                    "worktrees": AnyResult(value: done.kept.map { WorktreeJSON(path: $0.path, keep: Null($0.keep)) })]
        case "profiles.get":
            return ProfilesJSON(profiles: ws.profiles?.profiles ?? [], defaultID: Null(ws.profiles?.defaultID))
        case "profiles.set":
            guard let list = p.profiles, let id = p.defaultID else { throw Failure("profiles.set needs profiles and a defaultID.") }
            try workspace.setProfiles(list, defaultID: id)
            return ProfilesJSON(profiles: workspace.profiles?.profiles ?? [], defaultID: Null(workspace.profiles?.defaultID))
        case "profiles.claim":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            var changed = workspace
            try await changed.claim(try need(p.email, "an email address", method), in: r)
            workspace = changed
            return ProfilesJSON(profiles: workspace.profiles?.profiles ?? [], defaultID: Null(workspace.profiles?.defaultID))
        case "repo.set":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            if let include = p.include { try workspace.setInclude(r, include) }
            try workspace.setRepo(r, profile: p.profile, scope: p.scope.map { Scope(branches: $0.branches, tags: $0.tags ?? true) }, method: p.method, dirtyAction: p.dirtyAction, autoClean: p.autoClean)
            return ["path": AnyResult(value: r), "choices": AnyResult(value: ChoicesJSON(workspace.repos.first { $0.path == r }))]
        case "settings.get":
            return SettingsJSON(ws.settings)
        case "settings.set":
            try ws.setSettings(backupFolder: p.backupFolder, backupsEnabled: p.backupsEnabled, backupMode: p.backupMode, keepBackups: p.keepBackups,
                               extraAI: p.extraAI, scanHidden: p.scanHidden, useRemoteAI: p.useRemoteAI, autoCleanAll: p.autoCleanAll)
            return SettingsJSON(ws.settings)
        case "ai.refresh":
            await ws.refreshAIList(force: p.force ?? false)
            return SettingsJSON(ws.settings)
        case "backup.estimate":
            guard let paths = p.paths else { throw Failure("backup.estimate needs paths.") }
            var bytes: Int64 = 0, remote = false
            if ws.settings.backupsEnabled, ws.settings.backupFolder != nil {
                for path in paths {
                    let r = try await chosen(path, ws, log)
                    bytes += await Engine.backupSize(r)
                    remote = await ws.engine(for: r, log: log).0.backupIsRemoteOffMain()
                }
            }
            return ["bytes": AnyResult(value: bytes), "bytesPerSecond": AnyResult(value: Null(ws.backupSpeed)), "remote": AnyResult(value: remote)]
        case "github.status":
            return await account()
        case "github.signIn":
            return try await keep(try need(p.token, "a token", method).trimmingCharacters(in: .whitespacesAndNewlines))
        case "github.deviceStart":
            return try await startDevice()
        case "github.deviceWait":
            return try await finishDevice()
        case "github.signOut":
            return try signOut()
        case "github.info":
            guard let paths = p.paths else { throw Failure("github.info needs paths.") }
            return ["repos": try await repoInfo(paths, ws)]
        case "github.graph":
            return try await graph(try await chosen(try need(p.path, "a path", method), ws, log), ws, log)
        case "backup.usage":
            guard let base = ws.settings.backupFolder else { throw Failure("Choose a backup folder in Settings.") }
            // A folder that can't be read is not one with no backups.
            if let problem = Self.backupReadProblem(await ws.engine(for: "", log: { _ in }).0) { throw Failure(problem) }
            return ["repos": await Engine.backupUsage(in: base).map { UsageJSON(name: $0.repo, count: $0.count, bytes: $0.bytes) }]
        case "access.check":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            // The app asks this on its own. Clean and push check again, and may ask to sign in.
            let access = await ws.engine(for: r, log: log).0.writeAccess(r, unattended: true)
            return ["path": AnyResult(value: r), "notYours": AnyResult(value: access == .no), "known": AnyResult(value: access != .unknown)]
        case "copies.check":
            var engines: [String: Engine] = [:], copies: [(id: String, origin: String)] = []
            for saved in ws.repos {
                let e = await ws.engine(for: saved.path, log: { _ in }).0
                engines[saved.path] = e
                copies.append((saved.path, await e.origin(saved.path)))
            }
            let found = engines
            let older = await behindCopies(copies) { id in await found[id]?.staleness(id, online: true) != nil }
            return ["older": marksWithLiveCopy(older, existing: Set(copies.map(\.id)))]
        case "github.repos":
            return ["repos": try await listRepos(ws)]
        case "github.local":
            return ["repos": await localCopies(under: p.folder ?? FileManager.default.homeDirectoryForCurrentUser.path, ws)]
        case "github.clone":
            guard let names = p.repos, !names.isEmpty else { throw Failure("github.clone needs repos.") }
            let o = try await cloneListed(names, into: try need(p.folder, "a folder", method), ws, log, events)
            if !o.added.isEmpty { try workspace.add(o.added) }
            return ClonedJSON(paths: o.added, failed: o.failed)
        case "github.texts":
            return try await texts(try await chosen(try need(p.path, "a path", method), ws, log), ws, log)
        case "github.cleanTexts":
            return ["cleaned": try await cleanTexts(try await chosen(try need(p.path, "a path", method), ws, log), ws, log)]
        case "github.pushProtected":
            let r = try await chosen(try need(p.path, "a path", method), ws, log)
            try await recoverAside(r, ws, log)
            let o = try await ws.pushThroughProtection(r, try await gitHub(), log: log, events: events)
            return ["path": AnyResult(value: o.path), "inspection": AnyResult(value: InspectionJSON(o.inspection)), "pushed": AnyResult(value: o.pushed)]
        case "github.restoreProtection":
            return ["warnings": await ws.restoreLiftedProtection(try? await gitHub(), log: log)]
        case "shutdown":
            return ["ok": true]
        default:
            throw Failure("Unknown method \"\(method)\".")
        }
    }

    /// Reads lines until they end or `shutdown`: requests run one at a time in arrival order, and cancel runs at once.
    public func run(lines: AsyncStream<String>, write: @escaping LineSink) async {
        let (work, queue) = AsyncStream.makeStream(of: String.self)
        let worker = Task { for await line in work { write(await self.reply(to: line, emit: write)) } }
        for await line in lines where !line.allSatisfy(\.isWhitespace) {
            let method = (try? JSONDecoder().decode(Probe.self, from: Data(line.utf8)))?.method
            if method == "cancel" { write(await reply(to: line, emit: write)) }
            else { queue.yield(line) }
            if method == "shutdown" { break }   // anything queued before it still runs; anything after is dropped
        }
        queue.finish()
        await worker.value   // a clean in progress finishes rather than being cut off mid-rewrite
    }

    /// Standard input and output, as bytes: no newline translation and UTF-8 throughout. Returns when stdin closes.
    public func runStandardIO() async {
        #if os(Windows)
        _ = _setmode(0, _O_BINARY); _ = _setmode(1, _O_BINARY)
        #else
        signal(SIGPIPE, SIG_IGN)   // a client that closes its read end must not kill serve mid-rewrite; the writes just fail
        #endif
        let (lines, input) = AsyncStream.makeStream(of: String.self)
        DispatchQueue.global().async {
            var pending = Data(), skipping = false   // skipping: the rest of a line already answered as too long
            func emit(_ bytes: Data) {
                var b = bytes
                if b.last == 0x0D { b.removeLast() }   // a Windows client's WriteLine ends in CR LF
                input.yield(String(decoding: b, as: UTF8.self))
            }
            while true {
                let chunk = FileHandle.standardInput.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    if skipping { skipping = false } else { emit(pending[..<end]) }
                    pending = Data(pending[pending.index(after: end)...])
                }
                if skipping || pending.count > Server.maxLine {
                    if !skipping { emit(pending.prefix(Server.maxLine + 1)); skipping = true }   // reply reads the length and refuses
                    pending = Data()
                }
            }
            if !pending.isEmpty { emit(pending) }
            input.finish()
        }
        let lock = NSLock()
        await run(lines: lines) { line in
            lock.lock(); defer { lock.unlock() }
            // One write per line, straight to the descriptor: nothing is buffered, so nothing needs a flush.
            try? FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
        }
    }
}
