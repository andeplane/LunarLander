// The Long Quiet, phase 2: time, light, air, power and the radio.
//
// One clock runs the story: hours after Kaia's landing (L+). On the trail it runs `timeScale`
// story seconds per real second (20: a story kilometre at the buggy's 14 km/h passes in about
// 13 real seconds, the time it takes to drive the 50 m that stand for it). Resting in the bivvy
// jumps it forward.

import Foundation
import simd

public enum TrailClock {
    /// Story seconds per real second while playing.
    public static let timeScale = 20.0
    /// The phase opens at L+20 h, after the walk to the mirror and a sleep.
    public static let start = 20.0
    /// The launch window (bible §6).
    public static let window = 108.0

    /// Sun elevation in degrees at the depot line (bible §6 table: 32° at L+20 down to 14° at L+66).
    public static func sunElevation(hours: Double) -> Double {
        let table: [(Double, Double)] = [(9, 37), (20, 32), (34, 26), (40, 24), (50, 20), (66, 14), (82, 8), (96, 2), (101, 1), (108.8, 0)]
        if hours <= table[0].0 { return table[0].1 }
        for i in 1..<table.count where hours <= table[i].0 {
            let (h0, e0) = table[i - 1], (h1, e1) = table[i]
            return e0 + (e1 - e0) * (hours - h0) / (h1 - h0)
        }
        return 0
    }

    /// Sun azimuth in the renderer's convention (direction = (sin az, ·, cos az), +x east, +z south):
    /// north-west in the afternoon ("the Sun behind my left shoulder" driving east), swinging
    /// towards due west as it sets.
    public static func sunAzimuth(hours: Double) -> Double {
        let t = min(max((hours - 20) / 88, 0), 1)
        return .pi * (1.30 + 0.17 * t)
    }

    /// "L+31.5 h"
    public static func label(_ hours: Double) -> String {
        let sign = hours < 0 ? "−" : "+"
        return String(format: "L%@%.1f h", sign, abs(hours))
    }
}

/// Air and the buggy's battery.
public struct TrailSupplies: Codable, Sendable, Equatable {
    /// Hours in a full suit bottle.
    public static let bottleHours = 8.0

    /// Full bottles on the trailer (not counting the one on the suit).
    public var spareBottles: Int
    /// Hours left in the bottle on the suit.
    public var bottleHoursLeft: Double
    /// Buggy battery, 0...100.
    public var battery: Double

    public init(spareBottles: Int = 9, bottleHoursLeft: Double = 8, battery: Double = 100) {
        self.spareBottles = spareBottles
        self.bottleHoursLeft = bottleHoursLeft
        self.battery = battery
    }

    /// Hours of air on the suit and the trailer together.
    public var airHours: Double { Double(spareBottles) * Self.bottleHours + bottleHoursLeft }
    /// Bottles counted the way the HUD shows them: "7 + 5 h".
    public var bottlesLabel: String { "\(spareBottles) + \(Int(bottleHoursLeft.rounded(.down))) h" }

    /// Breathes `hours` from the suit, changing bottles as they run out. False when the air is gone.
    public mutating func breathe(hours: Double) -> Bool {
        var need = hours
        while need > 0 {
            if bottleHoursLeft >= need { bottleHoursLeft -= need; return true }
            need -= bottleHoursLeft
            bottleHoursLeft = 0
            guard spareBottles > 0 else { return false }
            spareBottles -= 1
            bottleHoursLeft = Self.bottleHours
        }
        return true
    }

    /// Percent per story hour at full speed on the flat (the motors).
    public static let drainAtFullSpeed = 12.0
    /// Percent per story hour standing still (radio, heaters, fans).
    public static let idleDrain = 1.0
    /// Percent per story hour the panels give with the Sun straight overhead.
    public static let solarAtZenith = 9.0
    /// Below this the controller limits the motors to save the cells.
    public static let reserve = 15.0

    /// Charges and drains the battery over `hours`: `speedShare` is speed over top speed (0...1),
    /// `climb` the share of that work spent lifting (0 on the flat, up to ~1 on a steep climb).
    public mutating func run(hours: Double, speedShare: Double, climb: Double, sunElevationDeg: Double) {
        let solar = Self.solarAtZenith * max(0, sin(sunElevationDeg * .pi / 180))
        let motors = Self.drainAtFullSpeed * speedShare * (1 + 1.5 * max(0, climb))
        battery = min(100, max(0, battery + (solar - motors - Self.idleDrain) * hours))
    }

    /// Top speed share the motor controller allows (it limps on the reserve).
    public var speedLimit: Double {
        battery > Self.reserve ? 1 : max(0.25, battery / Self.reserve * 0.6)
    }
}

/// Heron's passes over the trail. Teo is in a 118-minute orbit; passes reach Kaia only within
/// about 34 hours of the moments the orbit plane crosses the site, so the last one on the trail
/// is orbit 29, a little short of L+34 (bible §4 Radio, chapter 4).
public enum HeronPasses {
    public static let period = 118.0 / 60
    /// Orbit 22 rises at the start of the phase.
    public static let firstOrbit = 22
    public static let firstRise = 19.9
    public static let lastOrbit = 29
    /// Teo's voice returns with orbit 50 at L+74.
    public static let returnHours = 74.0

    public struct Pass: Sendable, Equatable {
        public let orbit: Int
        /// Acquisition and loss of signal, story hours.
        public let rise: Double
        public let set: Double
    }

    /// The passes of the phase, shortening as the Moon turns the site out from under the orbit.
    public static var passes: [Pass] {
        (firstOrbit...lastOrbit).map { orbit in
            let k = Double(orbit - firstOrbit)
            let rise = firstRise + k * period
            let minutes = max(2, 9 - k * 1.0)
            return Pass(orbit: orbit, rise: rise, set: rise + minutes / 60)
        }
    }

    /// The pass in progress at `hours`, if any.
    public static func current(at hours: Double) -> Pass? {
        passes.first { hours >= $0.rise && hours < $0.set }
    }

    /// The next pass that has not begun.
    public static func next(after hours: Double) -> Pass? {
        passes.first { $0.rise > hours }
    }

    /// The HUD's radio line: "HERON · orbit 24 · 6 min", "Next pass in 1 h 12 min", "No contact until L+74".
    public static func status(at hours: Double) -> String {
        if let p = current(at: hours) {
            return String(format: "HERON · orbit %d · %d min left", p.orbit, Int(((p.set - hours) * 60).rounded(.up)))
        }
        if let n = next(after: hours) {
            let m = Int(((n.rise - hours) * 60).rounded(.up))
            return m >= 60 ? "Next pass in \(m / 60) h \(m % 60) min" : "Next pass in \(m) min"
        }
        return "No contact until L+\(Int(returnHours))"
    }
}
