import AppKit
import RepoZestCore

extension AppModel {
    var gitHub: GitHub? { githubToken.map(GitHub.init) }

    /// Signs in with a saved or GitHub CLI token, if there is one. Quietly does nothing otherwise.
    func connectGitHub() async {
        guard let found = await GitHub.findToken() else { return }
        guard let err = await signIn(token: found.token, source: found.source, save: false) else { return }
        append("GitHub sign-in failed: \(err)\n")
        if err.hasPrefix(GitHub.rejectedPrefix) {
            alert(String(localized: "GitHub sign-in expired"), String(localized: "The saved token was rejected. Sign in again in Settings > GitHub."))
        } else {
            // Offline or a GitHub outage: keep the token so GitHub features work once the network is back.
            githubToken = found.token; githubSource = found.source
            retrySignIn(found.token, source: found.source)
        }
    }

    /// After an offline start, tries again a few times so the sign-in completes without a relaunch.
    private func retrySignIn(_ token: String, source: String) {
        Task {
            for delay in [10, 60, 300] {
                try? await Task.sleep(for: .seconds(delay))
                guard githubToken == token, githubLogin == nil else { return }
                if await signIn(token: token, source: source, save: false) == nil {
                    // An offline launch couldn't put back protection left lifted; retry now that GitHub answers.
                    await restoreLiftedProtection()
                    return
                }
            }
        }
    }

    /// Checks the token with GitHub before keeping it.
    @discardableResult
    func signIn(token: String, source: String = "RepoZest", save: Bool = true) async -> String? {
        do {
            let login = try await GitHub(token: token).login()
            if save { try GitHub.saveToken(token) }
            githubToken = token; githubLogin = login; githubSource = source
            append("Signed in to GitHub as \(login) (token from \(source)).\n")
            await loadGitHubInfo(repos.map(\.id))
            // A fresh sign-in puts back protection an interrupted push left lifted, once nothing is running.
            if save { Task { while running { try? await Task.sleep(for: .seconds(1)) }; await restoreLiftedProtection() } }
            return nil
        } catch { return message(error) }
    }

    func signOut() {
        do { try GitHub.saveToken(nil) } catch {
            alert(String(localized: "Couldn't sign out"), message(error))
            return
        }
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

    /// Forks or other people's commits: a force-push of this repository is asked about even with Auto-Push on.
    func othersHaveCopies(_ r: Repo) -> Bool {
        r.info.analysis.kept > 0 || (r.github.map { $0.forksCount > 0 || $0.parent != nil } ?? false)
    }

    /// Who else might hold a copy: shown before a force-push.
    func cloneWarnings(_ r: Repo) -> [String] {
        var w: [String] = []
        if let g = r.github {
            if !g.private { w.append(String(localized: "Public")) }
            if g.forksCount > 0 { w.append(plural(g.forksCount, "fork", "forks")) }
            if let p = g.parent { w.append(String(localized: "Fork of \(p.fullName)")) }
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
                scanning = String(localized: "Reading your text on GitHub…")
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
                    alert(String(localized: "Already clean on GitHub"), String(localized: "None of your \(texts.count) descriptions and comments in \(r.name) has an AI co-author line or footer."))
                    return
                }
                let list = changes.prefix(8).map { "\($0.0.kind.label)\($0.0.kind == .pull || $0.0.kind == .issue ? " #\($0.0.number)" : ""): \($0.0.title)" }.joined(separator: "\n")
                guard alert(String(localized: "Clean \(plural(changes.count, "description or comment", "descriptions and comments")) on GitHub?"),
                            String(localized: "AI co-author lines and \"Generated with\" footers are removed from:\n\n\(list)\(changes.count > 8 ? "\n" + String(localized: "and \(changes.count - 8) more") : "")\n\nGitHub keeps the old text in each one's edit history."),
                            confirm: String(localized: "Clean on GitHub")) else { return }
                for (t, body) in changes {
                    try await gh.setText(slug.owner, slug.name, t, body)
                    append("Cleaned \(t.kind.rawValue.lowercased()): \(t.title)\n")
                }
            } catch { alert(String(localized: "Couldn't clean text on GitHub"), message(error)) }
        }
    }

    // MARK: Branch protection and rulesets

    static var liftedURL: URL { supportFolder.appendingPathComponent("lifted-protection.json") }

    private static func loadLifted() -> [LiftedProtection] { LiftedProtection.load(liftedURL) }

    private func saveLifted(_ l: LiftedProtection?, owner: String, name: String) throws {
        try LiftedProtection.write(l, owner: owner, name: name, to: Self.liftedURL)
    }

    /// Puts back everything recorded, and returns what couldn't be put back.
    private func putBack(_ l: LiftedProtection, _ gh: GitHub) async -> [String] {
        var left: [String] = []
        for (b, data) in l.branches {
            guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { left.append(String(localized: "Branch: \(b)")); continue }
            do { try await gh.restoreProtection(l.owner, l.name, branch: b, body) } catch { left.append(String(localized: "Branch: \(b)")) }
        }
        for (id, rules) in l.rulesets {
            do { try await gh.setRulesetRules(l.owner, l.name, id: id, rules) } catch { left.append(String(localized: "Ruleset: \(l.names[id] ?? "\(id)")")) }
        }
        return left
    }

