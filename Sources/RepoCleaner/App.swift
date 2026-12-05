import SwiftUI
import AppKit

enum DirtyAction: String, CaseIterable, Identifiable {
    case skip = "Skip Repository", asIs = "Force-Push As-Is", commit = "Commit All Changes & Clean"
    var id: Self { self }
}

enum Status: Equatable {
    case inspecting, ready, working(String), done(String), skipped(String), tooLarge, protected, failed(String), error(String)
}

struct Repo: Identifiable {
    let id: String   // repository root path
    var info = Inspection()
    var includeOverride: Bool?
    var dirtyAction = DirtyAction.skip
    var status = Status.inspecting
    var verified: String?
    var verifiedOK = false
    var name: String { (id as NSString).lastPathComponent }
    var pushFailed: Bool { switch status { case .tooLarge, .protected, .failed: true; default: false } }
}

struct Candidate: Identifiable {
    let id: String
    let info: Inspection
    var pick = true
    var name: String { (id as NSString).lastPathComponent }
}

@MainActor final class Model: ObservableObject {
    static let shared = Model()
    @Published var repos: [Repo] = []
    @Published var identity = Identity()
    @Published var autoPush = false
    @Published var pushOnly = false
    @Published var busy = false
    @Published var log = ""
    @Published var showConsole = true
    @Published var scanning: String?
    @Published var candidates: [Candidate] = []
    @Published var showScan = false
    @Published var scanHidden = UserDefaults.standard.bool(forKey: "scanHidden") {
        didSet { UserDefaults.standard.set(scanHidden, forKey: "scanHidden") }
    }

    var engine: Engine {
        Engine { text in Task { @MainActor in Model.shared.append(text) } }
    }
    // shortcut: keeps the last 200k characters, write to a file if full logs are ever needed
    func append(_ s: String) { log += s; if log.utf8.count > 250_000 { log = String(log.suffix(200_000)) } }

    func included(_ r: Repo) -> Bool {
        r.includeOverride ?? (pushOnly || (!r.info.isClean(identity) && r.info.latestBackup == nil))
    }

    private func update(_ id: String, _ change: (inout Repo) -> Void) {
        if let i = repos.firstIndex(where: { $0.id == id }) { change(&repos[i]) }
    }

    func loadIdentity() async { identity = await Engine.identity() }

    func add(_ urls: [URL]) {
        Task {
            for url in urls {
                guard let root = await engine.root(of: url.path) else {
                    alert("Not a Git repository", url.path); continue
                }
                if !repos.contains(where: { $0.id == root }) { repos.append(Repo(id: root)) }
                await inspect(root)
            }
        }
    }

    func inspect(_ id: String) async {
        do {
            let info = try await engine.inspect(id)
            update(id) { $0.info = info; $0.status = .ready }
        } catch { update(id) { $0.status = .error(message(error)) } }
    }

