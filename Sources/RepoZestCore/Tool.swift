import Foundation
#if os(Windows)
import WinSDK
#endif

public struct Failure: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

#if !canImport(Darwin)
extension String {
    /// Windows Foundation has no String(localized:); the engine's messages stay English there, with the same call sites.
    init(localized value: String) { self = value }
}
#endif

/// "3 commits". In the app, the "%lld <many>" entry in Localizable.stringsdict supplies the wording; without one (the CLI,
/// tests, Windows) it's the English passed in. `english` is for console and command lines, which are never translated.
public func plural(_ n: Int, _ one: String, _ many: String, english: Bool = false) -> String {
    #if canImport(Darwin)
    if !english {
        let format = Bundle.main.localizedString(forKey: "%lld \(many)", value: "\u{1}", table: nil)
        if format != "\u{1}" { return String.localizedStringWithFormat(format, n) }
    }
    #endif
    return "\(n) \(n == 1 ? one : many)"
}

public typealias Log = @Sendable (String) -> Void

/// Hides credentials embedded in remote URLs before they reach the UI or the log.
public func redact(_ s: String) -> String {
    // Up to the LAST "@" in the host part: a password may itself contain "@". The host part ends at the first "/",
    // "?", or "#", as git and curl read it, so masking can never change which host an address appears to name.
    s.replacingOccurrences(of: #"(?i)((?:https?|ftps?)://)[^/?#\s]*@"#, with: "$1", options: .regularExpression)
        // ssh:// and git:// keep the user name (git@ is not a secret) and lose only a password.
        .replacingOccurrences(of: #"(?i)((?:ssh|git)://[^/?#\s:@]*):[^/?#\s]*@"#, with: "$1@", options: .regularExpression)
}

/// The browser address for a remote, from either its SSH or HTTPS form.
public func webURL(_ remote: String) -> URL? {
    var s = redact(remote)
    s = s.replacingOccurrences(of: #"^(ssh://)?git@([^:/]+)[:/]"#, with: "https://$2/", options: .regularExpression)
    if s.hasSuffix(".git") { s.removeLast(4) }
    // Only a web page: a repo's own remote URL could otherwise name any app's URL scheme.
    guard let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
    return url
}

public enum Tool {
    #if os(Windows)
    /// The inherited PATH (Windows spells the key "Path").
    static let dirs = searchDirs(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? "")
    /// Absolute entries only: a relative one (".", "bin", or an empty entry) resolves against the current folder, which is
    /// the untrusted repository while git and filter-repo run. Also minus the Microsoft Store's app aliases: its python.exe
    /// and python3.exe are stubs that open the Store instead of running Python.
    static func searchDirs(_ path: String) -> [String] {
        path.split(separator: ";").map { dir -> String in
            var d = dir.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            while d.count > 3, d.hasSuffix("\\") || d.hasSuffix("/") { d.removeLast() }   // python.org writes "...\Python315\"
            return d
        }
            .filter { isAbsolute($0) && !$0.replacingOccurrences(of: "/", with: "\\").lowercased().contains(#"\microsoft\windowsapps"#) }
    }
    #else
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin",
                       "/Library/Frameworks/Python.framework/Versions/Current/bin", "/usr/bin", "/bin"]
    #endif

    /// A repo's own config can name programs for read-only git to run (core.fsmonitor, and gpg.program through
    /// log.showSignature), and scanned repos are untrusted. Neither override changes commits or pushes.
    static let gitHardening = ["-c", "core.fsmonitor=false", "-c", "log.showSignature=false"]

    /// GNU tar on Windows: "C:" is a drive, not a remote host, and names are names, not patterns.
    #if os(Windows)
    static let tarOptions = ["--force-local", "--no-wildcards"]
    #else
    static let tarOptions: [String] = []
    #endif

    #if os(Windows)
    /// Windows Foundation before Swift 6.5 opens the file behind an atomic write (and createFile) as inheritable, so a
    /// child process started meanwhile holds it and the write fails with a sharing violation. Those writes and process
    /// starts take turns under this lock.
    static let startLock = NSLock()
    #endif

    /// Runs `body` so that on Windows it never overlaps a process start or an atomic write elsewhere in this process.
    static func exclusive<T>(_ body: () throws -> T) rethrows -> T {
        #if os(Windows)
        startLock.lock(); defer { startLock.unlock() }
        #endif
        return try body()
    }

    /// A full path, never searched for: "/x" on the Mac; on Windows "C:\x", "C:/x", and UNC "\\server\share".
    static func isAbsolute(_ p: String) -> Bool {
        #if os(Windows)
        let c = Array(p.utf8.prefix(3))
        let drive = c.count == 3 && (c[0] | 0x20 >= 97 && c[0] | 0x20 <= 122) && c[1] == 58 && (c[2] == 92 || c[2] == 47)
        return drive || p.hasPrefix(#"\\"#) || p.hasPrefix("//")   // not "\x" or "/x": those follow the current drive
        #else
        return p.hasPrefix("/")
        #endif
    }

    #if os(Windows)
    /// Only real programs run, whatever PATHEXT says: a .bat or .cmd runs through cmd.exe, which would read repo-derived
    /// arguments (a branch named x&calc) as commands.
    static let programExtensions = ["exe", "com"]

    static func isFile(_ p: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && !dir.boolValue
    }

    /// Windows has no execute bit: a program is an .exe or .com file, never one of the Store's app aliases.
    static func isProgram(_ p: String) -> Bool {
        isFile(p) && programExtensions.contains((p as NSString).pathExtension.lowercased())
            && !p.replacingOccurrences(of: "/", with: "\\").lowercased().contains(#"\microsoft\windowsapps\"#)
    }

    public static func path(_ name: String) throws -> String {
        let local = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "LOCALAPPDATA" }?.value
        return try path(name, searching: dirs, managed: local.map { $0 + #"\Python"# })
    }

    /// The newest runtime of python.org's install manager (Python 3.14 and later), under `root`. Its PATH commands are app
    /// aliases in WindowsApps, which stay excluded, so the runtime's own python.exe is run by its full path.
    static func managedPython(in root: String) -> String? {
        guard isAbsolute(root) else { return nil }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return names.compactMap { n -> (minor: Int, path: String)? in
            guard n.range(of: #"^pythoncore-3\.\d+-(32|64|arm64)$"#, options: .regularExpression) != nil,
                  let minor = Int(n.dropFirst("pythoncore-3.".count).prefix { $0.isNumber }), isProgram(#"\#(root)\\#(n)\python.exe"#) else { return nil }
            return (minor, #"\#(root)\\#(n)\python.exe"#)
        }.max { ($0.minor, $0.path) < ($1.minor, $1.path) }?.path
    }

    /// The one place tar may come from: <Git>\usr\bin, for a git.exe in <Git>\cmd, \bin, or an environment folder such as \ucrt64\bin. Never a search upward,
    /// which would reach folders other users can write to.
    static func gitTar(beside git: String) -> String? {
        var parts = git.replacingOccurrences(of: "/", with: "\\").split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 2, ["cmd", "bin"].contains(parts[parts.count - 2].lowercased()) else { return nil }
        parts.removeLast(2)
        if ["ucrt64", "mingw64", "mingw32", "clang64", "clangarm64"].contains(parts.last?.lowercased() ?? "") { parts.removeLast() }
        return (parts + ["usr", "bin", "tar.exe"]).joined(separator: "\\")
    }

    static func path(_ name: String, searching dirs: [String], managed: String? = nil) throws -> String {
        let name = name == "python3" ? "python" : name   // python.org's installer has no python3.exe
        let ext = (name as NSString).pathExtension.lowercased()
        var found: String?, script: String?
        if ["bat", "cmd"].contains(ext) {
            script = name
        } else if isAbsolute(name) {
            if isProgram(name) { found = name }
        } else if name == "tar" {
            // Git for Windows' GNU tar. Windows' own tar.exe crashes on a file name outside the ANSI code page.
            if let tar = gitTar(beside: try path("git", searching: dirs)), isProgram(tar) { found = tar }
        } else {
            let exts = programExtensions.contains(ext) ? [""] : programExtensions.map { "." + $0 }
            search: for d in dirs where isAbsolute(d) {
                for e in exts where isProgram(#"\#(d)\\#(name)\#(e)"#) { found = #"\#(d)\\#(name)\#(e)"#; break search }
                // A .bat or .cmd shim (pyenv-win installs python.bat) never runs; with no real program on PATH, the error names it.
                if script == nil, let s = [".bat", ".cmd"].map({ #"\#(d)\\#(name)\#($0)"# }).first(where: isFile) { script = s }
            }
        }
        if found == nil, name == "python", let managed { found = managedPython(in: managed) }
        if let script, found == nil {
            throw Failure("\(script) is a .bat or .cmd shim (pyenv-win installs these), which RepoZest won't run. Install Python from "
                          + "python.org, and Git for Windows (git-scm.com), then try again.")
        }
        // Never a path relative to the current folder, which is often the untrusted repository.
        guard let found, isAbsolute(found) else {
            throw Failure("\(name) was not found. Install Git for Windows (git-scm.com) and Python 3 (python.org), then try again.")
        }
        return found
    }
    #else
    public static func path(_ name: String) throws -> String {
        if name.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: name) { return name }   // absolute: no PATH search
        for d in dirs where FileManager.default.isExecutableFile(atPath: "\(d)/\(name)") { return "\(d)/\(name)" }
        throw Failure(String(localized: "\(name) was not found. Install Apple's Command Line Tools: \("xcode-select --install")"))
    }
    #endif

    /// Runs a tool and waits for it. With `log`, stdout and stderr are merged and streamed as they arrive.
    /// Without it, stderr is dropped, or handed to `errors` (redacted) once the tool exits.
    public static func run(_ name: String, _ args: [String], in dir: String? = nil,
                           env: [String: String] = [:], input: Data? = nil, inputFile: String? = nil, log: Log? = nil, errors: Log? = nil, collect: Bool = true) async throws -> (code: Int32, out: String) {
        let exe = try path(name)
        // A stalled HTTPS transfer (git has no default low-speed limit) must not hang forever; callers' own -c settings come later and win.
        let args = name == "git" ? gitHardening + ["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=60"] + args : name == "tar" ? tarOptions + args : args
        // Git's tar would otherwise "restore" a symlink as a copy of whatever it points to, even outside the repository.
        let env = name == "tar" ? env.merging(["MSYS": "winsymlinks:nativestrict"]) { $1 } : env
        let handle = Handle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                // A GCD thread, so a long rewrite or push never ties up Swift's cooperative pool.
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(with: Result { try runBlocking(exe, args, dir, env, log, input: input, inputFile: inputFile, handle: handle, errors: errors, collect: collect) })
                }
            }
        } onCancel: { handle.cancel() }
    }

    /// Lets task cancellation end the child process, even if cancel arrives before the process starts.
    final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?, cancelled = false
        func start(_ p: Process) throws {
            lock.lock(); defer { lock.unlock() }
            try Tool.exclusive { try p.run() }
            process = p
            if cancelled { p.terminate() }
        }
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            process?.terminate()
        }
    }

    /// What every child process gets: the vetted PATH, no prompts, and no lazy fetch.
    static func environment(_ env: [String: String] = [:]) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        #if os(Windows)
        e = e.filter { $0.key.uppercased() != "PATH" }   // one key: Windows matches names in any case
        e["Path"] = dirs.joined(separator: ";")
        #else
        e["PATH"] = dirs.joined(separator: ":")
        #endif
        e["GIT_TERMINAL_PROMPT"] = "0"   // a GUI app has no terminal: fail instead of hanging
        e["GIT_PAGER"] = "cat"
        e["GIT_SSH_COMMAND"] = e["GIT_SSH_COMMAND"] ?? "ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4"
        // A downloaded repository can claim to be a partial clone whose "remote" runs a command, and plain `git log` would then
        // fetch from it. Git never fetches behind our back, for any repository (filter-repo's git inherits this).
        return e.merging(env) { $1 }.merging(["GIT_NO_LAZY_FETCH": "1"]) { $1 }
    }

    static func runBlocking(_ exe: String, _ args: [String], _ dir: String?,
                            _ env: [String: String], _ log: Log?, input: Data? = nil, inputFile: String? = nil, handle: Handle = Handle(),
                            errors: Log? = nil, collect: Bool = true,
                            tempDir: URL = FileManager.default.temporaryDirectory) throws -> (code: Int32, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
        p.environment = environment(env)
        let stdin = input.map { _ in Pipe() }
        #if os(Windows)
        // nullDevice isn't a real handle there: a child that passes it on (Python's subprocess) fails with WinError 6.
        let null = FileHandle(forUpdatingAtPath: "NUL") ?? FileHandle.nullDevice
        #else
        let null = FileHandle.nullDevice
        #endif
        let source = try inputFile.map { try FileHandle(forReadingFrom: URL(fileURLWithPath: $0)) }
        defer { try? source?.close() }
        p.standardInput = source ?? stdin ?? null
        p.standardOutput = pipe
        // A file, not a pipe: nothing reads stderr while stdout drains, so a full pipe would stall the tool.
        let errURL = log == nil && errors != nil ? tempDir.appendingPathComponent("rz-stderr-\(UUID().uuidString)") : nil
        defer { if let errURL { try? FileManager.default.removeItem(at: errURL) } }
        let errFile = errURL.flatMap { u in Tool.exclusive { FileManager.default.createFile(atPath: u.path, contents: nil) } ? try? FileHandle(forWritingTo: u) : nil }
        p.standardError = log == nil ? errFile ?? null : pipe
        try handle.start(p)
        if let stdin, let input {
            // Written from another thread: a large input would otherwise block while the output pipe fills.
            // No SIGPIPE and a throwing write: a child that exits early must not kill the app.
            #if !os(Windows)   // Windows has no SIGPIPE: the write just fails
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            #endif
            DispatchQueue.global().async { try? stdin.fileHandleForWriting.write(contentsOf: input); try? stdin.fileHandleForWriting.close() }
        }
        var all = Data(), pending = Data()
        // Log whole lines only: a credential URL split across two reads would otherwise escape redaction.
        func emit(_ bytes: Data) {
            guard let log, !bytes.isEmpty else { return }
            log(redact(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r", with: "\n")))
        }
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            if collect { all.append(chunk) }   // collect: false streams to `log` only, for huge listings
            pending.append(chunk)
            if let end = pending.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                emit(pending[...end])
                pending = Data(pending[pending.index(after: end)...])
            }
        }
        emit(pending)
        p.waitUntilExit()
        try? errFile?.close()
        if let errURL, let errors { errors(redact(String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self))) }
        return (p.terminationStatus, String(decoding: all, as: UTF8.self))
    }
}

extension Tool {
    /// A path in one canonical spelling for comparing two paths. On Windows the 8.3 short form ("C:\Users\ANDREW~1")
    /// and the long form ("C:\Users\Andrew Example") name the same folder, so each is expanded (the nearest existing
    /// ancestor, when the path itself doesn't exist yet), slashes are forward, and case is folded. Elsewhere it
    /// only resolves symlinks.
    static func canonicalPath(_ path: String) -> String {
        #if os(Windows)
        var existing = path.replacingOccurrences(of: "\\", with: "/"), tail = [String]()
        while !existing.isEmpty, !FileManager.default.fileExists(atPath: existing) {
            guard let slash = existing.lastIndex(of: "/") else { break }
            tail.insert(String(existing[existing.index(after: slash)...]), at: 0)
            existing = String(existing[..<slash])
        }
        var long = existing
        let wide = Array(existing.replacingOccurrences(of: "/", with: "\\").utf16) + [0]
        let need = GetLongPathNameW(wide, nil, 0)
        if need > 0 {
            var buf = [UInt16](repeating: 0, count: Int(need))
            let got = GetLongPathNameW(wide, &buf, need)
            if got > 0, got < need { long = String(decoding: buf.prefix(Int(got)), as: UTF16.self) }
        }
        let joined = ([long.replacingOccurrences(of: "\\", with: "/")] + tail).joined(separator: "/")
        return URL(fileURLWithPath: joined).resolvingSymlinksInPath().path
            .replacingOccurrences(of: "\\", with: "/").lowercased()
        #else
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        #endif
    }
}