    /// At launch: protection left lifted by an interrupted push goes back on.
    func restoreLiftedProtection() async {
        let (records, unreadable) = LiftedProtection.loadChecked(Self.liftedURL)
        if let unreadable {
            alert(String(localized: "Branch protection may still be off"), String(localized: "RepoZest couldn't read its saved protection record after an interrupted push. The file is at \(unreadable.path). Check branch protection in your repositories' settings on GitHub."))
        }
        for l in records {
            guard let gh = gitHub else {
                alert(String(localized: "Branch protection is still off"), String(localized: "A push through protection on \(l.owner)/\(l.name) was interrupted. Sign in to GitHub in Settings so RepoZest can turn it back on, or turn it back on in the repository's settings on GitHub."))
                return
            }
            let left = await putBack(l, gh)
            if left.isEmpty {
                do { try saveLifted(nil, owner: l.owner, name: l.name) } catch { append("Couldn't clear the saved protection record for \(l.owner)/\(l.name): \(message(error))\n") }
                append("Protection on \(l.owner)/\(l.name) put back after an interrupted push.\n")
            }
            else { alert(String(localized: "Protection is still off on \(l.owner)/\(l.name)"), String(localized: "Couldn't put back: \(left.joined(separator: ", ")). Turn it back on in the repository's settings on GitHub.")) }
        }
    }

    /// Allows force pushes on each protected branch and removes only the force-push rule from blocking rulesets, pushes,
    /// and puts everything back, even when the push fails.
    func pushThroughProtection(_ id: String) {
        guard let gh = gitHub, let r = repo(id), let slug = GitHub.slug(r.info.origin) else { return }
        guard alert(String(localized: "Allow force pushes for \(r.name) just for this push?"),
                    String(localized: "RepoZest turns on \"Allow force pushes\" for its protected branches and lifts only the force-push rule from repository rulesets, pushes, then puts every setting back the way it was."),
                    confirm: String(localized: "Push")) else { return }
        let force = r.method != .mailmap
        solo(id, "Pushing through branch protection", then: { [self] in
            update(id) { $0.status = .done($0.cleanVerified ? RepoStatus.pushed : RepoStatus.pushedAsIs) }
            trashPushedClones([id])
        }) { engine in
            let branches = try await Tool.run("git", ["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: id).out
                .split(separator: "\n").map(String.init)
            // Start from an unrestored record for this repository, so its originals are kept.
            var lifted = Self.loadLifted().first { $0.owner == slug.owner && $0.name == slug.name } ?? LiftedProtection(owner: slug.owner, name: slug.name)
            var orgRules: [String] = []
            let outcome: Result<PushResult, Error>
            do {
                for b in branches {
                    // Read first and record, then change: a crash after the change still leaves the original on disk.
                    guard let original = try await gh.forcePushBlock(slug.owner, slug.name, branch: b) else { continue }
                    lifted.branches[b] = try JSONSerialization.data(withJSONObject: original)
                    // Record, then change: the change runs only if the save succeeded. Inline because `original` isn't Sendable.
                    try self.saveLifted(lifted, owner: slug.owner, name: slug.name)
                    try await gh.allowForcePush(slug.owner, slug.name, branch: b, original: original)
                }
                let rs = try await gh.blockingRulesets(slug.owner, slug.name)
                orgRules = rs.org
                for rule in rs.repo {
                    lifted.rulesets[rule.id] = rule.rules; lifted.names[rule.id] = rule.name
                    try await GitHub.recordThenChange({ try self.saveLifted(lifted, owner: slug.owner, name: slug.name) }) {
                        try await gh.setRulesetRules(slug.owner, slug.name, id: rule.id, GitHub.withoutForcePushBlock(rule.rules))
                    }
                }
                outcome = .success(try await engine.push(id, force: force))
            } catch { outcome = .failure(error) }
            let left = await self.putBack(lifted, gh)
            if !left.isEmpty {
                throw Failure(String(localized: "Protection couldn't be put back on \(left.joined(separator: ", ")). RepoZest tries again at its next launch; to be safe, turn it back on in the repository's settings on GitHub now."))
            }
            try? self.saveLifted(nil, owner: slug.owner, name: slug.name)
            if !lifted.branches.isEmpty { self.append("Branch protection restored on \(lifted.branches.keys.sorted().joined(separator: ", ")).\n") }
            if !lifted.rulesets.isEmpty { self.append("Force-push rule put back in: \(lifted.names.values.sorted().joined(separator: ", ")).\n") }
            let result = try outcome.get()
            if result != .ok {
                throw Failure(result != .protected ? String(localized: "The push failed. The console has the details.")
                              : orgRules.isEmpty ? String(localized: "GitHub still blocked the push. Check the repository's Rules settings.")
                              : String(localized: "Your organization's rulesets (\(orgRules.joined(separator: ", "))) block force pushes. Only an organization owner can change them."))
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
    func clone(_ picks: [GitHubRepo], keep: Bool = true) {
        guard !picks.isEmpty else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = String(localized: "Clone Here")
        p.message = String(localized: "Choose where to put the \(plural(picks.count, "repository", "repositories")).")
        guard p.runModal() == .OK, let base = p.url else { return }
        showGitHubRepos = false
        scanning = String(localized: "Cloning…")
        Task {
            var added: [URL] = []
            var failed: [String] = []
            for (i, g) in picks.enumerated() {
                scanning = String(localized: "Cloning \(i + 1) of \(picks.count)…")
                let dest = base.appendingPathComponent(g.name)
                guard !FileManager.default.fileExists(atPath: dest.path) else { append("Skipped \(g.fullName): \(dest.path) already exists.\n"); continue }
                let r = try? await Tool.run("git", ["clone", "--quiet", g.cloneUrl, dest.path], log: { [weak self] s in Task { @MainActor in self?.append(s) } })
                if r?.code == 0 { added.append(dest) } else { append("Couldn't clone \(g.fullName).\n"); failed.append(g.fullName) }
            }
            scanning = nil
            if !failed.isEmpty { alert(String(localized: "Couldn't clone \(failed.joined(separator: ", "))"), String(localized: "The console has the details. For a private repository, check that you're signed in to GitHub.")) }
            add(added, trashAfterPush: !keep)
        }
    }
}