    func refresh() { Task { await loadIdentity(); for r in repos { await inspect(r.id) } } }

    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        if p.runModal() == .OK { add(p.urls) }
    }

    func scan() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.prompt = "Scan"
        p.message = "Choose a folder to search for repositories that still need cleaning."
        p.showsHiddenFiles = scanHidden
        let box = NSButton(checkboxWithTitle: "Include hidden folders (like ~/.claude)", target: nil, action: nil)
        box.state = scanHidden ? .on : .off
        box.sizeToFit()
        let accessory = NSView(frame: box.frame.insetBy(dx: -12, dy: -8))
        box.setFrameOrigin(NSPoint(x: 12, y: 8))
        accessory.addSubview(box)
        p.accessoryView = accessory
        p.isAccessoryViewDisclosed = true
        guard p.runModal() == .OK, let base = p.url else { return }
        scanHidden = box.state == .on
        let hidden = scanHidden
        scanning = "Finding repositories…"
        Task {
            let paths = await Task.detached { Engine.findRepos(under: base, hidden: hidden) }.value
            let engine = engine
            var found: [Candidate] = [], notMine = 0
            // shortcut: checks repos one at a time, parallelize if scans of 100+ repos feel slow
            for (i, path) in paths.enumerated() {
                scanning = "Checking \(i + 1) of \(paths.count)…"
                let root = await engine.root(of: path) ?? path
                guard !repos.contains(where: { $0.id == root }), !found.contains(where: { $0.id == root }),
                      let info = try? await engine.inspect(root), !info.isClean(identity) else { continue }
                // A repo with none of your commits is someone else's project or a tool install: never offer to rewrite it.
                if identity.isSet, !info.authors.contains(identity.line) { notMine += 1; continue }
                found.append(Candidate(id: root, info: info))
            }
            append("Scanned \(base.path): \(paths.count) repositories, \(found.count) need cleaning, \(notMine) with none of your commits left out.\n")
            scanning = nil
            candidates = found
            showScan = true
        }
    }

    func addCandidates() {
        for c in candidates where c.pick && !repos.contains(where: { $0.id == c.id }) {
            repos.append(Repo(id: c.id, info: c.info, status: .ready))
        }
        showScan = false
    }

    private func message(_ e: Error) -> String { (e as? Failure)?.message ?? e.localizedDescription }

    @discardableResult
    func alert(_ title: String, _ text: String, confirm: String? = nil) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let confirm { a.addButton(withTitle: confirm); a.addButton(withTitle: "Cancel") }
        return a.runModal() == .alertFirstButtonReturn
    }

    private func requireNAS() -> Bool {
        if engine.nasMounted { return true }
        alert("NAS not mounted", "Connect \"Leftward Labs\" in Finder (Go > Connect to Server), then run again.")
        return false
    }

    private enum Job { case push, asIs, clean(commit: Bool) }

    private func job(for r: Repo) -> Job? {
        guard included(r), r.status != .inspecting else { return nil }
        if pushOnly { return .push }
        guard r.info.dirty else { return .clean(commit: false) }
        switch r.dirtyAction {
        case .skip: return nil
        case .asIs: return .asIs
        case .commit: return .clean(commit: true)
        }
    }

    var runnable: Int { repos.filter { job(for: $0) != nil }.count }

    func run() {
        let jobs = repos.compactMap { r in job(for: r).map { (r.id, $0) } }
        if jobs.contains(where: { if case .clean = $0.1 { true } else { false } }) {
            guard identity.isSet else { alert("Git identity missing", "Set your name and email with Edit Identity."); return }
            guard requireNAS() else { return }
        }
        let id = identity, auto = autoPush
        busy = true
        Task {
            for (repo, job) in jobs { await process(repo, job, id, auto) }
            busy = false
        }
    }

    private func process(_ repo: String, _ job: Job, _ id: Identity, _ auto: Bool) async {
        let engine = engine
        append("\n===== \(repo) =====\n")
        update(repo) { $0.verified = nil }
        do {
            switch job {
            case .push: break
            case .asIs:
                update(repo) { $0.status = .working("Checking remote") }
                try await engine.checkRemoteNotAhead(repo)
            case .clean(let commit):
                update(repo) { $0.status = .working("Checking remote") }
                try await engine.checkRemoteNotAhead(repo)
                if commit { update(repo) { $0.status = .working("Committing") }; try await engine.commitAll(repo) }
                update(repo) { $0.status = .working("Backing up") }
                try await engine.backup(repo)
                update(repo) { $0.status = .working("Rewriting history") }
                try await engine.rewrite(repo, as: id)
                try await verify(repo, id)
            }
            let info = try await engine.inspect(repo)
            update(repo) { $0.info = info; $0.includeOverride = included($0) }
            guard !info.origin.isEmpty else { update(repo) { $0.status = .done("Done locally (no origin)") }; return }
            if !auto, !alert("Force-push \((repo as NSString).lastPathComponent)?",
                             "This overwrites branches and tags on \(redact(info.origin)).", confirm: "Force-Push") {
                update(repo) { $0.status = .skipped("Push skipped") }
                return
            }
            try await push(repo)
        } catch {
            append("ERROR: \(message(error))\n")
            update(repo) { $0.status = .error(message(error)) }
        }
    }

    private func verify(_ repo: String, _ id: Identity) async throws {
        let h = try await engine.history(repo)
        let sole = h.authors.allSatisfy { $0 == id.line }
        let text = "\(h.coauthors) Co-Authored-By trailers remain · " + (sole ? "sole author: \(id.line)" : "authors: \(h.authors.joined(separator: ", "))")
        append(text + "\n")
        update(repo) { $0.verified = text; $0.verifiedOK = h.coauthors == 0 && sole }
        guard h.coauthors == 0 && sole else { throw Failure("Verification failed. Nothing was pushed.") }
    }

    private func push(_ repo: String) async throws {
        update(repo) { $0.status = .working("Pushing") }
        let result = try await engine.push(repo)
        update(repo) {
            $0.status = switch result {
            case .ok: .done("Pushed")
            case .tooLarge: .tooLarge
            case .protected: .protected
            case .failed(let m): .failed(m)
            }
        }
    }

    func retryFailed() {
        let ids = repos.filter(\.pushFailed).map(\.id)
        busy = true
        Task {
            for id in ids {
                do { try await push(id) } catch { update(id) { $0.status = .failed(message(error)) } }
            }
            busy = false
        }
    }

    func stripAndRetry(_ repo: String) {
        guard requireNAS() else { return }
        busy = true
        Task {
            do {
                update(repo) { $0.status = .working("Backing up") }
                try await engine.backup(repo)
                update(repo) { $0.status = .working("Stripping files over 95 MB") }
                try await engine.stripBigFiles(repo)
                await inspect(repo)
                try await push(repo)
            } catch { update(repo) { $0.status = .failed(message(error)) } }
            busy = false
        }
    }
}

