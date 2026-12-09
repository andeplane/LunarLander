// The clock that runs the end of The Long Quiet (chapters 12 to 15), from the
// story bible: hours after Kaia's landing (L), the Sun's height at the Porch
// and at the base, Heron's passes, and the arithmetic of the drive west that
// decides how many transfer packs she can keep.

import Foundation

public enum HomeClock {
    /// Kaia leaves the rim of the Well.
    public static let leaveWell = 100.2
    /// The launch window: Heron's pass on which a normal climb meets it.
    public static let window = 108.0
    /// The low road: the pass after the window.
    public static let lowRoad = 110.0
    public static let porchSunset = 108.8
    public static let baseSunset = 102.2
    /// Heron's passes over the Porch during the drive and after (every 118 minutes, rounded as in the bible).
    public static let heronPasses: [Double] = [100.1, 102.1, 104.1, 106.0, 108.0, 110.0]
    /// Teo's orbit count on the window pass ("Sixty-seven").
    public static let windowOrbit = 67

    public static let driveKm = 80.0
    /// Where the choice comes: kilometre 30 of the drive.
    public static let choiceKm = 30.0
    /// Pumping one transfer pack into the Plover, minutes.
    public static let packMinutes = 22.0
    /// CLIMB points per transfer pack.
    public static let tanksPerPack = 4.0
    /// Packs on the trailer when she leaves the Well.
    public static let packsLoaded = 6
    /// The bible rounds its times to a tenth of an hour; allow that much at the window.
    public static let windowSlack = 0.1

    // MARK: Sun

    /// Sun elevation at the Porch, degrees, from the bible's chapter table
    /// (41° at L−3 down to sunset at L+108.8). Negative after sunset.
    public static func porchSun(hours t: Double) -> Double {
        let table: [(Double, Double)] = [
            (-3, 41), (0, 40), (9, 37), (20, 32), (34, 26), (40, 24), (50, 20), (66, 14), (70, 12),
            (82, 8), (90, 5), (96, 2), (101, 1), (107, 0.5), (108.8, 0),
        ]
        if t <= table[0].0 { return table[0].1 }
        for i in 1..<table.count where t <= table[i].0 {
            let (t0, e0) = table[i - 1], (t1, e1) = table[i]
            return e0 + (e1 - e0) * (t - t0) / (t1 - t0)
        }
        // After sunset the Sun sinks at the lunar rate, about half a degree an hour.
        return -(t - porchSunset) * 0.508
    }

    /// Sun elevation at the base, 80 km east: it sets 6.6 hours earlier.
    public static func baseSun(hours t: Double) -> Double {
        porchSun(hours: t + (porchSunset - baseSunset))
    }

    /// Sun elevation along the drive west, `km` from the base.
    public static func driveSun(hours t: Double, km: Double) -> Double {
        let f = max(0, min(1, km / driveKm))
        return porchSun(hours: t + (porchSunset - baseSunset) * (1 - f))
    }

    // MARK: The drive west

    /// Buggy speed, km/h: 14 empty, 12.5 with three packs, 11 with six.
    public static func buggySpeed(packs: Int) -> Double {
        14 - 0.5 * Double(max(0, packs))
    }

    public struct DrivePlan: Equatable {
        public var packs: Int
        /// Arrival at the Porch, L hours.
        public var arrival: Double
        /// All kept packs pumped into the Plover, L hours.
        public var fuelled: Double
        /// CLIMB at launch.
        public var tanks: Double
        /// Fuelled at the window with a full climb's worth: a normal launch.
        public var normalClimb: Bool
        /// At the Porch, fuelled, before the window: Teo can still be told, the low road can be flown.
        public var makesWindow: Bool
    }

    /// The arithmetic at kilometre 30: keep `packs` of the six, drive the last 50 km.
    public static func plan(keeping packs: Int, tanksNow: Double, at hours: Double = leaveWell + choiceKm / buggySpeed(packs: packsLoaded)) -> DrivePlan {
        let arrival = hours + (driveKm - choiceKm) / buggySpeed(packs: packs)
        // Only what is needed for a normal climb is pumped before the window; the rest
        // would not be needed. With fewer, everything is.
        let needed = max(0, Int(ceil((100 - tanksNow) / tanksPerPack - 1e-9)))
        let pumped = min(packs, needed)
        let readyForWindow = arrival + Double(pumped) * packMinutes / 60
        let fuelled = arrival + Double(packs) * packMinutes / 60
        let tanks = tanksNow + Double(packs) * tanksPerPack
        let normal = tanksNow + Double(pumped) * tanksPerPack >= 100 - 1e-9 && readyForWindow <= window + windowSlack
        return DrivePlan(packs: packs, arrival: arrival, fuelled: fuelled, tanks: tanks,
                         normalClimb: normal, makesWindow: readyForWindow <= window + windowSlack)
    }

    /// Status line in the bible's form: "L+107 h · Sun 0.5° · Tanks 96 · Low road at L+110 h".
    /// `lowRoad`: the window is given up and the low road is set (from the drive's last pass on).
    public static func statusLine(hours t: Double, tanks: Double, lowRoad: Bool = false) -> String {
        let sun = porchSun(hours: t)
        let sunText = sun > 0.05 ? String(format: "Sun %.1f°", sun) : "Sun down"
        let windowText: String
        if t < window - 0.05 && !lowRoad {
            windowText = String(format: "Window in %.0f h", (window - t).rounded(.up))
        } else if t < Self.lowRoad - 0.05 {
            windowText = "Low road at L+110 h"
        } else {
            windowText = "Window now"
        }
        return String(format: "L+%.0f h · %@ · Tanks %.0f · %@", t.rounded(.down), sunText, tanks, windowText)
    }
}
