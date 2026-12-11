import RepoZestCore
import SwiftUI

struct RepoDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let repo: Repo

    var body: some View {
        let style = repo.style(included: model.included(repo))
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                StatusCard(repo: repo, style: style)
                stats
                if let v = repo.verification { VerificationCard(v: v, identity: model.profile(forPath: repo.id).identity) }
                RunOptionsCard(repo: repo)
                if !repo.notYours {
                    MethodCard(repo: repo)
                    SafetyCard(repo: repo)
                }
                if repo.info.analysis.commits > 0 { AIShareCard(repo: repo) }
                if GitHub.slug(repo.info.origin) != nil { GitHubCard(repo: repo) }
                if !repo.info.analysis.authors.isEmpty { AuthorsCard(authors: repo.info.analysis.authors, busy: model.running,
                                                                          claim: repo.notYours ? nil : { model.claim($0, in: repo.id) }) }
            }
            .padding(28)
            .textSelection(.enabled)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .animation(reduceMotion ? nil : .smooth, value: repo.status)
        // `-scrollTo 0.5` starts the detail scrolled, for screenshot checks of the lower cards.
        .defaultScrollAnchor(UnitPoint(x: 0, y: UserDefaults.standard.double(forKey: "scrollTo")))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(repo.name).font(.largeTitle.weight(.bold)).textSelection(.enabled)
                if let url = webURL(repo.info.origin) {
                    Link(destination: url) { Label(redact(repo.info.origin), systemImage: "link") }
                        .font(.callout).foregroundStyle(Color.brandText)
                } else {
                    Text(repo.info.origin.isEmpty ? String(localized: "No origin remote") : redact(repo.info.origin))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text(repo.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                ProfilePicker(repo: repo)
            }
            Spacer()
            Button { model.reveal(repo.id) } label: { Label("Show in Finder", systemImage: "folder") }
        }
    }

    private var stats: some View {
        let a = repo.info.analysis
        let checking = repo.status == .inspecting
        func value(_ n: Int) -> String { checking ? "…" : n.formatted() }
        let backup = repo.info.latestBackup.flatMap(backupDate)
        let cards = [
            StatCard(title: String(localized: "AI Lines"), symbol: "text.badge.minus", value: value(a.trailers + a.footers),
                     caption: a.footers > 0 ? String(localized: "\(a.trailers) co-author, \(plural(a.footers, "footer line", "footer lines")) to remove") : String(localized: "co-author lines to remove")),
            StatCard(title: String(localized: "Commits to Claim"), symbol: "person.crop.circle.badge.checkmark", value: value(a.toClaim),
                     caption: String(localized: "of \(plural(a.commits, "commit", "commits")) become yours")),
            StatCard(title: String(localized: "Contributors Kept"), symbol: "person.2", value: value(a.kept),
                     caption: a.kept == 1 ? String(localized: "other person keeps their credit") : String(localized: "other people keep their credit")),
            StatCard(title: String(localized: "Last Backup"), symbol: "externaldrive",
                     value: backup?.formatted(.dateTime.month(.abbreviated).day()) ?? String(localized: "None"),
                     caption: backup?.formatted(.dateTime.year().hour().minute()) ?? String(localized: "made before each rewrite")),
        ]
        // Four across when they fit, otherwise two by two: never an orphan card on its own row.
        return ViewThatFits(in: .horizontal) {
            Grid(horizontalSpacing: 12) { GridRow { ForEach(cards.indices, id: \.self) { cards[$0] } } }
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow { cards[0]; cards[1] }
                GridRow { cards[2]; cards[3] }
            }
        }
    }
}

struct StatCard: View {
    let title: String, symbol: String, value: String, caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(minWidth: 150, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .combine)
    }
}

