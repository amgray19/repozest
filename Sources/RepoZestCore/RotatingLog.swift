import Foundation

/// Console lines (already masked) mirrored to a file: `repozest.log` rotates to `repozest.log.1` past `limit` bytes, so two files at most.
public final class RotatingLog: @unchecked Sendable {
    public let url: URL
    private let limit: Int
    private let lock = NSLock()
    public init(folder: URL, limit: Int = 1_000_000) {
        self.url = folder.appendingPathComponent("repozest.log"); self.limit = limit
    }
    public var previousURL: URL { url.appendingPathExtension("1") }

    public func append(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size >= limit { try? fm.removeItem(at: previousURL); try? fm.moveItem(at: url, to: previousURL) }
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(s.utf8))
    }

    /// Older file first, then the current one.
    public func contents() -> String {
        lock.lock(); defer { lock.unlock() }
        return [previousURL, url].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }
}
