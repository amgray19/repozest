import Foundation

/// One-time carry-over from the app's earlier name, RepoCleaner: its data folder and its settings.
/// The old copies are left in place, so going back to an old build loses nothing.
enum Migration {
    static let oldName = "RepoCleaner", oldDomain = "com.leftwardlabs.repocleaner"

    static func fromRepoCleaner(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                                defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "migratedFromRepoCleaner") else { return }
        let fm = FileManager.default
        let old = support.appendingPathComponent(oldName), new = support.appendingPathComponent("RepoZest")
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            do { try fm.copyItem(at: old, to: new) } catch { NSLog("RepoZest could not copy \(old.path): \(error)"); return }   // try again next launch
        }
        for (key, value) in defaults.persistentDomain(forName: oldDomain) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: "migratedFromRepoCleaner")
    }
}
