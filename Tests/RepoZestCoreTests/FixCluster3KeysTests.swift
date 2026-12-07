import Foundation
import Testing
@testable import RepoZestCore

@Test func remoteKeysMatchNormalizeRemoteAndTolerateRepeatedIds() throws {
    func repo(_ name: String, _ url: String) throws -> GitHubRepo {
        let json = """
        {"full_name":"\(name)","owner":{"login":"o"},"name":"n","private":false,"fork":false,"forks_count":0,
        "default_branch":"main","html_url":"h","clone_url":"\(url)"}
        """
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(GitHubRepo.self, from: Data(json.utf8))
    }
    let a = try repo("o/a", "https://github.com/o/a.git")
    let dup = try repo("o/a", "https://github.com/o/a.git")
    let b = try repo("o/b", "https://github.com/o/b")
    let keys = GitHubRepo.remoteKeys([a, dup, b])
    #expect(keys.count == 2)
    #expect(keys["o/a"] == Engine.normalizeRemote(a.cloneUrl))
    #expect(keys["o/b"] == Engine.normalizeRemote(b.cloneUrl))
}
