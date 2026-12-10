// Small input rules of the macOS host, kept free of AppKit so they can be
// tested: when losing window focus pauses the game, what the scroll wheel does
// in each mode, and the --keys script that drives a headless run.

import Foundation

/// The front-end screen that is up.
public enum PlayScreen: Equatable, Sendable {
    case menu, playing, paused, settings, photo
}

public enum FocusLoss {
    public struct State: Equatable, Sendable {
        public var screen: PlayScreen
        /// A mode's start panel is up (the game is already frozen behind it).
        public var intro: Bool
        /// The lander is on its briefing or debrief screen: nothing is moving.
        public var landerIdle: Bool
        /// Autoplay, benchmark and headless runs carry on without anyone at the keyboard.
        public var unattended: Bool

        public init(screen: PlayScreen, intro: Bool = false, landerIdle: Bool = false, unattended: Bool = false) {
            self.screen = screen
            self.intro = intro
            self.landerIdle = landerIdle
            self.unattended = unattended
        }
    }

    /// True when the window losing focus should open the pause screen: only while something
    /// is actually running. Menus, the pause and settings screens and photo mode (already
    /// frozen) stay as they are.
    public static func pauses(_ state: State) -> Bool {
        state.screen == .playing && !state.intro && !state.landerIdle && !state.unattended
    }
}

/// What a turn of the scroll wheel changes.
public enum ScrollTarget: Equatable, Sendable {
    /// The photo camera's move speed.
    case photoSpeed
    /// Explore's flight speed.
    case exploreSpeed
    /// The lander chase camera's distance.
    case chaseZoom
    /// Nothing: a menu is up, the rover is being driven (web RoverMode has no wheel handler),
    /// or the mode has a view of its own that takes the wheel itself.
    case nothing

    /// `ownView`: orbital descent, the low road or the walk on foot is on screen; their own
    /// cameras handle the wheel (or ignore it), so nothing here may change.
    public static func route(photo: Bool, blocked: Bool, exploring: Bool, driving: Bool, ownView: Bool = false) -> ScrollTarget {
        if photo { return .photoSpeed }
        if blocked || ownView { return .nothing }
        if exploring { return .exploreSpeed }
        if driving { return .nothing }
        return .chaseZoom
    }
}

public enum ExploreSpeed {
    /// Base flight speed limits in m/s (web FlightController: 1 to 1000).
    public static let range = FreeFlight.speedRange
    /// Speed change per scroll point.
    public static let perPoint = 0.02

    public static func scrolled(_ speed: Double, by deltaY: Double) -> Double {
        min(max(speed * (1 + deltaY * perPoint), range.lowerBound), range.upperBound)
    }
}

/// `--keys T:key,T:key~S,T:blur,T:scroll=N,...`: key presses and other input on a timeline,
/// for headless checks of the menus and panels. `key` is a key name (return, space, esc, tab,
/// up, down, left, right, slash, shift, a letter or a digit); `key~S` holds it for S seconds;
/// `blur` is the window losing focus; `scroll=N` turns the wheel by N points.
public struct InputScript: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case press(String)
        case release(String)
        case focusLoss
        case scroll(Double)
    }

    public struct Event: Equatable, Sendable {
        public var time: Double
        public var action: Action
        public init(time: Double, action: Action) {
            self.time = time
            self.action = action
        }
    }

    /// How long a plain key press is held, so that it is down for at least a frame.
    public static let tapSeconds = 0.05

    /// In time order; events at the same time keep the order they were written in.
    public private(set) var events: [Event]

    /// Nil when the text is not a valid script.
    public init?(_ text: String) {
        var events: [Event] = []
        for item in text.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let time = Double(parts[0].trimmingCharacters(in: .whitespaces)), time.isFinite, time >= 0
            else { return nil }
            let what = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
            guard !what.isEmpty else { return nil }
            if what == "blur" {
                events.append(Event(time: time, action: .focusLoss))
            } else if what.hasPrefix("scroll=") {
                guard let delta = Double(what.dropFirst("scroll=".count)), delta.isFinite else { return nil }
                events.append(Event(time: time, action: .scroll(delta)))
            } else {
                let hold = what.split(separator: "~", omittingEmptySubsequences: false)
                var seconds = Self.tapSeconds
                if hold.count == 2 {
                    guard let s = Double(hold[1]), s.isFinite, s > 0 else { return nil }
                    seconds = s
                } else if hold.count != 1 {
                    return nil
                }
                let key = String(hold[0])
                guard !key.isEmpty, !key.contains("=") else { return nil }
                events.append(Event(time: time, action: .press(key)))
                events.append(Event(time: time + seconds, action: .release(key)))
            }
        }
        guard !events.isEmpty else { return nil }
        // A stable sort: equal times stay in written order
        self.events = events.enumerated().sorted { a, b in
            a.element.time != b.element.time ? a.element.time < b.element.time : a.offset < b.offset
        }.map(\.element)
    }

    /// Removes and returns the events whose time has come. A press and its release are never
    /// handed out together, so a key is down for at least one frame even when a frame stalls.
    public mutating func due(at time: Double) -> [Event] {
        var out: [Event] = []
        var pressed: Set<String> = []
        var kept: [Event] = []
        var holding = false
        for event in events {
            guard !holding, event.time <= time else { kept.append(event); continue }
            if case let .release(key) = event.action, pressed.contains(key) {
                // Its press goes out in this frame: this and everything after it wait
                holding = true
                kept.append(event)
                continue
            }
            if case let .press(key) = event.action { pressed.insert(key) }
            out.append(event)
        }
        events = kept
        return out
    }

    public var isFinished: Bool { events.isEmpty }
}

/// File names of headless shots (--ui-shot): `ui_TTT.png` with the run time in seconds and as
/// many decimals as it needs (up to milliseconds), and `_2`, `_3` for times that would still
/// give the same name.
public enum ShotNames {
    public static func names(prefix: String = "ui", times: [Double]) -> [String] {
        var seen: [String: Int] = [:]
        return times.map { time in
            var stem = String(format: "%07.3f", time)
            while stem.hasSuffix("0") { stem.removeLast() }
            if stem.hasSuffix(".") { stem.removeLast() }
            let base = "\(prefix)_\(stem)"
            let n = (seen[base] ?? 0) + 1
            seen[base] = n
            return n == 1 ? base + ".png" : "\(base)_\(n).png"
        }
    }
}
