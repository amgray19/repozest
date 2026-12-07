import Foundation

/// One-time carry-over from the app's earlier name, RepoCleaner: its data folder and its settings.
/// The old copies are left in place, so going back to an old build loses nothing.
public enum Migration {
    public static let oldName = "RepoCleaner", oldDomain = "com.leftwardlabs.repocleaner"

    /// The defaults to read settings from, migrated first, so the first launch after the rename sees the user's settings.
    public static func migrated(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                                defaults: UserDefaults = .standard, from oldDomain: String = Migration.oldDomain) -> UserDefaults {
        fromRepoCleaner(support: support, defaults: defaults, from: oldDomain)
        return defaults
    }

    public static func fromRepoCleaner(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                                       defaults: UserDefaults = .standard, from oldDomain: String = Migration.oldDomain) {
        guard !defaults.bool(forKey: "migratedFromRepoCleaner") else { return }
        let fm = FileManager.default
        let old = support.appendingPathComponent(oldName), new = support.appendingPathComponent("RepoZest")
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            // Copy to a sibling and rename on success, so a failed copy never leaves a partial RepoZest folder.
            let temp = support.appendingPathComponent("RepoZest.migrating")
            do {
                try? fm.removeItem(at: temp)
                try fm.copyItem(at: old, to: temp)
                try fm.moveItem(at: temp, to: new)
            } catch { try? fm.removeItem(at: temp); NSLog("RepoZest could not copy \(old.path): \(error)"); return }   // try again next launch
        }
        for (key, value) in defaults.persistentDomain(forName: oldDomain) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: "migratedFromRepoCleaner")
    }
}
