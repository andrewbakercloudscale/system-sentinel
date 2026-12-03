import Foundation

/// Results the views and insights would otherwise rebuild on every redraw: a week of usage
/// summaries is ~1,400 entries by 168 hours, and SwiftUI redraws a card on every published
/// change, every hover and every keystroke in a filter.
///
/// A value is reused while its `stamp` is unchanged and it is younger than `ttl`. Views that
/// follow each sample pass `model.sampleGeneration` as the stamp; slower ones a `ttl` of a
/// minute or five, since an hourly bucket barely moves in that time.
@MainActor
final class Memo {
    private var store: [String: (at: Date, stamp: Int, value: Any)] = [:]

    func value<T>(_ key: String, ttl: TimeInterval = .infinity, stamp: Int = 0, _ make: () -> T) -> T {
        let now = Date()
        if let hit = store[key], hit.stamp == stamp, now.timeIntervalSince(hit.at) < ttl, let v = hit.value as? T {
            return v
        }
        let v = make()
        store[key] = (now, stamp, v)
        return v
    }

    /// Drops everything, for example after the history retention changes.
    func clear() { store.removeAll() }
}
