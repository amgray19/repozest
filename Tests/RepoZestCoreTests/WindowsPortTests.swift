import Foundation
import Testing
@testable import RepoZestCore
#if os(Windows)
import WinSDK
#endif

// Helpers that let the Unix-flavored tests run on Windows, and tests for the code only Windows uses.

/// A Unix tool a test calls by name or path. On Windows it comes with Git for Windows (usr\bin), which need not be on PATH.
func unix(_ name: String) -> String {
    #if os(Windows)
    var dir = URL(fileURLWithPath: (try? Tool.path("git")) ?? "")
    for _ in 0..<4 {
        dir.deleteLastPathComponent()
        let tool = dir.appendingPathComponent("usr/bin/\((name as NSString).lastPathComponent).exe").path
        if FileManager.default.fileExists(atPath: tool) { return tool }
    }
    #endif
    return name
}

#if os(Windows)
let notRoot = true   // a handle that shares nothing stops administrators too
#else
let notRoot = geteuid() != 0
#endif

/// Makes a file unreadable until `release`: mode 000 on the Mac. On Windows, where mode bits only set the read-only flag,
/// a handle that shares nothing; with `allowRead` it shares reads and blocks only renames and deletes.
final class Locked {
    #if os(Windows)
    private var handle: HANDLE?
    init(_ path: String, allowRead: Bool = false) throws {
        let h = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), allowRead ? DWORD(FILE_SHARE_READ) : 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let h, h != INVALID_HANDLE_VALUE else { throw Failure("Couldn't lock \(path) (\(GetLastError())).") }
        handle = h
    }
    func release() { if let h = handle { CloseHandle(h); handle = nil } }
    #else
    let path: String
    init(_ path: String) throws {
        self.path = path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
    }
    func release() { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
    #endif
    deinit { release() }
}

@Test func copyFolderCopiesLikeRsyncWithItsExcludes() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-copy-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    let src = "\(tmp)/src", dst = "\(tmp)/dst"
    for d in ["a/b", "web/node_modules/pkg", ".git/repocleaner", "sub/.git/repocleaner", "empty"] {
        try fm.createDirectory(atPath: "\(src)/\(d)", withIntermediateDirectories: true)
    }
    for (file, text) in [("top.txt", "1"), ("a/b/deep.txt", "2"), (".hidden", "3"), ("web/node_modules/pkg/index.js", "4"),
                         (".git/HEAD", "5"), (".git/repocleaner/undo.bundle", "6"), ("sub/.git/repocleaner/kept", "7"), ("venv", "8")] {
        try Tool.exclusive { try text.write(toFile: "\(src)/\(file)", atomically: true, encoding: .utf8) }
    }
    try fm.createDirectory(atPath: dst, withIntermediateDirectories: true)
    try Engine.copyFolder(src, to: dst, skipping: ["node_modules", ".venv", "venv"], skippingFromRoot: [".git/repocleaner"])
    for (file, text) in [("top.txt", "1"), ("a/b/deep.txt", "2"), (".hidden", "3"), (".git/HEAD", "5"), ("sub/.git/repocleaner/kept", "7")] {
        #expect(try String(contentsOfFile: "\(dst)/\(file)", encoding: .utf8) == text, "\(file) is copied")
    }
    #expect(fm.fileExists(atPath: "\(dst)/empty"), "empty folders are copied")
    #expect(fm.fileExists(atPath: "\(dst)/web") && !fm.fileExists(atPath: "\(dst)/web/node_modules"), "a skipped name goes at any depth")
    #expect(!fm.fileExists(atPath: "\(dst)/venv"), "files with a skipped name go too, as with rsync")
    #expect(fm.fileExists(atPath: "\(dst)/.git") && !fm.fileExists(atPath: "\(dst)/.git/repocleaner"), "a root path goes only at the root")
}

