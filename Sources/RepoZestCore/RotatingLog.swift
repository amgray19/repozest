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

    /// One handle stays open and the size is tracked in memory, so an append is a single write.
    private var handle: FileHandle?
    private var size = 0

    public func append(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        if handle != nil && size >= limit {
            try? handle?.close(); handle = nil
            try? fm.removeItem(at: previousURL); try? fm.moveItem(at: url, to: previousURL)
        }
        if handle == nil {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if size >= limit { try? fm.removeItem(at: previousURL); try? fm.moveItem(at: url, to: previousURL); size = 0 }
            if !fm.fileExists(atPath: url.path) { _ = Tool.exclusive { fm.createFile(atPath: url.path, contents: nil) } }
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
        }
        let data = Data(s.utf8)
        guard (try? handle?.write(contentsOf: data)) != nil else { try? handle?.close(); handle = nil; return }
        size += data.count
    }

    deinit { try? handle?.close() }

    /// Older file first, then the current one.
    public func contents() -> String {
        lock.lock(); defer { lock.unlock() }
        return [previousURL, url].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }
}
