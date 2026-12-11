import RepoZestCore
import SwiftUI

/// Every commit the clean would change, before anything changes.
struct PreviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var plan: [PlannedChange]?
    @State private var trial: TrialResult?
    @State private var trialError: String?
    @State private var loadError: String?
    @State private var trying = false
    /// Set for a .mailmap repository: what is added instead of a rewrite.
    @State private var mailmap: [String]?
    private let limit = 500

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What Cleaning \((id as NSString).lastPathComponent) Changes").font(.title2.weight(.bold))
                Text(loadError != nil ? String(localized: "Couldn't read this repository's history.") : mailmap.map { $0.isEmpty ? String(localized: ".mailmap already credits every address.") : String(localized: "History isn't rewritten. These lines are added to .mailmap, then pushed normally.") } ?? plan.map { plural($0.count, "commit changes. Every commit after the first change also gets a new hash.", "commits change. Every commit after the first change also gets a new hash.") } ?? String(localized: "Reading history…"))
                    .foregroundStyle(.secondary)
            }
            if let loadError {
                Label(loadError, systemImage: "xmark.octagon").foregroundStyle(Color.dangerText).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let mailmap {
                List(mailmap, id: \.self) { Text($0).font(.caption.monospaced()) }.brandList()
            } else if let plan {
                List(plan.prefix(limit)) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(c.subject).font(.headline).lineLimit(1)
                            Spacer()
                            Text(c.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                            Text(String(c.sha.prefix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        if let to = c.newAuthor {
                            Text("Author: \(c.author)  →  \(to)").font(.callout)
                        } else if c.newCommitter {
                            Text("Committer becomes you").font(.callout)
                        }
                        if c.removesFinderFiles { Text("Removes .DS_Store files").font(.callout) }
                        ForEach(c.removedTrailers + c.removedFooters, id: \.self) { line in
                            Text(line).font(.caption.monospaced()).strikethrough().foregroundStyle(Color.dangerText)
                                .accessibilityLabel("Removed: \(line)")
                        }
                    }
                    .padding(.vertical, 3)
                }
                .brandList()
                if plan.count > limit { Text("Showing the newest \(limit).").font(.caption).foregroundStyle(.secondary) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if mailmap == nil {
                    Button(trying ? "Testing…" : "Test in a Copy") { testRun() }
                        .disabled(trying || plan?.isEmpty != false)
                        .help("Cleans a temporary copy and checks the result against this list. It does not remove ticked secrets or sign commits. Your repository isn't touched.")
                }
                if trying { ProgressView().controlSize(.small) }
                trialSummary
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).prominent()
            }
        }
        .textSelection(.enabled)
        .padding(24)
        .frame(width: 760, height: 560)
        .task {
            let engine = model.engine(for: id), rules = model.rules(for: id)
            do {
                if model.repo(id)?.method == .mailmap { mailmap = try await engine.mailmapLines(id); return }
                plan = await Self.plan(rules, try await engine.commits(id), try await engine.finderCommits(id))
            } catch { loadError = model.message(error) }
            if UserDefaults.standard.bool(forKey: "trial") { testRun() }   // `-trial YES`, for screenshot checks
        }
    }
}

extension PreviewSheet {
    /// Off the main actor: a long history makes this slow.
    @concurrent static func plan(_ rules: Rules, _ commits: [Commit], _ finder: Set<String>) async -> [PlannedChange] { rules.plan(commits, finderCommits: finder) }

    @ViewBuilder var trialSummary: some View {
        if let trialError {
            Label(trialError, systemImage: "xmark.octagon").foregroundStyle(Color.dangerText).lineLimit(2)
        } else if let t = trial {
            if t.ok {
                Label("The test copy came out exactly as listed, with no AI lines left.", systemImage: "checkmark.seal").foregroundStyle(Color.okText)
            } else {
                let first = t.mismatches.first ?? String(localized: "\(t.left.trailers + t.left.footers) AI lines left")
                Label(t.mismatches.count > 1 ? String(localized: "The test copy differs: \(first) and \(t.mismatches.count - 1) more") : String(localized: "The test copy differs: \(first)"),
                      systemImage: "exclamationmark.triangle").foregroundStyle(Color.warnText).lineLimit(2)
            }
        }
    }

