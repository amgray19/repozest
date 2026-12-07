import Foundation
import Testing
@testable import RepoZestCore

@Test func backupStampIsUTCAndRoundTrips() {
    let old = NSTimeZone.default
    NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
    defer { NSTimeZone.default = old }
    let d = Date(timeIntervalSince1970: 1_796_655_600)
    let name = "backup-\(Engine.stamp(d))"
    #expect(name == "backup-20261207150000Z")
    #expect(BackupInfo.date(named: name) == d)
    #expect(BackupInfo.date(named: name + ".tar") == d)
}

@Test func legacyBackupStampReadsAsLocalTime() {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let old = NSTimeZone.default
    NSTimeZone.default = la
    defer { NSTimeZone.default = old }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = la
    let want = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 7))!
    #expect(BackupInfo.date(named: "backup-20261207070000") == want)
}
