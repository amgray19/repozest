import RepoCleanerCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Profiles", systemImage: "person.crop.circle") { ProfilesSettings() }
            Tab("Backups", systemImage: "externaldrive") { BackupSettings() }
            Tab("Cleaning", systemImage: "sparkles") { CleaningSettings() }
        }
        .frame(width: 720)
    }
}

struct ProfilesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selected: Profile.ID?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(model.profiles, selection: $selected) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(p.label).font(.headline)
                            if p.id == model.defaultProfile.id { Text("Default").font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(p.identity.isSet ? p.identity.email : "No identity").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(p.id)
                    .padding(.vertical, 2)
                }
                Divider()
                HStack(spacing: 0) {
                    Button { selected = model.addProfile() } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                        .accessibilityLabel("Add Profile")
                    Button { if let s = selected { model.deleteProfile(s); selected = model.profiles.first?.id } } label: {
                        Image(systemName: "minus").frame(width: 24, height: 20)
                    }
                    .accessibilityLabel("Delete Profile")
                    .disabled(model.profiles.count < 2 || selected == nil)
                    Spacer()
                }
                .buttonStyle(.borderless).padding(6)
            }
            .frame(width: 210)
            Divider()
            if let p = model.profiles.first(where: { $0.id == selected }) {
                ProfileEditor(original: p).id(p.id)
            } else {
                ContentUnavailableView("Select a Profile", systemImage: "person.crop.circle")
            }
        }
        .frame(height: 520)
        .onAppear { selected = selected ?? model.defaultProfile.id }
    }
}

struct ProfileEditor: View {
    @Environment(AppModel.self) private var model
    let original: Profile
    @State private var draft: Profile
    @State private var error: String?

    init(original: Profile) {
        self.original = original
        _draft = State(initialValue: original)
    }

    var body: some View {
        let isDefault = original.id == model.defaultProfile.id
        Form {
            Section {
                TextField("Label", text: $draft.label, prompt: Text("Personal, Work, Client…"))
                TextField("Name", text: $draft.identity.name)
                TextField("Email", text: $draft.identity.email)
            } header: {
                Text("Identity")
            } footer: {
                Text(isDefault
                     ? "The default profile, used outside every profile's folders. Saving also sets your global Git name and email."
                     : "Cleaned commits in this profile's folders carry this name and email.")
            }
            Section {
                StringListEditor(items: $draft.aliases, placeholder: "old-address@example.com")
            } header: {
                Text("Other Email Addresses")
            } footer: {
                Text("Commits from these addresses become this identity. Other profiles' addresses are left alone.")
            }
            Section {
                ForEach(draft.folders, id: \.self) { folder in
                    HStack {
                        Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { draft.folders.removeAll { $0 == folder } } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(folder)")
                    }
                }
                Button("Add Folder…") { if let f = chooseFolder() , !draft.folders.contains(f) { draft.folders.append(f) } }
            } header: {
                Text("Folders")
            } footer: {
                Text("Repositories inside these folders use this profile. The closest folder wins, and you can pick a profile for any one repository.")
            }
            Section {
                Toggle("Set this identity in each repository it cleans", isOn: $draft.setRepoEmail)
                if !isDefault {
                    Button("Make Default") { model.defaultProfileID = original.id }
                }
            } footer: {
                Text("With the switch on, new commits in those repositories carry this identity even when your global Git setting is different.")
            }
            HStack {
                if let error { Text(error).foregroundStyle(.red) }
                Spacer()
                Button("Revert") { draft = original }.disabled(draft == original)
                Button("Save") {
                    Task { do { try await model.saveProfile(draft); error = nil } catch { self.error = model.message(error) } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft == original || draft.label.trimmingCharacters(in: .whitespaces).isEmpty
                          || (!draft.identity.email.isEmpty && !Rules.isAddress(draft.identity.email)))
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.prompt = "Use Folder"
        return p.runModal() == .OK ? p.url?.path : nil
    }
}

struct BackupSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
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
                Picker("Method", selection: $model.backupMode) {
                    Text("One archive file (fastest)").tag(BackupMode.archive)
                    Text("File by file (browsable in Finder)").tag(BackupMode.files)
                }
                HStack {
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: model.backupFolder)) }
                        .disabled(model.backupFolder.isEmpty || problem != nil)
                    Button("Choose Folder…") { model.chooseBackupFolder() }
                }
            } footer: {
                Text("Before rewriting a repository, RepoCleaner saves a dated copy here, skipping node_modules and Python virtual environments. An archive is a single .tar file, much faster over a network drive; open it in Finder to unpack it. File by file makes a folder you can browse, but copies slowly to a network drive when a repository has thousands of files.")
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
