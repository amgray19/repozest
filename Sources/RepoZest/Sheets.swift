import RepoZestCore
import SwiftUI

struct ScanSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.candidates.isEmpty ? "Nothing to Clean" : "\(plural(model.candidates.count, "Repository Needs Cleaning", "Repositories Need Cleaning"))")
                    .font(.title2.weight(.bold))
                Text(model.candidates.isEmpty
                     ? "No repository to add. Ones already in your list or with none of your commits are left out. The scan skips Downloads, folders more than four levels down, and tool and cache folders."
                     : "Choose which to add. Shared repositories and older copies start unticked, and ones with none of your commits were left out.")
                    .foregroundStyle(.secondary)
                if model.scanFailed > 0 {
                    Text("\(plural(model.scanFailed, "repository couldn't be checked", "repositories couldn't be checked")). See the console.")
                        .foregroundStyle(Color.warnText)
                }
            }
            if model.candidates.isEmpty {
                Spacer()
            } else {
                List($model.candidates) { $c in
                    Toggle(isOn: $c.pick) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(c.name).font(.headline)
                                if c.info.analysis.kept > 0 {
                                    Pill(text: plural(c.info.analysis.kept, "other contributor", "other contributors"), color: .orange)
                                        .help("Their commits keep their credit, but every commit hash after your first change is rewritten. Anyone with a clone has to clone again.")
                                }
                                if c.info.latestBackup != nil { Pill(text: String(localized: "Backed up before"), color: .orange) }
                                if let live = c.olderThan {
                                    Pill(text: String(localized: "Older copy"), color: .orange)
                                        .help("\((live as NSString).abbreviatingWithTildeInPath) has the same remote and is up to date. Clean that one instead.")
                                }
                            }
                            Text(c.id).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Text("\(plural(c.info.analysis.trailers, "AI trailer", "AI trailers")), \(plural(c.info.analysis.toClaim, "commit", "commits")) to claim")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 3)
                }
                .brandList()
            }
            HStack {
                if !model.candidates.isEmpty {
                    let all = model.candidates.allSatisfy(\.pick)
                    Button(all ? "Select None" : "Select All") {
                        for i in model.candidates.indices { model.candidates[i].pick = !all }
                    }
                }
                Spacer()
                Button("Cancel") { model.showScan = false }.keyboardShortcut(.cancelAction)
                if !model.candidates.isEmpty {
                    Button("Add \(model.candidates.filter(\.pick).count)") { model.addCandidates() }
                        .keyboardShortcut(.defaultAction).prominent()
                        .disabled(!model.candidates.contains(where: \.pick))
                }
            }
        }
        .textSelection(.enabled)
        .padding(24)
        .frame(width: 640, height: 500)
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Before You Start").font(.title.weight(.bold))
                Text("RepoZest works with tools already on your Mac. Here's what it found.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(model.setupItems) { item in
                    HStack(spacing: 12) {
                        Image(systemName: item.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.title2).foregroundStyle(item.ok ? Color.green : Color.orange)   // icon
                            .accessibilityLabel(item.ok ? "Ready" : "Needs attention")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.headline)
                            Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if !item.ok { fix(item) }
                    }
                    .padding(.vertical, 10)
                    if item.id != model.setupItems.last?.id { Divider() }
                }
            }
            .card()
            HStack {
                Button("Check Again") { Task { await model.checkSetup() } }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).prominent()
            }
        }
        .padding(28)
        .textSelection(.enabled)
        .frame(width: 580)
    }

    @ViewBuilder private func fix(_ item: SetupItem) -> some View {
        switch item.kind {
        case .tools: Button("Install Tools") { model.installCommandLineTools() }
        case .identity: Button("Open Settings") { openSettings() }
        case .backups: Button("Choose Folder…") { model.chooseBackupFolder() }
        }
    }
}

