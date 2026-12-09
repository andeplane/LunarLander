// The Long Quiet, phase 2: finding a depot by its pinger (chapter 4, "Three Clicks").
//
// A survey stake sends three clicks a minute to anything in line of sight. A click tells you a
// stake exists, not where: you turn the hand loop until the click vanishes (a loop hears nothing
// from a signal square to its face), read the bearing, drive well across that line, take a
// second bearing, and search where the two lines cross.

import Foundation
import simd

public enum TrailPinger {
    /// Hearing range in metres of real terrain (about four story kilometres).
    public static let range = 210.0
    /// Height of the buggy's receiver mast and of the stake's head above the ground.
    public static let receiverHeight = 1.8
    public static let stakeHeight = 1.0
    /// Seconds of story time between clicks (three a minute).
    public static let clickInterval = 20.0
    /// The two bearing lines must cross at least this steeply (degrees) for a fix.
    public static let minimumCrossing = 20.0
    /// A second bearing must be taken at least this far (metres) from the first.
    public static let minimumBaseline = 35.0

    /// True when the stake at `stake` (x, z) is within range and in line of sight from `receiver`.
    public static func audible(receiver: SIMD2<Double>, stake: SIMD2<Double>, height: (Double, Double) -> Double) -> Bool {
        let d = simd_distance(receiver, stake)
        guard d <= range else { return false }
        let a = SIMD3(receiver.x, height(receiver.x, receiver.y) + receiverHeight, receiver.y)
        let b = SIMD3(stake.x, height(stake.x, stake.y) + stakeHeight, stake.y)
        let samples = max(2, Int(d / 4))
        for i in 1..<samples {
            let t = Double(i) / Double(samples)
            let p = a + (b - a) * t
            if height(p.x, p.z) > p.y + 0.05 { return false }
        }
        return true
    }

    /// Compass bearing in degrees (0 north = -z, 90 east = +x) from `from` to `to`.
    public static func bearing(from: SIMD2<Double>, to: SIMD2<Double>) -> Double {
        let d = to - from
        let deg = atan2(d.x, -d.y) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }

    /// Unit direction (x, z) of a compass bearing.
    public static func direction(_ degrees: Double) -> SIMD2<Double> {
        let r = degrees * .pi / 180
        return SIMD2(sin(r), -cos(r))
    }

    /// What the loop reads: the true bearing, off by a small, repeatable error (the dial is a pin
    /// and its shadow), rounded to whole degrees.
    public static func loopReading(from: SIMD2<Double>, to stake: SIMD2<Double>) -> Double {
        let truth = bearing(from: from, to: stake)
        // Hash of the spot: the same place always reads the same
        let h = sin(from.x * 12.9898 + from.y * 78.233) * 43758.5453
        let error = (h - h.rounded(.down) - 0.5) * 3   // ±1.5°
        let r = (truth + error).rounded()
        return r >= 360 ? r - 360 : (r < 0 ? r + 360 : r)
    }

    /// Where two bearing lines cross, if they do so steeply enough and ahead of both stations.
    public static func cross(_ a: TrailBearing, _ b: TrailBearing) -> SIMD2<Double>? {
        let da = direction(a.degrees), db = direction(b.degrees)
        let det = da.x * (-db.y) - da.y * (-db.x)
        let angle = asin(min(1, abs(da.x * db.y - da.y * db.x))) * 180 / .pi
        guard abs(det) > 1e-9, angle >= minimumCrossing, simd_distance(a.station, b.station) >= minimumBaseline else { return nil }
        let r = b.station - a.station
        let t = (r.x * (-db.y) - r.y * (-db.x)) / det
        let s = (da.x * r.y - da.y * r.x) / det
        guard t > 0, s > 0 else { return nil }
        return a.station + da * t
    }
}

/// One bearing taken with the loop.
public struct TrailBearing: Codable, Sendable, Equatable {
    /// Where the buggy stood (x, z).
    public let station: SIMD2<Double>
    /// Compass degrees read off the dial.
    public let degrees: Double
    /// Which depot it points at.
    public let target: TrailSiteID

    public init(station: SIMD2<Double>, degrees: Double, target: TrailSiteID) {
        self.station = station
        self.degrees = degrees
        self.target = target
    }
}
