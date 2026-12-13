import Foundation
import Synchronization

/// How big a backup will be, and how far along one is, so a run can say how long it will take.
extension Engine {
    /// Bytes a backup copies: the whole folder minus what backups skip. Read from the local disk, off the main thread.
    @concurrent public static func backupSize(_ repo: String) async -> Int64 { folderSize(repo) }

    static func folderSize(_ repo: String) -> Int64 {
        let skip: Set<String> = ["node_modules", ".venv", "venv"]
        let undo = URL(fileURLWithPath: repo).appendingPathComponent(".git/repocleaner").path
        #if os(Windows)
        // A hand walk (see Engine.walk), and file sizes: Windows Foundation has no allocated sizes.
        var size: Int64 = 0
        walk(URL(fileURLWithPath: repo)) { url, _, isFolder in
            if isFolder { return !skip.contains(url.lastPathComponent) && url.path != undo }
            size += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            return false
        }
        return size
        #else
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .nameKey]
        guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: repo), includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk {
            guard let v = try? url.resourceValues(forKeys: keys) else { continue }
            if v.isDirectory == true {
                if skip.contains(v.name ?? "") || url.path == undo { walk.skipDescendants() }
                continue
            }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return total
        #endif
    }

    /// Bytes each repository's backup in progress has written, counted here as they are written. Asking a network
    /// share for the growing file's size (a listing, stat, or fstat) took 8 to 33 seconds while it was taking the backup.
    static let written = Mutex<[String: Int64]>([:])

    /// Bytes written so far to the backup in progress for this repository, or nil when none is being written.
    /// Archive backups only; file-by-file backups aren't measured.
    @concurrent public func backupProgress(_ repo: String) async -> Int64? { Self.written.withLock { $0[repo] } }

    /// Runs `tar -cf - args` and writes its output to `file`, counting the bytes for `backupProgress`.
    /// Any write error, a failed close, or a nonzero exit from tar throws.
    func archive(_ repo: String, _ args: [String], in dir: String? = nil, to file: String) async throws {
        log("$ tar -cf - \(redact(args.joined(separator: " "))) > \(redact(file))\n")
        let exe = try Tool.path("tar"), handle = Tool.Handle(), log = log
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(with: Result {
                        guard Tool.exclusive({ FileManager.default.createFile(atPath: file, contents: nil) }), let out = FileHandle(forWritingAtPath: file) else {
                            throw Failure(String(localized: "Couldn't create the backup file at \(file)."))
                        }
                        #if canImport(Darwin)
                        // Unbuffered: otherwise macOS takes a whole archive into memory in a second and sends it to a
                        // network share over the next minute, so the count would read "done" from the start.
                        _ = fcntl(out.fileDescriptor, F_NOCACHE, 1)
                        #endif
                        let p = Process(), data = Pipe(), errors = Pipe()
                        p.executableURL = URL(fileURLWithPath: exe)
                        p.arguments = Tool.tarOptions + ["-cf", "-"] + args
                        if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
                        p.standardInput = FileHandle.nullDevice; p.standardOutput = data; p.standardError = errors
                        Self.written.withLock { $0[repo] = 0 }
                        defer { Self.written.withLock { $0[repo] = nil } }
                        try handle.start(p)
                        // Drained on its own thread, so a long list of warnings never stalls tar.
                        let said = Mutex(Data()), drained = DispatchSemaphore(value: 0)
                        DispatchQueue.global().async {
                            let d = errors.fileHandleForReading.readDataToEndOfFile(); said.withLock { $0 = d }; drained.signal()
                        }
                        var failure: Error?
                        do {
                            while let chunk = try data.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
                                try out.write(contentsOf: chunk)
                                Self.written.withLock { $0[repo, default: 0] += Int64(chunk.count) }
                            }
                            try out.synchronize()   // a network share can report a failed write only here or at close
                            try out.close()
                        } catch { failure = error; p.terminate(); try? out.close() }
                        p.waitUntilExit(); drained.wait()
                        let text = redact(String(decoding: said.withLock { $0 }, as: UTF8.self))
                        if !text.isEmpty { log(text) }
                        if let failure { throw Failure(String(localized: "Writing the backup failed: \(failure.localizedDescription)")) }
                        guard p.terminationStatus == 0 else { throw Failure(String(localized: "tar failed (exit \(String(p.terminationStatus))). The console has the details.")) }
                    })
                }
            }
        } onCancel: { handle.cancel() }
    }

    /// Whether the backup folder is on another machine (a NAS or file server), where the link speed decides how long backups take.
    /// Read off the main thread: a stalled share can hold the volume lookup for tens of seconds.
    @concurrent public func backupIsRemoteOffMain() async -> Bool { backupIsRemote }

    var backupIsRemote: Bool {
        guard let base = backupBase, !base.isEmpty else { return false }
        return (try? URL(fileURLWithPath: base).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
    }
}

/// "about 6 minutes", "about 2 hours", "under a minute".
public func roughDuration(_ seconds: Double) -> String {
    if seconds < 60 { return String(localized: "under a minute") }
    let minutes = Int((seconds / 60).rounded())
    if minutes < 90 { return minutes == 1 ? String(localized: "about 1 minute") : String(localized: "about \(minutes) minutes") }
    let hours = (seconds / 3600 * 2).rounded() / 2
    // A whole number of hours has its own key, so a language's plural rules apply to it.
    return hours == hours.rounded() ? String(localized: "about \(Int(hours)) hours")
        : String(localized: "about \(hours.formatted(.number.precision(.fractionLength(0...1)))) hours")
}
