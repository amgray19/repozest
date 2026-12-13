import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession off Apple platforms
#endif
#if canImport(Security)
import Security
#elseif os(Windows)
import WinSDK
#endif

public struct GitHubRepo: Sendable, Equatable, Decodable, Identifiable {
    public struct Owner: Sendable, Equatable, Decodable { public let login: String }
    public struct Parent: Sendable, Equatable, Decodable { public let fullName: String }
    public struct Permissions: Sendable, Equatable, Decodable { public let push: Bool?; public let admin: Bool? }
    public let fullName: String
    public let owner: Owner
    public let name: String
    public let `private`: Bool
    public let fork: Bool
    public let forksCount: Int
    public let parent: Parent?
    public let permissions: Permissions?
    public let defaultBranch: String
    public let htmlUrl: String
    public let cloneUrl: String
    public let pushedAt: Date?
    public var id: String { fullName }

    /// Normalized remote by repo id; merge-tolerant so a repeated id cannot trap.
    public static func remoteKeys(_ repos: [GitHubRepo]) -> [String: String] {
        Dictionary(repos.map { ($0.id, Engine.normalizeRemote($0.cloneUrl)) }, uniquingKeysWith: { a, _ in a })
    }
}

public struct GitHubPull: Sendable, Equatable, Decodable, Identifiable {
    public struct User: Sendable, Equatable, Decodable { public let login: String }
    public let number: Int
    public let title: String
    public let body: String?
    public let user: User
    public let htmlUrl: String
    public var id: Int { number }
}

/// GitHub's REST API with the user's own token: from RepoZest's Keychain item, or from the GitHub CLI's sign-in.
public struct GitHub: Sendable {
    public let token: String
    public init(token: String) { self.token = token }

    // MARK: Token

    /// Kept from the app's earlier name, RepoCleaner, so an existing sign-in carries over.
    static var service: String { "com.leftwardlabs.repocleaner.github" + (isFakeGitHub ? ".test" : "") }

    /// The OAuth app's client ID, the one in the Mac app's Info.plist. It is public; there is no secret.
    public static let publicClientID = "Ov23liTQAVuFNkG60FrR"

    // Debug builds can be pointed at a stand-in GitHub on this machine. Release builds ignore the variable, so a token
    // can never be sent anywhere but GitHub.
    #if DEBUG
    static let stand = ProcessInfo.processInfo.environment["REPOZEST_GITHUB_API"]
    #else
    static let stand: String? = nil
    #endif
    static var isFakeGitHub: Bool { stand?.hasPrefix("http://127.0.0.1:") == true }
    static var apiBase: String { isFakeGitHub ? stand! : "https://api.github.com" }
    static var webBase: String { isFakeGitHub ? stand! : "https://github.com" }