@Test(.enabled(if: notRoot)) func copyFolderStopsOnAnUnreadableFile() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-copy-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    try fm.createDirectory(atPath: "\(tmp)/src", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: "\(tmp)/dst", withIntermediateDirectories: true)
    try Tool.exclusive { try "secret".write(toFile: "\(tmp)/src/locked", atomically: true, encoding: .utf8) }
    let lock = try Locked("\(tmp)/src/locked")
    defer { lock.release() }
    #expect(throws: (any Error).self) { try Engine.copyFolder("\(tmp)/src", to: "\(tmp)/dst") }
}

/// The Windows hook's sh wrapper, run by git on this platform too: the same cleaning as the Python hook.
@Test func windowsHookCleansNewCommits() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let path = try await e.hookPath(f.repo)
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Tool.exclusive { try Rules.windowsHook(f.rules.hookScript, python: Tool.path("python3")).write(toFile: path, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    #expect(await e.hookState(f.repo) == .installed)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/new.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "new.txt"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-q", "-m",
                           "new\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-authored-by: Pat Human <pat@example.com>"],
                          in: f.repo)
    #expect(try await Fixture.git(["log", "-1", "--format=%B"], in: f.repo) == "new\n\nCo-authored-by: Pat Human <pat@example.com>\n\n")
    try await e.removeHook(f.repo)
    #expect(await e.hookState(f.repo) == .none)
}

@Test func windowsHookQuotesTheInterpreterPath() {
    let hook = Rules.windowsHook("#!/usr/bin/env python3\nprint(1)\n", python: #"C:\Users\it's me\python.exe"#)
    #expect(hook.hasPrefix("#!/bin/sh\n\(Engine.hookMarker): runs the Python below.\nfor py in 'C:/Users/it'\\''s me/python.exe' py python3 python; do\n"))
    #expect(hook.contains("exec \"$py\" -I - \"$@\" <<'REPOZEST_HOOK'\nprint(1)\nREPOZEST_HOOK\ndone\n"))
}

/// The hook's Python reads its script from stdin, which would import modules from the current folder: the work tree.
@Test func windowsHookIgnoresModulesPlantedInTheRepo() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let path = try await e.hookPath(f.repo)
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Tool.exclusive { try Rules.windowsHook(f.rules.hookScript, python: Tool.path("python3")).write(toFile: path, atomically: true, encoding: .utf8) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    let marker = "\(f.tmp)/planted-module-ran".replacingOccurrences(of: "\\", with: "/")
    for module in ["json", "base64"] {
        try Tool.exclusive { try "open('\(marker)', 'a').write('\(module)')\n".write(toFile: "\(f.repo)/\(module).py", atomically: true, encoding: .utf8) }
    }
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/new.txt", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "new.txt"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sole Owner", "-c", "user.email=owner@example.com", "commit", "-q", "-m",
                           "new\n\nCo-Authored-By: Claude <noreply@anthropic.com>"], in: f.repo)
    #expect(!FileManager.default.fileExists(atPath: marker), "a planted json.py or base64.py never runs")
    #expect(try await Fixture.git(["log", "-1", "--format=%B"], in: f.repo) == "new\n\n")
}

/// Arguments go to the program as they are: no shell reads them, so a branch named like a command stays a name.
@Test func repoDerivedArgumentsReachGitVerbatim() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rz-args-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: tmp) }
    let arg = #"x&echo ran>marker|calc "quoted" %PATH% ^& \"#
    #expect(try await Fixture.git(["-c", "repozest.test=\(arg)", "config", "--get", "repozest.test"], in: tmp) == arg + "\n")
    #expect(try FileManager.default.contentsOfDirectory(atPath: tmp).isEmpty, "nothing ran")
}

/// Callers check this already; an empty value must never reach git, where Windows would drop it from the command line.
@Test func anEmptyIdentityIsNeverWritten() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = Engine(backupBase: "\(f.tmp)/backups", filterRepo: Fixture.filterRepo, rules: Rules(identity: Identity(name: "Sole Owner", email: " ")),
                   retryDelay: .zero, backupMode: .archive) { _ in }
    await #expect(throws: Failure.self) { try await e.setLocalIdentity(f.repo) }
    #expect((try? await Fixture.git(["config", "--local", "user.name"], in: f.repo)) == nil)
    await #expect(throws: Failure.self) { try await Engine.save(Identity(name: "", email: "owner@example.com")) }
}

