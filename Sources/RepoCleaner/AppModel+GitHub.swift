import AppKit
import RepoCleanerCore

extension AppModel {
    var gitHub: GitHub? { githubToken.map(GitHub.init) }

    /// Signs in with a saved or GitHub CLI token, if there is one. Quietly does nothing otherwise.
    func connectGitHub() async {
        guard let found = await GitHub.findToken() else { return }
        await signIn(token: found.token, source: found.source, save: false)
    }

    /// Checks the token with GitHub before keeping it.
    @discardableResult
    func signIn(token: String, source: String = "RepoCleaner", save: Bool = true) async -> String? {
        do {
            let login = try await GitHub(token: token).login()
            if save { try GitHub.saveToken(token) }
            githubToken = token; githubLogin = login; githubSource = source
            append("Signed in to GitHub as \(login) (token from \(source)).\n")
            await loadGitHubInfo(repos.map(\.id))
            return nil
        } catch { return message(error) }
    }

    func signOut() {
        try? GitHub.saveToken(nil)
        githubToken = nil; githubLogin = nil; githubSource = nil; githubEmails = nil
        for i in repos.indices { repos[i].github = nil }
    }

    /// Fork, visibility, and push permission for each GitHub remote. Permission settles Not Yours when the probe couldn't.
    func loadGitHubInfo(_ ids: [String]) async {
        guard let gh = gitHub else { return }
        for id in ids {
            guard let r = repo(id), let slug = GitHub.slug(r.info.origin) else { continue }
            guard let info = try? await gh.repo(slug.owner, slug.name) else { continue }
            update(id) {
                $0.github = info
                if info.permissions?.push == false { $0.access = .no }
                else if info.permissions?.push == true, $0.access == .unknown { $0.access = .yes }
            }
        }
    }

    /// Who else might hold a copy: shown before a force-push.
    func cloneWarnings(_ r: Repo) -> [String] {
        var w: [String] = []
        if let g = r.github {
            if !g.private { w.append("Public") }
            if g.forksCount > 0 { w.append(plural(g.forksCount, "fork", "forks")) }
            if let p = g.parent { w.append("Fork of \(p.fullName)") }
        }
        if r.info.analysis.kept > 0 { w.append(plural(r.info.analysis.kept, "other contributor", "other contributors")) }
        return w
    }

    // MARK: Pull requests, issues, and comments