struct StatusCard: View {
    @Environment(AppModel.self) private var model
    let repo: Repo, style: StatusStyle

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: style.symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(style.color)
                .frame(width: 54, height: 54)
                .background(style.color.opacity(0.14), in: .circle)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.rotate, isActive: repo.status.isWorking)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(style.title).font(.title3.weight(.semibold))
                Text(style.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if repo.status.isWorking, let fraction = model.backupFraction[repo.id] {
                    ProgressView(value: fraction)
                        .frame(maxWidth: 320)
                        .accessibilityLabel("Backup progress")
                        .accessibilityValue("\(Int(fraction * 100)) percent")
                }
                if repo.needsYou {
                    Button { copyText("\(repo.name): \(style.title). \(style.detail)") } label: { Label("Copy Message", systemImage: "doc.on.doc") }
                        .buttonStyle(.link).font(.callout)
                }
            }
            Spacer(minLength: 12)
            actions
        }
        .card()
    }

    @ViewBuilder private var actions: some View {
        switch repo.status {
        case .tooLarge:
            VStack(alignment: .trailing, spacing: 6) {
                if !repo.notYours {
                    Button("Strip Files Over 95 MB…") { model.stripAndRetry(repo.id) }
                        .prominent().disabled(model.running)
                }
                ForEach(repo.largeFiles.prefix(3), id: \.path) { f in
                    Text("\(f.path), \(f.bytes / 1_048_576) MB").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        case .protected:
            VStack(alignment: .trailing, spacing: 8) {
                if model.githubLogin != nil, repo.github?.permissions?.admin == true {
                    Button("Allow Force Push and Push…") { model.pushThroughProtection(repo.id) }.prominent().disabled(model.running)
                }
                if let url = webURL(repo.info.origin)?.appending(path: "settings/branches") {
                    Button("Open Branch Settings") { NSWorkspace.shared.open(url) }
                }
                Button("Push Again") { model.pushNow(repo.id) }.disabled(model.running)
            }
        case .auth:
            VStack(alignment: .trailing, spacing: 8) {
                Button("Sign-In Help") {
                    NSWorkspace.shared.open(URL(string: "https://docs.github.com/en/get-started/getting-started-with-git/caching-your-github-credentials-in-git")!)
                }
                Button("Push Again") { model.pushNow(repo.id) }.prominent().disabled(model.running)
            }
        case .remoteAhead(.behind, _):
            Button("Update from Remote") { model.takeRemote(repo.id) }.prominent().disabled(model.running)
        case .remoteAhead(.alreadyRewritten, _):
            Button("Use Remote Version…") { model.takeRemote(repo.id) }.prominent().disabled(model.running)
        case .remoteAhead(.diverged, _):
            HStack {
                Button("Open in Terminal") { model.openInTerminal(repo.id) }
                Button("Combine with Remote…") { model.combineWithRemote(repo.id) }.prominent().disabled(model.running)
            }
        case .ready where repo.olderThan != nil:
            VStack(alignment: .trailing, spacing: 8) {
                Button("Show Live Copy") { model.selection = repo.olderThan }.prominent()
                Button("Remove from List") { model.remove(repo.id) }.disabled(model.running)
            }
        case .ready where repo.notYours:
            if webURL(repo.info.origin) != nil { Button("Open Remote") { model.openRemote(repo.id) } }
        case .failed:
            Button("Push Again") { model.pushNow(repo.id) }.prominent().disabled(model.running)
        case .error(Engine.extraWorktreesProblem):
            Button("Remove Extra Worktrees…") { model.removeWorktrees(repo.id) }.prominent().disabled(model.running)
        default:
            EmptyView()
        }
    }
}

struct VerificationCard: View {
    let v: Verification, identity: Identity

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(v.ok ? "Verified Clean" : "Verification Failed", systemImage: v.ok ? "checkmark.shield.fill" : "xmark.shield.fill")
                .font(.headline).foregroundStyle(v.ok ? .green : .red)
            line(v.trailers == 0, String(localized: "\(v.trailers) Co-Authored-By trailers remain from AI tools or you"))
            line(v.footers == 0, String(localized: "\(v.footers) \"Generated with\" footer lines remain"))
            line(v.toClaim == 0, v.toClaim == 0 ? String(localized: "Sole author of your commits: \(identity.line)") : String(localized: "\(plural(v.toClaim, "commit is", "commits are")) still not yours"))
            line(true, String(localized: "\(plural(v.kept, "other person keeps", "other people keep")) their credit"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func line(_ ok: Bool, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(ok ? Color.green : Color.red)
                .accessibilityLabel(ok ? "Passed" : "Failed")
            Text(text)
        }
    }
}

struct RunOptionsCard: View {
    @Environment(AppModel.self) private var model
    let repo: Repo

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Next Run").font(.headline)
            Toggle("Include in the next run", isOn: Binding(get: { model.included(repo) }, set: { model.setIncluded(repo.id, $0) }))
                .disabled(model.running || repo.notYours)
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            if repo.info.dirty && !model.pushOnly {
                Picker("Uncommitted changes", selection: Binding(get: { repo.dirtyAction }, set: { v in model.update(repo.id) { $0.dirtyAction = v } })) {
                    ForEach(DirtyAction.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .disabled(model.running)
            }
            HStack(spacing: 10) {
                Button { model.cleanNow(repo.id) } label: { Label("Clean Now", systemImage: "sparkles") }
                    .prominent()
                    .disabled(model.running || repo.notYours || repo.status == .inspecting || model.cleanJob(for: repo) == nil || (repo.info.isClean && !repo.info.dirty))
                Button { model.pushNow(repo.id) } label: { Label("Push Only", systemImage: "arrow.up.circle") }
                    .disabled(model.running || repo.notYours || repo.info.origin.isEmpty)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var note: String? {
        guard repo.includeOverride == nil, !model.pushOnly else { return nil }
        if repo.info.isClean { return String(localized: "Already clean, so it's left out unless you include it.") }
        if let b = repo.info.latestBackup.flatMap(backupDate) {
            return String(localized: "An earlier run backed it up on \(b.formatted(date: .abbreviated, time: .shortened)), so it's left out unless you include it.")
        }
        return nil
    }
}

struct AuthorsCard: View {
    let authors: [AuthorSummary], busy: Bool
    /// Nil hides "This Is Me": in someone else's project, every author is someone else.
    let claim: ((String) -> Void)?
    private let limit = 40

    var body: some View {
        let shown = Array(authors.prefix(limit))
        VStack(alignment: .leading, spacing: 10) {
            Text("Authors").font(.headline)
            if claim != nil, authors.contains(where: \.likelyYou) {
                Text("Some of these look like you. Mark them and their commits become yours too, in every repository.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(shown) { a in
                HStack(spacing: 10) {
                    Text(a.line).font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Text(plural(a.commits, "commit", "commits")).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    if a.role == .kept, let claim {
                        let me = Button("This Is Me") { claim(a.email) }
                            .controlSize(.small).disabled(busy).help("Treat \(a.email) as one of your addresses")
                        if a.likelyYou { me.prominent() } else { me }
                    }
                    Pill(text: a.likelyYou ? String(localized: "Probably you") : a.role.tag.text, color: a.likelyYou ? .orange : a.role.tag.color)
                        .frame(width: 150, alignment: .trailing)
                }
                if a.id != shown.last?.id { Divider() }
            }
            if authors.count > limit {
                Text("and \(authors.count - limit) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}


/// Which profile a repo's commits are credited to: automatic by folder, or a fixed choice.
struct ProfilePicker: View {
    @Environment(AppModel.self) private var model
    let repo: Repo

    var body: some View {
        let current = model.profile(forPath: repo.id)
        Menu {
            Picker("Profile", selection: Binding(get: { repo.profileOverride }, set: { model.setProfile($0, for: repo.id) })) {
                Text("Automatic (by folder)").tag(nil as Profile.ID?)
                Divider()
                ForEach(model.profiles) { p in
                    Text("\(p.label): \(p.identity.isSet ? p.identity.email : String(localized: "no identity"))").tag(Optional(p.id))
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Label("\(current.label) · \(current.identity.isSet ? current.identity.line : String(localized: "no identity"))", systemImage: "person.crop.circle")
        }
        .menuStyle(.button).buttonStyle(.borderless).fixedSize()
        .font(.callout)
        .disabled(model.running)
        .help("Commits from this profile's addresses and your AI tools become this identity")
    }
}