#if os(Windows)
@Test func windowsPathsAreAbsolute() {
    for p in [#"C:\x"#, "c:/x", #"\\server\share\x"#, "//server/share"] { #expect(Tool.isAbsolute(p), "\(p)") }
    for p in ["x", #"x\y"#, "C:x", "git", ".", "", "/x", #"\x"#] { #expect(!Tool.isAbsolute(p), "\(p)") }
}

/// A relative PATH entry resolves against the current folder, which is the untrusted repository while git runs.
@Test func relativePathEntriesNeverFindAPlantedProgram() throws {
    let fm = FileManager.default
    let planted = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("git.exe").path
    try #require(!fm.fileExists(atPath: planted))
    try fm.copyItem(atPath: try #require(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "COMSPEC" }?.value), toPath: planted)
    defer { try? fm.removeItem(atPath: planted) }
    let real = (try Tool.path("git") as NSString).deletingLastPathComponent
    let dirs = Tool.searchDirs(".;;bin;.\\;\(real)")
    #expect(dirs == [real], "only absolute entries are searched")
    #expect(try Tool.path("git", searching: dirs) == Tool.path("git"))
    #expect(throws: Failure.self, "path() itself skips relative entries") { try Tool.path("git", searching: [".", "", ".\\"]) }
}

@Test func windowsToolSearchSkipsStoreStubsAndFindsPython() throws {
    #expect(!Tool.dirs.contains { $0.lowercased().contains(#"\microsoft\windowsapps"#) })
    let python = try Tool.path("python3")
    #expect(python.lowercased().hasSuffix("python.exe") && !python.lowercased().contains("windowsapps"), "\(python)")
    #expect(try Tool.path("git").lowercased().hasSuffix("git.exe"))
    #expect(try Tool.path("tar").lowercased().hasSuffix(#"\usr\bin\tar.exe"#), "Git's GNU tar: Windows' tar.exe crashes on non-ANSI names")
    #expect(throws: Failure.self) { try Tool.path("repozest-no-such-tool") }
}

@Test func windowsCredentialRoundTrips() throws {
    let target = "com.leftwardlabs.repozest.tests.\(UUID().uuidString)"
    defer { try? GitHub.saveCredential(nil, target) }
    #expect(GitHub.credential(target) == nil)
    try GitHub.saveCredential("ghp_first", target)
    #expect(GitHub.credential(target) == "ghp_first")
    try GitHub.saveCredential("ghp_second", target)
    #expect(GitHub.credential(target) == "ghp_second", "a new token replaces the old one")
    try GitHub.saveCredential(nil, target)
    #expect(GitHub.credential(target) == nil)
    try GitHub.saveCredential(nil, target)   // deleting what is not there is fine
}

@Test func windowsDataFolderIsRoamingAppData() throws {
    let appData = try #require(ProcessInfo.processInfo.environment["APPDATA"])
    #expect(Migration.appSupport.standardizedFileURL == URL(fileURLWithPath: appData, isDirectory: true).standardizedFileURL)
}
/// Programs are .exe or .com only: a .bat or .cmd shim runs through cmd.exe, which reads & and | in arguments as commands.
@Test func batchAndCmdShimsNeverRun() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-shims-\(UUID().uuidString)").path
    try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: tmp) }
    for name in ["python.bat", "git.cmd"] {
        try Tool.exclusive { try "@echo off\r\n".write(toFile: "\(tmp)\\\(name)", atomically: true, encoding: .utf8) }
    }
    for (name, dirs) in [("python3", [tmp]), ("git", [tmp]), ("\(tmp)\\python.bat", []), ("python.bat", [tmp])] {
        do { _ = try Tool.path(name, searching: dirs); Issue.record("\(name) was found") }
        catch let error as Failure { #expect(error.message.contains("python.org") && error.message.contains("Git for Windows"), "\(error.message)") }
    }
    #expect(!Tool.isProgram("\(tmp)\\python.bat"))
    let real = (try Tool.path("python3") as NSString).deletingLastPathComponent
    #expect(try Tool.path("python3", searching: [tmp, real]) == Tool.path("python3"), "a shim is passed over, never run")
}

/// Git for Windows runs commit-msg.exe when there is no commit-msg (run-command.c find_hook, STRIP_EXTENSION).
@Test func aCommitMsgExeIsSomeoneElsesHook() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let e = f.engine()
    let path = try await e.hookPath(f.repo)
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try FileManager.default.copyItem(atPath: try #require(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "COMSPEC" }?.value), toPath: path + ".exe")
    #expect(await e.hookState(f.repo) == .blocked("This repository already has its own commit-msg hook."))
    await #expect(throws: Failure.self) { try await e.installHook(f.repo) }
    #expect(!FileManager.default.fileExists(atPath: path))
}

/// filter-repo starts git by bare name, and Windows looks in the current folder (the repository) before PATH.
@Test func aGitExePlantedInTheRepoNeverRuns() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let fm = FileManager.default
    let marker = "\(f.tmp)/planted-git-ran".replacingOccurrences(of: "/", with: "\\")
    let windir = try #require(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "WINDIR" }?.value)
    let csc = #"\#(windir)\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#
    try Tool.exclusive {
        try "class P { static int Main() { System.IO.File.AppendAllText(@\"\(marker)\", \"ran\"); return 1; } }"
            .write(toFile: "\(f.tmp)/planted.cs", atomically: true, encoding: .utf8)
    }
    let built = try await Tool.run(csc, ["/nologo", "/out:" + "\(f.repo)/git.exe".replacingOccurrences(of: "/", with: "\\"),
                                         "\(f.tmp)/planted.cs".replacingOccurrences(of: "/", with: "\\")])
    try #require(built.code == 0, "\(built.out)")
    // How filter-repo ran before the launcher: --version runs git hash-object by bare name.
    _ = try? await Tool.run("python3", [Fixture.filterRepo, "--version"], in: f.repo)
    print("RepoZest S2 check: the planted git.exe ran without the launcher: \(fm.fileExists(atPath: marker))")
    try? fm.removeItem(atPath: marker)
    let e = f.engine()
    #expect(await e.setup().first { $0.id == "filter" }?.ok == true)
    try await e.rewrite(f.repo)
    #expect(!fm.fileExists(atPath: marker), "the planted git.exe never ran")
    #expect(try await !Fixture.git(["log", "--format=%ae"], in: f.repo).contains("noreply@anthropic.com"), "the rewrite ran")
}

