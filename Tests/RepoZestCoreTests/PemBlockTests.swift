import Foundation
import Testing
@testable import RepoZestCore

@Test func aPrivateKeyInsideAScriptIsRemovedWholeNotJustItsHeader() async throws {
    let f = try await Fixture.make(); defer { f.cleanup() }
    let script = "cat > k <<EOF\n-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAbodyline1\nbodyline2+/=\n-----END RSA PRIVATE KEY-----\nEOF\n"
    try Tool.exclusive { try script.write(toFile: "\(f.repo)/deploy.sh", atomically: true, encoding: .utf8) }
    try await Fixture.git(["add", "-A"], in: f.repo)
    try await Fixture.git(["-c", "user.name=Sam Owner", "-c", "user.email=sam@example.com", "commit", "-qm", "oops"], in: f.repo)
    let e = f.engine()
    let found = try await e.scanSecrets(f.repo)
    #expect(found.count == 1)
    try await e.removeSecrets(f.repo, found)
    let shown = try await Fixture.git(["show", "HEAD:deploy.sh"], in: f.repo)
    #expect(!shown.contains("bodyline1") && !shown.contains("END RSA"))
    #expect(shown.contains("***REMOVED***"))
}
