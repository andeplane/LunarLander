// Where Explore and the rover start.
//
// On the web one camera is shared by every mode, so Explore begins at the menu
// camera, near the ground, and the rover is parked under the camera wherever the
// player last was (ExploreMode.enter, RoverMode.enter). The Mac modes each have
// their own camera, so the same rule is written out here from where the player
// has been since the rover was last parked (PlayerTrail).

import Foundation
import simd

/// Where the player has been on the ground since the rover was last parked, and whose the
/// lander on the ground is. A rover that already exists stays where it was left until the
/// player has been somewhere else; then a new one is parked at the most recent such place.
public struct PlayerTrail: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        /// Explore was entered (its camera is a place).
        case explore
        /// Fly the Lander was entered (a place only once the lander stands on the ground).
        case lander
        /// The Long Quiet ran: it drives a buggy of its own and leaves it, and the lander, far away.
        case campaign
    }

    /// The places entered since the rover was last parked, the most recent last, each once.
    public private(set) var sinceParking: [Place] = []
    /// The lander on the ground is where the campaign left it, not a landing of the player's.
    public private(set) var landerIsTheCampaigns = false

    public init() {}

    public mutating func entered(_ place: Place) {
        sinceParking.removeAll { $0 == place }
        sinceParking.append(place)
        switch place {
        case .lander: landerIsTheCampaigns = false   // a mission puts the lander back in the air
        case .campaign: landerIsTheCampaigns = true
        case .explore: break
        }
    }

    /// The rover was parked (or kept) and driven from here: nothing before counts any more.
    public mutating func parked() { sinceParking.removeAll() }

    /// The lander counts as a place: it stands on the ground after a landing of the player's.
    public func playersLander(onGround: Bool) -> Bool { onGround && !landerIsTheCampaigns }

    /// True when a rover that already exists stays where it was left: since it was parked the
    /// player has only opened Fly the Lander without landing. Explore, a landing or the
    /// campaign since then move the rover to that place.
    public func keepsRover(landerOnGround: Bool) -> Bool {
        sinceParking.allSatisfy { $0 == .lander && !playersLander(onGround: landerOnGround) }
    }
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

    /// - Parameters:
    ///   - trail: where the player has been since the rover was last parked
    ///   - explorer: the Explore camera, nil if Explore has not been entered in this run
    ///   - lander: the lander, nil unless it stands on the ground after a landing of the player's
    ///   - pad: the landing site of the current mission
    public static func choose(trail: PlayerTrail, explorer: Explorer?, lander: Lander?, pad: SIMD3<Double>) -> RoverStart {
        // The most recent place the player has been since the rover was last parked
        for place in trail.sinceParking.reversed() {
            switch place {
            case .explore:
                // Under the camera, facing the way it looked (web RoverMode.enter)
                if let explorer { return RoverStart(origin: explorer.position, offset: .zero, yaw: explorer.yaw) }
            case .lander:
                if let lander { return beside(lander) }
            case .campaign:
                // Its buggy and lander are far off on its own route: back to the landing site
                return byThePad(pad)
            }
        }
        // Nothing new (the first rover of the run): beside the landed lander, else where the
        // player explored, else by the landing site
        if let lander { return beside(lander) }
        if let explorer { return RoverStart(origin: explorer.position, offset: .zero, yaw: explorer.yaw) }
        return byThePad(pad)
    }

    /// Beside the lander, clear of its legs.
    private static func beside(_ lander: Lander) -> RoverStart {
        let h = lander.heading
        return RoverStart(origin: lander.position, offset: SIMD3(cos(h), 0, -sin(h)) * sideDistance, yaw: h)
    }

    /// Beside the landing site, nose towards it.
    private static func byThePad(_ pad: SIMD3<Double>) -> RoverStart {
        let nose = SIMD3(sin(padBearing), 0, -cos(padBearing))
        return RoverStart(origin: pad, offset: -nose * sideDistance, yaw: -padBearing)
    }
}