/// Makes a junction with cmd's mklink, the way a user would.
func junction(_ link: String, to target: String) async throws {
    let comspec = try #require(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "COMSPEC" }?.value)
    let r = try await Tool.run(comspec, ["/c", "mklink", "/J", link.replacingOccurrences(of: "/", with: "\\"),
                                         target.replacingOccurrences(of: "/", with: "\\")])
    try #require(r.code == 0, "\(r.out)")
}

@Test func junctionsAreNeverFollowed() async throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-junction-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    for d in ["outside/inner/.git", "src", "dst"] { try fm.createDirectory(atPath: "\(tmp)/\(d)", withIntermediateDirectories: true) }
    try Tool.exclusive {
        try "secret".write(toFile: "\(tmp)/outside/secret.txt", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(tmp)/src/top.txt", atomically: true, encoding: .utf8)
    }
    try await junction("\(tmp)/src/link", to: "\(tmp)/outside")
    #expect(Engine.reparseTag("\(tmp)/src/link") == 0xA000_0003, "a mount point (junction)")
    #expect(Engine.reparseTag("\(tmp)/src/top.txt") == nil && Engine.reparseTag("\(tmp)/src") == nil)
    var seen: [String] = []
    Engine.walk(URL(fileURLWithPath: "\(tmp)/src")) { url, _, isFolder in seen.append(url.lastPathComponent); return isFolder }
    #expect(seen.sorted() == ["link", "top.txt"], "the walk doesn't go into the junction")
    #expect(Engine.folderSize("\(tmp)/src") == 1)
    #expect(Engine.findRepos(under: URL(fileURLWithPath: "\(tmp)/src"), hidden: true).isEmpty, "no repository found through it")
    #expect(throws: Failure.self) { try Engine.copyFolder("\(tmp)/src", to: "\(tmp)/dst") }
    #expect(!fm.fileExists(atPath: "\(tmp)/dst/link"), "the target is never copied")
    try fm.removeItem(atPath: "\(tmp)/src/link")   // the link only
    #expect(fm.fileExists(atPath: "\(tmp)/outside/secret.txt"))
}

