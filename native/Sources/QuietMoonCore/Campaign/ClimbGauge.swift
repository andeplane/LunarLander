// The Plover hopper and its CLIMB gauge (The Long Quiet, chapter 2): the
// propellant on board as a percentage of what a climb from the ground back to
// Heron costs. 100 is a climb with nothing spare. The rocket equation makes
// stripping mass (78 → 84) and 40 kg transfer packs (about +4 each) follow
// from the physics.

import Foundation

public enum PloverSpec {
    /// Descent/ascent engine specific impulse, seconds.
    public static let isp = 311.0
    public static let exhaustSpeed = isp * 9.80665
    /// Dry mass with everything aboard, and after phase 2 strips it.
    public static let dryKg = 1065.0
    public static let strippedDryKg = 970.0
    /// One Petrel transfer pack, full.
    public static let packKg = 40.0
    /// Δv of a normal climb from the Porch to Heron's orbit, m/s.
    public static let climbDeltaV = 1830.0
    /// Tanks full at undocking: the descent from the 15 km orbit (about 1.7 km/s) plus a climb and margin.
    public static let fullTanks = 200.0
    public static var fullPropellantKg: Double { ClimbGauge.propellantKg(forTanks: fullTanks, dryKg: dryKg) }
}

public enum ClimbGauge {
    /// Δv the propellant gives the ship, m/s.
    public static func deltaV(propellantKg: Double, dryKg: Double) -> Double {
        guard dryKg > 0 else { return 0 }
        return PloverSpec.exhaustSpeed * log((dryKg + max(0, propellantKg)) / dryKg)
    }

    /// The gauge reading: 100 × Δv / climb Δv.
    public static func tanks(propellantKg: Double, dryKg: Double) -> Double {
        100 * deltaV(propellantKg: propellantKg, dryKg: dryKg) / PloverSpec.climbDeltaV
    }

    /// Propellant that reads `tanks` on the gauge for this dry mass.
    public static func propellantKg(forTanks tanks: Double, dryKg: Double) -> Double {
        dryKg * (exp(max(0, tanks) / 100 * PloverSpec.climbDeltaV / PloverSpec.exhaustSpeed) - 1)
    }

    /// Change of the reading per kilogram burned at this load (positive; tanks per kg).
    public static func tanksPerKg(propellantKg: Double, dryKg: Double) -> Double {
        100 * PloverSpec.exhaustSpeed / (PloverSpec.climbDeltaV * (dryKg + max(0, propellantKg)))
    }

    /// "78", "104": the gauge as the story reads it (whole points, never negative).
    public static func text(_ tanks: Double) -> String { "\(reading(tanks))" }

    /// The whole-point reading. A hair of slack keeps a load set to exactly 84 (which comes back
    /// from the rocket equation as 83.99999...) reading 84, not 83.
    public static func reading(_ tanks: Double) -> Int { Int((max(0, tanks) + 1e-6).rounded(.down)) }
}
