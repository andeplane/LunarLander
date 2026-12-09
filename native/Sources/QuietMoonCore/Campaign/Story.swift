// Story beats: radio lines and captions (Teo in orbit, Flight on Earth, Kaia's
// own thoughts, notes found on the ground) shown one after another at the
// bottom of the screen, and kept in the campaign log.

import Foundation

/// Who is speaking. String-backed so a phase can add its own voices.
public struct Speaker: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ name: String) { rawValue = name }

    /// Teo Marek, the pilot of Heron in orbit.
    public static let teo = Speaker("TEO")
    /// Mission control on Earth (1.3 s each way).
    public static let flight = Speaker("FLIGHT")
    /// Kaia Voss, the player, aloud or on the radio.
    public static let kaia = Speaker("KAIA")
    /// Kaia's thoughts and narration (drawn in italics, no name).
    public static let narration = Speaker("")
    /// Writing found in the world (the cairn panel, a card).
    public static let note = Speaker("NOTE")
    /// The ship's own voice: alarms, computer messages.
    public static let plover = Speaker("PLOVER")
}

public struct StoryLine: Codable, Equatable, Sendable {
    public var speaker: Speaker
    public var text: String
    /// Mission clock (L+ hours) when it was said; set by the director when the line is shown.
    public var clock: Double?
    /// Seconds on screen; nil = from the length of the text.
    public var duration: Double?

    public init(_ speaker: Speaker, _ text: String, duration: Double? = nil) {
        self.speaker = speaker
        self.text = text
        self.duration = duration
    }

    /// About 3 words a second, at least 3 s.
    public var displaySeconds: Double {
        if let duration { return duration }
        let words = text.split(whereSeparator: { $0 == " " }).count
        return max(3, 1.2 + Double(words) * 0.33)
    }
}

/// Lines waiting to be shown, one at a time.
public struct CaptionQueue: Sendable {
    public private(set) var showing: StoryLine?
    private var pending: [StoryLine] = []
    private var remaining = 0.0
    /// Gap between two lines, seconds.
    public var gap = 0.35
    private var gapLeft = 0.0

    public init() {}

    public var isIdle: Bool { showing == nil && pending.isEmpty }
    public var queuedCount: Int { pending.count }

    public mutating func enqueue(_ line: StoryLine) { pending.append(line) }

    public mutating func clear() {
        pending.removeAll()
        showing = nil
        remaining = 0
        gapLeft = 0
    }

    /// Advances the clock; returns the line that starts showing on this step, if any.
    public mutating func advance(_ dt: Double) -> StoryLine? {
        if showing != nil {
            remaining -= dt
            if remaining > 0 { return nil }
            showing = nil
            gapLeft = gap
            return nil  // the gap starts on the next step, so lines never run back to back
        }
        if gapLeft > 0 {
            gapLeft -= dt
            if gapLeft > 0 { return nil }
        }
        guard !pending.isEmpty else { return nil }
        let line = pending.removeFirst()
        showing = line
        remaining = line.displaySeconds
        return line
    }

    /// Ends the line on screen now (the player skips it).
    public mutating func skip() {
        guard showing != nil else { return }
        remaining = 0
    }
}
