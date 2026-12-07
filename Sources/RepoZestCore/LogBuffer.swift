import Foundation

/// Console text: appends queue in `pending` and join `text` on flush, which keeps the last ~300k characters and a pre-sliced tail for display.
public struct LogBuffer: Sendable {
    public private(set) var text = ""
    public private(set) var tail = ""
    public private(set) var pending = ""
    public init() {}
    public var isEmpty: Bool { text.isEmpty && pending.isEmpty }
    public mutating func append(_ s: String) { pending += s }
    public mutating func flush() {
        text += pending; pending = ""
        if text.utf8.count > 400_000 { text = String(text.suffix(300_000)) }
        tail = String(text.suffix(30_000))
    }
    public mutating func clear() { self = LogBuffer() }
}
