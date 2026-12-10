// The Long Quiet, phase 2: the trail by buggy. Where things are.
//
// In the story the depot line runs 80 km east from the Porch (where Kaia's Plover stands, by the
// mirror) to the survey's base at the Gnomon. The game compresses the open legs: one story
// kilometre is `metresPerStoryKm` of real terrain (50 m, so the whole line is a 4 km drive),
// while the base itself (spires, stakes, the Petrel, the shelter, the kettle) keeps its real
// size. The line follows the easiest ground: a dynamic-programming search over lateral offsets
// that avoids steep slopes, then smoothed. The crew's ruts lie along it.
//
// Axes: +x is east, -z is north (a rover bearing of 0° faces -z, 90° faces +x).

import Foundation
import simd

/// Named places of the trail phase.
public enum TrailSiteID: String, CaseIterable, Codable, Sendable {
    /// Kaia's lander, by the mirror at the Porch (story km 0).
    case plover
    /// Depot Two, 27 story km east: a pinger stake beside a buried oxygen cache.
    case depotTwo
    /// Depot One, 53 story km east: Sami's cairn.
    case depotOne
    /// The Gnomon: twin spires at the base, story km 80.
    case gnomon
    /// The fourteen noon stakes south of the taller spire.
    case stakes
    /// Survey Four's lander, tilted on a sunk leg.
    case petrel
    /// The crew's shelter.
    case shelter
    /// The oxygen kettle and its orange-glass quarry, framed in the notch.
    case kettle
    /// Where the buried cable surfaces in a junction plate.
    case cablePlate
    /// The rim of the Well, where the cable goes over (the phase ends here).
    case wellRim
}

public struct TrailSite: Sendable, Equatable {
    public let id: TrailSiteID
    /// World x, z.
    public let position: SIMD2<Double>
    /// Distance along the depot line in story kilometres (base sites report 80).
    public let storyKm: Double
}

public struct TrailRoute: Sendable {
    /// Story length of the depot line, Porch to base.
    public static let storyLength = 80.0
    public static let depotTwoKm = 27.0
    public static let depotOneKm = 53.0

    /// Real metres of terrain per story kilometre on the open legs.
    public let metresPerStoryKm: Double
    /// The line from the Plover to the Gnomon, world x/z, about `spacing` apart.
    public let points: [SIMD2<Double>]
    /// Cumulative world length at each point.
    public let lengths: [Double]
    public let sites: [TrailSiteID: TrailSite]
    /// Spacing of the route points in metres.
    public static let spacing = 20.0

    public var worldLength: Double { lengths.last ?? 0 }

    /// Builds the route east from the Plover. `height(x, z)` is the terrain.
    public init(plover: SIMD2<Double>, metresPerStoryKm: Double = 50, height: (Double, Double) -> Double) {
        self.metresPerStoryKm = metresPerStoryKm
        let start = plover + SIMD2(30, 0)   // the buggy starts beside the ship
        let length = Self.storyLength * metresPerStoryKm
        let steps = Int((length / Self.spacing).rounded())
        let raw = Self.easiestLine(from: start, steps: steps, height: height)
        let smooth = Self.smoothed(raw, passes: 3)
        points = smooth
        var acc = [0.0]
        for i in 1..<smooth.count { acc.append(acc[i - 1] + simd_distance(smooth[i - 1], smooth[i])) }
        lengths = acc

        var s: [TrailSiteID: TrailSite] = [:]
        s[.plover] = TrailSite(id: .plover, position: plover, storyKm: 0)
        let worldLength = acc.last ?? 0
        func along(_ km: Double, side: Double) -> SIMD2<Double> {
            let d = km / Self.storyLength * worldLength
            let p = Self.point(points: smooth, lengths: acc, at: d)
            let t = Self.tangent(points: smooth, lengths: acc, at: d)
            // Right of the direction of travel (east) is south (+z)
            return p + SIMD2(-t.y, t.x) * side
        }
        // Depot Two lies well off the ruts (a kilometre and a quarter in the story), Depot One on a
        // low rise just south of them.
        s[.depotTwo] = TrailSite(id: .depotTwo, position: along(Self.depotTwoKm, side: -62), storyKm: Self.depotTwoKm)
        s[.depotOne] = TrailSite(id: .depotOne, position: along(Self.depotOneKm, side: 28), storyKm: Self.depotOneKm)
        let end = smooth.last ?? start
        let base = TrailBase(gnomon: end + TrailBase.gnomonBeyondRouteEnd)
        for (id, p) in base.sites { s[id] = TrailSite(id: id, position: p, storyKm: Self.storyLength) }
        sites = s
    }

