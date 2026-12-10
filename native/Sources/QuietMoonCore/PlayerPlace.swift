// Where Explore and the rover start.
//
// On the web one camera is shared by every mode, so Explore begins at the menu
// camera, near the ground, and the rover is parked under the camera wherever the
// player last was (ExploreMode.enter, RoverMode.enter). The Mac modes each have
// their own camera, so the same rule is written out here from what the player
// did last.

import Foundation
import simd

/// The mode the player was in most recently during this app run.
public enum LastPlayed: Equatable, Sendable {
    case nothing, explore, lander, rover
    /// The Long Quiet: it drives a rover of its own and leaves it (and the lander) far away.
    case campaign
}

/// The pose Explore begins with the first time it is entered: near the ground beside the
/// landing site, looking at it.
public struct ExploreStart: Equatable, Sendable {
    /// Height above the ground under the camera (m).
    public static let height = 6.0
    /// Horizontal distance to the place it looks at (m).
    public static let standOff = 32.0
    /// The compass direction the camera looks along (rad, 0 = -Z, positive towards +X): about
    /// north-east, across the light of the default sun (which stands in the south-east, +X +Z),
    /// so that craters and rocks show their shadows.
    public static let viewBearing = 0.9
    /// Aim this far above the subject's base (m), so the horizon sits in the upper half of the view.
    public static let aimHeight = 1.5

    public var position: SIMD3<Double>
    /// Yaw about +Y and pitch about the camera's X (rad), the angles the free-flight camera keeps.
    public var yaw: Double
    public var pitch: Double

    public init(position: SIMD3<Double>, yaw: Double, pitch: Double) {
        self.position = position
        self.yaw = yaw
        self.pitch = pitch
    }

    /// `subject` is the place to look at on the ground: the landed lander, or else the pad centre.
    public static func pose(subject: SIMD3<Double>, ground: (Double, Double) -> Double) -> ExploreStart {
        // Looking along the bearing means standing off the other way
        let along = SIMD3(sin(viewBearing), 0, -cos(viewBearing))
        var p = subject - along * standOff
        // Above the local ground, and never below the subject (a pad on a rise stays in view)
        p.y = max(ground(p.x, p.z) + height, subject.y + aimHeight + 1)
        let target = subject + SIMD3(0, aimHeight, 0)
        let d = target - p
        let flat = (d.x * d.x + d.z * d.z).squareRoot()
        return ExploreStart(position: p, yaw: atan2(-d.x, -d.z), pitch: atan2(d.y, flat))
    }
}

/// Where the rover is parked when driving starts.
public struct RoverStart: Equatable, Sendable {
    /// How far beside the lander or the pad centre the rover parks (m).
    public static let sideDistance = 14.0
    /// Compass bearing the rover faces when it starts by the landing site (rad, 0 = -Z, positive
    /// towards +X): about east, which puts the default sun (south-east, +X +Z) on the side the
    /// chase camera starts on, so the first view of the rover is lit and not a silhouette.
    public static let padBearing = 1.7

    /// The place the player was, and the step from it to where parking is looked for.
    public var origin: SIMD3<Double>
    public var offset: SIMD3<Double>
    /// Yaw about +Y the rover faces (rad).
    public var yaw: Double

    public var anchor: SIMD3<Double> { origin + offset }

    public init(origin: SIMD3<Double>, offset: SIMD3<Double>, yaw: Double) {
        self.origin = origin
        self.offset = offset
        self.yaw = yaw
    }

    /// The lander standing (or lying) on the ground.
    public struct Lander: Equatable, Sendable {
        public var position: SIMD3<Double>
        public var heading: Double
        public init(position: SIMD3<Double>, heading: Double) {
            self.position = position
            self.heading = heading
        }
    }

    /// An Explore camera the player has flown.
    public struct Explorer: Equatable, Sendable {
        public var position: SIMD3<Double>
        public var yaw: Double
        public init(position: SIMD3<Double>, yaw: Double) {
            self.position = position
            self.yaw = yaw
        }
    }

    /// True when a rover that already exists stays where it was left: the player has not been
    /// anywhere else on the ground since they last drove it. Flying in Explore, or landing the
    /// lander, moves the rover to that place; a lander left in the air does not.
    public static func keepsRover(last: LastPlayed, landerOnGround: Bool) -> Bool {
        switch last {
        case .rover, .nothing: return true
        case .explore, .campaign: return false
        case .lander: return !landerOnGround
        }
    }

    /// - Parameters:
    ///   - last: what the player did most recently
    ///   - explorer: the Explore camera, nil if Explore has not been entered in this run
    ///   - lander: the lander, nil unless it is on the ground
    ///   - pad: the landing site of the current mission
    public static func choose(last: LastPlayed, explorer: Explorer?, lander: Lander?, pad: SIMD3<Double>) -> RoverStart {
        // Straight from Explore: under the camera, facing the way it looked (web RoverMode.enter)
        if last == .explore, let explorer {
            return RoverStart(origin: explorer.position, offset: .zero, yaw: explorer.yaw)
        }
        // Beside the landed lander, clear of its legs (not one the campaign left somewhere)
        if last != .campaign, let lander {
            let h = lander.heading
            return RoverStart(origin: lander.position, offset: SIMD3(cos(h), 0, -sin(h)) * sideDistance, yaw: h)
        }
        // Explored earlier, then left a lander in the air: back to where they explored
        if let explorer {
            return RoverStart(origin: explorer.position, offset: .zero, yaw: explorer.yaw)
        }
        // Nothing to go by: beside the landing site, nose towards it
        let nose = SIMD3(sin(padBearing), 0, -cos(padBearing))
        return RoverStart(origin: pad, offset: -nose * sideDistance, yaw: -padBearing)
    }
}
