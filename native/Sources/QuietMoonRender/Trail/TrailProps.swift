// The Long Quiet, phase 2: what the crew left along the depot line and at the base, as story
// props (Props/PropRenderer.swift). Built once per route from the terrain heights; a few pieces
// change with the phase (the Plover's stripped gear, the dug depot, the bivvy).

import Foundation
import QuietMoonCore
import simd

public enum TrailProps {
    // Linear albedos
    static let mast: SIMD3<Float> = [0.30, 0.30, 0.31]
    static let foil: SIMD3<Float> = [0.80, 0.78, 0.70]
    static let white: SIMD3<Float> = [0.70, 0.70, 0.68]
    static let dark: SIMD3<Float> = [0.07, 0.07, 0.075]
    static let orange: SIMD3<Float> = [0.36, 0.14, 0.04]
    static let cinder: SIMD3<Float> = [0.035, 0.03, 0.03]
    static let soil: SIMD3<Float> = [0.17, 0.16, 0.15]
    static let gold: SIMD3<Float> = [0.55, 0.40, 0.14]

    static func yaw(_ radians: Double) -> simd_quatd { simd_quatd(angle: radians, axis: [0, 1, 0]) }

    /// The props that never change: depots, cairn, spires, stakes, the Petrel, shelter, kettle, array.
    public static func fixed(route: TrailRoute, height: (Double, Double) -> Double) -> [PropInstance] {
        var out: [PropInstance] = []
        func ground(_ p: SIMD2<Double>, _ lift: Double = 0) -> SIMD3<Double> { SIMD3(p.x, height(p.x, p.y) + lift, p.y) }
        var seed: UInt64 = 0x51A3_0F7E
        func rnd() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let base = TrailBase(gnomon: route.site(.gnomon).position)

        // Survey stakes with a foil tag (the depot pingers and the noon stakes)
        func stake(_ p: SIMD2<Double>, height h: Double = 1.0, tag: Bool = true) {
            out.append(PropInstance(.cylinder, at: ground(p, -0.15), scale: [0.022, h + 0.15, 0.022], color: mast))
            if tag {
                let turn = rnd() * 2 * .pi
                let side = SIMD2(cos(turn), sin(turn)) * 0.05
                out.append(PropInstance(.box, at: ground(p + side, h - 0.12), orientation: yaw(-turn), scale: [0.01, 0.07, 0.11], color: foil))
            }
        }

        // Depot Two: a knee-high pinger beside a patch of turned soil
        let d2 = route.site(.depotTwo).position
        stake(d2, height: 0.55)
        out.append(PropInstance(.box, at: ground(d2 + SIMD2(0.9, 0.3), -0.02), orientation: yaw(0.3), scale: [1.2, 0.05, 0.8], color: soil,
                                castsShadow: false))

        // Depot One: Sami's cairn, two metres by one, the pinger at its head, the ration tin
        let d1 = route.site(.depotOne).position
        let head = d1, axis = simd_normalize(SIMD2<Double>(1, 0.15)), across = SIMD2(-axis.y, axis.x)
        stake(head, height: 1.1)
        out.append(PropInstance(.cylinder, at: ground(head + axis * 0.25 + across * 0.18, 0.05), scale: [0.05, 0.1, 0.05], color: [0.5, 0.48, 0.44]))
        for layer in 0..<3 {
            let rows = 7 - layer * 2, cols = 3 - (layer == 2 ? 1 : 0)
            for i in 0..<rows {
                for j in 0..<cols {
                    let along = 0.35 + (Double(i) + 0.5) / Double(rows) * (1.9 - Double(layer) * 0.35) + Double(layer) * 0.17
                    let side = (Double(j) - Double(cols - 1) / 2) * (0.82 - Double(layer) * 0.2) / Double(cols) * 1.4
                    let jitter = SIMD2(rnd() - 0.5, rnd() - 0.5) * 0.08
                    let p = head + axis * along + across * side + jitter
                    let s = 0.26 + 0.1 * rnd() - Double(layer) * 0.03
                    out.append(PropInstance(.rock(Int(rnd() * 512)), at: ground(p, Double(layer) * 0.16 - 0.03),
                                            orientation: yaw(rnd() * 2 * .pi), scale: [s, s * 0.75, s * 1.1], onSoil: layer == 0))
                }
            }
        }

        // The Gnomon: two towers of dark rock with a notch between them
        func spire(_ at: SIMD2<Double>, height total: Double, width: Double, shapes: [Int]) {
            var y = height(at.x, at.y) - 1.5
            let top = y + total
            var w = width
            var k = 0
            while y < top - 2 {
                let shape = shapes[k % shapes.count]
                let ratio = rockHeightRatio(shape)
                let piece = min(top - y, w * 2.2)
                let scaleY = piece / ratio
                let drift = SIMD2(rnd() - 0.5, rnd() - 0.5) * w * 0.12
                out.append(PropInstance(.rock(shape), at: SIMD3(at.x + drift.x, y, at.y + drift.y), orientation: yaw(rnd() * 2 * .pi),
                                        scale: [w, scaleY, w * (0.8 + 0.3 * rnd())], color: [0.55, 0.53, 0.5], onSoil: k == 0))
                y += piece * 0.78
                w *= 0.8
                k += 1
            }
        }
        let tall = (0..<64).filter { rockArchetype($0) == .block || rockArchetype($0) == .wedge }
        spire(base.tallSpire, height: TrailBase.tallSpireHeight, width: 15, shapes: Array(tall.prefix(6)))
        spire(base.shortSpire, height: TrailBase.shortSpireHeight, width: 13, shapes: Array(tall.dropFirst(6).prefix(6)))
        // Orange glass where boots and wheels scuffed the grey skin off
        for _ in 0..<26 {
            let a = rnd() * 2 * .pi, r = 8 + rnd() * 34
            let p = base.gnomon + SIMD2(cos(a) * r * 1.4, sin(a) * r)
            let size = 2.5 + rnd() * 4
            out.append(PropInstance(.cylinder, at: ground(p, -0.06), orientation: yaw(rnd() * 3), scale: [size, 0.09, size * (0.5 + 0.4 * rnd())],
                                    color: orange, castsShadow: false))
        }

        // The noon stakes: fourteen, an analemma five metres across
        for p in base.stakePositions { stake(p, height: 1.0) }

        // The Petrel, standing on its bad leg, with the empty pack rack on its flank
        let petrel = base.petrel
        out.append(PropInstance(.lander, at: ground(petrel, -0.55), orientation: yaw(0.6) * simd_quatd(angle: 0.13, axis: [1, 0, 0.4]) ))
        out.append(PropInstance(.box, at: ground(petrel + SIMD2(2.3, 1.4), 1.2), orientation: yaw(0.6), scale: [0.08, 1.1, 1.6], color: mast))
        // The vent scar: a pale fan of scoured ground
        out.append(PropInstance(.box, at: ground(petrel + SIMD2(-9, 14), -0.02), orientation: yaw(-0.9), scale: [5, 0.05, 26],
                                color: [0.3, 0.29, 0.28], castsShadow: false))

        // The shelter: a low hull banked to its shoulders with bagged soil, the port facing south
        let shelter = base.shelter
        let hullY = height(shelter.x, shelter.y)
        out.append(PropInstance(.cylinder, at: SIMD3(shelter.x - 5, hullY + 0.9, shelter.y),
                                orientation: simd_quatd(angle: -.pi / 2, axis: [0, 0, 1]), scale: [1.9, 10, 1.9], color: white))
        for i in 0..<9 {
            for side in [-1.0, 1.0] {
                let x = -4.4 + Double(i) * 1.1
                let p = shelter + SIMD2(x, side * 1.75)
                out.append(PropInstance(.box, at: ground(p, 0.35), orientation: yaw(rnd() * 0.2) * simd_quatd(angle: side * 0.35, axis: [1, 0, 0]),
                                        scale: [1.05, 0.7, 0.55], color: [0.22, 0.21, 0.19]))
                out.append(PropInstance(.box, at: ground(p + SIMD2(0, side * 0.25), 1.0), orientation: simd_quatd(angle: side * 0.5, axis: [1, 0, 0]),
                                        scale: [1.0, 0.5, 0.45], color: [0.22, 0.21, 0.19]))
            }
        }
        // Hatch on the west end, the port above the bench on the south side
        out.append(PropInstance(.cylinder, at: SIMD3(shelter.x - 5.05, hullY + 1.0, shelter.y), orientation: simd_quatd(angle: .pi / 2, axis: [0, 0, 1]),
                                scale: [0.6, 0.06, 0.6], color: [0.45, 0.45, 0.44]))
        out.append(PropInstance(.cylinder, at: SIMD3(shelter.x + 0.5, hullY + 1.9, shelter.y + 1.6), orientation: simd_quatd(angle: .pi / 2, axis: [1, 0, 0]),
                                scale: [0.14, 0.05, 0.14], color: dark))

        // The kettle in the notch: a frame, a mirrored dish turned to the Sun, the pot, the quarry
        let kettle = base.kettle
        let ky = height(kettle.x, kettle.y)
        for (dx, dz) in [(-0.7, -0.7), (0.7, -0.7), (-0.7, 0.7), (0.7, 0.7)] {
            out.append(PropInstance(.cylinder, at: SIMD3(kettle.x + dx, ky - 0.1, kettle.y + dz), scale: [0.03, 1.8, 0.03], color: mast))
        }
        out.append(PropInstance(.sphere, at: SIMD3(kettle.x, ky + 1.9, kettle.y - 0.2),
                                orientation: simd_quatd(angle: 0.7, axis: [1, 0, 0]) * yaw(0.4), scale: [1.1, 0.18, 1.1], color: [0.75, 0.75, 0.76]))
        out.append(PropInstance(.cylinder, at: SIMD3(kettle.x, ky + 1.3, kettle.y), scale: [0.22, 0.4, 0.22], color: dark))
        // Trench spoil along the cut, and the heap of baked cinder
        for i in 0..<10 {
            let p = kettle + SIMD2(3 + Double(i) * 3, 2.5 + (rnd() - 0.5))
            out.append(PropInstance(.cone, at: ground(p, -0.1), orientation: yaw(rnd() * 3), scale: [1.3, 0.55, 1.0], color: orange))
        }
        out.append(PropInstance(.cone, at: ground(kettle + SIMD2(-4, 3), -0.1), scale: [2.2, 1.4, 2.0], color: cinder))

        // The array field: ground-screen panels on a grid, with twelve lifted (they are the mirror)
        let array = base.array
        var lifted = 0
        for i in 0..<6 {
            for j in 0..<5 {
                let p = array + SIMD2(Double(i) * 4.5 - 11, Double(j) * 4 - 8)
                let gone = (i + j * 2) % 5 < 2 && lifted < 12
                if gone { lifted += 1; continue }
                out.append(PropInstance(.box, at: ground(p, 0.05), scale: [3.0, 0.02, 2.6], color: foil, castsShadow: false))
            }
        }
        for k in 0..<4 {
            out.append(PropInstance(.cylinder, at: ground(array + SIMD2(Double(k) * 9 - 13, -11)), scale: [0.04, 3, 0.04], color: mast))
        }

        // The cable plate, and the cable coming up out of the soil at the lip of the Well
        out.append(PropInstance(.box, at: ground(base.cablePlate, 0.02), orientation: yaw(0.33), scale: [0.6, 0.04, 0.6], color: [0.4, 0.4, 0.41]))
        let rim = base.wellRim
        out.append(PropInstance(.cylinder, at: ground(rim, -0.05), orientation: simd_quatd(angle: .pi / 2 - 0.3, axis: [0, 0, 1]) * yaw(0.33),
                                scale: [0.03, 2.5, 0.03], color: dark))
        return out
    }

