import Foundation

/// What one run will do to each repository, as far as safety goes. The confirm sheet reads this to say what will happen and
/// `AppModel.process` reads the same rules to do it, so the two cannot drift apart.
public struct RunSafety: Sendable, Equatable {
    public enum Step: Sendable { case push, asIs, clean, takeRemote, combine }
    public struct Entry: Sendable {
        public let step: Step, mailmap: Bool, remote: Bool
        public init(step: Step, mailmap: Bool, remote: Bool = true) { self.step = step; self.mailmap = mailmap; self.remote = remote }
    }

    /// Cleans that rewrite history: each gets a backup (when on) and an undo point first.
    public let rewrites: Int
    /// Cleans that only add a .mailmap and commit it: no backup, no undo point.
    public let mailmapCleans: Int
    /// Pushes that replace branches and tags on the remote. A .mailmap repository is never force-pushed.
    public let forcePushes: Int
    /// Pushes that are normal pushes (a .mailmap repository's).
    public let plainPushes: Int
    /// Repositories that get a safety copy: rewriting cleans and combines.
    public let safetyCopies: Int
    public let total: Int

    /// The per-repository rules, the one place both the sheet and the run read.
    public static func pushes(_ e: Entry) -> Bool { e.remote && (e.step == .push || e.step == .asIs || e.step == .clean) }
    public static func forces(_ e: Entry) -> Bool { pushes(e) && !e.mailmap }
    public static func rewrites(_ e: Entry) -> Bool { e.step == .clean && !e.mailmap }
    /// Takes a safety copy (a backup when on, and an undo point) before anything changes; a push alone does not.
    public static func copies(_ e: Entry) -> Bool { rewrites(e) || e.step == .combine }

    public init(_ entries: [Entry]) {
        func count(_ test: (Entry) -> Bool) -> Int { entries.filter(test).count }
        rewrites = count(Self.rewrites)
        mailmapCleans = count { $0.step == .clean && $0.mailmap }
        forcePushes = count(Self.forces)
        plainPushes = count { Self.pushes($0) && $0.mailmap }
        safetyCopies = count(Self.copies)
        total = entries.count
    }

    public var pushes: Bool { forcePushes + plainPushes > 0 }
    public var cleans: Bool { rewrites + mailmapCleans > 0 }

    /// `rewrite`, `mailmapOnly` and `plainPushOnly` say "each one" and are used only when that is true of every repository.
    public enum Summary: Sendable { case noPush, rewrite, mailmapOnly, plainPushOnly, mixed }
    /// Which wording the confirmation uses.
    public var summary: Summary {
        if !pushes { return .noPush }
        if safetyCopies == total && rewrites == forcePushes && plainPushes + mailmapCleans == 0 { return .rewrite }
        if mailmapCleans == total { return .mailmapOnly }
        if plainPushes == total { return .plainPushOnly }
        return .mixed
    }
}
