import AppKit
import RepoZestCore
import SwiftUI

nonisolated extension NSColor {
    convenience init(hex: Int) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    /// The accent as a filled surface; white text passes 4.5:1 on it (tested in Palette).
    static let brand = Color(nsColor: NSColor(hex: Palette.brandFill))
    /// The accent as words and symbols, lifted in dark mode to pass 4.5:1.
    static let brandText = Color(nsColor: NSColor(name: nil) { @Sendable appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: Palette.brandTextDark) : NSColor(hex: Palette.brandTextLight)
    })
}

private func adaptive(_ light: Int, _ dark: Int) -> Color {
    Color(nsColor: NSColor(name: nil) { @Sendable a in
        NSColor(hex: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
    })
}

extension Color {
    /// Status words on the pale backdrop; the system hues are about 2:1 there, these pass 4.5:1 in light mode.
    static let warnText = adaptive(0x8A3B00, 0xFF9F0A)
    static let okText = adaptive(0x1B6B2E, 0x32D74B)
    static let dangerText = adaptive(0xB3261E, 0xFF6961)
    /// Solid fill for the sidebar footer: the gradient's darkest blue, so it reads as part of the window.
    static let footer = adaptive(0xE9F0FF, 0x0B1633)
}

/// The window backdrop: deep navy into blue and indigo, with a teal glow near the accent. Pale tints in light mode.
struct Backdrop: View {
    var body: some View {
        MeshGradient(width: 3, height: 3, points: [
            [0, 0], [0.5, 0], [1, 0],
            [0, 0.5], [0.55, 0.45], [1, 0.5],
            [0, 1], [0.5, 1], [1, 1],
        ], colors: [
            adaptive(0xEEF3FF, 0x0A1128), adaptive(0xE3ECFF, 0x0F1F4D), adaptive(0xE6E9FF, 0x1B1B4F),
            adaptive(0xE8F1FF, 0x0C1A3E), adaptive(0xDCE7FF, 0x14306E), adaptive(0xE9E6FF, 0x221E5C),
            adaptive(0xE3F4F4, 0x08263A), adaptive(0xDDEFF6, 0x0D3B5C), adaptive(0xE4EEFF, 0x13224F),
        ])
        .ignoresSafeArea()
    }
}

extension View {
    /// The main window's navy-and-blue backdrop, for every other window: forms and lists drop their gray so it shows through.
    func brandWindow() -> some View {
        scrollContentBackground(.hidden).containerBackground(for: .window) { Backdrop() }
    }

    /// A list on the blue backdrop: frosted like the cards, instead of gray and black stripes.
    func brandList() -> some View {
        listStyle(.inset(alternatesRowBackgrounds: false)).scrollContentBackground(.hidden)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    /// A filled action in brand teal. Plain controls keep the user's system accent, so labels never sit in dark teal on dark gray.
    func prominent() -> some View { buttonStyle(.borderedProminent).tint(.brand) }

    /// The content surface: frosted over the backdrop. Liquid Glass stays on the toolbar and sidebar.
    func card() -> some View {
        padding(18)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }
}

struct StatusStyle {
    let symbol: String, color: Color, title: String, detail: String
}

extension Repo {
    var summary: String {
        let a = info.analysis
        let claim = plural(a.toClaim, "commit", "commits")
        let main = a.footers > 0
            ? String(localized: "\(plural(a.trailers, "AI co-author line", "AI co-author lines")) and \(plural(a.footers, "AI footer", "AI footers")) to remove and \(claim) to credit to you.")
            : String(localized: "\(plural(a.trailers, "AI co-author trailer", "AI co-author trailers")) to remove and \(claim) to credit to you.")
        return info.finderFiles > 0
            ? main + "\n" + String(localized: "Finder .DS_Store files in \(plural(info.finderFiles, "commit", "commits")) are removed too.")
            : main
    }

    func style(included: Bool) -> StatusStyle {
        if status == .ready, notYours {
            return StatusStyle(symbol: "hand.raised.fill", color: .secondary, title: String(localized: "Not yours"),
                               detail: String(localized: "The remote doesn't accept pushes from you, so this is someone else's project. RepoZest never rewrites or pushes it."))
        }
        if status == .ready, let live = olderThan {
            return StatusStyle(symbol: "doc.on.doc", color: .orange, title: String(localized: "Older copy"),
                               detail: String(localized: "Another copy in your list, \((live as NSString).abbreviatingWithTildeInPath), is up to date with the same remote. Clean that one instead."))
        }
        return switch status {
        case .inspecting:
            StatusStyle(symbol: "magnifyingglass", color: .secondary, title: String(localized: "Checking history"), detail: String(localized: "Reading commits and trailers."))
        case .ready where info.isClean:
            StatusStyle(symbol: "checkmark.seal.fill", color: .green, title: String(localized: "Already clean"),
                        detail: String(localized: "Every commit from you or your AI tools is yours, and no AI co-author trailers or Finder .DS_Store files remain."))
        case .ready where info.dirty:
            StatusStyle(symbol: "exclamationmark.triangle.fill", color: .orange, title: String(localized: "Uncommitted changes"),
                        detail: String(localized: "Choose what happens to them below.") + "\n" + summary)
        case .ready:
            included ? StatusStyle(symbol: "sparkles", color: .brandText, title: String(localized: "Ready to clean"), detail: summary)
                     : StatusStyle(symbol: "minus.circle", color: .secondary, title: String(localized: "Not in the next run"), detail: summary)
        case .working(let step):
            StatusStyle(symbol: "arrow.triangle.2.circlepath", color: .brandText, title: step, detail: String(localized: "Keep RepoZest open until this finishes."))
        case .done(let s):
            StatusStyle(symbol: "checkmark.circle.fill", color: .green, title: s,
                        detail: info.origin.isEmpty ? String(localized: "There's no origin remote, so nothing was pushed.")
                            : s == RepoStatus.pushedAsIs ? String(localized: "Pushed from this Mac. This was not a verified clean.")
                            : String(localized: "The clean history is on the remote."))
        case .skipped(let s):
            StatusStyle(symbol: "forward.end.circle", color: .secondary, title: s, detail: s == RepoStatus.leftUnpushed ? String(localized: "Nothing was cleaned or pushed.") : String(localized: "The clean history is only on this Mac. Push it when you're ready."))
        case .tooLarge:
            StatusStyle(symbol: "externaldrive.badge.xmark", color: .red, title: String(localized: "A file is too large for GitHub"),
                        detail: String(localized: "GitHub rejects files over 100 MB. Strip files over 95 MB from the history, then push again."))
        case .protected:
            StatusStyle(symbol: "lock.fill", color: .red, title: String(localized: "Branch protection blocked the push"),
                        detail: String(localized: "Allow force pushes for this repository on GitHub, push again, then turn protection back on."))
        case .auth:
            StatusStyle(symbol: "person.crop.circle.badge.exclamationmark", color: .red, title: String(localized: "Git couldn't sign in to GitHub"),
                        detail: String(localized: "Run \("gh auth login") in Terminal or add an SSH key, then push again."))
        case .failed(let m):
            StatusStyle(symbol: "xmark.octagon.fill", color: .red, title: String(localized: "Push failed"), detail: m)
        case .remoteAhead(let gap, let branches):
            switch gap {
            case .behind:
                StatusStyle(symbol: "arrow.down.circle.fill", color: .orange, title: String(localized: "The remote has newer commits"),
                            detail: String(localized: "Update from the remote to bring \(branches.joined(separator: ", ")) up to date, then clean. Nothing here is lost."))
            case .alreadyRewritten:
                StatusStyle(symbol: "checkmark.arrow.trianglehead.counterclockwise", color: .orange, title: String(localized: "Already cleaned from another copy"),
                            detail: String(localized: "The remote has the same files with cleaned history, so this copy is out of date. Use the remote's version instead of cleaning again."))
            case .diverged:
                StatusStyle(symbol: "arrow.triangle.branch", color: .red, title: String(localized: "Changed here and on the remote"),
                            detail: String(localized: "\(branches.joined(separator: ", ")) has commits in both places. Combine with the remote to keep both, then clean again."))
            }
        case .error(let m):
            StatusStyle(symbol: "xmark.octagon.fill", color: .red, title: String(localized: "Stopped"), detail: m)
        }
    }
}

struct Pill: View {
    let text: String, color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.14), in: .capsule)
    }
}

extension AuthorSummary.Role {
    var tag: (text: String, color: Color) {
        switch self {
        case .you: (String(localized: "You"), .brandText)
        case .alias: (String(localized: "Your other address"), .blue)
        case .ai: (String(localized: "AI, becomes you"), .purple)
        case .kept: (String(localized: "Keeps credit"), .secondary)
        }
    }
}

func backupDate(_ name: String) -> Date? { BackupInfo.date(named: name) }
