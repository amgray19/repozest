import RepoZestCore
import SwiftUI

/// The menu bar menu: what needs cleaning, and a way back to the window.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let needing = model.needingClean
        Text(needing.isEmpty ? "Everything is clean" : "\(plural(needing.count, "repository needs cleaning", "repositories need cleaning"))")
        ForEach(needing.prefix(10)) { r in
            Button(r.name) { open(); model.selection = r.id }
        }
        if needing.count > 10 { Text("and \(needing.count - 10) more") }
        Divider()
        if let last = model.lastWatch { Text("Checked \(last.formatted(date: .omitted, time: .shortened))") }
        Button("Check Now") { Task { await model.watchOnce() } }.disabled(model.running)
        Button("Open RepoZest") { open() }
        Divider()
        Button("Quit RepoZest") { NSApp.terminate(nil) }
    }

    private func open() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