/// Recreating a link takes an administrator or Developer Mode; CI runs as an administrator.
@Test func symbolicLinksAreCopiedAsLinks() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-symlink-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    for d in ["outside", "src", "dst"] { try fm.createDirectory(atPath: "\(tmp)/\(d)", withIntermediateDirectories: true) }
    try Tool.exclusive {
        try "secret".write(toFile: "\(tmp)/outside/secret.txt", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(tmp)/src/top.txt", atomically: true, encoding: .utf8)
    }
    try fm.createSymbolicLink(atPath: "\(tmp)/src/file-link", withDestinationPath: "top.txt")
    try fm.createSymbolicLink(atPath: "\(tmp)/src/dir-link", withDestinationPath: "\(tmp)/outside")
    #expect(Engine.reparseTag("\(tmp)/src/dir-link") == 0xA000_000C)
    var seen: [String] = []
    Engine.walk(URL(fileURLWithPath: "\(tmp)/src")) { url, _, isFolder in seen.append(url.lastPathComponent); return isFolder }
    #expect(seen.sorted() == ["dir-link", "file-link", "top.txt"], "the walk doesn't go into a linked folder")
    try Engine.copyFolder("\(tmp)/src", to: "\(tmp)/dst")
    #expect(try fm.destinationOfSymbolicLink(atPath: "\(tmp)/dst/file-link") == "top.txt")
    #expect(try fm.destinationOfSymbolicLink(atPath: "\(tmp)/dst/dir-link") == fm.destinationOfSymbolicLink(atPath: "\(tmp)/src/dir-link"))
    var isDir: ObjCBool = false
    #expect(fm.fileExists(atPath: "\(tmp)/dst/dir-link", isDirectory: &isDir) && isDir.boolValue, "still a folder link")
    #expect(try String(contentsOfFile: "\(tmp)/dst/file-link", encoding: .utf8) == "x")
}

@Test func copyFolderKeepsHiddenFolders() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-hidden-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    for d in ["src/.git", "src/shown", "dst"] { try fm.createDirectory(atPath: "\(tmp)/\(d)", withIntermediateDirectories: true) }
    func attributes(_ p: String) -> DWORD { p.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } }
    _ = "\(tmp)/src/.git".withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_HIDDEN)) }
    try Engine.copyFolder("\(tmp)/src", to: "\(tmp)/dst")
    #expect(attributes("\(tmp)/dst/.git") & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0, "Git for Windows' hidden .git stays hidden")
    #expect(attributes("\(tmp)/dst/shown") & DWORD(FILE_ATTRIBUTE_HIDDEN) == 0)
}

@Test func replacedFoldersGoToTheRecycleBin() async throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-recycle-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    try fm.createDirectory(atPath: "\(tmp)/old/.git", withIntermediateDirectories: true)
    #expect(Engine.recycle("\(tmp)/old") == 0)
    #expect(!fm.fileExists(atPath: "\(tmp)/old"))
    // A real repository (git makes its objects read-only), named the way restore names it.
    let f = try await Fixture.make(); defer { f.cleanup() }
    let aside = "\(f.tmp)/project (replaced 20261207000000Z)"
    try fm.moveItem(atPath: f.repo, toPath: aside)
    #expect(Engine.recycle(aside) == 0)
    #expect(!fm.fileExists(atPath: aside))
}

