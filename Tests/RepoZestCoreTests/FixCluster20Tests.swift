import Foundation
import Testing
@testable import RepoZestCore

@Test func legacyBackupStampUsesGivenZoneOnAnyHost() {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    #expect(BackupInfo.date(named: "backup-20261207070000", legacyTimeZone: la) == Date(timeIntervalSince1970: 1_796_655_600))
}
