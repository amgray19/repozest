import Foundation

/// One entry that can't be decoded is dropped alone, as the app does, so the rest of the array survives.
public struct Lossy<T: Decodable>: Decodable {
    public let value: T?
    public init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
