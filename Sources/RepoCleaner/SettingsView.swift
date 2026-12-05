import RepoCleanerCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "person.crop.circle") { GeneralSettings() }
            Tab("Backups", systemImage: "externaldrive") { BackupSettings() }
            Tab("Cleaning", systemImage: "sparkles") { CleaningSettings() }
        }
        .frame(width: 580)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var draft = Identity()
    @State private var error: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("Name", text: $draft.name)
                TextField("Email", text: $draft.email)
                HStack {
                    if let error { Text(error).foregroundStyle(.red) }
                    Spacer()
                    Button("Save to Git") {
                        Task { do { try await model.saveIdentity(draft); error = nil } catch { self.error = model.message(error) } }
                    }
                    .disabled(!draft.isSet || draft == model.identity)
                }
            } header: {
                Text("Your Git Identity")
            } footer: {
                Text("Saved to your global Git config. Cleaned commits carry this name and email.")
            }
            Section {
                StringListEditor(items: $model.aliases, placeholder: "old-address@example.com")
            } header: {
                Text("Your Other Email Addresses")
            } footer: {
                Text("Commits from these addresses are credited to you too. Everyone else keeps their credit.")
            }
        }
        .formStyle(.grouped)
        .onAppear { draft = model.identity }
        .onChange(of: model.identity) { _, new in draft = new }
    }
}

struct BackupSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let problem = model.engine.backupProblem
        Form {
            Section {
                LabeledContent("Folder") {
                    Text(model.backupFolder.isEmpty ? "Not chosen" : model.backupFolder)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                LabeledContent("Status") {
                    Label(problem ?? "Ready", systemImage: problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(problem == nil ? Color.green : Color.orange)
                }
                HStack {
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: model.backupFolder)) }
                        .disabled(model.backupFolder.isEmpty || problem != nil)
                    Button("Choose Folder…") { model.chooseBackupFolder() }
                }
            } footer: {
                Text("Before rewriting a repository, RepoCleaner copies it to a dated folder here. node_modules and Python virtual environments are skipped.")
            }
        }
        .formStyle(.grouped)
    }
}

struct CleaningSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                ForEach(Rules.builtInAI.map { $0.label }, id: \.self) { label in
                    LabeledContent(label) { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                }
            } header: {
                Text("AI Tools Recognized")
            } footer: {
                Text("Matched by each tool's bot address, never by a person's name.")
            }
            Section {
                StringListEditor(items: $model.extraAI, placeholder: "bot@example.com")
            } header: {
                Text("Also Treat as AI")
            } footer: {
                Text("Any author or co-author containing this text, case ignored, is treated as an AI tool.")
            }
            Section {
                Toggle("Include hidden folders when scanning", isOn: $model.scanHidden)
            } header: {
                Text("Scanning")
            } footer: {
                Text("Finds repositories like ~/.claude. Caches, tool installs, and repositories with none of your commits are always left out.")
            }
        }
        .formStyle(.grouped)
    }
}

struct StringListEditor: View {
    @Binding var items: [String]
    let placeholder: String
    @State private var entry = ""

    var body: some View {
        ForEach(items, id: \.self) { item in
            HStack {
                Text(item)
                Spacer()
                Button { items.removeAll { $0 == item } } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless).accessibilityLabel("Remove \(item)")
            }
        }
        HStack {
            TextField("Add", text: $entry, prompt: Text(placeholder)).labelsHidden().onSubmit(add)
            Button("Add", action: add).disabled(trimmed.isEmpty)
        }
    }

    private var trimmed: String { entry.trimmingCharacters(in: .whitespaces) }
    private func add() {
        guard !trimmed.isEmpty, !items.contains(trimmed) else { return }
        items.append(trimmed)
        entry = ""
    }
}
