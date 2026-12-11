import Foundation

/// What one run will do to each repository, as far as safety goes. The confirm sheet reads this to say what will happen and
/// `AppModel.process` reads the same rules to do it, so the two cannot drift apart.
public struct RunSafety: Sendable, Equatable {
    public enum Step: Sendable { case push, asIs, clean, takeRemote, combine }
    public struct Entry: Sendable {
        public let step: Step, mailmap: Bool
        public init(step: Step, mailmap: Bool) { self.step = step; self.mailmap = mailmap }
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
    /// Repositories whose clean takes a backup, sized for the time estimate.
    public let backedUp: Int

    /// The per-repository rules, the one place both the sheet and the run read.
    public static func pushes(_ e: Entry) -> Bool { e.step == .push || e.step == .asIs || e.step == .clean }
    public static func forces(_ e: Entry) -> Bool { pushes(e) && !e.mailmap }
    public static func rewrites(_ e: Entry) -> Bool { e.step == .clean && !e.mailmap }

    public init(_ entries: [Entry]) {
        func count(_ test: (Entry) -> Bool) -> Int { entries.filter(test).count }
        rewrites = count(Self.rewrites)
        mailmapCleans = count { $0.step == .clean && $0.mailmap }
        forcePushes = count(Self.forces)
        plainPushes = count { Self.pushes($0) && $0.mailmap }
        safetyCopies = rewrites + count { $0.step == .combine }
        backedUp = rewrites
    }

    public var pushes: Bool { forcePushes + plainPushes > 0 }
    public var cleans: Bool { rewrites + mailmapCleans > 0 }

    public enum Summary: Sendable { case noPush, rewrite, mailmapOnly, plainPushOnly, mixed }
    /// Which wording the confirmation uses.
    public var summary: Summary {
        if !pushes { return .noPush }
        if forcePushes == 0 { return mailmapCleans > 0 ? .mailmapOnly : .plainPushOnly }
        return plainPushes == 0 && mailmapCleans == 0 ? .rewrite : .mixed
    }
}
