import Foundation
#if os(Windows)
import WinSDK
#endif

/// An exclusive lock on a file, held against other processes too. The system drops it if the process dies.
final class FileLock {
    #if os(Windows)
    private var handle: HANDLE?
    #else
    private var descriptor: Int32 = -1
    #endif

    /// Creates the file if needed and waits up to `wait` seconds for whoever holds it. Nil: still held. Any other
    /// failure throws at once, as itself.
    init?(_ path: String, wait: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            #if os(Windows)
            // No sharing: a second open fails until this handle closes. No security attributes: children don't inherit it.
            let h = path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            if h != INVALID_HANDLE_VALUE { handle = h; return }
            let code = GetLastError()
            guard code == DWORD(ERROR_SHARING_VIOLATION) else { throw Failure("Couldn't lock \(path) (Windows error \(code)).") }
            #else
            let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Failure("Couldn't lock \(path): \(String(cString: strerror(errno)))") }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { descriptor = fd; return }
            let code = errno
            close(fd)
            guard code == EWOULDBLOCK || code == EINTR else { throw Failure("Couldn't lock \(path): \(String(cString: strerror(code)))") }
            #endif
            guard Date() < deadline else { return nil }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    func release() {
        #if os(Windows)
        if let handle { CloseHandle(handle) }
        handle = nil
        #else
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
        #endif
    }

    deinit { release() }
}

/// Held while a repository's history, or the changes set aside for that, are being worked on. This process may take it
/// again while it holds it (a clean holds it around the rewrite, which takes it too); another process may not.
public final class RewriteLock: @unchecked Sendable {
    private static let access = NSLock()
    nonisolated(unsafe) private static var held: [String: (file: FileLock, count: Int)] = [:]
    private let path: String
    private var released = false

    /// Nil: another process holds it, after waiting up to `wait` seconds.
    init?(_ path: String, wait: TimeInterval) throws {
        self.path = path
        if Self.again(path) { return }
        // Waited for outside `access`, so one repository's wait never stalls another's.
        guard let file = try FileLock(path, wait: wait) else { return nil }
        Self.access.lock(); defer { Self.access.unlock() }
        Self.held[path] = (file, 1)
    }

    private static func again(_ path: String) -> Bool {
        access.lock(); defer { access.unlock() }
        guard held[path] != nil else { return false }
        held[path]!.count += 1
        return true
    }

    public func release() {
        Self.access.lock(); defer { Self.access.unlock() }
        guard !released, let entry = Self.held[path] else { return }
        released = true
        if entry.count > 1 { Self.held[path]!.count -= 1 } else { entry.file.release(); Self.held[path] = nil }
    }
}
