// --prop-demo: a row of story props beside the landing pad, seen from a fixed camera, for headless
// checks of the prop renderer (Props/PropRenderer.swift): every primitive, a stone cairn, a thin
// foil panel with a glint, and a second LM standing on a sunk leg.

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

enum PropDemo {
    /// Centre of the row: 40 m east of the pad.
    static func center(pad: PadSite, sampler: TerrainHeightSampler) -> SIMD3<Double> {
        let x = pad.x + 40, z = pad.z
        return SIMD3(x, sampler.height(x, z), z)
    }

    static func props(pad: PadSite, sampler: TerrainHeightSampler, time: Double) -> [PropInstance] {
        let c = center(pad: pad, sampler: sampler)
        func ground(_ dx: Double, _ dz: Double) -> SIMD3<Double> {
            SIMD3(c.x + dx, sampler.height(c.x + dx, c.z + dz), c.z + dz)
        }
        let yaw = { (deg: Double) in simd_quatd(angle: deg * .pi / 180, axis: [0, 1, 0]) }
        var out: [PropInstance] = []
        // A survey stake with a foil tag
        out.append(PropInstance(.cylinder, at: ground(-12, 0), scale: [0.02, 1.0, 0.02], color: [0.35, 0.33, 0.3]))
        out.append(PropInstance(.box, at: ground(-12, 0) + [0.06, 0.85, 0], scale: [0.1, 0.07, 0.004], color: [0.75, 0.75, 0.78]))
        // A cairn: stones stacked two metres by one
        var seed: UInt64 = 7
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        for row in 0..<3 {
            for i in 0..<(9 - row * 3) {
                let dx = -6 + (Double(i) / Double(max(1, 8 - row * 3)) - 0.5) * (1.8 - Double(row) * 0.5)
                let dz = (rnd() - 0.5) * (0.8 - Double(row) * 0.25)
                var p = ground(dx, dz)
                p.y += Double(row) * 0.18
                let s = 0.28 + 0.12 * rnd()
                out.append(PropInstance(.rock(Int(rnd() * 64)), at: p, orientation: yaw(rnd() * 360), scale: [s, s * 0.8, s],
                                        onSoil: row == 0))
            }
        }
        // The primitives
        out.append(PropInstance(.box, at: ground(-1, 0) + [0, 0.5, 0], orientation: yaw(20), scale: [1, 1, 1], color: [0.55, 0.5, 0.42]))
        out.append(PropInstance(.cylinder, at: ground(1.5, 0), scale: [0.4, 1.2, 0.4], color: [0.6, 0.6, 0.62]))
        out.append(PropInstance(.cone, at: ground(3.5, 0), scale: [0.5, 1.0, 0.5], color: [0.62, 0.4, 0.2]))
        out.append(PropInstance(.sphere, at: ground(5.5, 0) + [0, 0.5, 0], scale: [0.5, 0.5, 0.5], color: [0.7, 0.7, 0.7]))
        // A thin foil panel on two masts, glinting
        let glint = Float(0.5 + 0.5 * sin(time * 2))
        out.append(PropInstance(.box, at: ground(9, 0) + [0, 1.4, 0], orientation: yaw(-30) * simd_quatd(angle: -0.3, axis: [1, 0, 0]),
                                scale: [1.5, 1.0, 0.01], color: [0.8, 0.78, 0.7], emissive: [glint, glint * 0.9, glint * 0.7]))
        for dx in [-0.65, 0.65] {
            out.append(PropInstance(.cylinder, at: ground(9 + dx * 0.87, dx * 0.5), scale: [0.025, 1.9, 0.025], color: [0.4, 0.4, 0.42]))
        }
        // A second LM, tilted onto one leg
        out.append(PropInstance(.lander, at: ground(0, 14) - [0, 0.4, 0],
                                orientation: yaw(35) * simd_quatd(angle: 0.12, axis: [0, 0, 1])))
        // A tall spire made from a rock shape
        out.append(PropInstance(.rock(3), at: ground(-4, 30), orientation: yaw(10), scale: [5, 22, 5]))
        return out
    }

    /// Looks at the row from the south-west, a little above it.
    static func camera(pad: PadSite, sampler: TerrainHeightSampler) -> Camera {
        let c = center(pad: pad, sampler: sampler)
        var cam = Camera()
        let eye = SIMD3(c.x - 6, sampler.height(c.x - 6, c.z - 18) + 4, c.z - 18)
        let look = simd_normalize(SIMD3(c.x, c.y + 1.5, c.z + 6) - eye)
        cam.position = eye
        cam.orientation = simd_quatd(angle: atan2(-look.x, -look.z), axis: [0, 1, 0]) * simd_quatd(angle: asin(look.y), axis: [1, 0, 0])
        cam.fovYRadians = 65 * .pi / 180
        return cam
    }
}
