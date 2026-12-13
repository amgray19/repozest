import Foundation

/// One of the people a user commits as (personal, studio, employer). A repo uses the profile whose folder
/// contains it most closely; another profile's addresses are treated like anyone else's.
public struct Profile: Codable, Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var label: String
    public var identity: Identity
    public var aliases: [String] = []
    public var folders: [String] = []
    /// After a clean, set this identity in the repo's own Git config so new commits match.
    public var setRepoEmail = false
    /// Stored optional so profiles saved before signing existed still load.
    private var sign: Bool?
    /// Sign the commits a clean credits to this identity with the Git signing key.
    public var signCommits: Bool { get { sign ?? false } set { sign = newValue } }

    public init(label: String, identity: Identity, aliases: [String] = [], folders: [String] = []) {
        self.label = label; self.identity = identity; self.aliases = aliases; self.folders = folders
    }

    public func rules(extraAI: [String]) -> Rules { Rules(identity: identity, aliases: aliases, extraAI: extraAI) }

    /// Length of the longest folder of this profile containing `path`, or nil when none does.
    func match(_ path: String) -> Int? {
        folders.filter { !$0.isEmpty }.map(Self.comparable)
            .filter { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
            .map(\.count).max()
    }

    /// One spelling for folder matching. Windows paths ignore case and are typed with backslashes.
    private static func comparable(_ path: String) -> String {
        #if os(Windows)
        Tool.canonicalPath(path)
        #else
        (path as NSString).standardizingPath
        #endif
    }

    /// Keeps the user's edits but picks up aliases claimed elsewhere while an editor was open.
    /// Alias-specific: other fields changed externally (label, folders, identity) are not merged, so a Save still overwrites them.
    public func rebased(from old: Profile, onto new: Profile) -> Profile {
        if self == old { return new }
        var d = self
        d.aliases += new.aliases.filter { !old.aliases.contains($0) && !d.aliases.contains($0) }
        return d
    }

    /// The override if it still exists, else the closest folder match, else the default profile.
    public static func resolve(_ path: String, in profiles: [Profile], defaultID: UUID?, override: UUID? = nil) -> Profile? {
        if let o = override, let p = profiles.first(where: { $0.id == o }) { return p }
        let path = comparable(path)
        let best = profiles.compactMap { p in p.match(path).map { (p, $0) } }.max { $0.1 < $1.1 }?.0
        return best ?? profiles.first { $0.id == defaultID } ?? profiles.first
    }
}
