import AppKit
import RepoZestCore
import SwiftUI
import UniformTypeIdentifiers

/// An address that looks like one of yours, found across the list.
struct AddressSuggestion: Identifiable, Equatable {
    let email: String, line: String, profile: Profile.ID
    var commits: Int
    var repos: [String]
    var pick = true
    /// A verified address on your signed-in GitHub account.
    var fromGitHub = false
    var id: String { "\(profile)-\(email.lowercased())" }
}

extension AppModel {
    /// One repository operation outside a run, with the same running guard and console framing.
    func solo(_ id: String, _ step: LocalizedStringResource, then: @escaping () -> Void = {}, _ work: @escaping (Engine) async throws -> Void) {
        guard !running else { return }
        let engine = engine(for: id)
        running = true
        Task {
            append("\n===== \((id as NSString).lastPathComponent): \(step.key) =====\n")
            update(id) { $0.status = .working(String(localized: step)) }
            do {
                try await work(engine)
                update(id) { $0.status = .inspecting }
                await inspect(id)
                then()
            } catch {
                append("ERROR: \(message(error))\n")
                update(id) { $0.status = .error(message(error)) }
            }
            running = false
        }
    }

    // MARK: Undo and restore

    func undo(_ id: String) {
        guard let r = repo(id), let date = r.liveUndoDate else { return }
        Task {
            let losses = (try? await engine(for: id).undoLosses(id)) ?? []
            let lost = losses.isEmpty ? "" : "\n\n" + String(localized: "Undo would lose work done since the clean: \(losses.map(\.line).joined(separator: "; ")).")
            guard alert(losses.isEmpty ? String(localized: "Undo the clean of \(r.name)?") : String(localized: "Undo the clean of \(r.name) and lose newer work?"),
                        String(localized: "Every branch and tag goes back to where it was on \(date.formatted(date: .abbreviated, time: .shortened)). This changes only this Mac: if the clean was pushed, the remote keeps the cleaned history until you push again.") + lost,
                        confirm: losses.isEmpty ? String(localized: "Undo Clean") : String(localized: "Undo Anyway"), destructive: !losses.isEmpty) else { return }
            runUndo(id, force: !losses.isEmpty)
        }
    }

    private func runUndo(_ id: String, force: Bool) {
        update(id) { $0.verification = nil }
        solo(id, "Undoing the last clean") { try await $0.undo(id, force: force) }
    }

    func restore(_ id: String, _ backup: BackupInfo) {
        guard let r = repo(id) else { return }
        let when = backup.date?.formatted(date: .abbreviated, time: .shortened) ?? backup.name
        guard alert(String(localized: "Replace \(r.name) with the backup from \(when)?"),
                    String(localized: "The current folder, including any uncommitted work, moves to the Trash, and the backup takes its place."),
                    confirm: String(localized: "Restore"), destructive: true) else { return }
        update(id) { $0.verification = nil }
        solo(id, "Restoring from backup") { try await $0.restore(id, from: backup) }
    }

    // MARK: Secrets and hook

    func scanSecrets(_ id: String) {
        guard !running, !secretsScanning.contains(id) else { return }
        let engine = engine(for: id)
        update(id) { $0.secrets = nil }
        secretsScanning.insert(id)
        Task {
            defer { secretsScanning.remove(id) }
            do {
                let found = try await engine.scanSecrets(id)
                update(id) { $0.secrets = found; $0.removeSecrets = Set(found.map(\.id)) }
                append("\((id as NSString).lastPathComponent): \(found.isEmpty ? "no secrets found" : plural(found.count, "possible secret", "possible secrets", english: true) + " found") in the history.\n")
            } catch { alert(String(localized: "Couldn't scan for secrets"), message(error)) }
        }
    }

    func setHook(_ id: String, on: Bool) {
        update(id) { $0.hookOverride = on }
        solo(id, on ? "Installing the commit hook" : "Removing the commit hook") { on ? try await $0.installHook(id) : try await $0.removeHook(id) }
    }

    /// Installs the hook where it is wanted and missing: this repository's choice, else the every-repository setting.
    /// Repositories with a hook of their own stay as they are.
    func applyHook(_ id: String) async {
        guard let r = repo(id), !r.notYours, r.status != .inspecting, r.hook == .none, r.hookOverride ?? hookAll else { return }
        do {
            try await engine(for: id).installHook(id)
            update(id) { $0.hook = .installed }
            append("\(r.name): commit hook installed.\n")
        } catch { append("\(r.name): commit hook not installed: \(message(error))\n") }
    }

    /// Turning the every-repository setting on installs the hook everywhere; turning it off removes it from
    /// repositories that were only following the setting.
    func applyHookAll(was: Bool) {
        guard hookAll != was, loaded else { return }
        Task {
            for r in repos {
                if hookAll { await applyHook(r.id) }
                else if r.hookOverride == nil, r.hook == .installed {
                    do { try await engine(for: r.id).removeHook(r.id); update(r.id) { $0.hook = .none } } catch {
                        append("\(r.name): commit hook not removed: \(message(error))\n")
                    }
                }
            }
        }
    }

    // MARK: Addresses that look like you

