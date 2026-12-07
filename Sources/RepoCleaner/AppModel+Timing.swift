import Foundation
import Network
import RepoCleanerCore

/// Backup speed, measured on each backup, and the network link, so a run can say how long it will take.
extension AppModel {
    /// Bytes per second the last backups to this folder took, including the check that reads them back.
    var backupSpeed: Double? {
        (UserDefaults.standard.dictionary(forKey: "backupSpeeds") as? [String: Double])?[backupFolder]
    }

    func recordBackupSpeed(bytes: Int64, seconds: Double) {
        // Small backups are mostly fixed overhead and would make big ones look fast.
        guard bytes > 50_000_000, seconds > 1 else { return }
        var all = UserDefaults.standard.dictionary(forKey: "backupSpeeds") as? [String: Double] ?? [:]
        let measured = Double(bytes) / seconds
        all[backupFolder] = all[backupFolder].map { ($0 + measured) / 2 } ?? measured
        UserDefaults.standard.set(all, forKey: "backupSpeeds")
    }

    func startLinkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let link: String? = path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : path.usesInterfaceType(.wifi) ? "Wi-Fi" : nil
            Task { @MainActor in AppModel.shared.link = link }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    /// One line for the confirm sheet: how much the backups copy and how long that should take.
    func backupEstimate(bytes: Int64) -> (text: String, slow: Bool) {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let remote = engine.backupIsRemote
        let over = remote ? (link.map { " over \($0)" } ?? " over the network") : ""
        guard let speed = backupSpeed else {
            let slow = remote && link == "Wi-Fi" && bytes > 2_000_000_000
            return ("Backups copy \(size) to \(backupFolderName)\(over). The first backup measures the speed, so later runs can say how long they'll take."
                    + (slow ? " That much over Wi-Fi can take a long time." : ""), slow)
        }
        let seconds = Double(bytes) / speed
        let rate = ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file)
        let slow = seconds > 300
        var text = "Backups copy \(size) to \(backupFolderName)\(over): \(roughDuration(seconds)) at the last measured \(rate) per second."
        if slow { text += remote && link == "Wi-Fi" ? " Plug in Ethernet to make it faster, or back up to a folder on this Mac in Settings > Backups." : " Choose a faster backup folder in Settings > Backups to shorten it." }
        return (text, slow)
    }

    var backupFolderName: String { (backupFolder as NSString).lastPathComponent }
}