    public func site(_ id: TrailSiteID) -> TrailSite { sites[id]! }

    /// The point `distance` metres along the line (clamped to its ends).
    public func point(at distance: Double) -> SIMD2<Double> { Self.point(points: points, lengths: lengths, at: distance) }

    /// Unit direction of travel at `distance`.
    public func tangent(at distance: Double) -> SIMD2<Double> { Self.tangent(points: points, lengths: lengths, at: distance) }

    /// Nearest point on the line: distance along it and signed offset (positive to the right, south of an eastward line).
    public func project(_ p: SIMD2<Double>) -> (distance: Double, offset: Double) {
        var best = (distance: 0.0, offset: Double.infinity)
        var bestSq = Double.infinity
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let ab = b - a
            let len2 = simd_length_squared(ab)
            let t = len2 > 0 ? min(max(simd_dot(p - a, ab) / len2, 0), 1) : 0
            let q = a + ab * t
            let dsq = simd_distance_squared(p, q)
            if dsq < bestSq {
                bestSq = dsq
                let dir = len2 > 0 ? ab / len2.squareRoot() : SIMD2<Double>(1, 0)
                let right = SIMD2(-dir.y, dir.x)
                best = (lengths[i] + t * len2.squareRoot(), simd_dot(p - q, right))
            }
        }
        return best
    }

    /// Story kilometres travelled along the line at world position `p` (0 at the Porch, 80 at the base).
    public func storyKm(at p: SIMD2<Double>) -> Double {
        let d = project(p).distance
        return worldLength > 0 ? d / worldLength * Self.storyLength : 0
    }

    // MARK: Building

    /// The line east over the easiest ground: at every step it may drift sideways by up to one
    /// lateral cell, and pays for slope under it and for turning. Lateral cells span ±`halfWidth`.
    static func easiestLine(from start: SIMD2<Double>, steps: Int, height: (Double, Double) -> Double,
                            halfWidth: Double = 160, cell: Double = 8) -> [SIMD2<Double>] {
        let lanes = Int(halfWidth / cell) * 2 + 1
        let mid = lanes / 2
        func position(_ step: Int, _ lane: Int) -> SIMD2<Double> {
            start + SIMD2(Double(step) * spacing, Double(lane - mid) * cell)
        }
        // Slope cost of a cell: the steepest of a few height differences around it
        func slopeCost(_ p: SIMD2<Double>) -> Double {
            let h = height(p.x, p.y)
            let r = 4.0
            var steepest = 0.0
            for (dx, dz) in [(r, 0.0), (-r, 0.0), (0.0, r), (0.0, -r)] {
                steepest = max(steepest, abs(height(p.x + dx, p.y + dz) - h) / r)
            }
            // Gentle ground is nearly free; slopes past ~12° cost a lot
            return steepest * steepest * 400 + max(0, steepest - 0.2) * 4000
        }
        var cost = [Double](repeating: .infinity, count: lanes)
        cost[mid] = 0
        var from = [[Int]](repeating: [Int](repeating: mid, count: lanes), count: steps + 1)
        for step in 1...max(1, steps) {
            var next = [Double](repeating: .infinity, count: lanes)
            for lane in 0..<lanes {
                let own = slopeCost(position(step, lane))
                // Mild pull back to the straight line so the route goes somewhere
                let pull = pow(Double(lane - mid) / Double(mid), 2) * 3
                for d in -1...1 {
                    let prev = lane + d
                    guard prev >= 0, prev < lanes, cost[prev].isFinite else { continue }
                    let c = cost[prev] + own + pull + (d == 0 ? 0 : 0.6)
                    if c < next[lane] { next[lane] = c; from[step][lane] = prev }
                }
            }
            cost = next
        }
        // The line ends back near the middle so the base sits where the route says it is
        var lane = (0..<lanes).min(by: { cost[$0] + Double(abs($0 - mid)) * 2 < cost[$1] + Double(abs($1 - mid)) * 2 }) ?? mid
        var out = [SIMD2<Double>](repeating: .zero, count: steps + 1)
        var step = steps
        while step >= 0 {
            out[step] = position(step, lane)
            lane = from[step][lane]
            step -= 1
        }
        out[0] = start
        return out
    }

    static func smoothed(_ p: [SIMD2<Double>], passes: Int) -> [SIMD2<Double>] {
        var q = p
        for _ in 0..<passes where q.count > 2 {
            var r = q
            for i in 1..<(q.count - 1) { r[i] = (q[i - 1] + q[i] * 2 + q[i + 1]) / 4 }
            q = r
        }
        return q
    }

    static func point(points: [SIMD2<Double>], lengths: [Double], at distance: Double) -> SIMD2<Double> {
        guard let first = points.first, let last = points.last else { return .zero }
        if distance <= 0 { return first }
        if distance >= (lengths.last ?? 0) { return last }
        var lo = 0, hi = lengths.count - 1
        while hi - lo > 1 {
            let m = (lo + hi) / 2
            if lengths[m] <= distance { lo = m } else { hi = m }
        }
        let span = lengths[hi] - lengths[lo]
        let t = span > 0 ? (distance - lengths[lo]) / span : 0
        return points[lo] + (points[hi] - points[lo]) * t
    }

    static func tangent(points: [SIMD2<Double>], lengths: [Double], at distance: Double) -> SIMD2<Double> {
        let a = point(points: points, lengths: lengths, at: distance - 10)
        let b = point(points: points, lengths: lengths, at: distance + 10)
        let d = b - a
        return simd_length(d) > 1e-9 ? simd_normalize(d) : SIMD2(1, 0)
    }
}

