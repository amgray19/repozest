import AppKit
import SwiftUI

/// Leftward Labs artwork, copied from the studio's canonical assets (LeftwardLabs owns them; replace, never redraw).
enum BrandArt {
    static func image(_ name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Brand") { return NSImage(contentsOf: url) }
        // Debug builds run outside an app bundle: read from the repository.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return NSImage(contentsOf: repo.appendingPathComponent("Resources/Brand/\(name).png"))
    }
}

/// The Leftward Labs wordmark in the variant that reads on the current appearance.
struct StudioWordmark: View {
    @Environment(\.colorScheme) private var scheme
    var height: CGFloat = 16
    var body: some View {
        if let img = BrandArt.image(scheme == .dark ? "leftwardlabs" : "leftwardlabs-light") {
            Image(nsImage: img).resizable().scaledToFit().frame(height: height)
                .accessibilityLabel("Leftward Labs")
        }
    }
}

struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "Version \(info?["CFBundleShortVersionString"] as? String ?? "dev") (\(info?["CFBundleVersion"] as? String ?? "0"))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            VStack(spacing: 4) {
                Text("RepoCleaner").font(.title.weight(.bold))
                Text(version).font(.callout).foregroundStyle(.secondary)
            }
            Text("Your commits, credited to you. AI co-author lines removed, everyone else's credit kept.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 4)
            if let mark = BrandArt.image("ll-mark") {
                Image(nsImage: mark).resizable().scaledToFit().frame(width: 64, height: 64)
                    .shadow(color: .cyan.opacity(0.45), radius: 14)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                Text("BY").font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(1.5)
                StudioWordmark(height: 18)
            }
            Text("Free and open source (MIT). © 2026 Leftward Labs LLC")
                .font(.caption).foregroundStyle(.secondary)
            Link("leftwardlabs.com", destination: URL(string: "https://leftwardlabs.com")!).font(.caption)
        }
        .padding(28)
        .frame(width: 380)
        .textSelection(.enabled)
        .brandWindow()
    }
}
