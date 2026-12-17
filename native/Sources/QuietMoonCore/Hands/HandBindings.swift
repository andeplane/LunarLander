// The hand gestures of each mode, worded for a controls panel and the
// first-run tips (the game controller wording is in Modes/GameMode.swift).
// "Main hand" is the right hand unless the player swapped hands in Settings.

/// One row of a controls panel: a gesture and what it does.
public struct HandBinding: Sendable, Equatable {
    /// SF Symbol name.
    public let symbol: String
    public let gesture: String
    public let action: String

    public init(_ symbol: String, _ gesture: String, _ action: String) {
        self.symbol = symbol
        self.gesture = gesture
        self.action = action
    }
}

public extension GameMode {
    /// The hand gestures, in the order a controls panel lists them.
    func handBindings(steering: HandSteering = .tilt, swapHands: Bool = false) -> [HandBinding] {
        let main = swapHands ? "Left hand" : "Right hand"
        let other = swapHands ? "Right hand" : "Left hand"
        let pause = HandBinding("pause.circle", "Either hand: pinch twice quickly", "Pause")
        switch self {
        case .lander:
            return [
                .init("hand.pinch", "Either hand: pinch once", "Begin descent, next mission"),
                steering == .tilt
                    ? HandBinding("rotate.3d", "\(main): pinch, hold and tilt", "Tilt the lander")
                    : HandBinding("arrow.up.and.down.and.arrow.left.and.right", "\(main): pinch, hold and move", "Tilt the lander"),
                .init("arrow.triangle.2.circlepath", "\(main): pinch, hold and twist", "Yaw left and right"),
                .init("arrow.up.and.down", "\(other): pinch, hold and raise or lower", "Throttle"),
                .init("hand.tap", "\(other): pinch once", "Hover hold"),
                pause,
            ]
        case .explore:
            return [
                .init("hand.pinch", "\(main): pinch, hold and push", "Fly that way; further is faster"),
                .init("hare", "\(main): push a long way", "Speed boost"),
                .init("arrow.left.and.right", "\(other): pinch, hold and move sideways", "Turn"),
                pause,
            ]
        case .rover:
            return [
                .init("steeringwheel", "Both hands: pinch, hold and turn like a wheel", "Steer"),
                .init("arrow.up.and.down", "Both hands: push away or pull back", "Drive, brake and reverse"),
                .init("hand.pinch", "One hand: pinch, hold and move", "Drive and steer like a joystick"),
                .init("hand.tap", "\(other): pinch once", "Driver's seat or chase view"),
                pause,
            ]
        }
    }

    /// Short hints shown the first time the mode starts (hand wording).
    func handTips(steering: HandSteering = .tilt, swapHands: Bool = false) -> [String] {
        let main = swapHands ? "left" : "right"
        let other = swapHands ? "right" : "left"
        switch self {
        case .lander:
            return ["Pinch once to begin the descent. Then pinch and hold your \(other) hand and raise it: that is the throttle.",
                    steering == .tilt
                        ? "Pinch and hold your \(main) hand and tilt it. The lander tilts the same way; let go and it levels out."
                        : "Pinch and hold your \(main) hand and move it like a joystick. Let go and the lander levels out.",
                    "Touch down below 2 m/s, upright and inside the pad ring. Pinch twice quickly to pause."]
        case .explore:
            return ["Pinch and hold your \(main) hand, then push it where you want to go. Further is faster.",
                    "Pinch and hold your \(other) hand and move it sideways to turn.",
                    "Let go to stop. Pinch twice quickly to pause."]
        case .rover:
            return ["Pinch both hands and hold them like a steering wheel. Turn it to steer.",
                    "Push the wheel away to drive, pull it back to brake and reverse.",
                    "A single pinch of your \(other) hand switches the view. Pinch twice quickly to pause."]
        }
    }
}
