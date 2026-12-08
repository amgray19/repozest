import Foundation

/// Protection lifted for a push, saved to disk before anything changes, so it is put back even if RepoZest quits mid-push.
public struct LiftedProtection: Codable, Sendable, Equatable {
    public var owner: String, name: String
    public var branches: [String: Data] = [:]   // branch: original protection body
    public var rulesets: [Int: Data] = [:]      // ruleset ID: original rules
    public var names: [Int: String] = [:]

    public init(owner: String, name: String) { self.owner = owner; self.name = name }

    /// Every record in the file, one per repository. Reads the old single-record file too.
    /// A file that doesn't decode is moved aside to `<name>.<time>.bad`, never overwritten, since it may hold protection still off.
    public static func load(_ url: URL) -> [LiftedProtection] { loadChecked(url).records }

    /// Same as `load`, plus `unreadable`: where the file that didn't decode now sits (the `.bad` copy, or `url` itself if the move failed), so a caller can warn that protection may still be off.
    public static func loadChecked(_ url: URL) -> (records: [LiftedProtection], unreadable: URL?) {
        guard let data = try? Data(contentsOf: url) else { return ([], nil) }
        if let all = try? JSONDecoder().decode([LiftedProtection].self, from: data) { return (all, nil) }
        if let one = try? JSONDecoder().decode(LiftedProtection.self, from: data) { return ([one], nil) }
        let bad = url.appendingPathExtension("\(Int(Date().timeIntervalSince1970)).bad")
        do { try FileManager.default.moveItem(at: url, to: bad) } catch { return ([], url) }
        return ([], bad)
    }

    /// Saves one repository's record (nil removes it) and leaves other repositories' records alone. Deletes the file when none are left.
    public static func save(_ l: LiftedProtection?, owner: String, name: String, to url: URL) {
        try? write(l, owner: owner, name: name, to: url)
    }

    /// Same as `save`, but a failed write throws so a caller can refuse to go on without the record on disk.
    public static func write(_ l: LiftedProtection?, owner: String, name: String, to url: URL) throws {
        var all = load(url).filter { !($0.owner == owner && $0.name == name) }
        if let l { all.append(l) }
        if all.isEmpty { try? FileManager.default.removeItem(at: url) }
        else { try Tool.exclusive { try JSONEncoder().encode(all).write(to: url, options: .atomic) } }
    }
}
