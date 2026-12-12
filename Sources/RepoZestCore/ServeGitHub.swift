import Foundation

/// The `github.*` methods. The token never appears in a reply.
extension Server {
    struct AccountJSON: Encodable { let signedIn: Bool, login: String?, source: String?, rejected: Bool }
    struct DeviceJSON: Encodable { let userCode: String, verificationUri: String }
    struct RepoInfoJSON: Encodable { let path: String, fullName: String, `private`: Bool, forks: Int, parent: String?, canPush: Bool?, admin: Bool? }
    struct ListedJSON: Encodable { let fullName: String, `private`: Bool, fork: Bool }
    struct TextJSON: Encodable { let id: String, label: String, number: Int?, title: String }
    struct TextsJSON: Encodable { let total: Int, changes: [TextJSON] }
    struct GraphJSON: Encodable { let fork: Bool, yours: Int, branch: String, email: String, verified: Bool?, known: Bool }
    struct LocalJSON: Encodable { let fullName: String, paths: [String] }
    struct ClonedJSON: Encodable { let paths: [String], failed: [String] }

    func gitHub() async throws -> GitHub {
        if !signedOut, let found = await GitHub.findToken() { return GitHub(token: found.token) }
        throw Failure("Sign in to GitHub in Settings first.")
    }

    func account() async -> AccountJSON {
        guard !signedOut, let found = await GitHub.findToken() else { return AccountJSON(signedIn: false, login: nil, source: nil, rejected: false) }
        do { return AccountJSON(signedIn: true, login: try await GitHub(token: found.token).login(), source: found.source, rejected: false) }
        catch {
            // Offline or a GitHub outage keeps the sign-in; a refused token does not.
            let rejected = Workspace.message(error).hasPrefix(GitHub.rejectedPrefix)
            return AccountJSON(signedIn: !rejected, login: nil, source: rejected ? nil : found.source, rejected: rejected)
        }
    }

    /// Saves a token only after GitHub accepted it.
    func keep(_ token: String) async throws -> AccountJSON {
        let login = try await GitHub(token: token).login()
        try GitHub.saveToken(token)
        signedOut = false
        return AccountJSON(signedIn: true, login: login, source: "RepoZest", rejected: false)
    }

    func startDevice() async throws -> DeviceJSON {
        let code = try await GitHub.startDeviceFlow(clientID: GitHub.publicClientID)
        device = code
        return DeviceJSON(userCode: code.userCode, verificationUri: code.verificationUri.absoluteString)
    }

    func finishDevice() async throws -> AccountJSON {
        guard let code = device else { throw Failure("Start the sign-in again.") }
        defer { device = nil }
        return try await keep(try await GitHub.finishDeviceFlow(clientID: GitHub.publicClientID, code))
    }

    func signOut() throws -> AccountJSON {
        try GitHub.saveToken(nil)
        signedOut = true   // the GitHub CLI's sign-in is left alone, but not used again until you sign in
        return AccountJSON(signedIn: false, login: nil, source: nil, rejected: false)
    }

    func repoInfo(_ paths: [String], _ ws: Workspace) async throws -> [RepoInfoJSON] {
        let gh = try await gitHub()
        var out: [RepoInfoJSON] = []
        for path in paths where ws.repos.contains(where: { $0.path == path }) {
            guard let slug = GitHub.slug(await ws.engine(for: path, log: { _ in }).0.origin(path)),
                  let info = try? await gh.repo(slug.owner, slug.name) else { continue }
            out.append(RepoInfoJSON(path: path, fullName: info.fullName, private: info.private, forks: info.forksCount,
                                    parent: info.parent?.fullName, canPush: info.permissions?.push, admin: info.permissions?.admin))
        }
        return out
    }

