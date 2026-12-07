import Foundation

public struct Failure: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

public typealias Log = @Sendable (String) -> Void

/// Hides credentials embedded in remote URLs before they reach the UI or the log.
public func redact(_ s: String) -> String {
    s.replacingOccurrences(of: #"(https?://)[^/@\s]+@"#, with: "$1", options: .regularExpression)
}

/// The browser address for a remote, from either its SSH or HTTPS form.
public func webURL(_ remote: String) -> URL? {
    var s = redact(remote)
    s = s.replacingOccurrences(of: #"^(ssh://)?git@([^:/]+)[:/]"#, with: "https://$2/", options: .regularExpression)
    if s.hasSuffix(".git") { s.removeLast(4) }
    return s.hasPrefix("http") ? URL(string: s) : nil
}

public enum Tool {
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin",
                       "/Library/Frameworks/Python.framework/Versions/Current/bin", "/usr/bin", "/bin"]

    /// A repo's own config can name programs for read-only git to run (core.fsmonitor, and gpg.program through
    /// log.showSignature), and scanned repos are untrusted. Neither override changes commits or pushes.
    static let gitHardening = ["-c", "core.fsmonitor=false", "-c", "log.showSignature=false"]

    public static func path(_ name: String) throws -> String {
        for d in dirs where FileManager.default.isExecutableFile(atPath: "\(d)/\(name)") { return "\(d)/\(name)" }
        throw Failure("\(name) was not found. Install Apple's Command Line Tools: xcode-select --install")
    }

    /// Runs a tool and waits for it. With `log`, stdout and stderr are merged and streamed as they arrive.
    public static func run(_ name: String, _ args: [String], in dir: String? = nil,
                           env: [String: String] = [:], input: Data? = nil, log: Log? = nil) async throws -> (code: Int32, out: String) {
        let exe = try path(name)
        let args = name == "git" ? gitHardening + args : args
        return try await withCheckedThrowingContinuation { done in
            // A GCD thread, so a long rewrite or push never ties up Swift's cooperative pool.
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try runBlocking(exe, args, dir, env, log, input: input) })
            }
        }
    }

    static func runBlocking(_ exe: String, _ args: [String], _ dir: String?,
                            _ env: [String: String], _ log: Log?, input: Data? = nil) throws -> (code: Int32, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = dirs.joined(separator: ":")
        e["GIT_TERMINAL_PROMPT"] = "0"   // a GUI app has no terminal: fail instead of hanging
        e["GIT_PAGER"] = "cat"
        e["GIT_SSH_COMMAND"] = e["GIT_SSH_COMMAND"] ?? "ssh -o BatchMode=yes"
        p.environment = e.merging(env) { $1 }
        let stdin = input.map { _ in Pipe() }
        p.standardInput = stdin ?? FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = log == nil ? FileHandle.nullDevice : pipe
        try p.run()
        if let stdin, let input {
            // Written from another thread: a large input would otherwise block while the output pipe fills.
            DispatchQueue.global().async { stdin.fileHandleForWriting.write(input); try? stdin.fileHandleForWriting.close() }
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
            all.append(chunk)
            pending.append(chunk)
            if let end = pending.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                emit(pending[...end])
                pending = Data(pending[pending.index(after: end)...])
            }
        }
        emit(pending)
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: all, as: UTF8.self))
    }
}