struct IdentityEditor: View {
    @EnvironmentObject var model: Model
    @Binding var shown: Bool
    @State var draft: Identity
    var body: some View {
        Form {
            TextField("Name", text: $draft.name)
            TextField("Email", text: $draft.email)
            Button("Save Globally") {
                Task {
                    do { try await Engine.save(draft); shown = false; model.refresh() }
                    catch { model.alert("Could not save", "\(error)") }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!draft.isSet)
        }
        .padding().frame(width: 340)
    }
}

struct ScanSheet: View {
    @EnvironmentObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.candidates.isEmpty ? "Nothing to clean" : "\(model.candidates.count) repositories need cleaning").font(.title2.bold())
            if model.candidates.isEmpty {
                Text("Every repository in that folder is already clean, already in the list, or has none of your commits.").foregroundStyle(.secondary)
                Spacer()
            } else {
                List($model.candidates) { $c in
                    Toggle(isOn: $c.pick) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(c.name).font(.headline)
                            Text(c.id).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Badge(text: "\(c.info.coauthorCommits) co-authored commits, \(c.info.authors.count) author(s)", symbol: "pencil", color: .blue)
                                if c.info.latestBackup != nil { Badge(text: "Has NAS backup", symbol: "externaldrive", color: .orange) }
                                if c.info.dirty { Badge(text: "Uncommitted changes", symbol: "exclamationmark.triangle", color: .yellow) }
                            }
                        }
                    }.padding(.vertical, 3)
                }
            }
            HStack {
                if !model.candidates.isEmpty {
                    let all = model.candidates.allSatisfy(\.pick)
                    Button(all ? "Select None" : "Select All") { for i in model.candidates.indices { model.candidates[i].pick = !all } }
                }
                Spacer()
                Button("Cancel") { model.showScan = false }.keyboardShortcut(.cancelAction)
                if !model.candidates.isEmpty {
                    Button("Add \(model.candidates.filter(\.pick).count)") { model.addCandidates() }
                        .keyboardShortcut(.defaultAction).disabled(!model.candidates.contains(where: \.pick))
                }
            }
        }
        .padding().frame(width: 620, height: 460)
    }
}

struct Badge: View {
    let text: String, symbol: String, color: Color
    var body: some View {
        Label(text, systemImage: symbol).font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
    }
}

