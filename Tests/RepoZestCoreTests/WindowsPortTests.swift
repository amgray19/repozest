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
    #expect(hook == "#!/bin/sh\n\(Engine.hookMarker): runs the Python below.\nexec 'C:/Users/it'\\''s me/python.exe' - \"$@\" <<'REPOZEST_HOOK'\nprint(1)\nREPOZEST_HOOK\n")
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
    try fm.copyItem(atPath: try #require(ProcessInfo.processInfo.environment["ComSpec"]), toPath: planted)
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
    #expect(try Tool.path("tar").lowercased().hasSuffix(#"\system32\tar.exe"#), "Windows' bsdtar, not Git's GNU tar")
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
#endif
