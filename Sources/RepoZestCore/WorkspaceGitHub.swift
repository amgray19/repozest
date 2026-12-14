import Foundation

/// The GitHub flows the Mac app runs itself (see AppModel+GitHub.swift), for front ends that go through `serve`.
extension Workspace {
    var liftedURL: URL { dataFolder.appendingPathComponent("lifted-protection.json") }

    /// Puts back everything recorded, and returns what couldn't be put back.
    func putBack(_ l: LiftedProtection, _ gh: GitHub) async -> [String] {
        var left: [String] = []
        for (b, data) in l.branches {
            guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { left.append("Branch: \(b)"); continue }
            do { try await gh.restoreProtection(l.owner, l.name, branch: b, body) } catch { left.append("Branch: \(b)") }
        }
        for (id, rules) in l.rulesets {
            do { try await gh.setRulesetRules(l.owner, l.name, id: id, rules) } catch { left.append("Ruleset: \(l.names[id] ?? "\(id)")") }
        }
        return left
    }

    /// Protection left lifted by an interrupted push goes back on. Returns the warnings to show.
    public func restoreLiftedProtection(_ gh: GitHub?, log: @escaping Log) async -> [String] {
        let (records, unreadable) = LiftedProtection.loadChecked(liftedURL)
        var warnings: [String] = []
        if let unreadable {
            warnings.append("RepoZest couldn't read its saved protection record after an interrupted push. The file is at \(unreadable.path). Check branch protection in your repositories' settings on GitHub.")
        }
        for l in records {
            guard let gh else {
                warnings.append("A push through protection on \(l.owner)/\(l.name) was interrupted. Sign in to GitHub in Settings so RepoZest can turn it back on, or turn it back on in the repository's settings on GitHub.")
                continue
            }
            let left = await putBack(l, gh)
            if left.isEmpty {
                do { try LiftedProtection.write(nil, owner: l.owner, name: l.name, to: liftedURL) } catch { log("Couldn't clear the saved protection record for \(l.owner)/\(l.name): \(Self.message(error))\n") }
                log("Protection on \(l.owner)/\(l.name) put back after an interrupted push.\n")
            } else {
                warnings.append("Protection is still off on \(l.owner)/\(l.name). Couldn't put back: \(left.joined(separator: ", ")). Turn it back on in the repository's settings on GitHub.")
            }
        }
        return warnings
    }

