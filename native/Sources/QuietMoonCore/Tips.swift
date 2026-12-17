// First-run tips: a short line of text, one tip after another.
//
// A tip counts as seen at the moment it is put up, so leaving a mode in the
// middle of the sequence keeps the rest for next time. The clock only runs
// while the game does: time on the pause screen, in photo mode or behind an
// intro panel does not use up a tip.

import Foundation

public struct TipSequence: Equatable, Sendable {
    /// How long each tip stays up, in seconds of play.
    public static let showSeconds = 6.0

    /// The tip on screen.
    public private(set) var current: String?
    /// Tips still to come, in order.
    public private(set) var pending: [String] = []
    /// How many of the mode's tips have been put up, counting earlier runs.
    public private(set) var seen = 0
    private var remaining = 0.0

    public init() {}

    /// Starts the sequence at the first tip not yet seen. The first one appears on the next
    /// `advance` that runs.
    public mutating func queue(_ tips: [String], seen: Int) {
        let done = min(max(seen, 0), tips.count)
        pending = Array(tips[done...])
        self.seen = done
        current = nil
        remaining = 0
    }

    /// Advances by `dt` seconds. While `running` is false nothing changes. Returns the new
    /// seen count in the frame a tip is put up (to be stored), otherwise nil.
    public mutating func advance(dt: Double, running: Bool) -> Int? {
        guard running else { return nil }
        remaining -= max(dt, 0)
        guard remaining <= 0 else { return nil }
        guard !pending.isEmpty else {
            current = nil
            remaining = 0
            return nil
        }
        current = pending.removeFirst()
        remaining = Self.showSeconds
        seen += 1
        return seen
    }

    /// "Show tips again" while the sequence is still running: it starts over at the first tip,
    /// so the seen count it hands back next counts from there. A finished sequence stays done
    /// (the mode queues its tips afresh the next time it starts).
    public mutating func rewind(_ tips: [String]) {
        guard current != nil || !pending.isEmpty else { return }
        queue(tips, seen: 0)
    }

    /// Drops the tip on screen and the ones not yet shown (they stay unseen).
    public mutating func clear() {
        pending.removeAll()
        current = nil
        remaining = 0
    }
}

/// How many of a mode's tips the player has seen, kept in the preference store.
public struct TipProgress {
    private let store: PreferenceStore

    public init(store: PreferenceStore) { self.store = store }

    /// Older builds stored one flag per mode, set as soon as the tips were queued.
    static func legacyKey(_ mode: String) -> String { "quietmoon.tipsSeen.\(mode)" }
    static func countKey(_ mode: String) -> String { "quietmoon.tipsShown.\(mode)" }

    public func seen(mode: String, total: Int) -> Int {
        if let count = store.integer(Self.countKey(mode)) { return min(max(count, 0), total) }
        return store.flag(Self.legacyKey(mode)) ? total : 0
    }

    public func markSeen(_ count: Int, mode: String, total: Int) {
        store.setInteger(min(max(count, 0), total), Self.countKey(mode))
        if count >= total { store.setFlag(true, Self.legacyKey(mode)) }
    }

    /// "Show tips again": every mode starts over.
    public func reset(modes: [String]) {
        for mode in modes {
            store.remove(Self.countKey(mode))
            store.remove(Self.legacyKey(mode))
        }
    }
}
