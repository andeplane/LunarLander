// The bridge between the visionOS app's SwiftUI front end (main thread) and
// the immersive engine's render thread: which mode to play, whether the game
// is held behind a menu, the saved settings, and the events the engine sends
// back (controller Menu button or two quick pinches, A while a panel is up, a
// pinch in the space, the space ending).

#if os(visionOS)
import Foundation
import QuietMoonCore

/// What the engine reports back to the front end. Delivered on the main queue.
public enum MoonEvent: Sendable, Equatable {
    /// The controller's Menu (or Options/View) button, or two quick pinches while the hands fly.
    case menuButton
    /// A while the game is held behind a panel (start, resume).
    case confirm
    /// A pinch in the immersive space, away from any window.
    case pinch
    /// The immersive space went away (Leave, or the Digital Crown).
    case ended
}

/// A few live numbers for the pause panel.
public struct MoonStatus: Sendable, Equatable {
    public var mode: GameMode = .lander
    public var landerPhase: LanderPhase = .briefing
    public var missionIndex = 0
    /// Explore: height above the ground; lander: radar altitude; rover: unused.
    public var altitude = 0.0
    /// Speed in m/s (lander: descent rate).
    public var speed = 0.0
    /// Rover: odometer in metres.
    public var distance = 0.0
    public var controllerConnected = false
    /// Hand gestures are flying the game (hand tracking runs and the setting is on).
    public var handGestures = false
    public init() {}
}

public final class MoonSession: @unchecked Sendable {
    struct Snapshot {
        var mode: GameMode
        var held: Bool
        var settings: GameSettings
        var restarts: Int
    }

    private let lock = NSLock()
    private var mode: GameMode
    private var held = false
    private var settings: GameSettings
    private var restarts = 0
    private var status = MoonStatus()
    private var handGestures = false

    /// `-autoplay`: the autopilot flies, the explorer drifts, the rover slaloms (screenshots, demos).
    public let autoplay: Bool
    /// Receives engine events on the main queue.
    public var onEvent: @MainActor (MoonEvent) -> Void = { _ in }

    public init(mode: GameMode = .lander, settings: GameSettings = GameSettings(), autoplay: Bool = false) {
        self.mode = mode
        self.settings = settings
        self.autoplay = autoplay
    }

    // MARK: Front end → engine

    /// Starts `mode` from the beginning (the same mode starts over).
    public func start(_ mode: GameMode) {
        lock.lock(); defer { lock.unlock() }
        self.mode = mode
        restarts += 1
    }

    /// Starts the current mode over (lander: the same mission).
    public func restart() {
        lock.lock(); defer { lock.unlock() }
        restarts += 1
    }

    /// Freezes the simulation (pause menu, mode intro). The Moon keeps rendering and head tracking.
    public func setHeld(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        held = value
    }

    public func update(settings: GameSettings) {
        lock.lock(); defer { lock.unlock() }
        self.settings = settings
    }

    public var currentMode: GameMode {
        lock.lock(); defer { lock.unlock() }
        return mode
    }

    /// True while hand gestures fly the game: a pinch in the space is then a control, and
    /// two quick pinches pause (the engine sends `.menuButton`).
    public var handGesturesActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return handGestures
    }

    public var currentStatus: MoonStatus {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    // MARK: Engine side

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(mode: mode, held: held, settings: settings, restarts: restarts)
    }

    func setHandGestures(active: Bool) {
        lock.lock(); defer { lock.unlock() }
        handGestures = active
    }

    func publish(_ status: MoonStatus) {
        lock.lock(); defer { lock.unlock() }
        self.status = status
    }

    func send(_ event: MoonEvent) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { onEvent(event) }
        }
    }
}
#endif