/// The survey base at real scale, laid out around the Gnomon (bible §4, chapters 6 and 7).
public struct TrailBase: Sendable {
    /// The route ends this far west of the spires' midpoint, on open ground.
    public static let gnomonBeyondRouteEnd = SIMD2<Double>(140, 0)
    /// Midpoint between the spires (the notch).
    public let gnomon: SIMD2<Double>

    public init(gnomon: SIMD2<Double>) { self.gnomon = gnomon }

    /// The taller spire (60 m) stands west of the notch, the other (52 m) east.
    public var tallSpire: SIMD2<Double> { gnomon + SIMD2(-13, 0) }
    public var shortSpire: SIMD2<Double> { gnomon + SIMD2(13, 0) }
    public static let tallSpireHeight = 60.0
    public static let shortSpireHeight = 52.0
    /// Centre of the analemma loop of noon stakes: south of the taller spire (the noon Sun is in
    /// the north at 38° south, so the noon shadow falls south), about 42 m out.
    public var stakes: SIMD2<Double> { tallSpire + SIMD2(0, 44) }
    /// The Petrel, three hundred metres from the spires.
    public var petrel: SIMD2<Double> { gnomon + SIMD2(250, 165) }
    /// The shelter, north of the spires: its port looks south through the notch.
    public var shelter: SIMD2<Double> { gnomon + SIMD2(0, -170) }
    /// The kettle and its quarry, framed in the notch from the shelter's port.
    public var kettle: SIMD2<Double> { gnomon + SIMD2(0, -55) }
    /// The array field, east of the shelter (twelve bare rectangles where panels were lifted).
    public var array: SIMD2<Double> { gnomon + SIMD2(150, -215) }
    /// The cable runs from the array, under the shelter's port, and on west-north-west to the Well.
    /// The story's 400 m to the plate and 2 km on to the rim are shortened to 160 m and 560 m.
    public var cableDirection: SIMD2<Double> { simd_normalize(SIMD2(-1, -0.35)) }
    public var cablePlate: SIMD2<Double> { shelter + SIMD2(0, -8) + cableDirection * 160 }
    public var wellRim: SIMD2<Double> { shelter + SIMD2(0, -8) + cableDirection * 720 }

    public var sites: [TrailSiteID: SIMD2<Double>] {
        [.gnomon: gnomon, .stakes: stakes, .petrel: petrel, .shelter: shelter, .kettle: kettle,
         .cablePlate: cablePlate, .wellRim: wellRim]
    }

    /// The fourteen noon stakes: a lunar analemma about five metres across (a figure-eight
    /// squashed into a closed loop by the Moon's slight seasons). Twelve close the loop; 13 and
    /// 14 stand a boot's length from 1 and 2.
    public var stakePositions: [SIMD2<Double>] {
        (0..<14).map { i in
            let a = Double(i) / 12 * 2 * .pi
            let p = SIMD2(2.5 * sin(a), 1.2 * sin(2 * a) + 0.8 * cos(a))
            let lap = i >= 12 ? SIMD2<Double>(0.3, 0.25) : .zero
            return stakes + p + lap
        }
    }

    /// Hollow ground near the Petrel: crust over voids that breaks under a moving wheel (or a
    /// boot). Centres and radii, all on the side the buggy comes from.
    public var hollows: [(center: SIMD2<Double>, radius: Double)] {
        [(petrel + SIMD2(-22, -6), 6), (petrel + SIMD2(-14, 12), 5), (petrel + SIMD2(-32, 10), 5), (petrel + SIMD2(4, 3), 3.5)]
    }
}
