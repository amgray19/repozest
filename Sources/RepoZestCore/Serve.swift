import Foundation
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
}

struct Request: Decodable { var id: RequestID; var method: String; var params: Params? }
/// Just enough of a line to answer it when the rest is wrong.
struct Probe: Decodable { var id: RequestID?; var method: String? }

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

struct SetupJSON: Encodable { let id: String, kind: String, title: String, detail: String, ok: Bool }
struct HelloJSON: Encodable { let `protocol`: Int, version: String, platform: String, setup: [SetupJSON] }
struct InspectionJSON: Encodable {
    let origin: String, dirty: Bool, analysis: Analysis, latestBackup: Null<String>, lastCommit: Null<Date>, finderFiles: Int, isClean: Bool
    init(_ i: Inspection) {
        origin = i.origin; dirty = i.dirty; analysis = i.analysis; latestBackup = Null(i.latestBackup)
        lastCommit = Null(i.lastCommit); finderFiles = i.finderFiles; isClean = i.isClean
    }
}
struct RepoJSON: Encodable { let path: String, inspection: Null<InspectionJSON>, error: Null<String> }
struct ChangeJSON: Encodable {
    let sha: String, subject: String, date: Date, author: String, newAuthor: Null<String>, newCommitter: Bool
    let removedTrailers: [String], removedFooters: [String]
    init(_ c: PlannedChange) {
        sha = c.sha; subject = c.subject; date = c.date; author = c.author; newAuthor = Null(c.newAuthor)
        newCommitter = c.newCommitter; removedTrailers = c.removedTrailers; removedFooters = c.removedFooters
    }
}
struct ProfilesJSON: Encodable { let profiles: [Profile], defaultID: Null<UUID> }

struct Success: Encodable { let id: RequestID, result: AnyResult }
struct Failed: Encodable { struct Body: Encodable { let message: String }; let id: RequestID, error: Body }
struct TextEvent: Encodable { let id: RequestID, event: String, text: String }
struct ProgressEvent: Encodable { let id: RequestID, event: String, done: Int64, total: Null<Int64> }

