import Foundation

/// Data (a name, an address, a path) shown inside a localized sentence, kept apart from the sentence's direction. Without it,
/// Latin text between two arrows or around "<" ">" in a right-to-left language joins the surrounding run and the arrow, or a
/// bracket, lands on the wrong side. First-strong isolates (U+2068 ... U+2069) are invisible and need no language check.
/// Display only: never for text that is copied, exported, or sent to git.
public func isolated(_ s: String) -> String {
    // A bidi control inside the data could close the isolate early, so those are dropped; wrapping twice is then the same as once.
    let clean = String(String.UnicodeScalarView(s.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    return "\u{2068}\(clean)\u{2069}"
}

extension PlannedChange {
    /// "Author: Old  →  New" for the preview, each name isolated so the arrow keeps pointing at the new author in Arabic and Hebrew.
    public var authorChangeLine: String? {
        guard let to = newAuthor else { return nil }
        return String(localized: "Author: \(isolated(author))  →  \(isolated(to))")
    }
}
