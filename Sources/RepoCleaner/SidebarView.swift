import RepoCleanerCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        // The list stops at the footer instead of scrolling underneath it, so neither is ever see-through.
        VStack(spacing: 0) {
            if !model.failed.isEmpty && !model.running { FailureBanner().padding(.top, 6) }
            repoList
            Divider()
            IdentityFooter().background(Color.footer)
        }
    }

    private var repoList: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            if !model.repos.isEmpty {
                Section("Repositories") {
                    ForEach(model.repos) { repo in
                        RepoRow(repo: repo).tag(repo.id as Repo.ID?)
                    }
                }
            }
        }
        .overlay {
            if model.repos.isEmpty {
                ContentUnavailableView("No Repositories", systemImage: "tray", description: Text("Drop repository folders here."))
            }
        }
    }
}

struct RepoRow: View {
    @Environment(AppModel.self) private var model
    let repo: Repo

    var body: some View {
        let style = repo.style(included: model.included(repo))
        HStack(spacing: 10) {
            Image(systemName: style.symbol)
                .font(.title3)
                .foregroundStyle(style.color)
                .frame(width: 24)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.rotate, isActive: repo.status.isWorking)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(repo.name).font(.headline).lineLimit(1)
                Text(style.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("Include \(repo.name) in the next run",
                   isOn: Binding(get: { model.included(repo) }, set: { model.setIncluded(repo.id, $0) }))
                .toggleStyle(.checkbox).labelsHidden().disabled(model.running)
                .help("Include in the next run")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Clean Now") { model.cleanNow(repo.id) }.disabled(model.running || model.cleanJob(for: repo) == nil)
            Button("Push Only") { model.pushNow(repo.id) }.disabled(model.running || repo.info.origin.isEmpty)
            Divider()
            Button("Show in Finder") { model.reveal(repo.id) }
            Button("Open Remote in Browser") { model.openRemote(repo.id) }.disabled(webURL(repo.info.origin) == nil)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(repo.id, forType: .string)
            }
            Divider()
            Button("Remove from List", role: .destructive) { model.remove(repo.id) }.disabled(model.running)
        }
    }
}

struct FailureBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let failed = model.failed
        VStack(alignment: .leading, spacing: 8) {
            Label(plural(failed.count, "Failed Push", "Failed Pushes"), systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.red)
            Text(failed.map(\.name).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Button { model.retryFailed() } label: { Text("Retry Failed Pushes").frame(maxWidth: .infinity) }
        }
        .padding(12)
        .background(.red.opacity(0.1), in: .rect(cornerRadius: 12))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

struct IdentityFooter: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var volumes = 0   // bumps when a drive mounts or unmounts, so backup status re-checks

    var body: some View {
        let id = model.identity
        let problem = model.engine.backupProblem
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(initials(id.name))
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.brand.gradient, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(id.isSet ? id.name : "No Git identity").font(.callout.weight(.semibold)).lineLimit(1)
                    Text(id.isSet ? id.email : "Cleaned commits need a name and email")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button { editing = true } label: { Image(systemName: "pencil.circle").font(.title2) }
                    .buttonStyle(.borderless)
                    .help("Edit Identity").accessibilityLabel("Edit Identity")
                    .disabled(model.running)
                    .popover(isPresented: $editing, arrowEdge: .trailing) {
                        IdentityEditor(draft: id) { editing = false }.environment(model)
                    }
            }
            HStack(spacing: 6) {
                Circle().fill(problem == nil ? Color.green : Color.orange).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(problem == nil ? (model.backupFolder as NSString).abbreviatingWithTildeInPath : "Backups unavailable")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(problem ?? model.backupFolder)
            .id(volumes)
        }
        .padding(14)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in volumes += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in volumes += 1 }
    }

    private func initials(_ name: String) -> String {
        let letters = name.split(separator: " ").compactMap(\.first).map(String.init)
        guard let first = letters.first else { return "?" }
        return (first + (letters.count > 1 ? letters.last! : "")).uppercased()
    }
}

struct IdentityEditor: View {
    @Environment(AppModel.self) private var model
    @State private var draft: Identity
    @State private var error: String?
    private let done: () -> Void

    init(draft: Identity, done: @escaping () -> Void) {
        _draft = State(initialValue: draft)
        self.done = done
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name)
                TextField("Email", text: $draft.email)
            } header: {
                Text("Git Identity")
            } footer: {
                Text(error ?? "Saved to your global Git config. Cleaned commits carry this name and email.")
                    .foregroundStyle(error == nil ? Color.secondary : Color.red)
            }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        do { try await model.saveIdentity(draft); done() } catch { self.error = model.message(error) }
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(!draft.isSet)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
    }
}
