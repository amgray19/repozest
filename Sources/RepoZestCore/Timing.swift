import Foundation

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

    /// Bytes written so far to the backup in progress for this repository, or nil when none is being written.
    /// Archive backups are one growing file, so this is one stat; file-by-file backups aren't measured.
    @concurrent public func backupProgress(_ repo: String) async -> Int64? {
        guard let folder = backupFolder(repo) else { return nil }
        guard let partial = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter({ $0.hasSuffix(".tar.partial") }).max() else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: "\(folder)/\(partial)")[.size] as? Int64) ?? nil
    }

    /// Whether the backup folder is on another machine (a NAS or file server), where the link speed decides how long backups take.
    public var backupIsRemote: Bool {
        guard let base = backupBase, !base.isEmpty else { return false }
        return (try? URL(fileURLWithPath: base).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
    }
}

/// "about 6 minutes", "about 2 hours", "under a minute".
public func roughDuration(_ seconds: Double) -> String {
    if seconds < 60 { return "under a minute" }
    let minutes = Int((seconds / 60).rounded())
    if minutes < 90 { return "about \(minutes) minute\(minutes == 1 ? "" : "s")" }
    let hours = (seconds / 3600 * 2).rounded() / 2
    return "about \(hours.formatted(.number.precision(.fractionLength(0...1)))) hours"
}