    /// Copies of the listed repositories already under `folder`. Only their configured origin is read: none is chosen yet.
    func localCopies(under folder: String, _ ws: Workspace) async -> [LocalJSON] {
        var wanted: [String: String] = [:]
        for g in listed { wanted[Engine.normalizeRemote(g.cloneUrl)] = g.fullName }
        var found: [String: [String]] = [:]
        for path in await Engine.findReposInBackground(under: URL(fileURLWithPath: folder).standardizedFileURL, hidden: false) {
            guard let name = wanted[Engine.normalizeRemote(await ws.engine(for: path, log: { _ in }).0.origin(path))] else { continue }
            found[name, default: []].append(path)
        }
        return found.map { LocalJSON(fullName: $0.key, paths: $0.value.sorted()) }.sorted { $0.fullName < $1.fullName }
    }

    /// Your repositories that aren't in the list.
    /// Whether your commits on the default branch will show on your contribution graph. `verified` is meaningful only
    /// when `known`; the account's addresses can't always be read.
    func graph(_ r: String, _ ws: Workspace, _ log: @escaping Log) async throws -> GraphJSON {
        let gh = try await gitHub()
        let (e, profile) = await ws.engine(for: r, log: log)
        guard let slug = GitHub.slug(await e.origin(r)) else { throw Failure("This repository isn't on GitHub.") }
        let info = try await gh.repo(slug.owner, slug.name)
        let email = profile.identity.email.lowercased()
        if info.parent != nil { return GraphJSON(fork: true, yours: 0, branch: info.defaultBranch, email: email, verified: nil, known: false) }
        let yours = (try? await e.graphCount(r, branch: info.defaultBranch))?.yours ?? 0
        let account = try await gh.accountEmails()
        let verified = account.emails.contains(email)
        return GraphJSON(fork: false, yours: yours, branch: info.defaultBranch, email: email, verified: verified, known: verified || account.complete)
    }

    func listRepos(_ ws: Workspace) async throws -> [ListedJSON] {
        var have: Set<String> = []
        for saved in ws.repos { have.insert(Engine.normalizeRemote(await ws.engine(for: saved.path, log: { _ in }).0.origin(saved.path))) }
        listed = try await gitHub().myRepos().filter { !have.contains(Engine.normalizeRemote($0.cloneUrl)) }
        return listed.map { ListedJSON(fullName: $0.fullName, private: $0.private, fork: $0.fork) }
    }

    /// Only repositories from the last listing are cloned: a request never names its own address.
    func cloneListed(_ names: [String], into folder: String, _ ws: Workspace, _ log: @escaping Log, _ events: CleanEvents) async throws -> (added: [String], failed: [String]) {
        let picks = listed.filter { names.contains($0.fullName) }
        guard picks.count == names.count else { throw Failure("Load your GitHub repositories again.") }
        return try await ws.clone(picks, into: folder, log: log, events: events)
    }

    func texts(_ r: String, _ ws: Workspace, _ log: @escaping Log) async throws -> TextsJSON {
        let found = try await ws.githubTexts(r, try await gitHub(), log: log)
        pendingTexts[r] = found.changes
        return TextsJSON(total: found.total, changes: found.changes.map {
            TextJSON(id: $0.text.id, label: $0.text.kind.label, number: $0.text.kind == .pull || $0.text.kind == .issue ? $0.text.number : nil, title: $0.text.title)
        })
    }

    /// Writes exactly what `github.texts` showed.
    func cleanTexts(_ r: String, _ ws: Workspace, _ log: @escaping Log) async throws -> Int {
        guard let changes = pendingTexts[r], !changes.isEmpty else { throw Failure("Read your text on GitHub again.") }
        let gh = try await gitHub()
        guard let slug = GitHub.slug(await ws.engine(for: r, log: log).0.origin(r)) else { throw Failure("This repository isn't on GitHub.") }
        for change in changes {
            try await gh.setText(slug.owner, slug.name, change.text, change.cleaned)
            log("Cleaned \(change.text.kind.rawValue.lowercased()): \(change.text.title)\n")
        }
        pendingTexts[r] = nil
        return changes.count
    }
}