@Test func scansSkipTheRecycleBin() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-scan-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    for d in ["$Recycle.Bin/S-1-5-21/$R1/.git", "real/.git"] { try fm.createDirectory(atPath: "\(tmp)/\(d)", withIntermediateDirectories: true) }
    #expect(Engine.findRepos(under: URL(fileURLWithPath: tmp), hidden: true).map { ($0 as NSString).lastPathComponent } == ["real"])
}

@Test func archiveBackupRefusesAJunctionAndArchivesNothing() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let fm = FileManager.default
    try fm.createDirectory(atPath: "\(f.tmp)/outside", withIntermediateDirectories: true)
    try Tool.exclusive { try "secret".write(toFile: "\(f.tmp)/outside/secret.txt", atomically: true, encoding: .utf8) }
    try await junction("\(f.repo)/link", to: "\(f.tmp)/outside")
    do { _ = try await f.engine(.archive).backup(f.repo); Issue.record("the backup ran") }
    catch let e as Failure { #expect(e.message.contains("link") && e.message.contains("junction")) }
    var made: [String] = []
    Engine.walk(URL(fileURLWithPath: "\(f.tmp)/backups")) { url, _, isFolder in made.append(url.lastPathComponent); return isFolder }
    #expect(made.allSatisfy { !$0.hasSuffix(".tar") && !$0.hasSuffix(".partial") }, "no archive was written: \(made)")
    try fm.removeItem(atPath: "\(f.repo)/link")
}

@Test func aSkippedFolderNameDeeperDownIsStillCheckedForJunctions() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let fm = FileManager.default
    for d in ["\(f.tmp)/outside", "\(f.repo)/node_modules", "\(f.repo)/lib/node_modules"] { try fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
    try await f.commit("Sole Owner", "owner@example.com", "tracked", in: f.repo)
    try Tool.exclusive { try "x".write(toFile: "\(f.repo)/lib/node_modules/kept.js", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-f", "lib/node_modules/kept.js"], in: f.repo)
    try await junction("\(f.repo)/lib/node_modules/link", to: "\(f.tmp)/outside")
    do { _ = try await f.engine(.archive).backup(f.repo); Issue.record("the backup ran") }
    catch let e as Failure { #expect(e.message.contains("junction"), "\(e.message)") }
    try fm.removeItem(atPath: "\(f.repo)/lib/node_modules/link")
}

/// No space anywhere in the path: Foundation then leaves arguments unquoted, and Git's tar would mangle these names.
@Test(arguments: ["it's", "x{a,b}", "папка", "[ab]"])
func archiveBackupRoundTripsAnAwkwardFolderName(_ name: String) async throws {
    let fm = FileManager.default, source = try await Fixture.make(); defer { source.cleanup() }
    let f = Fixture(tmp: "C:/Users/Public/rz-\(UUID().uuidString)")
    defer { try? fm.removeItem(atPath: f.tmp) }
    let repo = "\(f.tmp)/\(name)/\(name)"
    try fm.createDirectory(atPath: "\(f.tmp)/\(name)", withIntermediateDirectories: true)
    try fm.moveItem(atPath: source.repo, toPath: repo)
    try fm.createDirectory(atPath: "\(repo)/node_modules", withIntermediateDirectories: true)
    try Tool.exclusive {
        try "x".write(toFile: "\(repo)/node_modules/skipped.js", atomically: true, encoding: .utf8)
        try "y".write(toFile: "\(repo)/untracked.txt", atomically: true, encoding: .utf8)
    }
    let e = f.engine(.archive)
    let dest = try await e.backup(repo)   // includes the check, which extracts .git
    try fm.removeItem(atPath: "\(repo)/untracked.txt")
    try await e.restore(repo, from: BackupInfo(name: (dest as NSString).lastPathComponent, path: dest))
    #expect(fm.fileExists(atPath: "\(repo)/.git/HEAD"))
    #expect(fm.contents(atPath: "\(repo)/untracked.txt") == Data("y".utf8))
    #expect(!fm.fileExists(atPath: "\(repo)/node_modules/skipped.js"), "left out of the backup")
}

@Test func backupUsageNeverFollowsAJunction() async throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("rz-usage-\(UUID().uuidString)").path
    defer { try? fm.removeItem(atPath: tmp) }
    for d in ["outside", "base/proj/backup-1"] { try fm.createDirectory(atPath: "\(tmp)/\(d)", withIntermediateDirectories: true) }
    try Tool.exclusive {
        try Data(count: 5000).write(to: URL(fileURLWithPath: "\(tmp)/outside/big.bin"))
        try "x".write(toFile: "\(tmp)/base/proj/backup-1/a.txt", atomically: true, encoding: .utf8)
    }
    try await junction("\(tmp)/base/proj/backup-1/link", to: "\(tmp)/outside")
    #expect(await Engine.backupUsage(in: "\(tmp)/base").first?.bytes == 1)
    try fm.removeItem(atPath: "\(tmp)/base/proj/backup-1/link")
}

@Test func theLauncherPinsPlatformAndRefusesAnExecutableOverride() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let script = "\(f.tmp)/probe.py"
    try Tool.exclusive {
        try """
        import platform, subprocess
        print(platform.system())
        try: subprocess.Popen(["git", "--version"], executable="cmd.exe")
        except SystemExit: print("refused")
        """.write(toFile: script, atomically: true, encoding: .utf8)
    }
    #expect(!Engine.filterRepoLauncher.contains("platform.system()"))
    #expect(Engine.filterRepoLauncher.contains(#"platform.system = lambda: "Windows""#), "the pin itself: on Windows the real query gives the same answer")
    let r = try await Tool.run("python3", try Engine.filterRepoCommand(script))
    #expect(r.out.contains("Windows") && r.out.contains("refused"), "\(r.out)")
}

@Test func toolSourceDoesNotPointAtStorePython() {
    #expect(!Engine.toolSource(git: false).contains("Store"))
}

#endif

@Test func aNewFileKeepsItsNonASCIINameAndBytes() throws {
    let dir = NSTemporaryDirectory() + "rc-\(UUID().uuidString)/папка é"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }
    let handle = try createExclusive("\(dir)/ключ.env", mode: 0o600)
    try handle.write(contentsOf: Data("a\nb".utf8))
    try handle.close()
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir) == ["ключ.env"])
    #expect(FileManager.default.contents(atPath: "\(dir)/ключ.env") == Data("a\nb".utf8))
    #expect(throws: (any Error).self) { try createExclusive("\(dir)/ключ.env", mode: 0o600) }
}