    func testRun() {
        trying = true; trial = nil; trialError = nil
        let engine = model.engine(for: id)
        Task {
            do { trial = try await engine.trialRun(id) } catch { trialError = model.message(error) }
            trying = false
        }
    }
}

/// Addresses across the list that look like you, to claim in one go.
struct AddressesSheet: View {
    @Environment(AppModel.self) private var model
    @State private var picks: [AddressSuggestion] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(picks.isEmpty ? "No Other Addresses Found" : "These Look Like You").font(.title2.weight(.bold))
                Text(picks.isEmpty
                     ? "No author in your list shares your name or username. Use This Is Me on a repository's Authors list for any address that is you."
                     : "They share your name or username. Ticked addresses join the profile shown, and their commits become yours in every repository that profile covers.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            List($picks) { $p in
                Toggle(isOn: $p.pick) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.line).font(.headline)
                        Text(detail(p))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .brandList()
            HStack {
                Spacer()
                Button("Cancel") { model.showAddresses = false }.keyboardShortcut(.cancelAction)
                Button("Claim \(picks.filter(\.pick).count)") { model.claimAll(picks) }
                    .keyboardShortcut(.defaultAction).prominent().disabled(!picks.contains(where: \.pick))
            }
        }
        .textSelection(.enabled)
        .padding(24)
        .frame(width: 620, height: 460)
        .task {
            picks = model.addressSuggestions
            // Signed in: add the account's addresses once they load.
            // The user may have unticked a namesake while this loaded: those choices stay as they set them.
            if await model.accountEmails() != nil { picks = carryingPicks(from: picks, into: model.addressSuggestions, pick: \.pick) }
        }
    }
}

extension AddressesSheet {
    private func detail(_ p: AddressSuggestion) -> String {
        let few = p.repos.prefix(3).joined(separator: ", ")
        let names = p.repos.count > 3 ? String(localized: "\(few) and \(p.repos.count - 3) more") : few
        var parts = [String(localized: "\(plural(p.commits, "commit", "commits")) in \(names)"), model.profiles.first { $0.id == p.profile }?.label ?? ""]
        if p.fromGitHub { parts.append(String(localized: "from your GitHub account")) }
        return parts.joined(separator: " · ")
    }
}

/// Your GitHub repositories that aren't on this Mac yet.
struct GitHubReposSheet: View {
    /// Normalized remotes by repo id, computed once at load: the row bodies re-run on every keystroke.
    @State private var keys: [GitHubRepo.ID: String] = [:]
    private func key(_ g: GitHubRepo) -> String { keys[g.id] ?? Engine.normalizeRemote(g.cloneUrl) }
    private var cloneLabel: String {
        let chosen = (all ?? []).filter { picked.contains($0.id) }
        let existing = chosen.filter { onMac?[key($0)] != nil }.count
        return existing == chosen.count && existing > 0 ? String(localized: "Add \(existing)") : existing == 0 ? String(localized: "Clone \(chosen.count)…") : String(localized: "Add \(existing), Clone \(chosen.count - existing)…")
    }

