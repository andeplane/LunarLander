// The Well (The Long Quiet, phase 3): a collapse pit into a lava tube, 100 m across and
// 105 m deep, 2 km from the crew's shelter. Its shaded floor stays near 17 °C, and the crew
// lived down there by night and stored the Petrel's propellant there.
//
// Geometry only (pure Swift): the mouth outline, the wall profile (a straight throat that
// leans away into a wider chamber under the roof), the floor with its rubble cone, where the
// crew's things are, and an exact sunlight test for any point in the pit. The renderer builds
// its meshes from these functions and its shader repeats the sunlight test, so what the
// player walks on, what is drawn and where the light stops all agree.
//
// World axes: metres, +x east, -z north, y up. Bearings here are math angles in the xz
// plane, atan2(dz, dx): 0 = east, +π/2 = south, -π/2 = north.

import Foundation
import simd

public struct WellSite: Sendable, Equatable {
    // MARK: Dimensions (bible: "100 m across, 105 m deep")

    public static let mouthRadius = 50.0
    public static let depth = 105.0
    /// Depth of the straight-walled throat under the rim. Below it the wall leans away.
    public static let shaftDepth = 34.0
    /// Depth where the chamber under the roof reaches its full width.
    public static let bellDepth = 62.0
    /// Chamber radius as a multiple of the mouth radius.
    public static let bellScale = 1.32

    /// The mouth is not a circle: r(θ) = mouthRadius · (1 + Σ a·cos(kθ + φ)). Each term is
    /// (k, a, φ). The shader that cuts the terrain is generated from the same table.
    public static let outlineTerms: [SIMD3<Double>] = [[2, 0.034, 0.7], [3, 0.024, 2.1], [5, 0.013, 4.0], [7, 0.007, 1.3]]

    // MARK: Placement

    /// World x/z of the pit's axis.
    public var center: SIMD2<Double>
    /// Reference rim height (world y): the mean ground height around the mouth.
    public var rimY: Double

    public init(center: SIMD2<Double>, rimY: Double) {
        self.center = center
        self.rimY = rimY
    }

    /// Places the pit beside `point`, a rim point on its west edge: the axis lies one mouth
    /// radius east of it. The rim height is the mean of the ground around the mouth.
    public static func beside(cablePoint point: SIMD2<Double>, ground: (Double, Double) -> Double) -> WellSite {
        centred(at: SIMD2(point.x + mouthRadius * outlineScale(.pi), point.y), ground: ground)
    }

