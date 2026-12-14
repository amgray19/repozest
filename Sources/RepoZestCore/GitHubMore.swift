import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession off Apple platforms
#endif

/// A piece of text you wrote on GitHub that can carry AI footers: a pull request or issue description, or a comment.
public struct GitHubText: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable {
        case pull = "Pull request", issue = "Issue", comment = "Comment", review = "Review comment"
        /// The name shown in the app; the raw value stays English for the console.
        public var label: String {
            switch self {
            case .pull: String(localized: "Pull request")
            case .issue: String(localized: "Issue")
            case .comment: String(localized: "Comment")
            case .review: String(localized: "Review comment")
            }
        }
    }
    public let kind: Kind
    /// The number for pulls and issues, the comment ID for comments.
    public let number: Int
    public let title: String
    public let body: String
    public var id: String { "\(kind.rawValue)-\(number)" }
    public init(kind: Kind, number: Int, title: String, body: String) { self.kind = kind; self.number = number; self.title = title; self.body = body }
}

extension GitHub {
    // MARK: Addresses on the account

    /// Addresses GitHub links to your account: verified ones from /user/emails when the token may read them,
    /// plus the two noreply forms GitHub always credits.
    public func accountEmails() async throws -> (emails: Set<String>, complete: Bool) {
        struct U: Decodable { let login: String; let id: Int; let email: String? }
        struct E: Decodable { let email: String; let verified: Bool }
        let u: U = try await get("/user")
        var set: Set<String> = ["\(u.id)+\(u.login)@users.noreply.github.com".lowercased(), "\(u.login)@users.noreply.github.com".lowercased()]
        if let e = u.email { set.insert(e.lowercased()) }
        let (data, code) = try await send("GET", "/user/emails?per_page=100")
        guard code == 200, let list = try? Self.decoder.decode([E].self, from: data) else { return (set, false) }
        for e in list where e.verified { set.insert(e.email.lowercased()) }
        return (set, true)
    }

    // MARK: Rulesets

