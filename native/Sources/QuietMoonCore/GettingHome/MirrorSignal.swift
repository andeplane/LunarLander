// Three flashes (The Long Quiet, chapter 14). The transmitter is gone, so Kaia
// signals Heron with a panel of her mother's mirror: she tips it so that the
// setting Sun lands on the moving star, three times.
//
// A mirror sends light out at twice its own tilt: the reflected direction is
// 2(n·s)n − s for unit normal n and sun direction s. The panel's foil is creased
// end to end, so the beam is several degrees wide ("I would have had to work to
// miss him").

import Foundation
import simd

public struct MirrorSignal {
    /// Half-width of the creased foil's beam, degrees.
    public var beamHalfWidth = 3.0
    /// A flash counts once the beam has stayed on Heron this long, seconds.
    public var holdToCount = 0.35
    /// Between flashes the beam must leave Heron by at least this, degrees ("Down").
    public var offToReset = 8.0
    public var needed = 3

    /// Panel normal (unit, local east-north-up or any frame shared with the other vectors).
    public var normal: SIMD3<Double>
    public private(set) var flashes = 0
    public private(set) var onTarget = false
    public private(set) var heldFor = 0.0
    private var armed = true

    public init(normal: SIMD3<Double>) {
        self.normal = simd_normalize(normal)
    }

    /// Where the panel sends sunlight.
    public func reflected(sun: SIMD3<Double>) -> SIMD3<Double> {
        let s = simd_normalize(sun)
        return simd_normalize(2 * simd_dot(normal, s) * normal - s)
    }

    /// Angle between the beam and a direction, degrees. The panel only reflects from
    /// its front (the side the Sun is on).
    public func miss(sun: SIMD3<Double>, target: SIMD3<Double>) -> Double {
        if simd_dot(normal, simd_normalize(sun)) <= 0 { return 180 }
        let c = simd_dot(reflected(sun: sun), simd_normalize(target))
        return acos(max(-1, min(1, c))) * 180 / Double.pi
    }

    /// The panel normal that puts the Sun exactly on `target` (the half-way vector).
    public static func aim(sun: SIMD3<Double>, target: SIMD3<Double>) -> SIMD3<Double> {
        simd_normalize(simd_normalize(sun) + simd_normalize(target))
    }

    /// Advance; returns true when a flash is counted. A flash needs the beam on
    /// target for `holdToCount`, then the panel tipped away before the next.
    @discardableResult
    public mutating func update(sun: SIMD3<Double>, target: SIMD3<Double>, dt: Double) -> Bool {
        let angle = miss(sun: sun, target: target)
        onTarget = angle <= beamHalfWidth
        if angle >= offToReset { armed = true }
        guard armed, flashes < needed else {
            heldFor = 0
            return false
        }
        if onTarget {
            heldFor += dt
            if heldFor >= holdToCount {
                flashes += 1
                armed = false
                heldFor = 0
                return true
            }
        } else {
            heldFor = 0
        }
        return false
    }

    public var done: Bool { flashes >= needed }
}

/// Heron crossing the Porch's sky on the window pass, as Kaia sees it: rising in
/// the east, passing nearly overhead and sinking into the west after the Sun.
/// Local frame: x east, y north, z up. A circular orbit `height` above the site.
public struct HeronPass {
    public var height = 100_000.0
    /// Minutes from horizon to horizon is about nine (bible: a pass gives at most nine minutes).
    public var period = 117.8 * 60
    /// The orbit plane passes this far north of the site, metres (a small cross-track offset).
    public var crossTrack = 8_000.0

    public init() {}

    /// Seconds from overhead; negative before.
    public func direction(at t: Double) -> SIMD3<Double> {
        let R = OrbitConstants.moonRadius
        let r = R + height
        let angle = 2 * Double.pi * t / period
        // Heron travels west (−x). Site at (0, 0, R) in a frame centred on the Moon.
        let x = -r * sin(angle)
        let z = r * cos(angle)
        let y = crossTrack
        let rel = SIMD3<Double>(x, y, z - R)
        return simd_normalize(rel)
    }

    /// Elevation above the horizon, degrees.
    public func elevation(at t: Double) -> Double {
        asin(max(-1, min(1, direction(at: t).z))) * 180 / Double.pi
    }

    /// Seconds from overhead at which Heron sets in the west (elevation 0).
    public var setTime: Double {
        var lo = 0.0, hi = period / 4
        for _ in 0..<60 {
            let mid = 0.5 * (lo + hi)
            if elevation(at: mid) > 0 { lo = mid } else { hi = mid }
        }
        return lo
    }
}