    /// The pit with its axis at `c` (CampaignState places["wellCentre"] from the trail phase).
    public static func centred(at c: SIMD2<Double>, ground: (Double, Double) -> Double) -> WellSite {
        var sum = 0.0
        let n = 48
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi
            let r = mouthRadius * outlineScale(a)
            sum += ground(c.x + cos(a) * r, c.y + sin(a) * r)
        }
        return WellSite(center: c, rimY: sum / Double(n))
    }

    /// A default site when no trail phase has run (headless checks, starting the phase on its
    /// own): the flattest of a few candidates near `near`, judged by how much the ground
    /// around the mouth varies.
    public static func find(near: SIMD2<Double>, ground: (Double, Double) -> Double) -> WellSite {
        var best: (site: WellSite, spread: Double)?
        for i in 0..<9 {
            let p = near + SIMD2(Double(i % 3 - 1) * 160, Double(i / 3 - 1) * 160)
            let site = WellSite.beside(cablePoint: p, ground: ground)
            var lo = Double.infinity, hi = -Double.infinity
            for j in 0..<24 {
                let a = Double(j) / 24 * 2 * .pi
                for ring in [1.0, 1.25] {
                    let r = mouthRadius * ring
                    let h = ground(site.center.x + cos(a) * r, site.center.y + sin(a) * r)
                    lo = min(lo, h); hi = max(hi, h)
                }
            }
            if best == nil || hi - lo < best!.spread { best = (site, hi - lo) }
        }
        return best!.site
    }

    // MARK: Shape

    /// Mouth outline factor at bearing `a` (1 = a circle of mouthRadius).
    public static func outlineScale(_ a: Double) -> Double {
        var s = 1.0
        for t in outlineTerms { s += t.y * cos(t.x * a + t.z) }
        return s
    }

    /// Wall radius multiplier at a depth below the rim: 1 in the throat, then the wall leans
    /// away into the chamber (the "roof" the crew lived under).
    public static func profileScale(depth d: Double) -> Double {
        let t = min(max((d - shaftDepth) / (bellDepth - shaftDepth), 0), 1)
        return 1 + (bellScale - 1) * t * t * (3 - 2 * t)
    }

    /// Distance from the axis to the wall at a depth below the rim and a bearing.
    public static func wallRadius(depth d: Double, bearing a: Double) -> Double {
        mouthRadius * outlineScale(a) * profileScale(depth: d)
    }

    public func bearing(_ x: Double, _ z: Double) -> Double { atan2(z - center.y, x - center.x) }
    public func radius(_ x: Double, _ z: Double) -> Double { simd_length(SIMD2(x, z) - center) }

    /// World position at a bearing and distance from the axis, at height y.
    public func point(bearing a: Double, radius r: Double, y: Double) -> SIMD3<Double> {
        [center.x + cos(a) * r, y, center.y + sin(a) * r]
    }

    /// True inside the mouth outline (over the void), with an optional margin added outward.
    public func overMouth(_ x: Double, _ z: Double, margin: Double = 0) -> Bool {
        radius(x, z) < Self.mouthRadius * Self.outlineScale(bearing(x, z)) + margin
    }

    /// How far a rim point is from the edge (negative over the void).
    public func distanceFromLip(_ x: Double, _ z: Double) -> Double {
        radius(x, z) - Self.mouthRadius * Self.outlineScale(bearing(x, z))
    }

    // MARK: Floor

    /// Rubble cone: what fell when the roof over the mouth collapsed. Its centre lies east of the
    /// axis (under the side the crew's line hangs from), so the line lands on its flank.
    public static let coneOffset = SIMD2<Double>(26, -4)
    public static let coneHeight = 22.0
    public static let coneRadius = 48.0

    /// Height of the floor (world y) at a point inside the pit.
    public func floorY(_ x: Double, _ z: Double) -> Double {
        let p = SIMD2(x, z) - center
        let rc = simd_length(p - Self.coneOffset)
        let u = max(0, 1 - rc / Self.coneRadius)
        let cone = Self.coneHeight * pow(u, 1.15)
        // Broken rock on the cone, a gentle undulation on the old tube floor
        let rough = WellNoise.value(p * 0.21) * (0.25 + 0.55 * u) + WellNoise.value(p * 0.045 + 7.1) * 0.6
        return rimY - Self.depth + cone + rough
    }

    /// Depth below the rim of a world height.
    public func depth(ofY y: Double) -> Double { rimY - y }

    /// Whether something at height y lies in the pit rather than on the ground around it (rim
    /// ground can sit some metres under the mean rim height; the floor is a hundred metres down).
    public func isFloor(y: Double) -> Bool { y < rimY - Self.depth / 2 }

    /// How far a floor point may go from the axis before it meets the wall (with clearance).
    public func floorReach(bearing a: Double, clearance: Double) -> Double {
        Self.wallRadius(depth: Self.depth - 1.5, bearing: a) - clearance
    }

    // MARK: Light

    /// True if `p` sees the sun `sun` (unit vector towards it) past the rim. Points above the
    /// rim are lit. Inside, the ray towards the sun must pass the mouth at the rim and at the
    /// foot of the straight throat (the narrowest places; the chamber below only widens).
    /// How far rim ground may dip below the mean rim height and still be rim, not pit (m).
    public static let rimDip = 3.0

    public func sunlit(_ p: SIMD3<Double>, sun: SIMD3<Double>) -> Bool {
        let d = rimY - p.y
        if d <= 0.05 { return true }
        // Open ground beside the mouth that only dips under the mean rim height: not in the pit
        if d < Self.rimDip, radius(p.x, p.z) > Self.wallRadius(depth: 0, bearing: bearing(p.x, p.z)) + Self.rimDip { return true }
        if sun.y <= 1e-4 { return false }
        for plane in [0.0, Self.shaftDepth * 0.5, Self.shaftDepth] where plane < d {
            let t = (d - plane) / sun.y
            let q = SIMD2(p.x + sun.x * t, p.z + sun.z * t)
            let a = bearing(q.x, q.y)
            if radius(q.x, q.y) > Self.wallRadius(depth: plane, bearing: a) - 0.02 { return false }
        }
        return true
    }

    /// Depth of the edge of sunlight on the wall at bearing `a` (the far, sunward-facing wall),
    /// or nil if that wall is not lit at all. Used for captions and checks.
    public func lightLineDepth(bearing a: Double, sun: SIMD3<Double>) -> Double? {
        var lo = 0.2, hi = Self.depth
        let probe: (Double) -> Bool = { d in
            let r = Self.wallRadius(depth: d, bearing: a) - 0.05
            return self.sunlit(self.point(bearing: a, radius: r, y: self.rimY - d), sun: sun)
        }
        if !probe(lo) { return nil }
        if probe(hi) { return hi }
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if probe(mid) { lo = mid } else { hi = mid }
        }
        return lo
    }

    // MARK: Temperature (the cuff)

    /// Suit cuff temperature (°C) on the floor. The pit floor sits near 17 °C day and night;
    /// it falls towards the north wall alcove, where sunlight has never reached ("the cold wall").
    public func floorTemperature(_ x: Double, _ z: Double) -> Double {
        let d = simd_length(SIMD2(x, z) - SIMD2(alcove.x, alcove.z))
        return 17 - 8 * exp(-max(d - 1.2, 0) / 16)
    }

    // MARK: Landmarks

    /// The crew's winch: bolted at the very lip on the east rim, its arm reaching out over the drop.
    public var lipPoint: SIMD3<Double> {
        let r = Self.mouthRadius * Self.outlineScale(0)
        return point(bearing: 0, radius: r, y: rimY)
    }
    /// Length of the winch arm beyond the lip, and its height above the rim.
    public static let armReach = 2.6
    public static let armHeight = 2.3
    /// Pulley at the end of the arm where the descent line hangs.
    public var descentPulley: SIMD3<Double> { lipPoint + SIMD3(-Self.armReach, Self.armHeight, -0.35) }
    /// The hoist line runs over the arm beside it.
    public var hoistPulley: SIMD3<Double> { lipPoint + SIMD3(-Self.armReach, Self.armHeight, 0.35) }
    /// Where the descent line meets the floor (on the rubble cone).
    public var lineFoot: SIMD3<Double> {
        let p = descentPulley
        return [p.x, floorY(p.x, p.z), p.z]
    }
    /// Where the hoist line's end lies on the floor.
    public var hoistFoot: SIMD3<Double> {
        let p = hoistPulley
        return [p.x, floorY(p.x, p.z), p.z]
    }

    /// The crew's camp under the south-east overhang: collapsed dome, bunks, the listening post.
    public var camp: SIMD3<Double> { floorPoint(bearing: 0.48, radius: 57) }
    /// The listening post: the recorder case at the end of the cable, against the dome's skirt.
    public var listeningPost: SIMD3<Double> { floorPoint(bearing: 0.42, radius: 54.5) }
    /// Ten packs in a row against the rock, beside the bunks.
    public var cache: SIMD3<Double> { floorPoint(bearing: 0.36, radius: 61) }
    /// The two graves, beyond the bunks.
    public var graves: SIMD3<Double> { floorPoint(bearing: 0.70, radius: 55) }
    /// The tally wall: fourteen rows of strokes scratched in the basalt beside the bunks.
    public var tallyWall: SIMD3<Double> { floorPoint(bearing: 0.53, radius: Self.floorReach(0.53) - 0.3) }
    /// The coil of spare line hanging from a peg by the camp.
    public var sparePeg: SIMD3<Double> { floorPoint(bearing: 0.45, radius: Self.floorReach(0.45) - 0.4) }
    /// The slot behind the slab at the foot of the north wall: cores, notebook and letter.
    public var alcove: SIMD3<Double> { floorPoint(bearing: -1.62, radius: Self.floorReach(-1.62) - 1.6) }
    /// Where the crew's cable comes down the west wall.
    public var cableFoot: SIMD3<Double> { floorPoint(bearing: .pi, radius: Self.floorReach(.pi) - 0.3) }

    static func floorReach(_ a: Double) -> Double { wallRadius(depth: depth - 1.5, bearing: a) }

    public func floorPoint(bearing a: Double, radius r: Double) -> SIMD3<Double> {
        let p = point(bearing: a, radius: r, y: 0)
        return [p.x, floorY(p.x, p.z), p.z]
    }

    /// One slot per pack in the cache row, along the wall (index 0...9).
    public func cacheSlot(_ i: Int) -> SIMD3<Double> {
        let a = 0.36 + (Double(i) - 4.5) * 0.0105
        return floorPoint(bearing: a, radius: 61.6)
    }
}

/// Small deterministic value noise for the pit's shape (not the terrain's simplex: the pit only
/// has to agree with itself).
public enum WellNoise {
    @inline(__always) static func hash(_ x: Int, _ y: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Double(h) / Double(UInt32.max)
    }

    /// Smooth value noise in [-1, 1].
    public static func value(_ p: SIMD2<Double>) -> Double {
        let x0 = floor(p.x), y0 = floor(p.y)
        let fx = p.x - x0, fy = p.y - y0
        let ix = Int(x0), iy = Int(y0)
        let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
        let a = hash(ix, iy), b = hash(ix + 1, iy), c = hash(ix, iy + 1), d = hash(ix + 1, iy + 1)
        return ((a + (b - a) * ux) * (1 - uy) + (c + (d - c) * ux) * uy) * 2 - 1
    }

    /// Two octaves.
    public static func fbm(_ p: SIMD2<Double>) -> Double {
        value(p) * 0.65 + value(p * 2.03 + 5.3) * 0.35
    }
}
