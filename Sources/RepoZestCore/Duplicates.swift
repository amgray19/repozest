import Foundation

/// Copies that share a remote: each copy that is behind it, mapped to the live copy it is behind. The slow checks (a network
/// call per copy) all run before this returns, so a caller can swap its whole assignment in at once and never show a half-built one.
public func behindCopies(_ copies: [(id: String, origin: String)], isBehind: @Sendable (String) async -> Bool) async -> [String: String] {
    let groups = Dictionary(grouping: copies.filter { !$0.origin.isEmpty }) { Engine.normalizeRemote($0.origin) }
    var older: [String: String] = [:]
    for group in groups.values where group.count > 1 {
        var behind: [String: Bool] = [:]
        for c in group { behind[c.id] = await isBehind(c.id) }
        guard let live = group.first(where: { behind[$0.id] == false }) else { continue }
        for c in group where behind[c.id] == true { older[c.id] = live.id }
    }
    return older
}

/// For work that can overlap (each run awaits the network): only the newest run's result may be applied.
public struct LatestWins: Sendable {
    private var latest = 0
    public init() {}
    public mutating func begin() -> Int { latest += 1; return latest }
    public func isCurrent(_ run: Int) -> Bool { run == latest }
}

/// Drops marks whose live copy is no longer in the list (removed or trashed while the checks ran): such a copy is not behind anything.
public func marksWithLiveCopy(_ older: [String: String], existing: Set<String>) -> [String: String] {
    older.filter { existing.contains($0.key) && existing.contains($0.value) }
}