/// `repozest serve`: one JSON request per line in, replies and events per line out. See docs/design/serve-protocol.md.
public actor Server {
    var workspace: Workspace
    let version: String
    private var running: [RequestID: Task<AnyResult, Error>] = [:]
    private var stopped: Set<RequestID> = []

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

    static func failure(_ id: RequestID, _ message: String) -> String { encode(Failed(id: id, error: .init(message: message))) }

    /// Answers one request line: events go to `emit` while it runs, and the returned line is the reply.
    public func reply(to line: String, emit: @escaping LineSink) async -> String {
        let data = Data(line.utf8)
        guard let req = try? JSONDecoder().decode(Request.self, from: data), req.id != .null else {
            let id = (try? JSONDecoder().decode(Probe.self, from: data))?.id ?? .null
            return Self.failure(id, "Not a valid request. Send one JSON object per line with id, method, and params.")
        }
        let id = req.id, p = req.params ?? Params()
        if req.method == "cancel" {
            guard let target = p.target else { return Self.failure(id, "cancel needs a target.") }
            let live = running[target] != nil
            if live { stopped.insert(target); running[target]?.cancel() }
            return Self.encode(Success(id: id, result: AnyResult(value: ["canceled": live])))
        }
        let log: Log = { emit(Self.encode(TextEvent(id: id, event: "log", text: $0))) }
        let events = CleanEvents(say: { log($0 + "\n") },
                                 status: { emit(Self.encode(TextEvent(id: id, event: "status", text: $0))) },
                                 bytes: { emit(Self.encode(ProgressEvent(id: id, event: "progress", done: $0, total: Null($1)))) })
        let task = Task { AnyResult(value: try await self.dispatch(req.method, p, log, events)) }
        running[id] = task
        defer { running[id] = nil; stopped.remove(id) }
        do { return Self.encode(Success(id: id, result: try await task.value)) }
        catch { return Self.failure(id, stopped.contains(id) ? "Stopped." : Workspace.message(error)) }
    }

    private func need(_ value: String?, _ what: String, _ method: String) throws -> String {
        guard let value, !value.isEmpty else { throw Failure("\(method) needs \(what).") }
        return value
    }

    private func dispatch(_ method: String, _ p: Params, _ log: @escaping Log, _ events: CleanEvents) async throws -> any Encodable {
        workspace.reload()
        let ws = workspace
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
            var out: [RepoJSON] = []
            for saved in ws.repos {
                let full = URL(fileURLWithPath: saved.path).standardizedFileURL.path
                guard let r = await ws.engine(for: full, log: { _ in }).0.root(of: full) else {
                    out.append(RepoJSON(path: saved.path, inspection: Null(nil), error: Null("not available"))); continue
                }
                do { out.append(RepoJSON(path: saved.path, inspection: Null(InspectionJSON(try await ws.engine(for: r, log: { _ in }).0.inspect(r))), error: Null(nil))) }
                catch { out.append(RepoJSON(path: saved.path, inspection: Null(nil), error: Null(Workspace.message(error)))) }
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
            return ["paths": await Engine.findReposInBackground(under: URL(fileURLWithPath: folder).standardizedFileURL, hidden: false)]
        case "inspect":
            let r = try await ws.root(try need(p.path, "a path", method), log: log)
            // Only a repository in the saved list is trusted with git status.
            let chosen = ws.repos.contains { $0.path == r }
            let i = try await ws.engine(for: r, log: log).0.inspect(r, withStatus: chosen)
            return ["path": AnyResult(value: r), "inspection": AnyResult(value: InspectionJSON(i))]
        case "preview":
            let r = try await ws.root(try need(p.path, "a path", method), log: log)
            let e = await ws.engine(for: r, log: log).0
            return ["path": AnyResult(value: r), "changes": AnyResult(value: e.rules.plan(try await e.commits(r)).map(ChangeJSON.init))]
        case "clean":
            let o = try await ws.clean(try need(p.path, "a path", method), push: p.push ?? false, backups: p.backup ?? true, log: log, events: events)
            return ["path": AnyResult(value: o.path), "inspection": AnyResult(value: InspectionJSON(o.inspection)), "pushed": AnyResult(value: o.pushed)]
        case "undo":
            let path = try need(p.path, "a path", method)
            try await ws.undo(path, log: log)
            let r = try await ws.root(path, log: log)
            return ["path": AnyResult(value: r), "inspection": AnyResult(value: InspectionJSON(try await ws.engine(for: r, log: log).0.inspect(r)))]
        case "combine":
            let path = try need(p.path, "a path", method)
            let branches = try await ws.combine(path, backups: p.backup ?? true, log: log, events: events)
            let r = try await ws.root(path, log: log)
            return ["path": AnyResult(value: r), "branches": AnyResult(value: branches),
                    "inspection": AnyResult(value: InspectionJSON(try await ws.engine(for: r, log: log).0.inspect(r)))]
        case "profiles.get":
            return ProfilesJSON(profiles: ws.profiles?.profiles ?? [], defaultID: Null(ws.profiles?.defaultID))
        case "settings.get":
            return ws.settings
        default:
            throw Failure("Unknown method \"\(method)\".")
        }
    }

    /// Reads lines until they end: requests run one at a time in arrival order, and cancel runs at once.
    public func run(lines: AsyncStream<String>, write: @escaping LineSink) async {
        let (work, queue) = AsyncStream.makeStream(of: String.self)
        let worker = Task { for await line in work { write(await self.reply(to: line, emit: write)) } }
        for await line in lines where !line.isEmpty {
            if (try? JSONDecoder().decode(Probe.self, from: Data(line.utf8)))?.method == "cancel" { write(await reply(to: line, emit: write)) }
            else { queue.yield(line) }
        }
        queue.finish()
        await worker.value   // a clean in progress finishes rather than being cut off mid-rewrite
    }

    /// Standard input and output, as bytes: no newline translation and UTF-8 throughout. Returns when stdin closes.
    public func runStandardIO() async {
        #if os(Windows)
        _ = _setmode(0, _O_BINARY); _ = _setmode(1, _O_BINARY)
        #endif
        let (lines, input) = AsyncStream.makeStream(of: String.self)
        DispatchQueue.global().async {
            var pending = Data()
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
                    emit(pending[..<end])
                    pending = Data(pending[pending.index(after: end)...])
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
