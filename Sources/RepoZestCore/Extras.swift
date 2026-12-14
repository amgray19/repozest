import Foundation

/// A key, token, or credentials file found in the history. `preview` is masked; the full value never leaves this struct.
public struct SecretFinding: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable { case file, token }
    public let kind: Kind
    public let label: String
    public let path: String
    public let preview: String
    let value: String?
    public var id: String { kind == .file ? "file:\(path)" : "token:\(path):\(preview):\(value?.hashValue ?? 0)" }
}

public enum HookState: Sendable, Equatable {
    case none, installed
    /// Another tool owns the hooks; RepoZest leaves them alone.
    case blocked(String)
}

extension Engine {
    // MARK: Secrets

    static let tokenPatterns: [(label: String, regex: NSRegularExpression)] = [
        (String(localized: "AWS access key"), #"\bAKIA[0-9A-Z]{16}\b"#),
        (String(localized: "GitHub token"), #"\bgh[pousr]_[A-Za-z0-9]{36,}\b"#),
        (String(localized: "GitHub token"), #"\bgithub_pat_[A-Za-z0-9_]{60,}\b"#),
        (String(localized: "Anthropic API key"), #"\bsk-ant-[A-Za-z0-9_\-]{20,}"#),
        (String(localized: "OpenAI API key"), #"\bsk-(?:proj-)?[A-Za-z0-9]{20,}[A-Za-z0-9_\-]*"#),
        (String(localized: "Stripe secret key"), #"\b[sr]k_live_[0-9A-Za-z]{20,}\b"#),
        (String(localized: "Slack token"), #"\bxox[baprs]-[A-Za-z0-9\-]{10,}"#),
        (String(localized: "Google API key"), #"\bAIza[0-9A-Za-z_\-]{35}\b"#),
        (String(localized: "Private key"), #"-----BEGIN ((?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY(?: BLOCK)?)-----(?:(?:(?!-----BEGIN \1-----)[\s\S])*?-----END \1-----)?"#),   // the whole block, so the body goes too; the body stops at the next BEGIN of the same kind (another kind, like a certificate, may sit inside), so a header with no END costs one pass, not a scan to the end of the file
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    /// What kind of secret a file is by its name alone, or nil.
    public static func secretFile(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        if name == ".env" || (name.hasPrefix(".env.") && !["example", "sample", "template", "dist", "defaults", "test"].contains(ext)) {
            return String(localized: "Environment file")
        }
        if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(name) { return String(localized: "SSH private key") }
        if ["pem", "key", "p12", "pfx", "keystore", "jks", "p8"].contains(ext) { return String(localized: "Key or certificate") }
        if ["credentials.json", ".netrc", ".pgpass", "google-services.json", "googleservice-info.plist"].contains(name)
            || (name.hasPrefix("client_secret") && ext == "json") || (name.contains("service-account") && ext == "json") {
            return String(localized: "Credentials file")
        }
        return nil
    }

    /// One replace-text line. A multi-line value (a PEM block) becomes a regex rule, since literal rules are single-line.
    static func replacementRule(_ value: String) -> String {
        guard value.contains(where: \.isNewline) else { return "\(value)==>***REMOVED***" }
        let pattern = value.unicodeScalars.map { c -> String in
            switch c {
            case "\n": return "\\n"
            case "\r": return "\\r"
            default: return c.isASCII && !(c.properties.isAlphabetic || ("0"..."9").contains(c)) ? "\\\(c)" : String(c)
            }
        }.joined()
        return "regex:\(pattern)==>***REMOVED***"
    }

    /// Raw `git cat-file --batch` output for one batch. The blocking read and waitUntilExit run on a GCD thread, never on
    /// the caller's executor: from an async context (main actor included) waitUntilExit could hang (2026-12-07, parallel tests).
    static func catFileBatch(_ repo: String, _ request: Data) async throws -> Data {
        try await catFile(repo, ["--batch"], request)
    }

    /// `git cat-file` with its output as bytes: `Tool.run` decodes text.
    private static func catFile(_ repo: String, _ args: [String], _ request: Data = Data()) async throws -> Data {
        let exe = try Tool.path("git")
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result {
                    let p = Process(), out = Pipe(), inp = Pipe()
                    p.executableURL = URL(fileURLWithPath: exe)
                    p.arguments = Tool.gitHardening + ["cat-file"] + args
                    p.currentDirectoryURL = URL(fileURLWithPath: repo)
                    p.environment = Tool.environment()
                    p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
                    try Tool.exclusive { try p.run() }
                    // Written from another thread: a large request would otherwise block while the output pipe fills.
                    // No SIGPIPE and a throwing write, as in Tool: a cat-file that exits early must not take the app with it.
                    #if !os(Windows)
                    _ = fcntl(inp.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                    #endif
                    DispatchQueue.global().async { try? inp.fileHandleForWriting.write(contentsOf: request); try? inp.fileHandleForWriting.close() }
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    guard p.terminationStatus == 0 else { throw Failure(String(localized: "git cat-file failed (exit \(String(p.terminationStatus)))")) }
                    return data
                })
            }
        }
    }

    static func mask(_ s: String) -> String { s.count <= 10 ? String(repeating: "•", count: s.count) : "\(s.prefix(6))…\(s.suffix(2))" }

    /// Credentials files and keys anywhere in the history in scope. Reads blobs up to 1 MB, skipping binary files.
    public func scanSecrets(_ repo: String) async throws -> [SecretFinding] {
        var findings: [SecretFinding] = []
        var paths: [String: String] = [:]   // blob → first path seen
        for line in try await git(repo, ["rev-list", "--objects"] + scope.revisions).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 1)
            if f.count == 2, paths[String(f[0])] == nil { paths[String(f[0])] = String(f[1]) }
        }
        // rev-list names each blob and folder once, so a copy or rename is missed: take file names from every commit too.
        var named: [String] = [], history: [String: Set<String>] = [:]   // every name; blob → every path it ever had
        var blob: Substring?
        for field in try await git(repo, ["log"] + scope.revisions + ["-m", "--root", "--no-renames", "--no-abbrev", "--format=", "--raw", "-z"]).split(separator: "\0") {
            // Pairs: ":oldmode newmode oldblob newblob status" (after a newline from the empty format), then the path.
            let entry = field.drop(while: \.isNewline)
            if let id = blob {
                named.append(String(field)); history[String(id), default: []].insert(String(field)); blob = nil
            } else if entry.hasPrefix(":") {
                let parts = entry.split(separator: " ")
                if parts.count >= 4 { blob = parts[3] }
            }
        }
        var seenFiles = Set<String>()
        for path in Set(paths.values).union(named).sorted() {
            if let label = Self.secretFile(path), seenFiles.insert(path).inserted {
                findings.append(SecretFinding(kind: .file, label: label, path: path, preview: "whole file", value: nil))
            }
        }
        let check = try await Tool.run("git", ["cat-file", "--batch-check=%(objectname) %(objecttype) %(objectsize)"], in: repo,
                                       input: Data(paths.keys.joined(separator: "\n").utf8))
        let blobs = check.out.split(separator: "\n").compactMap { line -> (name: String, size: Int)? in
            let f = line.split(separator: " ")
            guard f.count == 3, f[1] == "blob", let size = Int(f[2]), size <= 1_048_576 else { return nil }
            return (String(f[0]), size)
        }
        guard !blobs.isEmpty else { return findings }
        // Batches of at most scanBatchBlobs blobs or scanBatchBytes per cat-file call, so a big history never sits in memory at once.
        var batches: [[String]] = [[]], batchBytes = 0
        for b in blobs {
            if batches[batches.count - 1].count >= scanBatchBlobs || batchBytes + b.size > scanBatchBytes, !batches[batches.count - 1].isEmpty {
                batches.append([]); batchBytes = 0
            }
            batches[batches.count - 1].append(b.name); batchBytes += b.size
        }
        var seenTokens = Set<String>()
        for batch in batches {
            let data = try await Self.catFileBatch(repo, Data(batch.joined(separator: "\n").utf8 + [0x0A]))
            var i = data.startIndex
            while i < data.endIndex, let nl = data[i...].firstIndex(of: 0x0A) {
                let header = String(decoding: data[i..<nl], as: UTF8.self).split(separator: " ")
                guard header.count == 3, let size = Int(header[2]) else { break }
                let start = data.index(after: nl)
                guard size >= 0, data.distance(from: start, to: data.endIndex) >= size else { throw Failure(String(localized: "git cat-file output was cut short")) }
                let end = data.index(start, offsetBy: size)
                let blob = data[start..<end]
                i = end < data.endIndex ? data.index(after: end) : end   // the newline after each object
                // UTF-16 text (PowerShell 5's Out-File) is full of zero bytes but isn't binary.
                let utf16 = blob.starts(with: [0xFF, 0xFE]) || blob.starts(with: [0xFE, 0xFF])
                guard utf16 || !blob.prefix(8000).contains(0) else { continue }
                let text = utf16 ? String(data: Data(blob), encoding: .utf16) ?? "" : String(decoding: blob, as: UTF8.self)
                let range = NSRange(text.startIndex..., in: text)
                for (label, regex) in Self.tokenPatterns {
                    for m in regex.matches(in: text, range: range) {
                        guard let r = Range(m.range, in: text) else { continue }
                        let value = String(text[r])
                        if utf16 {
                            // filter-repo's replace-text skips a blob with zero bytes, so the key only leaves with its whole file.
                            let id = String(header[0])
                            for path in (history[id] ?? []).union(paths[id].map { [$0] } ?? []).sorted() where seenFiles.insert(path).inserted {
                                findings.append(SecretFinding(kind: .file, label: label, path: path, preview: "whole file", value: nil))
                            }
                        } else if seenTokens.insert(value).inserted {
                            findings.append(SecretFinding(kind: .token, label: label, path: paths[String(header[0])] ?? "", preview: Self.mask(value), value: value))
                        }
                    }
                }
            }
        }
        return findings
    }

    /// A file's contents in the changes set aside for this run: tracked edits, or the untracked-files commit. Nil when it isn't there.
    func asideExists(_ repo: String) async -> Bool {
        (try? await git(repo, ["rev-parse", "--verify", "--quiet", Self.asideRef])).map { !$0.isEmpty } == true
    }

    /// The file mode comes from that commit's entry, so an executable keeps its bit even though the stash removed it from disk.
    func asideCopy(_ repo: String, _ path: String) async -> (data: Data, executable: Bool, isLink: Bool)? {
        guard await asideExists(repo) else { return nil }
        for spec in ["\(Self.asideRef):\(path)", "\(Self.asideRef)^3:\(path)"] {
            guard let data = try? await Self.catFileBatch(repo, Data((spec + "\n").utf8)),
                  let nl = data.firstIndex(of: 0x0A) else { continue }
            let header = String(decoding: data[data.startIndex..<nl], as: UTF8.self).split(separator: " ")
            guard header.count == 3, header[1] == "blob", let size = Int(header[2]),
                  data.distance(from: data.index(after: nl), to: data.endIndex) >= size else { continue }
            let entry = (try? await git(repo, ["ls-tree", String(spec.split(separator: ":", maxSplits: 1)[0]), "--", path])) ?? ""
            var bytes = data[data.index(after: nl)..<data.index(data.index(after: nl), offsetBy: size)]
            // The blob is what Git stores (LF, an LFS pointer, ciphertext); the file on disk is that through the checkout
            // filters. A filter that fails leaves the stored bytes, which still hold the edit.
            if !entry.hasPrefix("120000"), let filtered = try? await Self.catFile(repo, ["--filters", spec]) { bytes = filtered }
            return (bytes, entry.hasPrefix("100755"), entry.hasPrefix("120000"))
        }
        return nil
    }

    /// Removes the chosen files from every commit and replaces the chosen tokens with ***REMOVED***. A removed file's
    /// current copy on this Mac is put back afterward and ignored locally, so a working .env keeps working.
    /// Returns a warning to show when a saved copy of an edited file had to be kept (it names the folder), else nil.
    @discardableResult
    public func removeSecrets(_ repo: String, _ findings: [SecretFinding]) async throws -> String? {
        guard !findings.isEmpty else { return nil }
        await logLeftoverKeeps(repo)
        let recordedModes = await asideModes(repo)
        let files = Array(Set(findings.filter { $0.kind == .file }.map(\.path))).sorted()
        let tokens = Array(Set(findings.compactMap(\.value)))
        // The saved copies live in the repository's own git folder, owner-only, not in the scratch folder that is deleted on exit:
        // for an edit set aside this run they are the only copy once filter-repo rewrites the set-aside ref. The folder is removed
        // only after every file is confirmed back on disk, and kept (with its path in the error) when a write-back fails.
        let keepRoot = try await undoFolder(repo) + "/keep-\(UUID().uuidString)"
        let warning: String? = try await { () async throws -> String? in
            let fm = FileManager.default
            var kept: [String] = []
            var verified = Set<String>()   // checked byte for byte right after the write, before the final mode can make it unreadable
            /// What each kept path is. A link is never followed: its text is saved as data and restored with createSymbolicLink, and
            /// nothing but a regular file is ever chmod'ed (chmod follows links, so it would change the file the link points at).
            enum Kind { case file(mode: NSNumber), link(destination: String) }
            var kinds: [String: Kind] = [:]
            func discardKeep() { try? fm.removeItem(atPath: keepRoot) }
            do {
                try fm.createDirectory(atPath: keepRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keepRoot)
                for path in files {
                    #if os(Windows)
                    // Such a name can't be a file from this history here, and joined to a folder it could point outside it.
                    guard Self.staysInside(path) else { continue }
                    #endif
                    let copy = "\(keepRoot)/\(path)", disk = "\(repo)/\(path)"
                    // Changes set aside for this run hold the file as the user left it; the tree is back at the committed copy,
                    // and filter-repo rewrites the set-aside ref too, so this is the only place the edit survives.
                    let saved = await asideCopy(repo, path)
                    // Set aside, a tracked file that is in neither commit was deleted by the user: it stays deleted (and still leaves history).
                    // Without it, the disk copy is the committed one and would bring the file back.
                    if saved == nil, await asideExists(repo), (try? await Tool.run("git", Tool.gitHardening + ["cat-file", "-e", "HEAD:\(path)"], in: repo))?.code == 0 { continue }
                    // lstat: the type of the entry itself, not of what a link points at.
                    let onDisk = try? fm.attributesOfItem(atPath: disk)
                    let type = onDisk?[.type] as? FileAttributeType
                    guard saved != nil || onDisk != nil else { continue }
                    // A socket, device, or fifo can't be kept; it still leaves history, and the run goes on.
                    if saved == nil, type != .typeRegular, type != .typeSymbolicLink { continue }
                    try fm.createDirectory(atPath: (copy as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    if let saved, saved.isLink {
                        try saved.data.write(to: URL(fileURLWithPath: copy))
                        kinds[path] = .link(destination: String(decoding: saved.data, as: UTF8.self))
                    } else if let saved {
                        try saved.data.write(to: URL(fileURLWithPath: copy))
                        // Disk mode first (a secret kept at 0600 must not widen); the stash's entry only when stash -u removed the file.
                        // A link on disk has no mode of its own to keep: its target's is never read here.
                        // The stash reverted the file to the umask mode: the mode it had before is the one saved at set-aside time.
                        let diskMode = recordedModes[path].map { NSNumber(value: $0) } ?? (type == .typeRegular ? onDisk?[.posixPermissions] as? NSNumber : nil)
                        kinds[path] = .file(mode: diskMode ?? NSNumber(value: saved.executable ? 0o755 : 0o600))
                    } else if type == .typeSymbolicLink {
                        let destination = try fm.destinationOfSymbolicLink(atPath: disk)
                        try Data(destination.utf8).write(to: URL(fileURLWithPath: copy))
                        kinds[path] = .link(destination: destination)
                    } else {
                        try fm.copyItem(atPath: disk, toPath: copy)
                        kinds[path] = .file(mode: onDisk?[.posixPermissions] as? NSNumber ?? NSNumber(value: 0o600))
                    }
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy)   // our own regular file, owner-only; the original mode is applied on restore
                    kept.append(path)
                }
            } catch {
                discardKeep()   // nothing has been rewritten yet: the files on disk are untouched
                throw error
            }
            var args: [String] = []
            var rules: Data?
            do { if let refs = try await scopedRefs(repo) { args += ["--refs"] + refs } } catch { discardKeep(); throw error }
            if !files.isEmpty { args += ["--prune-empty", "never", "--invert-paths"] + files.flatMap { ["--path", $0] } }
            if !tokens.isEmpty {
                rules = Data(tokens.map { Self.replacementRule($0) }.joined(separator: "\n").utf8 + [0x0A])
                args += ["--replace-text", Self.replacementsOnStdin]
            }
            func putBack() throws {
                // Absent means nothing at all at the path, a dangling link included (fileExists would follow it and say no).
                for path in kept where (try? fm.attributesOfItem(atPath: "\(repo)/\(path)")) == nil {
                    let disk = "\(repo)/\(path)"
                    try fm.createDirectory(atPath: (disk as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    switch kinds[path] {
                    case .link(let destination)?:
                        try fm.createSymbolicLink(atPath: disk, withDestinationPath: destination)
                        if Self.linkPoints(disk, to: destination) { verified.insert(path) }
                    case .file(let mode)?:
                        try fm.copyItem(atPath: "\(keepRoot)/\(path)", toPath: disk)
                        // Compared now: a mode like 0000 or 0200 makes the file unreadable for the check once it is applied.
                        if let now = fm.contents(atPath: disk), now == fm.contents(atPath: "\(keepRoot)/\(path)") { verified.insert(path) }
                        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: disk)   // the file just made here, never a link
                    case nil: break
                    }
                }
            }
            /// True when no kept file depends on the saved copy any more: it is on disk with the saved bytes (checked as it was
            /// written, or now), or the set-aside changes still hold the same bytes (the rewrite failed before they were rewritten).
            func settled() async -> Bool {
                for path in kept where !verified.contains(path) {
                    let disk = "\(repo)/\(path)", type = (try? fm.attributesOfItem(atPath: disk))?[.type] as? FileAttributeType
                    guard let mine = fm.contents(atPath: "\(keepRoot)/\(path)") else { return false }
                    switch kinds[path] {
                    case .link(let destination)?: if type == .typeSymbolicLink, Self.linkPoints(disk, to: destination) { continue }
                    case .file?: if type == .typeRegular, let now = fm.contents(atPath: disk), now == mine { continue }
                    case nil: return false
                    }
                    if let held = await asideCopy(repo, path), held.data == mine { continue }
                    return false
                }
                return true
            }
            func savedAt(_ cause: Error?) -> Failure {
                let text = cause.map { ($0 as? Failure)?.message ?? $0.localizedDescription } ?? "a different file is there"
                log("Could not restore \(kept.joined(separator: ", ")): \(text). The saved copy is in \(keepRoot).\n")
                #if os(Windows)
                // No owner-only promise: POSIX permissions set no access list on Windows.
                return Failure("Couldn't put \(kept.joined(separator: ", ")) back on disk, so your copy is saved in \(keepRoot). Copy it back, then delete that folder.")
                #else
                return Failure(String(localized: "Couldn't put \(kept.joined(separator: ", ")) back on disk, so your copy is saved in \(keepRoot). Only you can read it. Copy it back, then delete that folder.") )
                #endif
            }
            do {
                try await runFilterRepo(repo, args, input: rules, shown: "git filter-repo (remove \(plural(files.count, "file", "files", english: true)) and \(plural(tokens.count, "key", "keys", english: true)) from history)")
                try afterFilterForTests?()
            } catch {
                // Put the files back even though the rewrite failed. Only a confirmed restore removes the saved copy.
                let first = (error as? Failure)?.message ?? error.localizedDescription
                do { try putBack() } catch let e { throw Failure(first + "\n" + savedAt(e).message) }
                if await settled() { discardKeep() } else { throw Failure(first + "\n" + savedAt(nil).message) }
                throw error
            }
            do { try putBack() } catch { throw savedAt(error) }
            var warning: String?
            if await settled() { discardKeep() } else { warning = savedAt(nil).message }
            if !kept.isEmpty {
                let exclude = try await git(repo, ["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"])
                let current = (try? String(contentsOfFile: exclude, encoding: .utf8)) ?? ""
                let add = kept.map { "/" + $0 }.filter { !current.components(separatedBy: "\n").contains($0) }
                if !add.isEmpty {
                    try fm.createDirectory(atPath: (exclude as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    let text = current + (current.isEmpty || current.hasSuffix("\n") ? "" : "\n") + "# Removed from history by RepoZest\n" + add.joined(separator: "\n") + "\n"
                    try Tool.exclusive { try text.write(toFile: exclude, atomically: true, encoding: .utf8) }
                }
            }
            return warning
        }()
        log("Removed from history. Removing a key from history doesn't make it safe: revoke or rotate every key that was committed.\n")
        return warning
    }

    /// False for a history path that Windows would read as leaving its folder, or as a drive or a stream.
    static func staysInside(_ path: String) -> Bool {
        !path.contains("\\") && !path.contains(":") && !path.split(separator: "/").contains("..")
    }

    /// True when the link at `path` points at `destination`. Windows hands a target back with backslashes, however it was
    /// written, while Git stores it with forward slashes.
    static func linkPoints(_ path: String, to destination: String) -> Bool {
        guard let now = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
        #if os(Windows)
        return now.replacingOccurrences(of: "\\", with: "/") == destination.replacingOccurrences(of: "\\", with: "/")
        #else
        return now == destination
        #endif
    }

    /// Names, never deletes, any saved copy an earlier run left in the git folder: path only, no contents.
    func logLeftoverKeeps(_ repo: String) async {
        guard let dir = try? await undoFolder(repo) else { return }
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() where name.hasPrefix("keep-") {
            log("A saved copy of an edited file from an earlier run is still in \(dir)/\(name). Copy what you need back, then delete that folder.\n")
        }
    }

    // MARK: Signing

    /// True when Git in this repo has a signing key, so cleaned commits can be signed again.
    public func canSign(_ repo: String) async -> Bool {
        !((try? await git(repo, ["config", "user.signingkey"])) ?? "").isEmpty
    }

    /// Signs, with your Git signing key (GPG or SSH), every commit whose author and committer are both you after the clean:
    /// your own work and your AI tools'. A commit someone else wrote, or one carrying your address without being yours to vouch for,
    /// only gets signed if its author is you. Rewriting dropped the old signatures.
    public func resign(_ repo: String) async throws {
        guard await canSign(repo) else { throw Failure(String(localized: "No signing key is set (git config user.signingkey), so commits were not signed.")) }
        let refs = try await scopedRefs(repo) ?? ["--branches", "--tags"]
        let filter = #"if [ "$GIT_COMMITTER_EMAIL" = "$RC_SIGN_EMAIL" ] && [ "$GIT_AUTHOR_EMAIL" = "$RC_SIGN_EMAIL" ]; then git commit-tree -S "$@"; else git commit-tree "$@"; fi"#
        do {
            try await must("git", ["filter-branch", "-f", "--commit-filter", filter, "--tag-name-filter", "cat", "--"] + refs, in: repo,
                           env: ["FILTER_BRANCH_SQUELCH_WARNING": "1", "RC_SIGN_EMAIL": rules.identity.email],
                           shown: "git filter-branch (sign commits by \(rules.identity.email))")
            // filter-branch keeps the unsigned history under refs/original; it is the same history the undo point holds.
            for ref in try await git(repo, ["for-each-ref", "--format=%(refname)", "refs/original"]).split(separator: "\n") {
                try await must("git", ["update-ref", "-d", String(ref)], in: repo)
            }
        } catch {
            await recordUndoTips(repo)   // refs may already have moved: the record is how a later push proves them ours
            throw error
        }
        await recordUndoTips(repo)
    }

    // MARK: .mailmap

    /// Lines crediting your other addresses and AI identities to you, for every one `git check-mailmap` doesn't already map.
    public func mailmapLines(_ repo: String) async throws -> [String] {
        var people: [String] = []
        for c in try await commits(repo) {
            for (n, e) in [(c.authorName, c.authorEmail), (c.committerName, c.committerEmail)] where rules.claimed(n, e) {
                let line = "\(n) <\(e)>"
                if !people.contains(line) { people.append(line) }
            }
        }
        var lines: [String] = []
        for chunk in stride(from: 0, to: people.count, by: 50).map({ Array(people[$0..<min($0 + 50, people.count)]) }) {
            let mapped = try await git(repo, ["check-mailmap", "--"] + chunk).split(separator: "\n").map(String.init)
            for (who, now) in zip(chunk, mapped) where now != rules.identity.line {
                lines.append("\(rules.identity.line) \(who)")
            }
        }
        return lines
    }

    /// Adds the missing lines to .mailmap and commits only that file. Returns how many were added.
    @discardableResult
    public func writeMailmap(_ repo: String) async throws -> Int {
        guard rules.identity.isSet else { throw Failure(String(localized: "Set your Git name and email first.")) }
        let path = "\(repo)/.mailmap"
        // The repository chooses what a link points at: reading it could commit and push a private file.
        guard !Self.isLink(path) else { throw Failure(String(localized: "\(".mailmap") is a link, so RepoZest won't read or replace it. Replace it with a regular file, then try again.")) }
        let lines = try await mailmapLines(repo)
        guard !lines.isEmpty else { return 0 }
        // Bytes, not text: a mailmap that isn't UTF-8 keeps every line.
        let before = FileManager.default.fileExists(atPath: path) ? try Data(contentsOf: URL(fileURLWithPath: path)) : nil
        let staged = try await git(repo, ["ls-files", "-s", "--", ".mailmap"])
        var data = before ?? Data()
        if !data.isEmpty, data.last != 0x0A { data.append(0x0A) }
        data.append(contentsOf: ("# Added by RepoZest\n" + lines.joined(separator: "\n") + "\n").utf8)
        try Tool.exclusive { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        do {
            try await must("git", ["add", ".mailmap"], in: repo)
            try await must("git", ["-c", "user.name=\(rules.identity.name)", "-c", "user.email=\(rules.identity.email)",
                                   "commit", "-q", "-m", "Credit commits with .mailmap", "--", ".mailmap"], in: repo)
        } catch {
            // Left behind, the new lines would read as already credited on a retry and never be committed.
            if let before { try Tool.exclusive { try before.write(to: URL(fileURLWithPath: path), options: .atomic) } }
            else { try FileManager.default.removeItem(atPath: path) }
            try await must("git", ["update-index", "--force-remove", ".mailmap"], in: repo)
            if !staged.isEmpty { try await must("git", ["update-index", "--index-info"], in: repo, input: Data((staged + "\n").utf8)) }
            throw error
        }
        return lines.count
    }

    // MARK: Commit hook

    static let hookMarker = "# Installed by RepoZest"
    /// Hooks written under the app's earlier name are still ours to update or remove.
    static let legacyHookMarker = "# Installed by RepoCleaner"

    func hookPath(_ repo: String) async throws -> String {
        try await git(repo, ["rev-parse", "--path-format=absolute", "--git-path", "hooks/commit-msg"])
    }

    public func hookState(_ repo: String) async -> HookState {
        if let custom = try? await git(repo, ["config", "core.hooksPath"]), !custom.isEmpty {
            return .blocked(String(localized: "This repository keeps its hooks in \(custom) (core.hooksPath), so RepoZest leaves them alone."))
        }
        #if os(Windows)
        // Git for Windows runs commit-msg.exe when there is no commit-msg (its only fallback): that is someone else's hook.
        if let path = try? await hookPath(repo), !FileManager.default.fileExists(atPath: path), FileManager.default.fileExists(atPath: path + ".exe") {
            return .blocked(String(localized: "This repository already has its own commit-msg hook."))
        }
        #endif
        guard let path = try? await hookPath(repo), FileManager.default.fileExists(atPath: path) else { return .none }
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return Self.isOurHook(text) ? .installed : .blocked(String(localized: "This repository already has its own commit-msg hook."))
    }

    /// A hook is RepoZest's only when its marker is the line after the shebang, not merely somewhere in the file.
    private static func isOurHook(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        return lines.count > 1 && (lines[1].hasPrefix(hookMarker) || lines[1].hasPrefix(legacyHookMarker))
    }

    /// A commit-msg hook that removes AI co-author trailers and "Generated with" footers as you commit, with this profile's rules.
    public func installHook(_ repo: String) async throws {
        if case .blocked(let why) = await hookState(repo) { throw Failure(why) }
        let path = try await hookPath(repo)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try writeHook(try hookText(), to: path)
        log("Commit hook installed: \(path)\n")
    }

    private func hookText() throws -> String {
        #if os(Windows)
        Rules.windowsHook(rules.hookScript, python: try Tool.path("python3"))
        #else
        rules.hookScript
        #endif
    }

    private func writeHook(_ script: String, to path: String) throws {
        try Tool.exclusive { try script.write(toFile: path, atomically: true, encoding: .utf8) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// Rewrites an out-of-date hook RepoZest wrote: its marker is the line after the shebang, not merely somewhere in the file.
    func refreshHook(_ repo: String) async throws {
        let path = try await hookPath(repo)
        guard !Self.isLink(path), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        guard Self.isOurHook(text) else { return }
        let script = try hookText()
        guard text != script else { return }
        try writeHook(script, to: path)
        log("Commit hook updated: \(path)\n")
    }

    public func removeHook(_ repo: String) async throws {
        guard await hookState(repo) == .installed else { return }
        try FileManager.default.removeItem(atPath: try await hookPath(repo))
        log("Commit hook removed.\n")
    }
}

extension Rules {
    /// The commit-msg hook: the same trailer and footer rules as the rewrite, with this profile's addresses baked in.
    var hookScript: String {
        let config: [String: Any] = ["mine": mine.sorted(), "ai": Self.aiPattern, "literals": literals,
                                     "footer": Self.footerPattern.replacingOccurrences(of: #"\x{1F916}"#, with: "\u{1F916}")]
        let b64 = (try! JSONSerialization.data(withJSONObject: config, options: .sortedKeys)).base64EncodedString()
        return """
        #!/usr/bin/env python3
        \(Engine.hookMarker). Removes AI co-author trailers and "Generated with" footer lines as you commit.
        # Remove it from RepoZest, or delete this file.
        import base64, json, re, sys
        c = json.loads(base64.b64decode("\(b64)"))
        mine = [m.encode() for m in c["mine"]]
        ai = re.compile(c["ai"].encode(), re.I)
        lits = [l.encode() for l in c["literals"]]
        footer = re.compile(c["footer"].encode(), re.I | re.M)
        def ours(who):
            w = who.lower()
            return bool(ai.search(who)) or any(l in w for l in lits)
        def trailer(m):
            v = m.group(1)
            a = re.search(rb"<([^>]*)>", v)
            return b"" if ours(v) or (a is not None and a.group(1).strip().lower() in mine) else m.group(0)
        path = sys.argv[1]
        with open(path, "rb") as f:
            old = f.read()
        msg = re.sub(rb"(?im)^[ \\t]*co-authored-by:([^\\n]*)(?:\\n|$)", trailer, old)
        msg = footer.sub(b"", msg)
        if msg != old:
            with open(path, "wb") as f:
                f.write(re.sub(rb"\\n{3,}", b"\\n\\n", msg).rstrip() + b"\\n")

        """
    }

    /// The same hook for Git for Windows, which runs a hook's interpreter by its bare name from PATH, where python3 may be
    /// missing or a Microsoft Store stub. Git's own sh runs the Python, fed on stdin, with the interpreter RepoZest found.
    /// -I: a script read from stdin would otherwise import modules from the current folder, the untrusted work tree.
    /// Not gated to Windows, so its tests also run on the Mac.
    static func windowsHook(_ script: String, python: String) -> String {
        let body = script.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().joined()   // drop the shebang
        let exe = python.replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "'", with: #"'\''"#)
        // The interpreter found at install can be uninstalled or upgraded away, so others on PATH are tried after it.
        return """
        #!/bin/sh
        \(Engine.hookMarker): runs the Python below.
        for py in '\(exe)' py python3 python; do
          "$py" -I -c 'import sys; sys.exit(sys.version_info[0] < 3)' </dev/null >/dev/null 2>&1 && exec "$py" -I - "$@" <<'REPOZEST_HOOK'
        \(body)REPOZEST_HOOK
        done
        echo "RepoZest commit hook: Python 3 wasn't found. Install it from python.org, or turn the hook off in RepoZest." >&2
        exit 1

        """
    }
}
