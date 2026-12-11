import Foundation

/// A fresh list of suggestions with the user's ticks carried over: an entry still present keeps the tick the user left on it,
/// a new entry keeps its default, and an entry that is gone is dropped. Order and details come from `fresh`.
public func carryingPicks<T: Identifiable>(from old: [T], into fresh: [T], pick: WritableKeyPath<T, Bool>) -> [T] {
    let ticks = Dictionary(old.map { ($0.id, $0[keyPath: pick]) }, uniquingKeysWith: { _, last in last })
    return fresh.map { item in
        var item = item
        if let tick = ticks[item.id] { item[keyPath: pick] = tick }
        return item
    }
}
