// The three ways to play Quiet Moon, described once for every host's menus:
// titles and subtitles, the game controller mapping and first-run tips.
//
// The visionOS app reads everything from here. The Mac front end still has its
// own PlayMode (keyboard and mouse) and can adopt this later.

/// A way to play.
public enum GameMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case lander, explore, rover

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lander: return "Fly the Lander"
        case .explore: return "Explore"
        case .rover: return "Drive the Rover"
        }
    }

    public var subtitle: String {
        switch self {
        case .lander: return "Land on the Moon, from inside the cockpit"
        case .explore: return "Free flight over the lunar surface"
        case .rover: return "Cross the lunar surface in the Apollo LRV"
        }
    }

    /// Small caps line above the title on intro screens.
    public var kicker: String {
        switch self {
        case .lander: return "Apollo Lunar Module"
        case .explore: return "Free flight"
        case .rover: return "Lunar Roving Vehicle"
        }
    }

    /// One sentence on what the mode is about.
    public var pitch: String {
        switch self {
        case .lander: return "Take the controls for the last few hundred metres and set the LM down on the pad, gently."
        case .explore: return "Fly anywhere you look. Craters, boulder fields and ridges go on forever."
        case .rover: return "Take the LRV out across the regolith. Mind the boulders and the crater rims."
        }
    }

    /// Game controller mapping, in the order a controls panel lists it.
    public var controllerBindings: [ControllerBinding] {
        switch self {
        case .lander:
            return [
                .init(.leftStick, "Tilt the lander"),
                .init(.rightStick, "Yaw left and right"),
                .init(.rightTrigger, "Throttle up"),
                .init(.leftTrigger, "Throttle down"),
                .init(.rightShoulder, "Full thrust (hold)"),
                .init(.buttonA, "Begin descent, next mission"),
                .init(.buttonB, "Hover hold"),
                .init(.buttonX, "Cut the engine"),
                .init(.buttonY, "Restart the mission"),
                .init(.menu, "Pause"),
            ]
        case .explore:
            return [
                .init(.leftStick, "Fly where you look, strafe"),
                .init(.rightStick, "Turn"),
                .init(.rightTrigger, "Climb"),
                .init(.leftTrigger, "Descend"),
                .init(.rightShoulder, "Speed boost (hold)"),
                .init(.dpadUpDown, "Faster or slower"),
                .init(.buttonY, "Back to the landing site"),
                .init(.menu, "Pause"),
            ]
        case .rover:
            return [
                .init(.rightTrigger, "Drive"),
                .init(.leftTrigger, "Reverse"),
                .init(.leftStick, "Steer"),
                .init(.buttonB, "Brake (hold)"),
                .init(.buttonX, "Driver's seat or chase view"),
                .init(.buttonY, "Back onto the wheels"),
                .init(.menu, "Pause"),
            ]
        }
    }

    /// Short hints shown the first time the mode starts (controller wording).
    public var controllerTips: [String] {
        switch self {
        case .lander:
            return ["Press A to begin the descent. The triggers set the throttle, the left stick tilts the LM.",
                    "Touch down below 2 m/s, upright and inside the pad ring for a good score.",
                    "B holds a hover while you line up. Y restarts the mission."]
        case .explore:
            return ["Push the left stick to fly where you look. The triggers climb and descend.",
                    "Hold the right shoulder button to boost, and use the d-pad to change speed.",
                    "Lost? Y takes you back to the landing site."]
        case .rover:
            return ["The right trigger drives, the left trigger reverses, the left stick steers.",
                    "X switches between the driver's seat and a chase view behind the rover.",
                    "Stuck or upside down? Y puts the rover back on its wheels."]
        }
    }
}

/// A control on an extended game controller (Xbox, PlayStation, and MFi layouts).
public enum ControllerInput: String, CaseIterable, Sendable {
    case leftStick, rightStick, leftTrigger, rightTrigger, leftShoulder, rightShoulder
    case buttonA, buttonB, buttonX, buttonY, dpadUpDown, dpadLeftRight, menu

    /// Name for a controls panel (Xbox-style letters; PlayStation pads map A, B, X, Y to ✕, ○, □, △).
    public var label: String {
        switch self {
        case .leftStick: return "Left stick"
        case .rightStick: return "Right stick"
        case .leftTrigger: return "Left trigger"
        case .rightTrigger: return "Right trigger"
        case .leftShoulder: return "Left shoulder"
        case .rightShoulder: return "Right shoulder"
        case .buttonA: return "A"
        case .buttonB: return "B"
        case .buttonX: return "X"
        case .buttonY: return "Y"
        case .dpadUpDown: return "D-pad up / down"
        case .dpadLeftRight: return "D-pad left / right"
        case .menu: return "Menu"
        }
    }
}

/// One row of a controls panel.
public struct ControllerBinding: Sendable, Equatable {
    public let input: ControllerInput
    public let action: String
    public init(_ input: ControllerInput, _ action: String) {
        self.input = input
        self.action = action
    }
}
