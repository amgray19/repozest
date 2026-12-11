import AppKit
import RepoZestCore
import SwiftUI

@main
struct RepoZestApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("RepoZest", id: "main") {
            ContentView().environment(model)
        }
        .defaultSize(width: 1280, height: 780)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView().environment(model).brandWindow()
        }

        Window("About RepoZest", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)

        Window("RepoZest Help", id: "help") {
            HelpView().brandWindow()
        }
        .defaultSize(width: 960, height: 680)

        MenuBarExtra("RepoZest", systemImage: "sparkles", isInserted: $model.menuBar) {
            MenuBarContent().environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Folders dropped on the Dock icon, or passed to `open -a RepoZest`.
    func application(_ app: NSApplication, open urls: [URL]) { AppModel.shared.add(urls) }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { !AppModel.shared.running && !AppModel.shared.menuBar }

    func applicationDidFinishLaunching(_ notification: Notification) {
        URLCache.shared.removeAllCachedResponses()   // earlier versions cached GitHub requests, token included
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    /// Finder's Services menu: "Clean with RepoZest" on selected folders.
    @objc func cleanFolders(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        AppModel.shared.openMain?()
        NSApp.activate()
        AppModel.shared.add(urls)
    }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.running else { return .terminateNow }
        AppModel.shared.alert(String(localized: "A run is in progress"),
                              String(localized: "Quitting now could leave a repository half rewritten. Choose Stop, wait for the current repository to finish, then quit."))
        return .terminateCancel
    }
}

struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Repositories…") { model.choose() }
                .keyboardShortcut("o").disabled(model.running)
            Button("Scan Folder…") { model.scan() }
                .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model.running || model.scanning != nil)
            Button("Add from GitHub…") { model.showGitHubRepos = true }
                .keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model.running || model.githubLogin == nil)
        }
        CommandGroup(after: .sidebar) {
            Button(model.showConsole ? "Hide Console" : "Show Console") { model.showConsole.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .option])
        }
        CommandMenu("Repository") {
            if model.running {
                Button("Stop After This Repository") { model.stop() }.keyboardShortcut(".").disabled(model.stopRequested || model.total == 0)
            } else {
                Button("Run") { model.run() }.keyboardShortcut("r").disabled(model.runnable == 0)
            }
            Button("Retry Failed Pushes") { model.retryFailed() }.disabled(model.running || model.failed.isEmpty)
            Button("Last Run Results…") { model.showResults = true }
                .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model.lastRun.isEmpty || model.running)
            Button("Export Run Report…") { model.exportReport() }.disabled(model.lastRun.isEmpty || model.running)
            Button("Check All Again") { model.refreshAll() }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.running || model.repos.isEmpty)
            Divider()
            Button("Show in Finder") { if let id = model.selection { model.reveal(id) } }
                .keyboardShortcut("r", modifiers: [.command, .option]).disabled(model.selection == nil)
            Button("Open Remote in Browser") { if let id = model.selection { model.openRemote(id) } }
                .disabled(model.repo(model.selection).flatMap { webURL($0.info.origin) } == nil)
            Button("Preview Changes…") { model.showPreview = model.selection }
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(model.selection == nil)
            Button("Undo Last Clean…") { if let id = model.selection { model.undo(id) } }
                .disabled(model.repo(model.selection)?.liveUndoDate == nil || model.running)
            Button("Remove from List") { if let id = model.selection { model.remove(id) } }
                .keyboardShortcut(.delete, modifiers: [.command, .option]).disabled(model.selection == nil || model.running)
            Divider()
            Button("Find My Other Addresses…") { model.showAddresses = true }.disabled(model.repos.isEmpty)
            Toggle("Keep Every Repository Clean as You Commit", isOn: Bindable(model).hookAll)
            Divider()
            Button("Setup Check…") { Task { await model.checkSetup(); model.showSetup = true } }
        }
        CommandGroup(replacing: .help) {
            Button("RepoZest Help") { openWindow(id: "help") }.keyboardShortcut("?")
            Button("Export Diagnostics…") { model.exportDiagnostics() }
        }
        CommandGroup(replacing: .appInfo) {
            Button("About RepoZest") { openWindow(id: "about") }
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await model.checkForUpdates(userInitiated: true) } }
        }
    }
}