    /// Props that follow the phase: the gear laid out beside the Plover once it is stripped, the
    /// opened cache at Depot Two, and the bivvy pitched beside the buggy while Kaia rests.
    public static func dynamic(phase: TrailPhase, rover: SIMD3<Double>?, roverBearing: Double) -> [PropInstance] {
        var out: [PropInstance] = []
        let route = phase.route
        func ground(_ p: SIMD2<Double>, _ lift: Double = 0) -> SIMD3<Double> {
            SIMD3(p.x, phase.groundHeight(p.x, p.y) + lift, p.y)
        }
        if phase.progress.flags.contains("stripped") {
            // In a row in the dust, forty metres off, where the engine would not throw it about
            let row = route.site(.plover).position + SIMD2(-8, 40)
            let sizes: [SIMD3<Double>] = [[0.6, 0.4, 0.45], [0.6, 0.4, 0.45], [0.6, 0.4, 0.45], [1.1, 0.9, 0.7], [2.2, 0.3, 1.2], [1.6, 0.25, 0.4]]
            for (i, s) in sizes.enumerated() {
                out.append(PropInstance(.box, at: ground(row + SIMD2(Double(i) * 1.6, 0), s.y / 2 - 0.03), scale: s,
                                        color: i < 3 ? [0.62, 0.62, 0.6] : (i == 3 ? gold : mast)))
            }
        }
        if phase.progress.flags.contains("depotTwo") {
            // Two dead bottles laid back beside the pit, the foil folded over
            let d2 = route.site(.depotTwo).position + SIMD2(0.9, 0.3)
            for k in 0..<2 {
                out.append(PropInstance(.cylinder, at: ground(d2 + SIMD2(Double(k) * 0.3 - 0.15, 0.6), 0.1),
                                        orientation: simd_quatd(angle: .pi / 2, axis: [1, 0, 0]), scale: [0.09, 0.55, 0.09], color: [0.55, 0.56, 0.6]))
            }
            out.append(PropInstance(.box, at: ground(d2 + SIMD2(0.6, -0.4), 0.02), orientation: yaw(0.5), scale: [0.9, 0.01, 0.7], color: foil))
        }
        if phase.resting, let r = rover {
            // The bivvy: a one-person tube with ribs, pitched beside the buggy
            let right = SIMD2(cos(roverBearing), sin(roverBearing))
            let p = SIMD2(r.x, r.z) + right * 2.6
            out.append(PropInstance(.cylinder, at: ground(p, 0.0) + SIMD3(-sin(roverBearing) * -1.1, 0.05, cos(roverBearing) * -1.1),
                                    orientation: yaw(-roverBearing) * simd_quatd(angle: .pi / 2, axis: [1, 0, 0]),
                                    scale: [0.55, 2.2, 0.5], color: [0.62, 0.58, 0.5]))
        }
        return out
    }
}
