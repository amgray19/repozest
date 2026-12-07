import Foundation

/// One-time carry-over from the app's earlier name, RepoCleaner: its data folder and its settings.
/// The old copies are left in place, so going back to an old build loses nothing.
public enum Migration {
    public static let oldName = "RepoCleaner", oldDomain = "com.leftwardlabs.repocleaner"

    /// The folder that holds the RepoZest data folder: Application Support on the Mac, %APPDATA% on Windows.
    public static var appSupport: URL {
        #if os(Windows)
        if let folder = ProcessInfo.processInfo.environment["APPDATA"], !folder.isEmpty { return URL(fileURLWithPath: folder, isDirectory: true) }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// The defaults to read settings from, migrated first, so the first launch after the rename sees the user's settings.
    public static func migrated(support: URL = Migration.appSupport,
                                defaults: UserDefaults = .standard, from oldDomain: String = Migration.oldDomain) -> UserDefaults {
        fromRepoCleaner(support: support, defaults: defaults, from: oldDomain, mergePending: true)
        return defaults
    }

    public static func fromRepoCleaner(support: URL = Migration.appSupport,
                                       defaults: UserDefaults = .standard, from oldDomain: String = Migration.oldDomain,
                                       mergePending: Bool = false) {
        guard !defaults.bool(forKey: "migratedFromRepoCleaner") else { return }
        let fm = FileManager.default
        let old = support.appendingPathComponent(oldName), new = support.appendingPathComponent("RepoZest")
        let pendingKey = "repoCleanerCopyPending"
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            // Copy to a sibling and rename on success, so a failed copy never leaves a partial RepoZest folder.
            let temp = support.appendingPathComponent("RepoZest.migrating")
            do {
                try? fm.removeItem(at: temp)
                try fm.copyItem(at: old, to: temp)
                try fm.moveItem(at: temp, to: new)
            } catch { try? fm.removeItem(at: temp); defaults.set(true, forKey: pendingKey); NSLog("RepoZest could not copy \(old.path): \(error)"); return }   // try again next launch
        } else if defaults.bool(forKey: pendingKey), fm.fileExists(atPath: old.path) {
            // Only the once-per-launch startup call merges; repeat calls in the failed launch must not overwrite what the app just wrote.
            guard mergePending else { return }
            // The failed launch already created RepoZest with defaults; the old files are the user's real data, so they replace same-named ones.
            do {
                for name in try fm.contentsOfDirectory(atPath: old.path) {
                    let dest = new.appendingPathComponent(name), src = old.appendingPathComponent(name)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: dest.path, isDirectory: &isDir) {
                        if isDir.boolValue { continue }   // shortcut: a folder (Logs) already in RepoZest is kept as is, not merged per file
                        let temp = new.appendingPathComponent(".migrating-\(name)")
                        try? fm.removeItem(at: temp)
                        try fm.copyItem(at: src, to: temp)
                        #if os(Windows)
                        // replaceItemAt is unimplemented there. The old file stays in place, so a failed move is retried next launch.
                        try fm.removeItem(at: dest)
                        try fm.moveItem(at: temp, to: dest)
                        #else
                        _ = try fm.replaceItemAt(dest, withItemAt: temp)
                        #endif
                    } else {
                        try fm.copyItem(at: src, to: dest)
                    }
                }
            } catch { NSLog("RepoZest could not merge \(old.path): \(error)"); return }
        }
        defaults.removeObject(forKey: pendingKey)
        for (key, value) in defaults.persistentDomain(forName: oldDomain) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: "migratedFromRepoCleaner")
    }
}