    /// The saved token, else the GitHub CLI's, else nil. Reads the Keychain and may run `gh`: call off the main actor.
    public static func findToken() async -> (token: String, source: String)? {
        if let t = keychainToken() { return (t, "RepoZest") }
        if !isFakeGitHub, let r = try? await Tool.run("gh", ["auth", "token"]), r.code == 0 {
            let t = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return (t, "GitHub CLI") }
        }
        return nil
    }

    /// A test copy (`-dataFolder`) leaves the Keychain alone: it is a different program each build, so macOS would ask
    /// for the login password every launch, and it must never replace or delete the real saved token.
    static let isTestCopy = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["dataFolder"] != nil

    #if canImport(Security)
    static func keychainToken() -> String? {
        if isTestCopy { return nil }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves the token in the login Keychain, or deletes it when nil.
    public static func saveToken(_ token: String?) throws {
        if isTestCopy { throw Failure(String(localized: "A test copy doesn't save or remove tokens.")) }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        let deleted = SecItemDelete(base as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw Failure(String(localized: "Couldn't remove the saved token from the Keychain (\(String(deleted))).")) }
        guard let token, !token.isEmpty else { return }
        var add = base
        add[kSecAttrAccount as String] = "github"
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(String(localized: "Couldn't save the token to the Keychain (\(String(status))).")) }
    }
    #elseif os(Windows)
    // Windows Credential Manager: a generic credential whose target name is the same service string as the Mac's Keychain item.
    static func keychainToken() -> String? { isTestCopy ? nil : credential(service) }

    /// Saves the token in Windows Credential Manager, or deletes it when nil.
    public static func saveToken(_ token: String?) throws {
        if isTestCopy { throw Failure(String(localized: "A test copy doesn't save or remove tokens.")) }
        try saveCredential(token, service)
    }

    static func credential(_ target: String) -> String? {
        var cred: PCREDENTIALW?
        guard target.withCString(encodedAs: UTF16.self, { CredReadW($0, DWORD(CRED_TYPE_GENERIC), 0, &cred) }), let c = cred else { return nil }
        defer { CredFree(c) }
        guard let blob = c.pointee.CredentialBlob else { return nil }
        return String(data: Data(bytes: blob, count: Int(c.pointee.CredentialBlobSize)), encoding: .utf8)
    }

    static func saveCredential(_ token: String?, _ target: String) throws {
        let deleted = target.withCString(encodedAs: UTF16.self) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) }
        guard deleted || GetLastError() == DWORD(ERROR_NOT_FOUND) else {
            throw Failure("Couldn't remove the saved token from Windows Credential Manager (\(GetLastError())).")
        }
        guard let token, !token.isEmpty else { return }
        var name = Array(target.utf16) + [0], user = Array("github".utf16) + [0], secret = Array(token.utf8)
        let saved = name.withUnsafeMutableBufferPointer { n in
            user.withUnsafeMutableBufferPointer { u in
                secret.withUnsafeMutableBufferPointer { s in
                    var c = CREDENTIALW()
                    c.`Type` = DWORD(CRED_TYPE_GENERIC)
                    c.TargetName = n.baseAddress
                    c.UserName = u.baseAddress
                    c.CredentialBlob = s.baseAddress
                    c.CredentialBlobSize = DWORD(s.count)
                    c.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)   // this user on this PC, never roamed
                    return CredWriteW(&c, 0)
                }
            }
        }
        guard saved else { throw Failure("Couldn't save the token to Windows Credential Manager (\(GetLastError())).") }
    }
    #endif

    // MARK: Requests

    /// owner/name for a github.com remote, in either form.
    public static func slug(_ remote: String) -> (owner: String, name: String)? {
        let n = Engine.normalizeRemote(remote)
        guard n.hasPrefix("github.com/") else { return nil }
        let parts = n.dropFirst("github.com/".count).split(separator: "/")
        guard parts.count == 2, parts.allSatisfy({ p in
            p != "." && p != ".." && p.utf8.allSatisfy { ($0 | 0x20 >= 97 && $0 | 0x20 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 46 || $0 == 45 || $0 == 95 }
        }) else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// Every GitHub, update, and AI-list request. No disk cache: URLSession.shared writes each request, the token header
    /// included, to Cache.db.
    public static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    /// Deletes the disk caches earlier versions wrote, by the app and by the command line, which hold the token. Only the
    /// URL cache's own files.
    public static func purgeOldCaches(in caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
        for folder in ["repozest", "RepoZest", "com.leftwardlabs.repozest"] {
            for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"] {
                try? FileManager.default.removeItem(at: caches.appendingPathComponent(folder).appendingPathComponent(name))
            }
        }
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func send(_ method: String, _ path: String, body: Any? = nil) async throws -> (Data, Int) {
        var req = URLRequest(url: URL(string: "\(Self.apiBase)\(path)")!)
        req.httpMethod = method
        // GitHub marks responses cacheable for 60 seconds; a re-check right after a change must see the change.
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("RepoZest", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: req)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        let (data, code) = try await send("GET", path)
        guard code == 200 else { throw Self.failure(code, data) }
        return try Self.decoder.decode(T.self, from: data)
    }

    /// GitHub refuses protection and ruleset calls on private repositories of free plans. Nothing can be enforced there,
    /// so nothing blocks a push.
    static func notOnPlan(_ code: Int, _ data: Data) -> Bool {
        code == 403 && ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? "").contains("Upgrade to GitHub Pro")
    }

    /// Start of the message for a rejected token; the app tells a 401 from an outage by it.
    public static let rejectedPrefix = String(localized: "GitHub didn't accept the token. Sign in again in Settings > GitHub.")

    /// Saves the record of what is about to change; the change runs only if the save succeeded.
    nonisolated(nonsending) public static func recordThenChange(_ save: () throws -> Void, _ change: () async throws -> Void) async throws {
        try save()
        try await change()
    }

    static func failure(_ code: Int, _ data: Data) -> Failure {
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? "HTTP \(code)"
        return Failure(code == 401 ? rejectedPrefix : String(localized: "GitHub said: \(message)"))
    }

    public func login() async throws -> String {
        struct U: Decodable { let login: String }
        return try await (get("/user") as U).login
    }

    public func repo(_ owner: String, _ name: String) async throws -> GitHubRepo { try await get("/repos/\(owner)/\(name)") }

    /// Repositories you own or collaborate on, most recently pushed first (up to 1,000).
    public func myRepos() async throws -> [GitHubRepo] {
        var all: [GitHubRepo] = []
        for page in 1...10 {
            let batch: [GitHubRepo] = try await get("/user/repos?affiliation=owner,collaborator&sort=pushed&per_page=100&page=\(page)")
            all += batch
            if batch.count < 100 { break }
        }
        return all
    }

    /// Pull requests you opened in a repository, open or closed (up to 1,000).
    public func myPulls(_ owner: String, _ name: String, login: String) async throws -> [GitHubPull] {
        var all: [GitHubPull] = []
        for page in 1...10 {
            let batch: [GitHubPull] = try await get("/repos/\(owner)/\(name)/pulls?state=all&per_page=100&page=\(page)")
            all += batch.filter { $0.user.login.caseInsensitiveCompare(login) == .orderedSame }
            if batch.count < 100 { break }
        }
        return all
    }

    // MARK: Branch protection

    /// A protected branch's protection, reshaped for PUT, when it blocks force pushes; nil when there is no classic
    /// protection (a ruleset may still block the push) or it already allows them.
    public func forcePushBlock(_ owner: String, _ name: String, branch: String) async throws -> [String: Any]? {
        let (data, code) = try await send("GET", Self.protectionPath(owner, name, branch))
        if code == 404 || Self.notOnPlan(code, data) { return nil }
        guard code == 200, let current = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Self.failure(code, data) }
        let original = Self.putBody(current, allowForce: nil)
        return (original["allow_force_pushes"] as? Bool) == true ? nil : original
    }

    /// The same protection with force pushes allowed.
    public func allowForcePush(_ owner: String, _ name: String, branch: String, original: [String: Any]) async throws {
        var body = original
        body["allow_force_pushes"] = true
        try await setProtection(Self.protectionPath(owner, name, branch), body)
    }

    public func restoreProtection(_ owner: String, _ name: String, branch: String, _ body: [String: Any]) async throws {
        try await setProtection(Self.protectionPath(owner, name, branch), body)
    }

    /// Branch names can hold characters a URL path can't, like # or spaces.
    static func protectionPath(_ owner: String, _ name: String, _ branch: String) -> String {
        let safe = branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? branch
        return "/repos/\(owner)/\(name)/branches/\(safe)/protection"
    }

    func setProtection(_ path: String, _ body: [String: Any]) async throws {
        let (data, code) = try await send("PUT", path, body: body)
        guard code == 200 else { throw Self.failure(code, data) }
    }

    /// The GET protection response reshaped into what PUT expects, optionally with force pushes allowed.
    static func putBody(_ g: [String: Any], allowForce: Bool?) -> [String: Any] {
        func enabled(_ k: String) -> Bool { (g[k] as? [String: Any])?["enabled"] as? Bool ?? false }
        func names(_ o: [String: Any]?) -> [String: Any] {
            ["users": (o?["users"] as? [[String: Any]] ?? []).compactMap { $0["login"] },
             "teams": (o?["teams"] as? [[String: Any]] ?? []).compactMap { $0["slug"] },
             "apps": (o?["apps"] as? [[String: Any]] ?? []).compactMap { $0["slug"] }]
        }
        var b: [String: Any] = [
            "enforce_admins": enabled("enforce_admins"),
            "required_linear_history": enabled("required_linear_history"),
            "allow_force_pushes": allowForce ?? enabled("allow_force_pushes"),
            "allow_deletions": enabled("allow_deletions"),
            "block_creations": enabled("block_creations"),
            "required_conversation_resolution": enabled("required_conversation_resolution"),
            "lock_branch": enabled("lock_branch"),
            "allow_fork_syncing": enabled("allow_fork_syncing"),
        ]
        if let s = g["required_status_checks"] as? [String: Any] {
            let checks = (s["checks"] as? [[String: Any]]) ?? (s["contexts"] as? [String] ?? []).map { ["context": $0] }
            b["required_status_checks"] = ["strict": s["strict"] as? Bool ?? false,
                                           // A null app_id is "any source". Left out, PUT would pick the app that last reported; -1 means any.
                                           "checks": checks.map { c in c.filter { ["context", "app_id"].contains($0.key) }.mapValues { $0 is NSNull ? -1 : $0 } }]
        } else { b["required_status_checks"] = NSNull() }
        if let r = g["required_pull_request_reviews"] as? [String: Any] {
            var reviews: [String: Any] = [:]
            for k in ["dismiss_stale_reviews", "require_code_owner_reviews", "required_approving_review_count", "require_last_push_approval"] {
                if let v = r[k] { reviews[k] = v }
            }
            if let d = r["dismissal_restrictions"] as? [String: Any] { reviews["dismissal_restrictions"] = names(d) }
            if let a = r["bypass_pull_request_allowances"] as? [String: Any] { reviews["bypass_pull_request_allowances"] = names(a) }
            b["required_pull_request_reviews"] = reviews
        } else { b["required_pull_request_reviews"] = NSNull() }
        b["restrictions"] = (g["restrictions"] as? [String: Any]).map(names) ?? NSNull()
        return b
    }
}

extension Rules {
    /// A message or PR description with AI co-author trailers, your own trailers, and AI footer lines removed: the same
    /// result the rewrite gives a commit message.
    public func clean(text: String) -> String {
        let ns = text as NSString
        var out = text
        let ranges = Self.trailerRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .filter { strips(trailer: ns.substring(with: $0.range(at: 1))) }.map(\.range)
            + Self.footerRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        guard !ranges.isEmpty else { return text }
        for r in ranges.sorted(by: { $0.location > $1.location }) {
            var full = r
            if NSMaxRange(r) < ns.length, ns.character(at: NSMaxRange(r)) == 0x0A { full.length += 1 }
            out = (out as NSString).replacingCharacters(in: full, with: "")
        }
        out = out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        while out.last?.isWhitespace == true { out.removeLast() }
        return out + "\n"
    }
}
