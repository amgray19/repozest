import RepoZestCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) var openSettings
    @Environment(\.openWindow) var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 400)
        } detail: {
            // A split inside the detail, not .inspector: the inspector kept the detail at full width and pushed the
            // sidebar half off the window.
            HStack(spacing: 0) {
                DetailView().frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.showConsole {
                    Divider()
                    ConsoleView().frame(width: 380).frame(maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("RepoZest")
        .navigationSubtitle(model.subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.choose() } label: { Label("Add Repositories", systemImage: "plus") }
                    .help("Add Repositories (⌘O)").disabled(model.running)
                Button { model.scan() } label: { Label("Scan Folder", systemImage: "magnifyingglass") }
                    .help("Scan a folder for repositories that need cleaning (⇧⌘F)")
                    .disabled(model.running || model.scanning != nil)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.running {
                    Button { model.stop() } label: { Label(model.stopRequested ? "Stopping" : "Stop", systemImage: "stop.fill") }
                        .labelStyle(.titleAndIcon).buttonStyle(.glassProminent).tint(.red).disabled(model.stopRequested || model.total == 0)
                        .help("Stop after the current repository finishes")
                } else {
                    Button { model.run() } label: {
                        Label(model.runnable > 0 ? "Run \(model.runnable)" : "Run", systemImage: "play.fill")
                    }
                    .labelStyle(.titleAndIcon).buttonStyle(.glassProminent).tint(.brand)
                    .disabled(model.runnable == 0).help("Run every included repository (⌘R)")
                }
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $model.autoPush) { Label("Auto-Push", systemImage: "bolt") }
                    .toggleStyle(.button).labelStyle(.titleAndIcon).disabled(model.running)
                    .help("Force-push each cleaned repository without asking first")
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $model.pushOnly) { Label("Push Only", systemImage: "arrow.up.circle") }
                    .toggleStyle(.button).labelStyle(.titleAndIcon).disabled(model.running)
                    .help("Skip backup and history rewrite; only force-push")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Button { model.showConsole.toggle() } label: { Label("Console", systemImage: "terminal") }
                    .labelStyle(.titleAndIcon)
                    .help(model.showConsole ? "Hide Console (⌥⌘L)" : "Show Console (⌥⌘L)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { openWindow(id: "help") } label: { Label("Help", systemImage: "questionmark.circle") }
                    .help("RepoZest Help (⌘?)")
            }
        }
        .sheet(isPresented: $model.showScan) { ScanSheet().presentationBackground { Backdrop() } }
        .sheet(isPresented: $model.showSetup) { SetupView().presentationBackground { Backdrop() } }
        .sheet(item: $model.pendingRun) { RunConfirmSheet(run: $0).presentationBackground { Backdrop() } }
        .sheet(isPresented: $model.showResults) { RunResultsSheet().presentationBackground { Backdrop() } }
        .sheet(item: Binding(get: { model.showPreview.map(PreviewID.init) }, set: { model.showPreview = $0?.id })) { PreviewSheet(id: $0.id).presentationBackground { Backdrop() } }
        .sheet(isPresented: $model.showAddresses) { AddressesSheet().presentationBackground { Backdrop() } }
        .sheet(isPresented: $model.showGitHubRepos) { GitHubReposSheet().presentationBackground { Backdrop() } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.running else { return false }
            model.add(urls)
            return true
        }
        .containerBackground(for: .window) { Backdrop() }
        // 900 fits scaled 1024-wide displays; extra toolbar buttons fall into the >> overflow. The open console needs its
        // own room on top: without it the sidebar and console slide off the two edges of a narrow window.
        .frame(minWidth: model.showConsole ? 1240 : 900, minHeight: 620)
        .onAppear {
            model.openMain = { [openWindow] in openWindow(id: "main") }
            // Getting Started opens by itself once, on the first launch.
            if !UserDefaults.standard.bool(forKey: "shownGettingStarted") {
                UserDefaults.standard.set(true, forKey: "shownGettingStarted")
                openWindow(id: "help")
            }
        }
        .task {
            await model.launch()
            #if DEBUG
            await debugPreview()
            #endif
        }
    }
}

#if DEBUG
extension ContentView {
    /// `-preview confirm|results|settings` opens that screen once repos are read, for screenshot checks of debug builds.
    func debugPreview() async {
        guard let which = UserDefaults.standard.string(forKey: "preview") else { return }
        try? await Task.sleep(for: .seconds(6))
        switch which {
        case "confirm": model.pendingRun = PendingRun(jobs: model.repos.map { (repo: $0.id, job: Job.clean(commit: false)) })
        case "results": model.debugResults()
        case "settings": openSettings()
        case "help": openWindow(id: "help")
        case "about": openWindow(id: "about")
        case "github": model.showGitHubRepos = true
        case "console": model.showConsole = true
        case "changes": model.showPreview = model.selection
        case "addresses": model.showAddresses = true
        case "run": model.start(PendingRun(jobs: model.repos.map { (repo: $0.id, job: Job.clean(commit: false)) }), push: true)
        default: break
        }
    }
}
#endif

struct PreviewID: Identifiable { let id: String }

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.repos.isEmpty {
            WelcomeView()
        } else if let repo = model.repo(model.selection) {
            RepoDetailView(repo: repo)
        } else {
            ContentUnavailableView("Select a Repository", systemImage: "sidebar.left",
                                   description: Text("Its history, backups, and run options appear here."))
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Clean Up Your Git History", systemImage: "sparkles")
        } description: {
            Text("Add repositories or scan a folder. Each repository is backed up first. Then commits from you and your AI tools are credited to you, AI co-author trailers are removed, and everyone else keeps their credit.")
        } actions: {
            Button { model.scan() } label: { Label("Scan Folder…", systemImage: "magnifyingglass") }
                .prominent().controlSize(.large)
            Button { model.choose() } label: { Label("Add Repositories…", systemImage: "plus") }
                .controlSize(.large)
        }
    }
}

struct ConsoleView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Console", systemImage: "terminal").font(.headline)
                Spacer()
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.fullLog(), forType: .string)
                }
                .disabled(!model.hasLog)
                Button("Clear") { model.clearLog() }.disabled(!model.hasLog || model.running)
            }
            .padding(12)
            Divider()
            ScrollView {
                Text(!model.hasLog ? String(localized: "Output from rsync, git-filter-repo, and git push appears here.") : model.logTail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(!model.hasLog ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .defaultScrollAnchor(.bottom)
        }
    }
}
