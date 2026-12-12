import Charts
import RepoZestCore
import SwiftUI
import UniformTypeIdentifiers

/// How the next clean works: method, which branches, and whether tags come along.
struct MethodCard: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    @State private var branches: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How to Clean").font(.headline)
            Picker("Method", selection: Binding(get: { repo.method }, set: { m in model.update(repo.id) { $0.method = m } })) {
                ForEach(CleanMethod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Text(repo.method == .rewrite
                 ? "Rewrites history and force-pushes. Removes AI co-author lines and footers, and anyone with a clone has to clone again."
                 : "Adds a .mailmap file that credits your other addresses and AI identities to you, then pushes normally. Nothing anyone has cloned changes. git log, shortlog, and blame show the corrected names; GitHub's web pages ignore .mailmap, and AI co-author lines stay.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if repo.method == .rewrite {
                HStack(spacing: 12) {
                    Menu {
                        Button { setBranches(nil) } label: { check(repo.scope.branches == nil, String(localized: "All Branches")) }
                        Divider()
                        ForEach(branches, id: \.self) { b in
                            Button { toggle(b) } label: { check(repo.scope.branches?.contains(b) ?? true, b) }
                        }
                    } label: {
                        Label(repo.scope.branches.map { $0.count == 1 ? $0[0] : plural($0.count, "branch", "branches") } ?? String(localized: "All branches"),
                              systemImage: "arrow.triangle.branch")
                    }
                    .fixedSize()
                    Toggle("Include tags", isOn: Binding(get: { repo.scope.tags }, set: { t in model.update(repo.id) { $0.scope.tags = t } }))
                        .help("Leave tags out to keep release tags pointing at the history they were made from")
                }
            }
        }
        .disabled(model.running || repo.notYours)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .task(id: repo.id) {
            branches = []
            let found = (try? await Tool.run("git", ["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: repo.id))?
                .out.split(separator: "\n").map(String.init) ?? []
            guard !Task.isCancelled else { return }   // a late result from the previously selected repo
            branches = found
        }
    }

    private func check(_ on: Bool, _ title: String) -> some View {
        on ? AnyView(Label(title, systemImage: "checkmark")) : AnyView(Text(title))
    }

    private func setBranches(_ b: [String]?) {
        model.update(repo.id) { $0.scope.branches = b }
        Task { model.update(repo.id) { $0.status = .inspecting }; await model.inspect(repo.id) }
    }

    private func toggle(_ b: String) {
        // From All Branches, choosing one cleans only that one.
        guard var set = repo.scope.branches else { setBranches(branches == [b] ? nil : [b]); return }
        if set.contains(b) { set.removeAll { $0 == b } } else { set.append(b) }
        guard !set.isEmpty else { return }   // at least one branch
        setBranches(Set(set) == Set(branches) ? nil : branches.filter(set.contains))
    }
}

/// Undo, backups, the commit hook, and secrets.
struct SafetyCard: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    @State private var backups: [BackupInfo] = []

    /// The undo point is pruned after `Engine.undoDays`, and `undoDate` isn't refreshed while the app stays open.
    private var undoDate: Date? {
        repo.undoDate.flatMap { Date().timeIntervalSince($0) > Double(Engine.undoDays) * 86_400 ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Safety").font(.headline)
            HStack(spacing: 10) {
                Button { model.undo(repo.id) } label: { Label("Undo Last Clean", systemImage: "arrow.uturn.backward") }
                    .disabled(undoDate == nil || model.running)
                Menu {
                    ForEach(backups) { b in
                        Button(b.date?.formatted(date: .abbreviated, time: .shortened) ?? b.name) { model.restore(repo.id, b) }
                    }
                } label: { Label("Restore from Backup", systemImage: "clock.arrow.circlepath") }
                .fixedSize()
                .disabled(backups.isEmpty || model.running)
            }
            Text(undoDate.map { "Undo puts every branch and tag back as they were before the clean on \($0.formatted(date: .abbreviated, time: .shortened)). It's kept for \(Engine.undoDays) days." }
                 ?? "After a clean, Undo is available here for \(Engine.undoDays) days.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            hook
            Divider()
            Toggle(isOn: Binding(get: { model.autoCleans(repo) && repo.method != .mailmap }, set: { on in model.update(repo.id) { $0.autoCleanOverride = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clean unpushed commits on a schedule")
                    Text(model.watchHours == 0
                         ? "When RepoZest rechecks your list, it cleans the commits you haven't pushed yet, here on this Mac. Your next push is a normal push. Nothing already on GitHub changes, and nothing is pushed for you. Needs Check the list again turned on in Settings > General."
                         : "When RepoZest rechecks your list, it cleans the commits you haven't pushed yet, here on this Mac. Your next push is a normal push. Nothing already on GitHub changes, and nothing is pushed for you.")
                        .font(.callout).foregroundStyle(.secondary)
                    if repo.method == .mailmap {
                        Text("Off for this repository: it uses .mailmap, which never rewrites history.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).disabled(model.running || repo.notYours || repo.method == .mailmap || (model.watchHours == 0 && !model.autoCleans(repo)))
            Divider()
            if repo.trashAfterPush {
                Toggle(isOn: Binding(get: { repo.trashAfterPush }, set: { on in model.update(repo.id) { $0.trashAfterPush = on } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Move to the Trash after pushing")
                        Text("Cloned from GitHub to be cleaned. Once its clean history is pushed, this copy goes to the Trash and leaves the list. Any backup stays.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).disabled(model.running)
                Divider()
            }
            secrets
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .task(id: "\(repo.id)|\(repo.info.latestBackup ?? "")|\(model.running)") {
            backups = []
            let e = model.engine(for: repo.id)
            let found = await e.listBackups(repo.id)
            guard !Task.isCancelled else { return }
            backups = found
        }
    }

    @ViewBuilder private var hook: some View {
        switch repo.hook {
        case .blocked(let why):
            Label("Commit hook unavailable", systemImage: "hook").foregroundStyle(.secondary)
            Text(why).font(.callout).foregroundStyle(.secondary)
        default:
            Toggle(isOn: Binding(get: { repo.hook == .installed }, set: { model.setHook(repo.id, on: $0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep it clean as you commit")
                    Text("A commit hook removes co-author lines and \"Generated with\" footers of the AI tools RepoZest recognizes from each new commit message.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch).disabled(model.running || repo.notYours)
        }
    }

    @ViewBuilder private var secrets: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Secrets in the history")
                Text("Keys, tokens, and credential files can be removed in the same clean.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.secretsScanning.contains(repo.id) { ProgressView().controlSize(.small) }
            Button(model.secretsScanning.contains(repo.id) ? "Scanning\u{2026}" : repo.secrets == nil ? "Scan History" : "Scan Again") { model.scanSecrets(repo.id) }.disabled(model.running || model.secretsScanning.contains(repo.id))
        }
        if let found = repo.secrets {
            if found.isEmpty {
                Label("No keys, tokens, or credential files found.", systemImage: "checkmark.shield").foregroundStyle(Color.okText)
                Text("Files over 1 MB and binary files aren't searched for keys.").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading) { ForEach(found) { s in
                    Toggle(isOn: Binding(get: { repo.removeSecrets.contains(s.id) },
                                         set: { on in model.update(repo.id) { if on { $0.removeSecrets.insert(s.id) } else { $0.removeSecrets.remove(s.id) } } })) {
                        HStack {
                            Text(s.label).font(.callout.weight(.medium))
                            Text(s.kind == .file ? s.path : String(localized: "\(s.preview) in \(s.path)")).font(.callout.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .toggleStyle(.checkbox)
                } }
                Text(repo.method == .mailmap
                     ? "Removing secrets rewrites history: switch How to Clean to Rewrite history."
                     : "Ticked items are removed in the next clean: files from every commit (your copy here stays), keys replaced with ***REMOVED***. Removing a key from history doesn't make it safe. Revoke or rotate each one.")
                    .font(.callout).foregroundStyle(Color.warnText).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// GitHub facts about the remote, and pull request cleanup.
struct GitHubCard: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    @State private var graph: (text: String, icon: String, color: Color)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("GitHub").font(.headline)
            if let g = repo.github {
                HStack(spacing: 8) {
                    VisibilityPill(isPrivate: g.private)
                    if g.forksCount > 0 { Pill(text: plural(g.forksCount, "fork", "forks"), color: .orange) }
                    if let p = g.parent { Pill(text: String(localized: "Fork of \(p.fullName)"), color: .orange) }
                    if g.permissions?.admin == true { Pill(text: String(localized: "You're an admin"), color: .secondary) }
                }
                if !g.private || g.forksCount > 0 {
                    Text("Other people may have copies. A force-push leaves their clones and forks on the old history until they clone again.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let graph { Label(graph.text, systemImage: graph.icon).font(.callout).foregroundStyle(graph.color).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Text("Your pull request and issue descriptions and comments can carry the same AI footers.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clean on GitHub…") { model.cleanGitHubText(repo.id) }.disabled(model.running || repo.notYours)
                }
            } else {
                Text(model.githubLogin == nil
                     ? "Sign in to GitHub in Settings to see forks and visibility, clean pull request descriptions, and push through branch protection."
                     : "GitHub didn't return details for this repository.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .task(id: "\(repo.id)-\(repo.github?.defaultBranch ?? "")-\(repo.info.analysis.commits)") { await loadGraph() }
    }

    /// Whether the commits that are yours after a clean will show on your GitHub contribution graph.
    private func loadGraph() async {
        graph = nil
        guard let g = repo.github else { return }
        if g.parent != nil {
            graph = (String(localized: "Commits in a fork count toward your contribution graph only after they're merged into the original repository."), "info.circle", .secondary)
            return
        }
        guard let count = try? await model.engine(for: repo.id).graphCount(repo.id, branch: g.defaultBranch), count.yours > 0,
              !Task.isCancelled else { return }
        let n = count.yours
        let email = model.profile(forPath: repo.id).identity.email.lowercased()
        guard let account = await model.accountEmails(), !Task.isCancelled else { return }
        if account.emails.contains(email) {
            graph = (String(localized: "\(n) commits on \(g.defaultBranch) will count toward your contribution graph."), "square.grid.3x3.fill", Color.okText)
        } else if account.complete {
            graph = (String(localized: "\(email) isn't a verified address on your GitHub account, so \(n) commits on \(g.defaultBranch) won't show on your contribution graph. Add it in GitHub's email settings."), "exclamationmark.triangle", Color.warnText)
        } else {
            graph = (String(localized: "\(n) commits on \(g.defaultBranch) will be yours. They count toward your contribution graph if \(email) is a verified address on your GitHub account."), "square.grid.3x3", .secondary)
        }
    }
}

/// How much of the history AI tools touched, by month.
struct AIShareCard: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    @State private var share: AIShare?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("AI in This History").font(.headline)
                Spacer()
                Button("Preview Changes…") { model.showPreview = repo.id }
                    .disabled(repo.info.isClean || repo.status == .inspecting)
                Button { saveImage() } label: { Label("Save Image…", systemImage: "square.and.arrow.down") }
                    .disabled(share == nil)
                if let share {
                    ShareLink(item: AIShareImage(name: repo.name, share: share), subject: Text("AI in \(repo.name)"),
                              message: Text("\(share.percent)% of commits in \(repo.name) had an AI tool as author, co-author, or footer. Made with RepoZest by Leftward Labs."),
                              preview: SharePreview("AI in \(repo.name)"))
                }
            }
            if let share {
                AIShareChart(name: repo.name, share: share)
            } else if let failure {
                Label("Couldn't read history", systemImage: "exclamationmark.triangle").foregroundStyle(Color.warnText)
                Text(failure).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .task(id: "\(repo.id)-\(repo.info.analysis.commits)-\(repo.info.lastCommit?.timeIntervalSince1970 ?? 0)") {
            share = nil
            failure = nil
            let engine = model.engine(for: repo.id), rules = model.rules(for: repo.id)
            do {
                let found = await Self.aiShare(rules, try await engine.commits(repo.id))
                guard !Task.isCancelled else { return }   // a late result from the previously selected repo
                share = found
            } catch {
                guard !Task.isCancelled else { return }
                failure = model.message(error)
            }
        }
    }

    /// Off the main actor: a regex pass and a calendar lookup per commit.
    @concurrent static func aiShare(_ rules: Rules, _ commits: [Commit]) async -> AIShare { rules.aiShare(commits) }

    private func saveImage() {
        guard let share, let png = AIShareImage(name: repo.name, share: share).png() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "\(repo.name) AI share.png")
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url) } catch { model.alert(String(localized: "Couldn't save the image"), error.localizedDescription) }
    }
}

/// The chart as a PNG, rendered only when Save Image or Share asks for it.
nonisolated struct AIShareImage: Transferable {
    let name: String, share: AIShare

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let png = await item.png() else { throw CocoaError(.fileWriteUnknown) }
            return png
        }
    }

    @MainActor func png() -> Data? {
        let view = AIShareChart(name: name, share: share, standalone: true)
            .padding(28).frame(width: 760).background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let tiff = renderer.nsImage?.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }
}

struct AIShareChart: View {
    let name: String, share: AIShare
    var standalone = false
    static let colors: [String: Color] = ["People": .gray.opacity(0.55), "Claude Code": .orange, "GitHub Copilot": .blue, "Cursor": .purple,
                                          "Aider": .green, "Google Jules": .pink, "Gemini Code Assist": .cyan, "Devin": .indigo,
                                          "OpenAI Codex": .mint, "Windsurf": .teal, "Other AI": .yellow]

    /// The two buckets that aren't a tool's name; the keys stay English for the colors.
    private static func display(_ tool: String) -> String {
        switch tool {
        case "People": String(localized: "People")
        case "Other AI": String(localized: "Other AI")
        default: tool
        }
    }

    var body: some View {
        let tools = ["People"] + share.byTool.sorted { $0.value > $1.value }.map(\.key)
        VStack(alignment: .leading, spacing: 10) {
            if standalone { Text(name).font(.title2.weight(.bold)) }
            Text("\(share.percent)% of \(share.commits) commits had an AI tool as author, co-author, or footer")
                .font(standalone ? .headline : .callout).foregroundStyle(standalone ? .primary : .secondary)
            Chart(share.months) { m in
                BarMark(x: .value("Month", m.month, unit: .month), y: .value("Commits", m.commits))
                    .foregroundStyle(by: .value("Who", Self.display(m.tool)))
            }
            .chartForegroundStyleScale(domain: tools.map(Self.display), range: tools.map { Self.colors[$0] ?? .yellow })
            .frame(height: 180)
            if standalone { Text("Made with RepoZest by Leftward Labs").font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(share.percent) percent of commits involved AI tools: \(share.byTool.map { "\(Self.display($0.key)) \($0.value)" }.joined(separator: ", "))")
    }
}
