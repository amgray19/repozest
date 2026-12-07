/// Opens once: the first `open()` returns true, every later one false. Guards one-shot work such as app launch.
public struct Latch: Sendable {
    private var opened = false
    public init() {}
    public mutating func open() -> Bool {
        defer { opened = true }
        return !opened
    }
}