    /// Your pull request and issue descriptions and your comments, with AI co-author lines and footers removed on GitHub.
    func cleanGitHubText(_ id: String) {
        guard let gh = gitHub, let login = githubLogin, let r = repo(id), let slug = GitHub.slug(r.info.origin), !running else { return }
        let rules = rules(for: id)
        running = true
        Task {
            defer { running = false }
            do {
                scanning = "Reading your text on GitHub…"
                defer { scanning = nil }
                let texts = try await gh.myPulls(slug.owner, slug.name, login: login)
                    .compactMap { p in p.body.map { GitHubText(kind: .pull, number: p.number, title: p.title, body: $0) } }
                    + gh.myTexts(slug.owner, slug.name, login: login)
                let changes = texts.compactMap { t -> (GitHubText, String)? in
                    let cleaned = rules.clean(text: t.body)
                    return cleaned.trimmingCharacters(in: .whitespacesAndNewlines) == t.body.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : (t, cleaned)
                }
                scanning = nil
                guard !changes.isEmpty else {
                    alert("Already clean on GitHub", "None of your \(plural(texts.count, "description or comment", "descriptions and comments")) in \(r.name) has an AI co-author line or footer.")
                    return
                }
                let list = changes.prefix(8).map { "\($0.0.kind.rawValue)\($0.0.kind == .pull || $0.0.kind == .issue ? " #\($0.0.number)" : ""): \($0.0.title)" }.joined(separator: "\n")
                guard alert("Clean \(plural(changes.count, "description or comment", "descriptions and comments")) on GitHub?",
                            "AI co-author lines and \"Generated with\" footers are removed from:\n\n\(list)\(changes.count > 8 ? "\nand \(changes.count - 8) more" : "")\n\nGitHub keeps the old text in each one's edit history.",
                            confirm: "Clean on GitHub") else { return }
                for (t, body) in changes {
                    try await gh.setText(slug.owner, slug.name, t, body)
                    append("Cleaned \(t.kind.rawValue.lowercased()): \(t.title)\n")
                }
            } catch { alert("Couldn't clean text on GitHub", message(error)) }
        }
    }

    // MARK: Branch protection

    /// Allows force pushes on each protected branch, pushes, and puts every protection back, even when the push fails.
    func pushThroughProtection(_ id: String) {
        guard let gh = gitHub, let r = repo(id), let slug = GitHub.slug(r.info.origin) else { return }
        guard alert("Allow force pushes for \(r.name) just for this push?",
                    "RepoCleaner turns on \"Allow force pushes\" for its protected branches and pauses repository rulesets that block force pushes, pushes, then puts every setting back the way it was.",
                    confirm: "Push") else { return }
        solo(id, "Pushing through branch protection") { engine in
            let branches = try await Tool.run("git", ["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: id).out
                .split(separator: "\n").map(String.init)
            var restore: [(String, [String: Any])] = []
            var paused: [(Int, String, String)] = []
            var orgRules: [String] = []
            var outcome: Result<PushResult, Error>
            do {
                for b in branches {
                    if let original = try await gh.allowForcePush(slug.owner, slug.name, branch: b) { restore.append((b, original)) }
                }
                let rs = try await gh.blockingRulesets(slug.owner, slug.name)
                orgRules = rs.org
                for r in rs.repo {
                    try await gh.setRulesetEnforcement(slug.owner, slug.name, id: r.0, "disabled")
                    paused.append(r)
                }
                outcome = .success(try await engine.push(id))
            } catch { outcome = .failure(error) }
            // Every branch that was unlocked and every ruleset that was paused gets put back, whatever happened above.
            var stillOpen: [String] = []
            for (b, body) in restore {
                do { try await gh.restoreProtection(slug.owner, slug.name, branch: b, body) } catch { stillOpen.append("branch \(b)") }
            }
            for (rid, name, enforcement) in paused {
                do { try await gh.setRulesetEnforcement(slug.owner, slug.name, id: rid, enforcement) } catch { stillOpen.append("ruleset \(name)") }
            }
            if !stillOpen.isEmpty {
                throw Failure("Protection couldn't be put back on \(stillOpen.joined(separator: ", ")). Turn it back on in the repository's settings on GitHub now.")
            }
            if !restore.isEmpty { self.append("Branch protection restored on \(restore.map(\.0).joined(separator: ", ")).\n") }
            if !paused.isEmpty { self.append("Rulesets turned back on: \(paused.map(\.1).joined(separator: ", ")).\n") }
            let result = try outcome.get()
            if result != .ok {
                throw Failure(result != .protected ? "The push failed. The console has the details."
                              : orgRules.isEmpty ? "GitHub still blocked the push. Check the repository's Rules settings."
                              : "Your organization's rulesets (\(orgRules.joined(separator: ", "))) block force pushes. Only an organization owner can change them.")
            }
        }
    }

    // MARK: Contribution graph

    /// Addresses GitHub links to your account, read once per sign-in.
    func accountEmails() async -> (emails: Set<String>, complete: Bool)? {
        if let e = githubEmails { return e }
        guard let gh = gitHub, let e = try? await gh.accountEmails() else { return nil }
        githubEmails = e
        return e
    }

    // MARK: Sign in with the browser

    static var githubClientID: String? {
        (Bundle.main.object(forInfoDictionaryKey: "RCGitHubClientID") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Clone from GitHub

    /// Clones the chosen GitHub repositories into a folder and adds them.
    func clone(_ picks: [GitHubRepo]) {
        guard !picks.isEmpty else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Clone Here"
        p.message = "Choose where to put the \(plural(picks.count, "repository", "repositories"))."
        guard p.runModal() == .OK, let base = p.url else { return }
        showGitHubRepos = false
        scanning = "Cloning…"
        Task {
            var added: [URL] = []
            for (i, g) in picks.enumerated() {
                scanning = "Cloning \(i + 1) of \(picks.count)…"
                let dest = base.appendingPathComponent(g.name)
                guard !FileManager.default.fileExists(atPath: dest.path) else { append("Skipped \(g.fullName): \(dest.path) already exists.\n"); continue }
                let r = try? await Tool.run("git", ["clone", "--quiet", g.cloneUrl, dest.path], log: { [weak self] s in Task { @MainActor in self?.append(s) } })
                if r?.code == 0 { added.append(dest) } else { append("Couldn't clone \(g.fullName).\n") }
            }
            scanning = nil
            add(added)
        }
    }
}
