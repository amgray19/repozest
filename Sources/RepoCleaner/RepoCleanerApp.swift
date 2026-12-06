import AppKit
import RepoCleanerCore
import SwiftUI

@main
struct RepoCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("RepoCleaner", id: "main") {
            ContentView().environment(model)
        }
        .defaultSize(width: 1180, height: 780)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView().environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Folders dropped on the Dock icon, or passed to `open -a RepoCleaner`.
    func application(_ app: NSApplication, open urls: [URL]) { AppModel.shared.add(urls) }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { !AppModel.shared.running }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.running else { return .terminateNow }
        AppModel.shared.alert("A run is in progress",
                              "Quitting now could leave a repository half rewritten. Choose Stop, wait for the current repository to finish, then quit.")
        return .terminateCancel
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Repositories…") { model.choose() }
                .keyboardShortcut("o").disabled(model.running)
            Button("Scan Folder…") { model.scan() }
                .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model.running || model.scanning != nil)
        }
        CommandGroup(after: .sidebar) {
            Button(model.showConsole ? "Hide Console" : "Show Console") { model.showConsole.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .option])
        }
        CommandMenu("Repository") {
            if model.running {
                Button("Stop After This Repository") { model.stop() }.keyboardShortcut(".").disabled(model.stopRequested)
            } else {
                Button("Run") { model.run() }.keyboardShortcut("r").disabled(model.runnable == 0)
            }
            Button("Retry Failed Pushes") { model.retryFailed() }.disabled(model.running || model.failed.isEmpty)
            Button("Last Run Results…") { model.showResults = true }
                .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model.lastRun.isEmpty || model.running)
            Button("Check All Again") { model.refreshAll() }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.running || model.repos.isEmpty)
            Divider()
            Button("Show in Finder") { if let id = model.selection { model.reveal(id) } }
                .keyboardShortcut("r", modifiers: [.command, .option]).disabled(model.selection == nil)
            Button("Open Remote in Browser") { if let id = model.selection { model.openRemote(id) } }
                .disabled(model.repo(model.selection).flatMap { webURL($0.info.origin) } == nil)
            Button("Remove from List") { if let id = model.selection { model.remove(id) } }
                .keyboardShortcut(.delete).disabled(model.selection == nil || model.running)
            Divider()
            Button("Setup Check…") { Task { await model.checkSetup(); model.showSetup = true } }
        }
    }
}