    /// Allows force pushes on each protected branch and lifts only the force-push rule from blocking rulesets, pushes,
    /// and puts everything back, even when the push fails.
    public func pushThroughProtection(_ path: String, _ gh: GitHub, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> CleanOutcome {
        let lifted = liftedURL
        return try await push(path, log: log, events: events) { engine, repo, force in
            guard let slug = GitHub.slug(await engine.origin(repo)) else { throw Failure("This repository isn't on GitHub.") }
            let branches = try await Tool.run("git", ["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: repo).out
                .split(separator: "\n").map(String.init)
            // Start from an unrestored record for this repository, so its originals are kept.
            var record = LiftedProtection.load(lifted).first { $0.owner == slug.owner && $0.name == slug.name } ?? LiftedProtection(owner: slug.owner, name: slug.name)
            var orgRules: [String] = []
            let outcome: Result<PushResult, Error>
            do {
                for b in branches {
                    // Read first and record, then change: a crash after the change still leaves the original on disk.
                    guard let original = try await gh.forcePushBlock(slug.owner, slug.name, branch: b) else { continue }
                    record.branches[b] = try JSONSerialization.data(withJSONObject: original)
                    try LiftedProtection.write(record, owner: slug.owner, name: slug.name, to: lifted)
                    try await gh.allowForcePush(slug.owner, slug.name, branch: b, original: original)
                }
                let rs = try await gh.blockingRulesets(slug.owner, slug.name)
                orgRules = rs.org
                for rule in rs.repo {
                    record.rulesets[rule.id] = rule.rules; record.names[rule.id] = rule.name
                    try LiftedProtection.write(record, owner: slug.owner, name: slug.name, to: lifted)
                    try await gh.setRulesetRules(slug.owner, slug.name, id: rule.id, GitHub.withoutForcePushBlock(rule.rules))
                }
                outcome = .success(try await engine.push(repo, force: force))
            } catch { outcome = .failure(error) }
            let left = await self.putBack(record, gh)
            if !left.isEmpty {
                throw Failure("Protection couldn't be put back on \(left.joined(separator: ", ")). RepoZest tries again at its next launch; to be safe, turn it back on in the repository's settings on GitHub now.")
            }
            try? LiftedProtection.write(nil, owner: slug.owner, name: slug.name, to: lifted)
            if !record.branches.isEmpty { log("Branch protection restored on \(record.branches.keys.sorted().joined(separator: ", ")).\n") }
            if !record.rulesets.isEmpty { log("Force-push rule put back in: \(record.names.values.sorted().joined(separator: ", ")).\n") }
            let result = try outcome.get()
            if result == .protected {
                throw Failure(orgRules.isEmpty ? "GitHub still blocked the push. Check the repository's Rules settings."
                              : "Your organization's rulesets (\(orgRules.joined(separator: ", "))) block force pushes. Only an organization owner can change them.")
            }
            return result
        }
    }

    /// Your pull request and issue descriptions and comments that carry AI lines, with what each becomes.
    public func githubTexts(_ path: String, _ gh: GitHub, log: @escaping Log) async throws -> (total: Int, changes: [(text: GitHubText, cleaned: String)]) {
        let (e, _) = await engine(for: path, log: log)
        guard let slug = GitHub.slug(await e.origin(path)) else { throw Failure("This repository isn't on GitHub.") }
        let login = try await gh.login()
        let texts = try await gh.myPulls(slug.owner, slug.name, login: login)
            .compactMap { p in p.body.map { GitHubText(kind: .pull, number: p.number, title: p.title, body: $0) } }
            + gh.myTexts(slug.owner, slug.name, login: login)
        let changes = texts.compactMap { t -> (text: GitHubText, cleaned: String)? in
            let cleaned = e.rules.clean(text: t.body)
            return cleaned.trimmingCharacters(in: .whitespacesAndNewlines) == t.body.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : (t, cleaned)
        }
        return (texts.count, changes)
    }

    /// Clones the chosen repositories into `folder`; an existing folder of the same name is left alone.
    public func clone(_ picks: [GitHubRepo], into folder: String, log: @escaping Log, events: CleanEvents = CleanEvents()) async throws -> (added: [String], failed: [String]) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { throw Failure("\(folder) is not a folder") }
        var added: [String] = [], failed: [String] = []
        for (i, g) in picks.enumerated() {
            if Task.isCancelled { break }   // the clones already made are returned, so they are listed
            events.status("Cloning \(i + 1) of \(picks.count)")
            let dest = URL(fileURLWithPath: folder).appendingPathComponent(g.name)
            guard g.name != ".", g.name != "..", !g.name.contains("/"), !g.name.contains("\\") else { failed.append(g.fullName); continue }
            guard !FileManager.default.fileExists(atPath: dest.path) else { log("Skipped \(g.fullName): \(dest.path) already exists.\n"); continue }
            let r = try? await Tool.run("git", ["clone", "--quiet", "--", g.cloneUrl, dest.path], log: log)
            // Its own task: a stop that lands after the clone finished must not lose it.
            if r?.code == 0 { added.append(try await Task { try await root(dest.path, log: log) }.value) }
            else if Task.isCancelled {
                // The killed git left a partial folder, and it wasn't there before: left behind, a retry would skip it.
                try? FileManager.default.removeItem(at: dest)
                break
            } else { log("Couldn't clone \(g.fullName).\n"); failed.append(g.fullName) }
        }
        return (added, failed)
    }
}