#if os(Windows)
@Test func tarComesOnlyFromTheGitFolder() {
    let tar = #"C:\Git\usr\bin\tar.exe"#
    for git in [#"C:\Git\cmd\git.exe"#, #"C:\Git\bin\git.exe"#, #"C:\Git\mingw64\bin\git.exe"#, #"C:\Git\ucrt64\bin\git.exe"#] { #expect(Tool.gitTar(beside: git) == tar) }
    #expect(Tool.gitTar(beside: #"C:\tools\git.exe"#) == nil)
}

@Test func tarRestoresALinkAsALinkAndNeverCopiesItsTarget() async throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("rz-link-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let repo = root.appendingPathComponent("repo"), out = root.appendingPathComponent("out")
    try fm.createDirectory(at: repo, withIntermediateDirectories: true)
    try fm.createDirectory(at: out, withIntermediateDirectories: true)
    try Tool.exclusive { try "secret".write(to: root.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8) }
    try fm.createSymbolicLink(atPath: repo.appendingPathComponent("link").path, withDestinationPath: "../outside.txt")
    let tar = root.appendingPathComponent("a.tar").path
    #expect(try await Tool.run("tar", ["-cf", tar, "-C", root.path, "./repo"]).code == 0)
    #expect(try await Tool.run("tar", ["-xf", tar, "-C", out.path]).code == 0)
    let restored = out.appendingPathComponent("repo/link").path
    #expect(try fm.attributesOfItem(atPath: restored)[.type] as? FileAttributeType == .typeSymbolicLink)
}
#endif