    @Environment(AppModel.self) private var model
    @State private var all: [GitHubRepo]?
    @State private var picked: Set<GitHubRepo.ID> = []
    @State private var keep = true
    @State private var error: String?
    @State private var search = ""
    /// Clones already on this Mac but not in the list, by normalized remote; nil while the home folder is searched.
    @State private var onMac: [String: String]?
    /// Remotes more than one folder claims: shown, never added automatically, because a copied or downloaded folder can claim any remote.
    @State private var ambiguous: [String: [String]] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add from GitHub").font(.title2.weight(.bold))
                Text("Your repositories that aren't in the list. Ones already on this Mac are added from where they are; the rest are cloned.").foregroundStyle(.secondary)
                if onMac == nil && all != nil {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Looking for copies already on this Mac…").font(.callout).foregroundStyle(.secondary) }
                }
            }
            if let error { Text(error).foregroundStyle(Color.dangerText) }
            if let all {
                let shown = all.filter { search.isEmpty || $0.fullName.localizedCaseInsensitiveContains(search) }
                TextField("Search", text: $search)
                List(shown, selection: $picked) { g in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.fullName).font(.headline)
                            if let paths = ambiguous[key(g)] {
                                Text("\(paths.count) copies on this Mac: \(paths.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")). Add the one you mean with Add Repositories.")
                                    .font(.caption).foregroundStyle(Color.warnText).fixedSize(horizontal: false, vertical: true)
                            } else if let path = onMac?[key(g)] {
                                Text("On this Mac at \((path as NSString).abbreviatingWithTildeInPath)").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text(g.pushedAt.map { String(localized: "Pushed \($0.formatted(date: .abbreviated, time: .omitted))") } ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if onMac?[key(g)] != nil { Pill(text: String(localized: "On this Mac"), color: .green) }
                        VisibilityPill(isPrivate: g.private)
                        if g.fork { Pill(text: String(localized: "Fork"), color: .orange) }
                    }
                    .tag(g.id)
                    .selectionDisabled(ambiguous[key(g)] != nil)
                }
                .brandList()
                .overlay {
                    if all.isEmpty {
                        ContentUnavailableView("Every GitHub Repository Is in Your List", systemImage: "checkmark.circle")
                    } else if shown.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Picker("After cleaning", selection: $keep) {
                Text("Keep the local copies").tag(true)
                Text("Move them to the Trash once they're cleaned and pushed").tag(false)
            }
            .pickerStyle(.radioGroup)
            HStack {
                Spacer()
                Button("Cancel") { model.showGitHubRepos = false }.keyboardShortcut(.cancelAction)
                Button(cloneLabel) {
                    let chosen = (all ?? []).filter { picked.contains($0.id) }
                    let existing = chosen.compactMap { onMac?[key($0)] }
                    let toClone = chosen.filter { onMac?[key($0)] == nil }
                    if !existing.isEmpty { model.add(existing.map { URL(fileURLWithPath: $0) }) }
                    if toClone.isEmpty { model.showGitHubRepos = false } else { model.clone(toClone, keep: keep) }
                }
                    .keyboardShortcut(.defaultAction).prominent().disabled(picked.isEmpty || onMac == nil)
            }
        }
        .textSelection(.enabled)
        .padding(24)
        .frame(width: 640, height: 520)
        .task {
            guard let gh = model.gitHub else { error = String(localized: "Sign in to GitHub in Settings first."); return }
            do {
                let local = Set(model.repos.map { Engine.normalizeRemote($0.info.origin) })
                let repos = try await gh.myRepos()
                let normalized = GitHubRepo.remoteKeys(repos)
                all = repos.filter { !local.contains(normalized[$0.id] ?? "") }
                keys = normalized
            } catch { self.error = model.message(error); return }
            // Reads only each clone's config for its remote, so nothing in an unchosen repository runs.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            var all: [String: [String]] = [:]
            for path in await Engine.findReposInBackground(under: URL(fileURLWithPath: home), hidden: model.scanHidden)
            {   // findRepos already skips Downloads and the Trash
                let remote = Engine.normalizeRemote(await model.engine.origin(path))
                if !remote.isEmpty { all[remote, default: []].append(path) }
            }
            onMac = all.compactMapValues { $0.count == 1 ? $0[0] : nil }
            ambiguous = all.filter { $0.value.count > 1 }
        }
    }
}

/// Public or Private, each in its own color, wherever a GitHub repository is shown.
struct VisibilityPill: View {
    let isPrivate: Bool
    var body: some View { Pill(text: isPrivate ? String(localized: "Private") : String(localized: "Public"), color: isPrivate ? .purple : .blue) }
}
