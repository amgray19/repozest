import RepoZestCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        // The list stops at the footer instead of scrolling underneath it, so neither is ever see-through.
        VStack(spacing: 0) {
            if !model.failed.isEmpty && !model.running { FailureBanner().padding(.top, 6) }
            if !model.repos.isEmpty { ListControls() }
            repoList
            Divider()
            IdentityFooter().background(Color.footer)
        }
    }

    private var repoList: some View {
        @Bindable var model = model
        let visible = model.visibleRepos
        return List(selection: $model.selection) {
            ForEach(visible) { repo in
                RepoRow(repo: repo).tag(repo.id as Repo.ID?)
            }
        }
        .searchable(text: $model.search, placement: .sidebar, prompt: "Search Repositories")
        .overlay {
            if model.repos.isEmpty {
                ContentUnavailableView("No Repositories", systemImage: "tray", description: Text("Drop repository folders here."))
            } else if visible.isEmpty {
                if model.search.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView {
                        Label("No Repositories Match", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("The current filter hides every repository.")
                    } actions: {
                        Button("Show All") { model.filter = .all }
                    }
                } else {
                    ContentUnavailableView.search(text: model.search)
                }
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
                .toggleStyle(.checkbox).labelsHidden().disabled(model.running || repo.notYours)
                .help("Include in the next run")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Clean Now") { model.cleanNow(repo.id) }.disabled(model.running || repo.notYours || model.cleanJob(for: repo) == nil)
            Button("Push Only") { model.pushNow(repo.id) }.disabled(model.running || repo.notYours || repo.info.origin.isEmpty)
            Divider()
            Button("Show in Finder") { model.reveal(repo.id) }
            Button("Open in Terminal") { model.openInTerminal(repo.id) }
            Button("Open Remote in Browser") { model.openRemote(repo.id) }.disabled(webURL(repo.info.origin) == nil)
            Button("Copy Path") { copyText(repo.id) }
            Button("Copy Status") { copyText("\(repo.name): \(style.title). \(style.detail)") }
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
                .font(.callout.weight(.semibold)).foregroundStyle(Color.dangerText)
            Text(failed.map(\.name).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            Button { model.retryFailed() } label: { Text("Retry Failed Pushes").frame(maxWidth: .infinity) }
        }
        .padding(12)
        .background(.red.opacity(0.1), in: .rect(cornerRadius: 12))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

/// Filter and sort for the repository list.
struct ListControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack {
            Picker(selection: $model.filter) {
                row(.all, String(localized: "All"))
                row(.needsCleaning, String(localized: "Needs Cleaning"))
                row(.problems, String(localized: "Needs You"))
                row(.done, String(localized: "Done"))
                row(.notYours, String(localized: "Not Yours"))
                row(.older, String(localized: "Older Copies"))
                if model.profiles.count > 1 {
                    Divider()
                    ForEach(model.profiles) { p in row(.profile(p.id), p.label) }
                }
            } label: { Text("Filter") }
            .labelsHidden().fixedSize()
            Spacer()
            Picker(selection: $model.sort) {
                ForEach(RepoSort.allCases) { Text($0.title).tag($0) }
            } label: { Image(systemName: "arrow.up.arrow.down") }
            .pickerStyle(.menu).fixedSize()
            .help("Sort")
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func row(_ f: RepoFilter, _ title: String) -> some View {
        Text("\(title) (\(model.count(f)))").tag(f)
    }
}

/// Who the selected repository's commits are credited to, and where backups go.
struct IdentityFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var volumes = 0   // bumps when a drive mounts or unmounts, so backup status re-checks

    var body: some View {
        let profile = model.selection.map { model.profile(forPath: $0) } ?? model.defaultProfile
        let id = profile.identity
        let problem = model.backupProblem
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(initials(id.name))
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.brand.gradient, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(id.isSet ? id.name : String(localized: "No Git identity")).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(id.isSet ? id.email : String(localized: "Cleaned commits need a name and email"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if model.profiles.count > 1 {
                        Text(profile.label).font(.caption2.weight(.semibold)).foregroundStyle(Color.brandText)
                    }
                }
                Spacer(minLength: 0)
                Button { openSettings() } label: { Label("Edit", systemImage: "pencil").labelStyle(.titleAndIcon) }
                    .buttonStyle(.bordered).controlSize(.small)
                    .help("Edit Profiles").accessibilityLabel("Edit Profiles")
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(!model.backupsEnabled ? Color.secondary : problem == nil ? Color.green : Color.orange)
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("Backup Location:").font(.caption.weight(.semibold))
                    Spacer()
                    Button(model.backupFolder.isEmpty ? "Select…" : "Change…") { model.chooseBackupFolder() }
                        .buttonStyle(.link).font(.caption).disabled(model.running)
                }
                // The whole path, wrapped across lines, so it is never cut off.
                Text(model.backupFolder.isEmpty ? String(localized: "None selected") : (model.backupFolder as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                if !model.backupsEnabled {
                    Text("Backups off, 7-day undo only").font(.caption).foregroundStyle(.secondary)
                } else if let problem, !model.backupFolder.isEmpty {
                    Text(problem).font(.caption).foregroundStyle(Color.warnText).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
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