/// One confirmation for the whole run, so it can then finish without anyone watching.
struct RunConfirmSheet: View {
    @Environment(AppModel.self) private var model
    let run: PendingRun
    @State private var backupBytes: Int64?
    @State private var backupRemote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(run.jobs.count == 1 ? "Run \((run.jobs[0].repo as NSString).lastPathComponent)?" : "Run \(run.jobs.count) Repositories?")
                    .font(.title2.weight(.bold))
                Text(intro)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            List(run.jobs, id: \.repo) { item in
                let profile = model.profile(forPath: item.repo)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text((item.repo as NSString).lastPathComponent).font(.headline)
                        Text("Credited to \(profile.identity.line)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if run.pushes, let r = model.repo(item.repo), r.method == .rewrite {
                        let warnings = model.cloneWarnings(r)
                        if !warnings.isEmpty {
                            Pill(text: warnings.joined(separator: " · "), color: .orange)
                                .help("Other people may have copies. After a force-push they need to clone again.")
                        }
                    }
                    Text(describe(item.job)).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .brandList()
            if safety.safetyCopies > 0 && model.backupsEnabled {
                if let bytes = backupBytes {
                    let e = model.backupEstimate(bytes: bytes, remote: backupRemote)
                    Label(e.text, systemImage: e.slow ? "exclamationmark.triangle.fill" : "clock")
                        .foregroundStyle(e.slow ? Color.warnText : .secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Measuring the backups…").foregroundStyle(.secondary) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { model.pendingRun = nil }.keyboardShortcut(.cancelAction)
                if run.cleans && safety.pushes {
                    Button("Clean Without Pushing") { model.start(run, push: false) }
                }
                Button(pushLabel) {
                    model.start(run, push: true)
                }
                .keyboardShortcut(.defaultAction).prominent()
            }
        }
        .textSelection(.enabled)
        .padding(24)
        .frame(width: 620, height: min(580, 290 + CGFloat(run.jobs.count) * 44))
        .task {
            var total: Int64 = 0
            // Only the jobs that take a safety copy back up (a rewriting clean, a combine), by the same rule `process` follows.
            for (repo, entry) in zip(run.jobs.map(\.repo), run.entries(model)) where RunSafety.copies(entry) { total += await Engine.backupSize(repo) }
            backupRemote = await model.engine.backupIsRemoteOffMain()
            backupBytes = total
        }
    }

    private var safety: RunSafety { run.safety(model) }

    private var intro: String {
        switch safety.summary {
        case .noPush: String(localized: "Nothing asks again until the run ends.")
        case .rewrite:
            model.backupsEnabled
            ? String(localized: "Each one gets a safety copy before it changes (a backup and a 7-day undo point). Force-pushing replaces its branches and tags on the remote, and nothing asks again until the run ends.")
            : String(localized: "Each one gets a safety copy before it changes (a 7-day undo point). Force-pushing replaces its branches and tags on the remote, and nothing asks again until the run ends.")
        case .mailmapOnly:
            String(localized: "Each one gets a .mailmap file that credits your addresses, committed and pushed normally. History isn't rewritten, so there is no backup or undo point, and nothing is force-pushed. Nothing asks again until the run ends.")
        case .plainPushOnly:
            String(localized: "Each one is pushed normally. Nothing is force-pushed, and nothing asks again until the run ends.")
        case .mixed:
            // Only what this run does: a sentence is added for each kind of work it holds.
            [safety.safetyCopies > 0 ? (model.backupsEnabled
                ? String(localized: "Repositories whose history changes get a safety copy first (a backup and a 7-day undo point).")
                : String(localized: "Repositories whose history changes get a safety copy first (a 7-day undo point).")) : nil,
             safety.forcePushes > 0 ? String(localized: "Force-pushing replaces branches and tags on the remote.") : nil,
             safety.forcePushes > safety.rewrites ? String(localized: "A push on its own takes no safety copy.") : nil,
             safety.mailmapCleans + safety.plainPushes > 0 ? String(localized: "Repositories set to add a .mailmap are pushed normally, with no backup, undo point, or force-push.") : nil,
             String(localized: "Nothing asks again until the run ends.")].compactMap { $0 }.joined(separator: " ")
        }
    }

    private var pushLabel: LocalizedStringKey {
        guard safety.pushes else { return "Start" }
        if safety.forcePushes > 0 { return run.cleans ? "Clean and Force-Push" : "Force-Push" }
        return run.cleans ? "Clean and Push" : "Push"
    }

    private func describe(_ job: Job) -> String {
        switch job {
        case .clean(let commit): commit ? String(localized: "Commit changes, then clean") : String(localized: "Clean")
        case .asIs: String(localized: "Push as is")
        case .push: String(localized: "Push only")
        case .takeRemote: String(localized: "Update from remote")
        case .combine: String(localized: "Combine with remote")
        }
    }
}

/// What happened in the last run, with anything that needs attention first.
struct RunResultsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let needs = model.lastRun.filter { r in model.repo(r.id)?.needsYou ?? false }
        let done = model.lastRun.filter { r in
            if case .done = r.status { return !needs.contains { $0.id == r.id } }
            return false
        }
        let other = model.lastRun.filter { r in !needs.contains { $0.id == r.id } && !done.contains { $0.id == r.id } }
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(needs.isEmpty ? "Run Finished" : "Run Finished: \(needs.count) Repositories Need You")
                    .font(.title2.weight(.bold))
                Text([plural(done.count, "done", "done"), plural(other.count, "stopped short of pushing", "stopped short of pushing"),
                      plural(needs.count, "needs attention", "need attention")].joined(separator: ", ") + ".").foregroundStyle(.secondary)
            }
            List {
                if !needs.isEmpty { section(String(localized: "Needs You"), needs) }
                if !done.isEmpty { section(String(localized: "Done"), done) }
                if !other.isEmpty { section(String(localized: "Not Pushed"), other) }
            }
            .brandList()
            HStack {
                Button("Export Report…") { model.exportReport() }
                if done.contains(where: { if case .done(RepoStatus.pushed) = $0.status { true } else { false } }) {
                    Button("Copy Note for Collaborators") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.collaboratorNote, forType: .string)
                    }
                    .help("What anyone with a clone runs after the force-push")
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).prominent()
            }
        }
        .textSelection(.enabled)
        .padding(24)
        .frame(width: 660, height: 480)
    }

    private func section(_ title: String, _ results: [RunResult]) -> some View {
        Section(title) {
            ForEach(results) { r in
                let style = (model.repo(r.id) ?? Repo(id: r.id, status: r.status)).style(included: true)
                HStack(spacing: 10) {
                    Image(systemName: style.symbol).foregroundStyle(style.color).frame(width: 20).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.name).font(.headline)
                        Text(style.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if model.repo(r.id) != nil {
                        Button("Show") { model.selection = r.id; dismiss() }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}
