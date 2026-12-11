import FinderSync
import RepoZestCore
import SwiftUI

struct SettingsView: View {
    // `-settingsTab <n>` opens a tab, for screenshot checks.
    @State private var tab = UserDefaults.standard.integer(forKey: "settingsTab")

    var body: some View {
        TabView(selection: $tab) {
            Tab("Profiles", systemImage: "person.crop.circle", value: 0) { ProfilesSettings() }
            Tab("Backups", systemImage: "externaldrive", value: 1) { BackupSettings() }
            Tab("Cleaning", systemImage: "sparkles", value: 2) { CleaningSettings() }
            Tab("GitHub", systemImage: "link", value: 3) { GitHubSettings() }
            Tab("General", systemImage: "gearshape", value: 4) { GeneralSettings() }
        }
        .textSelection(.enabled)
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
                        Text(p.identity.isSet ? p.identity.email : String(localized: "No identity")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                Toggle("Sign cleaned commits with my Git signing key", isOn: $draft.signCommits)
                if !isDefault {
                    Button("Make Default") { model.defaultProfileID = original.id }
                }
            } footer: {
                Text("Setting the identity means new commits in those repositories carry it even when your global Git setting is different. Signing uses the GPG or SSH key in git config user.signingkey and signs only commits you both wrote and committed, so GitHub shows them as Verified again.")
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
        .onChange(of: original) { old, new in draft = draft.rebased(from: old, onto: new) }
    }

    private func chooseFolder() -> String? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.prompt = String(localized: "Use Folder")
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
                Toggle("Back up to a folder before each clean", isOn: $model.backupsEnabled)
            } footer: {
                Text(model.backupsEnabled
                     ? "Each backup is checked with git fsck and a commit count before history changes. Every clean also keeps an undo point inside the repository for 7 days, or longer while it has not been pushed (at most 180)."
                     : "Off: a clean keeps only an undo point inside the repository, for 7 days or longer while it has not been pushed (at most 180). If the folder itself is lost, so is the old history.")
            }
            Section {
                LabeledContent("Folder") {
                    Text(model.backupFolder.isEmpty ? String(localized: "Not chosen") : model.backupFolder)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                LabeledContent("Status") {
                    Label(problem ?? String(localized: "Ready"), systemImage: problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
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
                Text("Before rewriting a repository, RepoZest saves a dated copy here, skipping node_modules and Python virtual environments. An archive is a single .tar file, much faster over a network drive; open it in Finder to unpack it. File by file makes a folder you can browse, but copies slowly to a network drive when a repository has thousands of files.")
            }
            .disabled(!model.backupsEnabled)
            Section {
                Picker("Keep", selection: $model.keepBackups) {
                    Text("Every backup").tag(0)
                    ForEach([1, 3, 5, 10], id: \.self) { Text("Newest \($0) per repository").tag($0) }
                }
                BackupUsageView()
            } header: {
                Text("Space")
            } footer: {
                Text("Older backups are deleted only after a new one checks out.")
            }
            .disabled(!model.backupsEnabled || problem != nil)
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
                Toggle("Keep it clean as you commit", isOn: $model.hookAll)
                Toggle("Clean unpushed commits on a schedule", isOn: $model.autoCleanAll)
                if model.autoCleanAll && model.watchHours == 0 {
                    Text("Needs Check the list again turned on in General.").font(.callout).foregroundStyle(.orange)
                }
            } header: {
                Text("Every Repository")
            } footer: {
                Text("The defaults for every repository in your list, including ones you add later. A repository's own switch, in its Safety card, overrides them. Repositories with a commit hook of their own keep it, and RepoZest's hook isn't added there.")
            }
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
                Toggle("Use RepoZest's list of new AI tools", isOn: $model.useRemoteAI)
                if model.useRemoteAI {
                    ForEach(model.remoteAI, id: \.self) { Text($0.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))).font(.callout.monospaced()) }
                }
            } header: {
                Text("Published List")
            } footer: {
                Text("RepoZest checks its GitHub repository once a day for AI tools added since this version. Only exact bot addresses and GitHub [bot] names are used, and the preview shows every change before a clean.")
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

struct BackupUsageView: View {
    @Environment(AppModel.self) private var model
    @State private var usage: [BackupUsage]?
    @State private var busy = false

    var body: some View {
        if let usage {
            LabeledContent("Total") {
                Text(ByteCountFormatter.string(fromByteCount: usage.map(\.bytes).reduce(0, +), countStyle: .file))
            }
            ForEach(usage.prefix(12)) { u in
                LabeledContent(u.repo) {
                    Text("\(plural(u.count, "backup", "backups")), \(ByteCountFormatter.string(fromByteCount: u.bytes, countStyle: .file))")
                        .foregroundStyle(.secondary)
                }
            }
        }
        HStack {
            Spacer()
            Button(busy ? "Measuring…" : usage == nil ? "Measure Space Used" : "Measure Again") {
                busy = true
                Task { usage = await Engine.backupUsage(in: model.backupFolder); busy = false }
            }
            .disabled(busy || model.backupFolder.isEmpty)
        }
    }
}

struct GitHubSettings: View {
    @Environment(AppModel.self) private var model
    @State private var device: GitHub.DeviceCode?
    @State private var flow: Task<Void, Never>?
    @State private var token = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                if let login = model.githubLogin {
                    LabeledContent("Signed in as") { Text(login) }
                    LabeledContent("Token from") { Text(model.githubSource ?? "") }
                    HStack {
                        Spacer()
                        Button("Sign Out") { model.signOut() }
                            .help(model.githubSource == "GitHub CLI" ? "Forgets it in RepoZest. The GitHub CLI stays signed in, so it's used again at the next launch." : "Deletes the token from your Keychain")
                    }
                } else {
                    if let clientID = AppModel.githubClientID {
                        if let device {
                            LabeledContent("Your code") {
                                Text(device.userCode).font(.title.monospaced().weight(.semibold)).textSelection(.enabled)
                            }
                            Text("Copy the code, paste it on the GitHub page that opens, and approve RepoZest. This window signs you in on its own after that.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Waiting for GitHub…").foregroundStyle(.secondary)
                                Spacer()
                                Button("Cancel") { flow?.cancel(); self.device = nil }
                                Button("Copy Code and Open GitHub") {
                                    copyText(device.userCode)
                                    NSWorkspace.shared.open(device.verificationUri)
                                }
                                .keyboardShortcut(.defaultAction)
                            }
                        } else {
                            HStack {
                                Text(error == nil && flow != nil && device == nil ? "Asking GitHub for a code…" : "Sign in with your GitHub account in the browser.")
                                Spacer()
                                Button("Sign In with GitHub…") { startDevice(clientID) }
                                    .disabled(flow != nil)
                            }
                        }
                    }
                    SecureField("Personal access token", text: $token, prompt: Text("github_pat_… or ghp_…"))
                    if let error { Text(error).foregroundStyle(.red) }
                    HStack {
                        Link("Create a Token on GitHub", destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=RepoZest")!)
                        Spacer()
                        Button(busy ? "Checking…" : "Sign In") {
                            busy = true
                            Task { error = await model.signIn(token: token.trimmingCharacters(in: .whitespaces)); busy = false; if error == nil { token = "" } }
                        }
                        .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                    }
                }
            } header: {
                Text("Account")
            } footer: {
                Text("If the GitHub CLI is signed in (\("gh auth login")), RepoZest uses its sign-in. Otherwise, paste a token with the repo scope; it's kept in your Keychain. Signing in lets RepoZest show forks and visibility, clean your pull request descriptions, add your GitHub repositories, and turn branch protection off and back on around a push.")
            }
        }
        .formStyle(.grouped)
        .onDisappear { flow?.cancel() }
    }

    private func startDevice(_ clientID: String) {
        error = nil
        flow?.cancel()
        flow = Task {
            do {
                let code = try await GitHub.startDeviceFlow(clientID: clientID)
                // The code shows here first; the browser opens only when asked, so it never covers the code.
                device = code
                let t = try await GitHub.finishDeviceFlow(clientID: clientID, code)
                error = await model.signIn(token: t)
            } catch is CancellationError {
            } catch { self.error = model.message(error) }
            device = nil; flow = nil
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var notificationsDenied = false

    var body: some View {
        @Bindable var model = model
        let _ = model.cliRevision
        Form {
            Section {
                Toggle("Show RepoZest in the menu bar", isOn: $model.menuBar)
                Picker("Check the list again", selection: $model.watchHours) {
                    Text("Never").tag(0)
                    Text("Every hour").tag(1)
                    Text("Every 6 hours").tag(6)
                    Text("Every day").tag(24)
                }
                Toggle("Notify me when a run finishes or a repository needs cleaning again", isOn: $model.notificationsEnabled)
                if notificationsDenied && model.notificationsEnabled {
                    HStack {
                        Text("Notifications are off for RepoZest")
                        Spacer()
                        Button("Open System Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings")!)
                        }
                    }
                }
            } header: {
                Text("Watching")
            } footer: {
                Text("With the menu bar on, RepoZest keeps running after you close its window and re-reads your repositories on this Mac on schedule. Nothing is pushed on its own, and only repositories set to clean unpushed commits on a schedule are cleaned.")
            }
            Section {
                LabeledContent("Finder badges") {
                    Text(FIFinderSyncController.isExtensionEnabled ? "On" : "Off").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Manage in System Settings…") { FIFinderSyncController.showExtensionManagementInterface() }
                }
            } footer: {
                Text("A badge on a repository's folder in Finder shows it needs cleaning. Turn on RepoZest under Login Items & Extensions > Finder.")
            }
            Section {
                LabeledContent("Command-line tool") {
                    Text(model.cliInstalled ? "~/.local/bin/repozest" : "Not installed").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if model.cliInstalled { Button("Remove") { model.removeCLI() } }
                    else { Button("Install") { model.installCLI() }.disabled(AppModel.cliSource == nil) }
                }
            } footer: {
                Text("repozest status, preview, clean, undo, secrets, hook, and share use the same engine and profiles as this app. Run \("repozest --help").")
            }
            Section {
                Toggle("Check for updates automatically", isOn: $model.autoUpdate)
                HStack {
                    Text("Version \(AppModel.version)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { Task { await model.checkForUpdates(userInitiated: true) } }
                }
            } header: {
                Text("Updates")
            }
            Section {
                Text("In Finder, select repository folders and choose Services > Clean with RepoZest. If it's missing, turn it on in System Settings > Keyboard > Keyboard Shortcuts > Services.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Finder")
            }
        }
        .formStyle(.grouped)
        .task { notificationsDenied = await AppModel.notificationsDenied() }
    }
}
