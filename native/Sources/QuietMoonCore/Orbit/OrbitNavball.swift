// Navball maths: port of src/orbit/Navball.ts (instrumentFrame, headingDegrees,
// the graticule's local directions, display projection and the PRO/RET/UP cue
// layout). The drawing itself lives in the host's HUD.

import Foundation
import simd

public enum OrbitNavball {
    /// Ball radius in the instrument's 200-unit square.
    public static let radius = 84.0
    private static let rad = Double.pi / 180

    /// Local horizon axes and the velocity direction in display space:
    /// x is right, y is up and z is distance toward the visible hemisphere.
    public struct Frame {
        public var up, east, north: SIMD3<Double>
        public var prograde: SIMD3<Double>?

        public init(up: SIMD3<Double>, east: SIMD3<Double>, north: SIMD3<Double>, prograde: SIMD3<Double>?) {
            self.up = up
            self.east = east
            self.north = north
            self.prograde = prograde
        }
    }

    public static func instrumentFrame(_ s: OrbitFlightState) -> Frame {
        let inverse = Quat.conjugate(s.orientation)
        func project(_ world: SIMD3<Double>) -> SIMD3<Double> {
            let body = V3.rotate(world, by: inverse)
            return SIMD3(body.x, body.z, body.y)
        }
        let radial = V3.normalize(s.position)
        // Geographic east = north pole × radial. At either pole use the east
        // direction approached along the prime meridian (world +X longitude zero).
        var east = SIMD3<Double>(radial.z, 0, -radial.x)
        if V3.lengthSq(east) < 1e-20 { east = SIMD3(0, 0, -1) }
        east = V3.normalize(east)
        let north = V3.normalize(V3.cross(radial, east))
        let velocity = s.velocity
        return Frame(up: project(radial), east: project(east), north: project(north),
                     prograde: V3.lengthSq(velocity) > 1e-12 ? project(V3.normalize(velocity)) : nil)
    }

    public static func headingDegrees(_ f: Frame) -> Int {
        // Math.round: halves round toward +infinity
        let degrees = (atan2(f.east.z, f.north.z) / rad + 0.5).rounded(.down)
        return (Int(degrees) + 360) % 360
    }

    /// Local directions are stored as east, elevation and north components. Angles in degrees.
    public static func localDirection(heading: Double, pitch: Double) -> SIMD3<Double> {
        let latitude = pitch * rad
        let longitude = heading * rad
        return SIMD3(sin(longitude) * cos(latitude), sin(latitude), cos(longitude) * cos(latitude))
    }

    public static func onDisplay(_ direction: SIMD3<Double>, _ f: Frame) -> SIMD3<Double> {
        SIMD3(f.east.x * direction.x + f.up.x * direction.y + f.north.x * direction.z,
              f.east.y * direction.x + f.up.y * direction.y + f.north.y * direction.z,
              f.east.z * direction.x + f.up.z * direction.y + f.north.z * direction.z)
    }

    /// A navigation marker in instrument units (origin at the centre, y down like a canvas).
    /// `name` is "PRO", "RET" or "UP". Aft targets park on the bezel; `arrow` asks for a rim arrow.
    public struct Cue {
        public var name: String
        public var x, y: Double
        public var aft, arrow: Bool
    }

    /// A caption shared by the co-located cues `names` ("RET/UP AFT"), centred at x, y with half-width `half`.
    public struct Caption {
        public var text: String
        public var x, y, half: Double
        public var names: [String]
    }

    static func cue(_ name: String, _ direction: SIMD3<Double>, sign: Double = 1) -> Cue {
        let x = sign * direction.x
        let y = -sign * direction.y
        let aft = sign * direction.z < 0
        if !aft { return Cue(name: name, x: radius * x, y: radius * y, aft: aft, arrow: false) }
        let side = jsHypot(x, y)
        // Exactly aft has no preferred turn direction. Park the symbol on the bottom bezel.
        return side < 0.005
            ? Cue(name: name, x: 0, y: 89, aft: aft, arrow: false)
            : Cue(name: name, x: (89 * x) / side, y: (89 * y) / side, aft: aft, arrow: true)
    }

    /// Preserve each projected direction. Co-located targets share a caption instead of
    /// placing two labels at the same position, notably RET and UP in a vertical descent.
    public static func navigationCues(_ f: Frame) -> (groups: [[Cue]], captions: [Caption]) {
        var marks = [cue("UP", f.up)]
        if let prograde = f.prograde {
            marks.append(cue("PRO", prograde))
            marks.append(cue("RET", prograde, sign: -1))
        }
        var groups: [[Cue]] = []
        for mark in marks {
            if let same = groups.firstIndex(where: { g in
                g[0].aft == mark.aft && jsHypot(g[0].x - mark.x, g[0].y - mark.y) < 10
            }) {
                groups[same].append(mark)
            } else {
                groups.append([mark])
            }
        }
        var captions: [Caption] = []
        for group in groups {
            let first = group[0]
            let text = group.map { $0.name }.joined(separator: "/") + (first.aft ? " AFT" : "")
            let half = Double(text.count) * 2.85 + 2
            let inward: Double = first.y > 10 ? -1 : 1
            // Prefer a caption above/below its symbol. Allow more clearance for two
            // vectors on opposite sides of the same near-horizon bearing.
            for row in 1...24 {
                let dy = Double((row + 1) / 2) * 13 * (row % 2 != 0 ? inward : -inward)
                let y = max(-85, min(85, first.y + dy))
                let limit = (96.0 * 96.0 - (abs(y) + 4.5) * (abs(y) + 4.5)).squareRoot() - half
                let x = max(-limit, min(limit, first.x))
                if abs(x) < half + 22 && abs(y - 2) < 7 { continue }   // Preserve the fixed reticle.
                if marks.contains(where: { m in abs(x - m.x) < half + 7 && abs(y - m.y) < 10 }) { continue }
                if captions.contains(where: { c in abs(x - c.x) < half + c.half + 2 && abs(y - c.y) < 11 }) { continue }
                captions.append(Caption(text: text, x: x, y: y, half: half, names: group.map { $0.name }))
                break
            }
        }
        return (groups, captions)
    }
}
