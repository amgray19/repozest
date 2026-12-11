import Foundation

public struct Identity: Equatable, Sendable, Codable {
    public var name: String
    public var email: String
    public init(name: String = "", email: String = "") { self.name = name; self.email = email }
    public var line: String { "\(name) <\(email)>" }
    public var isSet: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !email.trimmingCharacters(in: .whitespaces).isEmpty }
}

public struct Commit: Sendable, Equatable {
    public var authorName, authorEmail, committerName, committerEmail, message: String
    public var sha = ""
    public var date = Date(timeIntervalSince1970: 0)
    public var subject: String { String(message.split(separator: "\n", maxSplits: 1).first ?? "") }
}

/// What a clean will do to one commit, for the preview.
public struct PlannedChange: Sendable, Equatable, Identifiable {
    public let sha: String, subject: String, date: Date
    public let author: String
    /// The new author line, or nil when the author stays.
    public let newAuthor: String?
    public let newCommitter: Bool
    public let removedTrailers: [String]
    public let removedFooters: [String]
    public var removesFinderFiles = false
    public var id: String { sha }
}

/// How much of a repository's history AI tools had a hand in: authored it, co-authored it, or signed a footer.
public struct AIShare: Sendable, Equatable {
    public struct Month: Sendable, Equatable, Identifiable {
        public let month: Date, tool: String, commits: Int
        public var id: String { "\(month.timeIntervalSince1970)-\(tool)" }
    }
    public var commits = 0
    public var aiCommits = 0
    public var byTool: [String: Int] = [:]
    /// Commits per calendar month, one entry per tool, "People" for commits no AI touched.
    public var months: [Month] = []
    public var percent: Int { commits == 0 ? 0 : Int((Double(aiCommits) / Double(commits) * 100).rounded()) }
}

public struct AuthorSummary: Sendable, Equatable, Identifiable, Codable {
    public enum Role: String, Sendable, Codable { case you, alias, ai, kept }
    public let line: String, email: String
    public let role: Role
    public var commits: Int
    /// Not one of your addresses, but it looks like you (same username or name). Shown as a suggestion, never claimed.
    public var likelyYou = false
    public var id: String { line }
}

public struct Analysis: Sendable, Equatable, Codable {
    public var commits = 0
    /// Co-authored-by trailers naming an AI tool or you.
    public var trailers = 0
    /// "Generated with Claude Code" style footer lines.
    public var footers = 0
    /// Commits whose author or committer becomes you.
    public var toClaim = 0
    /// At least one commit is by one of your addresses: the repo is yours to clean.
    public var hasYours = false
    public var authors: [AuthorSummary] = []
    public var kept: Int { authors.filter { $0.role == .kept }.count }
    public init() {}
}