    /// Repository rulesets that block force pushes and that you can't bypass: (id, name, the ruleset's rules as JSON).
    /// Organization rulesets come back separately by name: only an organization owner can change them.
    public func blockingRulesets(_ owner: String, _ name: String) async throws -> (repo: [(id: Int, name: String, rules: Data)], org: [String]) {
        struct Summary: Decodable { let id: Int; let name: String; let sourceType: String?; let enforcement: String }
        let (listData, listCode) = try await send("GET", "/repos/\(owner)/\(name)/rulesets?includes_parents=true&per_page=100")
        if Self.notOnPlan(listCode, listData) { return ([], []) }
        guard listCode == 200 else { throw Self.failure(listCode, listData) }
        let list = try Self.decoder.decode([Summary].self, from: listData)
        var repo: [(id: Int, name: String, rules: Data)] = [], org: [String] = []
        for s in list where s.enforcement == "active" {
            let (data, code) = try await send("GET", "/repos/\(owner)/\(name)/rulesets/\(s.id)")
            guard code == 200, let d = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Self.failure(code, data) }
            let rules = d["rules"] as? [[String: Any]] ?? []
            guard rules.contains(where: { $0["type"] as? String == "non_fast_forward" }), d["current_user_can_bypass"] as? String != "always" else { continue }
            if s.sourceType == "Repository" { repo.append((s.id, s.name, try JSONSerialization.data(withJSONObject: rules))) } else { org.append(s.name) }
        }
        return (repo, org)
    }

    /// The same rules without the one that blocks force pushes. Every other rule stays in force.
    public static func withoutForcePushBlock(_ rules: Data) throws -> Data {
        let list = try JSONSerialization.jsonObject(with: rules) as? [[String: Any]] ?? []
        return try JSONSerialization.data(withJSONObject: list.filter { $0["type"] as? String != "non_fast_forward" })
    }

    public func setRulesetRules(_ owner: String, _ name: String, id: Int, _ rules: Data) async throws {
        let list = try JSONSerialization.jsonObject(with: rules)
        let (data, code) = try await send("PUT", "/repos/\(owner)/\(name)/rulesets/\(id)", body: ["rules": list])
        guard code == 200 else { throw Self.failure(code, data) }
    }

    // MARK: Issues and comments

    /// Your issue descriptions, issue and pull request comments, and review comments in a repository (up to 1,000 of each).
    public func myTexts(_ owner: String, _ name: String, login: String) async throws -> [GitHubText] {
        struct User: Decodable { let login: String }
        struct Issue: Decodable { let number: Int; let title: String; let body: String?; let user: User; let pullRequest: AnyCodable? }
        struct Comment: Decodable { let id: Int; let body: String?; let user: User }
        func mine(_ u: User) -> Bool { u.login.caseInsensitiveCompare(login) == .orderedSame }
        var out: [GitHubText] = []
        for page in 1...10 {
            let batch: [Issue] = try await get("/repos/\(owner)/\(name)/issues?state=all&creator=\(login)&per_page=100&page=\(page)")
            out += batch.filter { $0.pullRequest == nil && mine($0.user) }
                .compactMap { i in i.body.map { GitHubText(kind: .issue, number: i.number, title: i.title, body: $0) } }
            if batch.count < 100 { break }
        }
        for (path, kind) in [("issues/comments", GitHubText.Kind.comment), ("pulls/comments", .review)] {
            for page in 1...10 {
                let batch: [Comment] = try await get("/repos/\(owner)/\(name)/\(path)?per_page=100&page=\(page)")
                out += batch.filter { mine($0.user) }.compactMap { c in
                    c.body.map { GitHubText(kind: kind, number: c.id, title: String($0.prefix(60)).replacingOccurrences(of: "\n", with: " "), body: $0) }
                }
                if batch.count < 100 { break }
            }
        }
        return out
    }

    private static func textPath(_ owner: String, _ name: String, _ t: GitHubText) -> String {
        switch t.kind {
        case .pull: "/repos/\(owner)/\(name)/pulls/\(t.number)"
        case .issue: "/repos/\(owner)/\(name)/issues/\(t.number)"
        case .comment: "/repos/\(owner)/\(name)/issues/comments/\(t.number)"
        case .review: "/repos/\(owner)/\(name)/pulls/comments/\(t.number)"
        }
    }

    /// The body as GitHub has it now.
    func text(_ owner: String, _ name: String, _ t: GitHubText) async throws -> String {
        struct R: Decodable { let body: String? }
        let now: R = try await get(Self.textPath(owner, name, t))
        return now.body ?? ""
    }

    public func setText(_ owner: String, _ name: String, _ t: GitHubText, _ body: String) async throws {
        let (data, code) = try await send("PATCH", Self.textPath(owner, name, t), body: ["body": body])
        guard code == 200 else { throw Self.failure(code, data) }
    }

    // MARK: Sign in with the browser (device flow)

    public struct DeviceCode: Sendable { public let userCode: String, verificationUri: URL, deviceCode: String, interval: Int, expiresIn: Int }

    /// Starts GitHub's device sign-in for an OAuth app. The client ID is public; there is no secret.
    public static func startDeviceFlow(clientID: String) async throws -> DeviceCode {
        struct R: Decodable { let deviceCode: String; let userCode: String; let verificationUri: String; let interval: Int; let expiresIn: Int }
        let r: R = try await form("\(webBase)/login/device/code", ["client_id": clientID, "scope": "repo user:email"])
        guard let url = URL(string: r.verificationUri), url.host == "github.com" else { throw Failure(String(localized: "GitHub sent an unexpected sign-in page.")) }
        return DeviceCode(userCode: r.userCode, verificationUri: url, deviceCode: r.deviceCode, interval: r.interval, expiresIn: r.expiresIn)
    }

    /// Waits for you to approve the code in the browser, then returns the token.
    public static func finishDeviceFlow(clientID: String, _ code: DeviceCode) async throws -> String {
        try await finishDeviceFlow(code) {
            try await form("\(webBase)/login/oauth/access_token",
                           ["client_id": clientID, "device_code": code.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
        }
    }

    struct DevicePoll: Decodable { let accessToken: String?; let error: String?; let interval: Int? }

    static func finishDeviceFlow(_ code: DeviceCode, poll: () async throws -> DevicePoll) async throws -> String {
        var wait = max(code.interval, 5)
        let deadline = Date().addingTimeInterval(TimeInterval(code.expiresIn))
        while Date() < deadline {
            try await Task.sleep(for: .seconds(wait))
            // A dropped connection or a server error is no answer: ask again until the code expires.
            let r: DevicePoll
            do { r = try await poll() } catch { try Task.checkCancellation(); continue }
            if let t = r.accessToken { return t }
            switch r.error {
            case "authorization_pending": continue
            case "slow_down": wait = (r.interval ?? wait + 5)
            case "access_denied": throw Failure(String(localized: "Sign-in was canceled on GitHub."))
            case "expired_token": throw Failure(String(localized: "The code expired. Try again."))
            default: throw Failure(String(localized: "GitHub sign-in failed: \(r.error ?? String(localized: "unknown error"))."))
            }
        }
        throw Failure(String(localized: "The code expired. Try again."))
    }

    static func form<T: Decodable>(_ url: String, _ fields: [String: String]) async throws -> T {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents(); c.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = Data((c.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(String(localized: "GitHub sign-in isn't available right now.")) }
        return try decoder.decode(T.self, from: data)
    }
}

/// Presence of a JSON value whose content doesn't matter.
struct AnyCodable: Decodable, Sendable { init(from decoder: Decoder) throws {} }