    var addressSuggestions: [AddressSuggestion] {
        var found: [String: AddressSuggestion] = [:]
        let account = githubEmails?.emails ?? []
        for r in repos where !r.notYours {
            let profile = profile(forPath: r.id)
            // Account addresses go only to the profile whose own address is on that account; unclaimed authors only.
            let linked = account.contains(profile.identity.email.lowercased())
            for a in r.info.analysis.authors where Rules.isAddress(a.email) {
                let theirs = linked && a.role == .kept && account.contains(a.email.lowercased())
                guard a.likelyYou || theirs else { continue }
                let key = "\(profile.id)-\(a.email.lowercased())"
                found[key, default: AddressSuggestion(email: a.email, line: a.line, profile: profile.id, commits: 0, repos: [])].commits += a.commits
                if theirs { found[key]?.fromGitHub = true }
                found[key]?.repos.append(r.name)
            }
        }
        return found.values.sorted { $0.commits > $1.commits }
    }

    func claimAll(_ picks: [AddressSuggestion]) {
        for p in picks where p.pick {
            guard let i = profiles.firstIndex(where: { $0.id == p.profile }), !profiles[i].aliases.contains(p.email) else { continue }
            profiles[i].aliases.append(p.email)
        }
        showAddresses = false
        refresh()
    }

    // MARK: Run report

    func exportReport() {
        guard !lastRun.isEmpty else { return }
        let panel = NSSavePanel()
        let day = Date().formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", locale: nil, timeZone: .current, calendar: .current))
        panel.nameFieldStringValue = String(localized: "RepoZest Run \(day).md")
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .commaSeparatedText]
        panel.message = String(localized: "Save as .md for a readable report, or .csv for a spreadsheet.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = url.pathExtension.lowercased() == "csv" ? RunReport.csv(lastRun, model: self) : RunReport.markdown(lastRun, model: self)
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { alert(String(localized: "Couldn't save the report"), error.localizedDescription) }
    }

    /// What collaborators run after a force-push, ready to paste into a message.
    var collaboratorNote: String {
        let pushed = lastRun.filter { if case .done(RepoStatus.pushed) = $0.status { true } else { false } }.map(\.name)
        let commands = """
            git fetch origin
            git reset --hard origin/<your branch>
        """
        guard !pushed.isEmpty else {
            return String(localized: """
            I rewrote the history of the repository to fix commit authors. If you have a clone, save any work you haven't pushed, then run:

            \(commands)

            Or delete your copy and clone it again.
            """)
        }
        return String(localized: """
        I rewrote the history of \(pushed.joined(separator: ", ")) to fix commit authors. If you have a clone, save any work you haven't pushed, then run:

        \(commands)

        Or delete your copy and clone it again.
        """)
    }
}

enum RunReport {
    static func outcome(_ s: RepoStatus) -> String {
        switch s {
        case .done(let m), .skipped(let m): m
        case .error(let m), .failed(let m): String(localized: "Stopped: \(m)")
        case .remoteAhead(.behind, _): String(localized: "Stopped: the remote has newer commits")
        case .remoteAhead(.alreadyRewritten, _): String(localized: "Stopped: the remote was already cleaned")
        case .remoteAhead(.diverged, _): String(localized: "Stopped: this copy and the remote both have new commits")
        case .tooLarge: String(localized: "Not pushed: file over 100 MB")
        case .protected: String(localized: "Not pushed: protected branch")
        case .auth: String(localized: "Not pushed: sign-in failed")
        case .working(let m): m
        case .ready, .inspecting: String(localized: "Not run")
        }
    }

    static func markdown(_ results: [RunResult], model: AppModel) -> String {
        var s = "# " + String(localized: "RepoZest run report") + "\n\n"
        s += String(localized: "\(Date().formatted(date: .long, time: .shortened)), \(plural(results.count, "repository", "repositories")).") + "\n\n"
        let columns = [String(localized: "Repository"), String(localized: "Outcome"), String(localized: "AI trailers removed"), String(localized: "AI footers removed"),
                       String(localized: "Commits credited to you"), String(localized: "Others kept"), String(localized: "Secrets removed"), String(localized: "Backup")]
        s += "| " + columns.joined(separator: " | ") + " |\n"
        s += "|---|---|---|---|---|---|---|---|\n"
        for r in results {
            let cleaned = r.verification != nil
            s += "| \(r.name) | \(outcome(r.status)) | \(cleaned ? "\(r.before.trailers)" : "0") | \(cleaned ? "\(r.before.footers)" : "0") | "
            s += "\(cleaned ? "\(r.before.toClaim)" : "0") | \(r.before.kept) | \(r.secretsRemoved) | \(r.backup ?? String(localized: "none")) |\n"
        }
        return s
    }

    static func csv(_ results: [RunResult], model: AppModel) -> String {
        func q(_ s: String) -> String { "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        var s = "repository,path,outcome,ai_trailers_removed,ai_footers_removed,commits_credited,others_kept,secrets_removed,backup,started,finished\n"
        for r in results {
            let cleaned = r.verification != nil
            s += [q(r.name), q(r.id), q(outcome(r.status)), cleaned ? "\(r.before.trailers)" : "0", cleaned ? "\(r.before.footers)" : "0",
                  cleaned ? "\(r.before.toClaim)" : "0", "\(r.before.kept)", "\(r.secretsRemoved)", q(r.backup ?? ""),
                  r.started.formatted(.iso8601), r.finished.formatted(.iso8601)].joined(separator: ",") + "\n"
        }
        return s
    }
}

extension AppModel {
    /// The saved console log plus app and macOS versions, for a problem report. The log is already masked.
    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "RepoZest Diagnostics.txt")
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let text = "RepoZest \(version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n\n" + diskLog.contents()
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { alert(String(localized: "Couldn't save the diagnostics"), error.localizedDescription) }
    }
}