/// Decides whose commits become yours. Other people keep their credit.
public struct Rules: Sendable {
    /// Bot identities of AI coding tools, matched case-insensitively against "Name <email>".
    /// Identities, not names: a person called Claude or Devin is never matched.
    public static let builtInAI: [(label: String, pattern: String)] = [
        ("Claude Code", #"noreply@anthropic\.com"#),
        ("GitHub Copilot", #"\+copilot@users\.noreply\.github\.com|copilot-swe-agent\[bot\]"#),
        ("Cursor", #"cursoragent@cursor\.com"#),
        ("Aider", #"noreply@aider\.chat"#),
        ("Google Jules", #"google-labs-jules\[bot\]"#),
        ("Gemini Code Assist", #"gemini-code-assist\[bot\]"#),
        ("Devin", #"devin-ai-integration\[bot\]"#),
    ]
    static let aiPattern = builtInAI.map(\.pattern).joined(separator: "|")
    static let builtInAIRegexes = builtInAI.map { ($0.label, try! NSRegularExpression(pattern: $0.pattern, options: .caseInsensitive)) }
    static let aiRegex = try! NSRegularExpression(pattern: aiPattern, options: .caseInsensitive)
    static let trailerRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*co-authored-by:([^\n]*)$"#, options: [.caseInsensitive, .anchorsMatchLines])
    /// A whole line that only says an AI tool generated the commit, such as "🤖 Generated with [Claude Code](https://claude.com/claude-code)".
    /// Shared with the Python callback, so it uses only syntax both engines read the same way.
    /// "Generated with" footers, and the Claude-Session link Claude Code on the web adds to each commit.
    static let footerPattern = #"^[ \t]*(?:(?:\x{1F916}[ \t]*)?generated (?:with|by|using) \[?(claude code|claude|openai codex|codex|cursor|aider|github copilot|copilot|gemini cli|gemini|devin|jules|windsurf)\]?(?:\([^)\n]*\))?[ \t]*\.?|claude-session:[ \t]*https://claude\.ai/\S*)[ \t]*$"#
    static let footerRegex = try! NSRegularExpression(pattern: footerPattern, options: [.caseInsensitive, .anchorsMatchLines])

    public func footers(in message: String) -> [String] {
        Self.footerRegex.matches(in: message, range: NSRange(message.startIndex..., in: message)).compactMap {
            Range($0.range, in: message).map { String(message[$0]).trimmingCharacters(in: .whitespaces) }
        }
    }

    /// The tool behind an identity or a footer, by its built-in label; extra patterns are "Other AI".
    public func aiTool(_ who: String) -> String? {
        let range = NSRange(who.startIndex..., in: who)
        if let t = Self.builtInAIRegexes.first(where: { $0.1.firstMatch(in: who, range: range) != nil }) {
            return t.0
        }
        let w = who.lowercased()
        return literals.contains { w.contains($0) } ? "Other AI" : nil
    }

    static func footerTool(_ line: String) -> String {
        let l = line.lowercased()
        let names: [(String, String)] = [("claude", "Claude Code"), ("copilot", "GitHub Copilot"), ("cursor", "Cursor"), ("aider", "Aider"),
                                         ("jules", "Google Jules"), ("gemini", "Gemini Code Assist"), ("devin", "Devin"),
                                         ("codex", "OpenAI Codex"), ("windsurf", "Windsurf")]
        return names.first { l.contains($0.0) }?.1 ?? "Other AI"
    }

    public var identity: Identity { didSet { mine = Self.mine(identity, aliases) } }
    /// Other email addresses that are you.
    public var aliases: [String] { didSet { mine = Self.mine(identity, aliases) } }
    /// Extra AI identities, matched as plain text, case ignored.
    public var extraAI: [String] { didSet { literals = Self.literals(extraAI) } }
    /// Derived once here, not per call: isMine, role, and isAI run several times per commit.
    private(set) var mine: Set<String>
    private(set) var literals: [String]

    public init(identity: Identity, aliases: [String] = [], extraAI: [String] = []) {
        self.identity = identity; self.aliases = aliases; self.extraAI = extraAI
        mine = Self.mine(identity, aliases); literals = Self.literals(extraAI)
    }

    private static func mine(_ identity: Identity, _ aliases: [String]) -> Set<String> {
        Set(([identity.email] + aliases).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter(isAddress))
    }
    private static func literals(_ extraAI: [String]) -> [String] {
        extraAI.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    /// local@domain with no spaces or brackets. Anything looser could make a stray string match other people.
    public static func isAddress(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
            && !s.contains(where: { $0.isWhitespace || "<>".contains($0) })
    }

    public func isMine(_ email: String) -> Bool { mine.contains(email.trimmingCharacters(in: .whitespaces).lowercased()) }

    public func isAI(_ who: String) -> Bool {
        let w = who.lowercased()
        return Self.aiRegex.firstMatch(in: who, range: NSRange(who.startIndex..., in: who)) != nil || literals.contains { w.contains($0) }
    }

    public func role(_ name: String, _ email: String) -> AuthorSummary.Role {
        if name == identity.name && email == identity.email { return .you }
        if isMine(email) { return .alias }
        return isAI("\(name) <\(email)>") ? .ai : .kept
    }

    static let bracketed = try! NSRegularExpression(pattern: #"<([^>]*)>"#)

    /// A trailer is removed when it names an AI tool or exactly one of your addresses; a person's trailer stays.
    public func strips(trailer value: String) -> Bool {
        if isAI(value) { return true }
        guard let m = Self.bracketed.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let r = Range(m.range(at: 1), in: value) else { return false }
        return isMine(String(value[r]))
    }

    /// A hint, not a rule: an address with your login or email username, or your first and last name.
    public func likelyYou(_ name: String, _ email: String, user: String = NSUserName()) -> Bool {
        let e = email.lowercased(), local = String(e.split(separator: "@").first ?? "")
        let handle = local.split(separator: "+").last.map(String.init) ?? local   // 12345+handle@users.noreply.github.com
        let users = Set([user.lowercased(), String(identity.email.lowercased().split(separator: "@").first ?? "")]).subtracting([""])
        func ends(_ n: String) -> [String] {
            let w = n.lowercased().split(separator: " ").map(String.init)
            return w.count < 2 ? w : [w.first!, w.last!]
        }
        return users.contains(handle) || users.contains(name.lowercased())
            || (!ends(identity.name).isEmpty && ends(name) == ends(identity.name))
    }

    public func coAuthors(in message: String) -> [String] {
        Self.trailerRegex.matches(in: message, range: NSRange(message.startIndex..., in: message)).compactMap {
            Range($0.range(at: 1), in: message).map { String(message[$0]) }
        }
    }

    public func analyze(_ commits: [Commit]) -> Analysis {
        var a = Analysis()
        a.commits = commits.count
        var counts: [String: (email: String, role: AuthorSummary.Role, commits: Int)] = [:]
        for c in commits {
            a.trailers += coAuthors(in: c.message).filter(strips).count
            a.footers += footers(in: c.message).count
            let ra = role(c.authorName, c.authorEmail), rc = role(c.committerName, c.committerEmail)
            if [ra, rc].contains(where: { $0 == .alias || $0 == .ai }) { a.toClaim += 1 }
            if isMine(c.authorEmail) || isMine(c.committerEmail) { a.hasYours = true }
            counts["\(c.authorName) <\(c.authorEmail)>", default: (c.authorEmail, ra, 0)].commits += 1
        }
        a.authors = counts.map {
            var s = AuthorSummary(line: $0.key, email: $0.value.email, role: $0.value.role, commits: $0.value.commits)
            s.likelyYou = s.role == .kept && likelyYou(String($0.key.split(separator: "<").first ?? "").trimmingCharacters(in: .whitespaces), s.email)
            return s
        }
            .sorted { $0.commits != $1.commits ? $0.commits > $1.commits : $0.line < $1.line }
        return a
    }

    func claimed(_ name: String, _ email: String) -> Bool { [.alias, .ai].contains(role(name, email)) }

    /// Every commit the clean would change, newest first, and how.
    public func plan(_ commits: [Commit], finderCommits: Set<String> = []) -> [PlannedChange] {
        commits.compactMap { c in
            let author = "\(c.authorName) <\(c.authorEmail)>"
            let newAuthor = claimed(c.authorName, c.authorEmail) ? identity.line : nil
            let newCommitter = claimed(c.committerName, c.committerEmail)
            let trailers = coAuthors(in: c.message).filter(strips).map { "Co-authored-by: " + $0.trimmingCharacters(in: .whitespaces) }
            let foot = footers(in: c.message)
            let finder = finderCommits.contains(c.sha)
            guard newAuthor != nil || newCommitter || !trailers.isEmpty || !foot.isEmpty || finder else { return nil }
            return PlannedChange(sha: c.sha, subject: c.subject, date: c.date, author: author, newAuthor: newAuthor,
                                 newCommitter: newCommitter, removedTrailers: trailers, removedFooters: foot, removesFinderFiles: finder)
        }
        .sorted { $0.date > $1.date }
    }

    /// Which AI tools touched which commits, by month. A commit counts once, for its author's tool first.
    public func aiShare(_ commits: [Commit], calendar: Calendar = .current) -> AIShare {
        var s = AIShare()
        var months: [Date: [String: Int]] = [:]
        var cached: DateInterval?   // commits cluster by month, so one interval usually covers many
        for c in commits {
            s.commits += 1
            let tool = aiTool("\(c.authorName) <\(c.authorEmail)>")
                ?? coAuthors(in: c.message).lazy.compactMap { self.aiTool($0) }.first
                ?? footers(in: c.message).first.map(Self.footerTool)
            if let tool { s.aiCommits += 1; s.byTool[tool, default: 0] += 1 }
            if cached?.contains(c.date) != true || c.date == cached?.end { cached = calendar.dateInterval(of: .month, for: c.date) }
            let month = cached?.start ?? c.date
            months[month, default: [:]][tool ?? "People", default: 0] += 1
        }
        s.months = months.flatMap { m, tools in tools.map { AIShare.Month(month: m, tool: $0.key, commits: $0.value) } }
            .sorted { ($0.month, $0.tool) < ($1.month, $1.tool) }
        return s
    }

    /// The same rules, as git-filter-repo callbacks. Must decide exactly as `role` and `strips` do.
    var filterRepoArgs: (args: [String], env: [String: String]) {
        let config: [String: Any] = ["name": identity.name, "email": identity.email, "mine": Array(mine),
                                     "ai": Self.aiPattern, "literals": literals,
                                     "footer": Self.footerPattern.replacingOccurrences(of: #"\x{1F916}"#, with: "\u{1F916}")]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: config), as: UTF8.self)
        let preamble = #"""
        import os, re, json
        g = globals()
        if "_rc_rules" not in g:
            c = json.loads(os.environ["RC_RULES"])
            g["_rc_rules"] = (c["name"].encode(), c["email"].encode(), [m.encode() for m in c["mine"]],
                              re.compile(c["ai"].encode(), re.I), [l.encode() for l in c["literals"]],
                              re.compile(c["footer"].encode(), re.I | re.M))
        name, email, mine, ai, lits, footer = g["_rc_rules"]
        def ours(who):
            w = who.lower()
            return bool(ai.search(who)) or any(l in w for l in lits)
        def claimed(n, e):
            return e.lower() in mine or ours(n + b" <" + e + b">")

        """#
        let commit = preamble + #"""
        if claimed(commit.author_name, commit.author_email):
            commit.author_name, commit.author_email = name, email
        if claimed(commit.committer_name, commit.committer_email):
            commit.committer_name, commit.committer_email = name, email
        def trailer(m):
            v = m.group(1)
            a = re.search(rb"<([^>]*)>", v)
            return b"" if ours(v) or (a is not None and a.group(1).strip().lower() in mine) else m.group(0)
        msg = re.sub(rb"(?im)^[ \t]*co-authored-by:([^\n]*)(?:\n|$)", trailer, commit.message)
        msg = footer.sub(b"", msg)
        if msg != commit.message:
            commit.message = re.sub(rb"\n{3,}", b"\n\n", msg).rstrip() + b"\n"
        """#
        let tag = preamble + #"""
        if tag.tagger_name is not None and claimed(tag.tagger_name, tag.tagger_email):
            tag.tagger_name, tag.tagger_email = name, email
        """#
        return (["--commit-callback", commit, "--tag-callback", tag], ["RC_RULES": json])
    }
}
