import RepoCleanerCore
import SwiftUI

struct ScanSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.candidates.isEmpty ? "Nothing to Clean" : "\(plural(model.candidates.count, "Repository Needs", "Repositories Need")) Cleaning")
                    .font(.title2.weight(.bold))
                Text(model.candidates.isEmpty
                     ? "Every repository in that folder is already clean, already in your list, or has none of your commits."
                     : "Choose which to add. Repositories shared with other people start unticked, and ones with none of your commits were left out.")
                    .foregroundStyle(.secondary)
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
                                if c.info.latestBackup != nil { Pill(text: "Backed up before", color: .orange) }
                            }
                            Text(c.id).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Text("\(plural(c.info.analysis.trailers, "AI trailer", "AI trailers")), \(plural(c.info.analysis.toClaim, "commit", "commits")) to claim")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 3)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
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
                Text("RepoCleaner works with tools already on your Mac. Here's what it found.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(model.setupItems) { item in
                    HStack(spacing: 12) {
                        Image(systemName: item.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.title2).foregroundStyle(item.ok ? Color.green : Color.orange)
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