struct Row: View {
    @EnvironmentObject var model: Model
    @Binding var repo: Repo
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Include \(repo.name)", isOn: Binding(get: { model.included(repo) }, set: { repo.includeOverride = $0 }))
                .labelsHidden().disabled(model.busy)
            VStack(alignment: .leading, spacing: 5) {
                Text(repo.name).font(.headline)
                Text(repo.info.origin.isEmpty ? "No origin remote" : redact(repo.info.origin))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Text(repo.id).font(.caption).foregroundStyle(.secondary)
                HStack {
                    if repo.status != .inspecting, repo.verified == nil {
                        if repo.info.isClean(model.identity) { Badge(text: "Already Clean", symbol: "checkmark.seal", color: .green) }
                        else { Badge(text: "\(repo.info.coauthorCommits) co-authored commits, \(repo.info.authors.count) author(s)", symbol: "pencil", color: .blue) }
                    }
                    if let b = repo.info.latestBackup { Badge(text: "NAS backup: \(stamp(b))", symbol: "externaldrive", color: .orange) }
                    if repo.info.dirty { Badge(text: "Uncommitted changes", symbol: "exclamationmark.triangle", color: .yellow) }
                }
                if let v = repo.verified { Badge(text: v, symbol: repo.verifiedOK ? "checkmark.circle" : "xmark.octagon", color: repo.verifiedOK ? .green : .red) }
                if repo.info.dirty && !model.pushOnly {
                    Picker("Uncommitted changes:", selection: $repo.dirtyAction) {
                        ForEach(DirtyAction.allCases) { Text($0.rawValue).tag($0) }
                    }.frame(maxWidth: 400).disabled(model.busy)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) { status }
            Button { model.repos.removeAll { $0.id == repo.id } } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).disabled(model.busy).accessibilityLabel("Remove \(repo.name)").help("Remove from list")
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder var status: some View {
        switch repo.status {
        case .inspecting: ProgressView().controlSize(.small)
        case .ready: Text("Ready").foregroundStyle(.secondary)
        case .working(let s): HStack { ProgressView().controlSize(.small); Text(s) }
        case .done(let s): Label(s, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped(let s): Text(s).foregroundStyle(.secondary)
        case .tooLarge:
            Label("File exceeds GitHub's size limit", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            Button("Strip Files >95MB & Retry") { model.stripAndRetry(repo.id) }.disabled(model.busy)
        case .protected:
            Label("Protected branch", systemImage: "lock.fill").foregroundStyle(.red)
            if let url = webURL(repo.info.origin) { Link("Open branch settings", destination: url.appendingPathComponent("settings/branches")) }
        case .failed(let m), .error(let m):
            Label(m, systemImage: "xmark.octagon.fill").foregroundStyle(.red).frame(maxWidth: 260, alignment: .trailing).textSelection(.enabled)
        }
    }

    func stamp(_ name: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss"
        guard let d = f.date(from: String(name.dropFirst("backup-".count).prefix(14))) else { return name }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

struct ContentView: View {
    @EnvironmentObject var model: Model
    @State private var editing = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "person.crop.circle").font(.title)
                VStack(alignment: .leading) {
                    Text(model.identity.name.isEmpty ? "No name set" : model.identity.name).font(.title3.bold())
                    Text(model.identity.email.isEmpty ? "No email set" : model.identity.email).foregroundStyle(.secondary)
                }
                Button("Edit Identity") { editing = true }.disabled(model.busy)
                    .popover(isPresented: $editing) { IdentityEditor(shown: $editing, draft: model.identity).environmentObject(model) }
                Spacer()
                Toggle("Auto-Push Mode", isOn: $model.autoPush).disabled(model.busy)
                    .help("Force-push without asking for each repository")
                Toggle("Push-Only Mode", isOn: $model.pushOnly).disabled(model.busy)
                    .help("Skip backup and history rewrite")
                Button("Run (\(model.runnable))") { model.run() }
                    .buttonStyle(.borderedProminent).disabled(model.busy || model.runnable == 0)
            }.padding()
            Divider()
            let failed = model.repos.filter(\.pushFailed)
            if !failed.isEmpty && !model.busy {
                HStack {
                    Label("Failed Pushes: \(failed.map(\.name).joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                    Spacer()
                    Button("Retry Failed Pushes") { model.retryFailed() }
                }.padding(10).background(Color.red.opacity(0.15))
            }
            if model.repos.isEmpty {
                ContentUnavailableView {
                    Label("No Repositories", systemImage: "folder.badge.plus")
                } description: { Text("Drop folders here or use Add Repositories.") }
                actions: {
                    Button("Add Repositories...") { model.choose() }
                    Button("Scan Folder...") { model.scan() }.disabled(model.scanning != nil)
                }
                .frame(maxHeight: .infinity)
            } else {
                List($model.repos) { $repo in Row(repo: $repo) }
            }
            Divider()
            HStack {
                Button { model.showConsole.toggle() } label: {
                    Label("Console", systemImage: model.showConsole ? "chevron.down" : "chevron.right")
                }.buttonStyle(.borderless)
                Spacer()
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.log, forType: .string)
                }.disabled(model.log.isEmpty)
            }.padding(8)
            if model.showConsole {
                ScrollView {
                    Text(String(model.log.suffix(20_000))).font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(8)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: 180).background(Color(nsColor: .textBackgroundColor))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            if model.busy { return false }
            model.add(urls); return true
        }
        .sheet(isPresented: $model.showScan) { ScanSheet().environmentObject(model) }
        .toolbar {
            if let s = model.scanning {
                HStack { ProgressView().controlSize(.small); Text(s).foregroundStyle(.secondary) }
            }
            Button { model.scan() } label: { Label("Scan Folder...", systemImage: "magnifyingglass") }
                .labelStyle(.titleAndIcon).disabled(model.busy || model.scanning != nil).keyboardShortcut("f", modifiers: [.command, .shift])
            Button { model.choose() } label: { Label("Add Repositories...", systemImage: "plus") }
                .labelStyle(.titleAndIcon).disabled(model.busy).keyboardShortcut("o")
            Button { model.refresh() } label: { Label("Re-check", systemImage: "arrow.clockwise") }.disabled(model.busy)
        }
        .frame(minWidth: 820, minHeight: 560)
        .task { await model.loadIdentity() }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { !Model.shared.busy }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard Model.shared.busy else { return .terminateNow }
        Model.shared.alert("A job is running", "Quitting now could leave a repository half rewritten. Wait for it to finish.")
        return .terminateCancel
    }
}

struct RepoCleanerApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("RepoCleaner", id: "main") { ContentView().environmentObject(Model.shared) }
    }
}

@main enum Main {
    // Synchronous on purpose: an async main wraps the AppKit run loop and stalls MainActor work.
    static func main() {
        guard CommandLine.arguments.contains("--selftest") else { RepoCleanerApp.main(); return }
        Task { await selfTest(); exit(0) }
        dispatchMain()
    }
}
