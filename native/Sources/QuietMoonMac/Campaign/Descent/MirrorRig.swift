// The mirror on the Porch, its cairn and the trail of bootprints, built from
// simple pieces: twelve foil panels (3 × 4 m) on antenna masts, leaning back so
// they put the afternoon Sun on the Earth, with guy lines to a stone anchor.
// Each panel is creased a little differently; one that reflects the Sun into
// the camera flares (the flash Kaia found from the Earth).

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

struct MirrorRig {
    let site: PorchSite
    /// Unit normal of the foil (front side), pointing between the Sun and the Earth.
    let normal: SIMD3<Double>
    /// Horizontal facing of the front.
    let facingDirection: SIMD3<Double>
    let sun: SIMD3<Double>
    private(set) var pieces: [PropInstance] = []
    /// Panel centres and creased normals, for the glint.
    private var panels: [(index: Int, centre: SIMD3<Double>, normal: SIMD3<Double>)] = []
    private var cairnPieces: [PropInstance] = []
    private var prints: [PropInstance] = []

    static let foil = SIMD3<Float>(0.62, 0.62, 0.64)
    static let mast = SIMD3<Float>(0.55, 0.55, 0.56)
    /// Bootprints: disturbed soil a little darker than the ground around them (not black).
    static let print = SIMD3<Float>(0.085, 0.082, 0.078)

    init(site: PorchSite, sun: SIMD3<Double>, earth: SIMD3<Double>, sampler: TerrainHeightSampler) {
        self.site = site
        self.sun = simd_normalize(sun)
        var n = simd_normalize(simd_normalize(sun) + simd_normalize(earth))
        // Never face the ground or straight up (a bad sky setting); keep it a standing panel
        n.y = min(max(n.y, 0.05), 0.7)
        n = simd_normalize(n)
        normal = n
        let flat = SIMD3(n.x, 0, n.z)
        facingDirection = simd_length(flat) > 1e-6 ? simd_normalize(flat) : PorchSite.west
        build(sampler: sampler)
    }

    /// Wipe marks: arcs swept from shoulders standing in front of the top row and the middle,
    /// overlapping; between them the foil keeps its bloom of dust.
    private static func wiped(u: Double, v: Double) -> Bool {
        let shoulders: [(Double, Double)] = [(-1.3, 2.3), (0.2, 2.4), (1.5, 2.2), (-0.6, 1.0), (1.0, 0.9)]
        for (x, y) in shoulders {
            let r = ((u - x) * (u - x) + (v - y) * (v - y)).squareRoot()
            if abs(r - 1.05) < 0.14 || abs(r - 1.55) < 0.12 { return true }
        }
        return false
    }

    /// The frame's local axes: right, up (along the leaning panel) and the front normal.
    private var frame: (right: SIMD3<Double>, up: SIMD3<Double>, front: SIMD3<Double>) {
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), facingDirection))
        let up = simd_normalize(simd_cross(normal, right))
        return (right, up, normal)
    }

    private static func basis(right: SIMD3<Double>, up: SIMD3<Double>, front: SIMD3<Double>) -> simd_quatd {
        simd_quatd(simd_double3x3(columns: (right, up, front)))
    }

    private mutating func build(sampler: TerrainHeightSampler) {
        let (right, up, front) = frame
        let base = site.mirror
        let centre = base + SIMD3(0, 2.15, 0)
        let lean = Self.basis(right: right, up: up, front: front)
        var rng = Alea(strings: ["long-quiet", "mirror"])
        // Twelve 1 m panels, three rows of four, each crumpled into facets a few degrees off the
        // frame (the creases that blind the lidar and scatter the glint). Dust dims the foil except
        // where someone wiped it with long curved strokes, each the reach of an arm.
        let facets = 4
        let size = 1.0 / Double(facets)
        for row in 0..<3 {
            for col in 0..<4 {
                let panelTilt = (rng.next() - 0.5) * 0.04
                for fy in 0..<facets {
                    for fx in 0..<facets {
                        let u = Double(col) - 2 + (Double(fx) + 0.5) * size      // −2...2 across
                        let v = Double(row) - 1.5 + (Double(fy) + 0.5) * size    // −1.5...1.5 up
                        let offset = right * u + up * v
                        let tilt = simd_quatd(angle: panelTilt + (rng.next() - 0.5) * 0.09, axis: right)
                            * simd_quatd(angle: (rng.next() - 0.5) * 0.09, axis: up)
                        let q = tilt * lean
                        let shade = Float(0.9 + rng.next() * 0.2) * (Self.wiped(u: u, v: v) ? 0.9 : 0.72)
                        panels.append((pieces.count, centre + offset, q.act(SIMD3(0, 0, 1))))
                        pieces.append(PropInstance(.box, at: centre + offset, orientation: q,
                                                   scale: [size * 0.985, size * 0.985, 0.01], color: Self.foil * shade))
                    }
                }
            }
        }
        // The wipe strokes themselves: bright bands of clean foil, a hand's width, on the dust
        let shoulders: [(Double, Double)] = [(-1.3, 2.3), (0.2, 2.4), (1.5, 2.2), (-0.6, 1.0), (1.0, 0.9)]
        for (sx, sy) in shoulders {
            for radius in [1.05, 1.55] {
                let segment = 0.1
                var angle = -Double.pi * 0.95
                while angle < -Double.pi * 0.05 {
                    let u = sx + cos(angle) * radius, v = sy + sin(angle) * radius
                    angle += segment / radius
                    guard abs(u) < 1.95, abs(v) < 1.45 else { continue }
                    let tangent = right * -sin(angle) + up * cos(angle)
                    let along = simd_normalize(tangent)
                    let across = simd_cross(front, along)
                    let q = simd_quatd(simd_double3x3(columns: (along, across, front)))
                    let width = 0.035 + rng.next() * 0.02
                    pieces.append(PropInstance(.box, at: centre + right * u + up * v + front * 0.012, orientation: q,
                                               scale: [segment * 1.15, width, 0.001],
                                               color: Self.foil * Float(1.06 + rng.next() * 0.06), castsShadow: false))
                }
            }
        }
        // Masts at both ends (vertical, on the ground) and cross bars along the top, middle and bottom
        let halfWidth = 2.08
        for side in [-1.0, 1.0] {
            let topOfPanels = centre + right * side * halfWidth + up * 1.5
            let foot = SIMD3(topOfPanels.x, sampler.height(topOfPanels.x, topOfPanels.z) - 0.2, topOfPanels.z)
            let length = topOfPanels.y + 0.25 - foot.y
            pieces.append(PropInstance(.cylinder, at: foot, orientation: simd_quatd(angle: 0, axis: [0, 1, 0]),
                                        scale: [0.035, length, 0.035], color: Self.mast))
            // Guy line from the top of the mast to the stone anchor behind
            let anchor = base - facingDirection * 3.4 + right * side * 2.6
            let anchorGround = SIMD3(anchor.x, sampler.height(anchor.x, anchor.z), anchor.z)
            let top = foot + SIMD3(0, length, 0)
            pieces.append(Self.rod(from: anchorGround, to: top, radius: 0.006, color: Self.mast))
            // A low pile of stones on the anchor
            for k in 0..<4 {
                let jitter = SIMD3((rng.next() - 0.5) * 0.5, 0, (rng.next() - 0.5) * 0.5)
                let p = anchorGround + jitter + SIMD3(0, Double(k) * 0.07, 0)
                pieces.append(PropInstance(.rock(k + 3), at: p, orientation: simd_quatd(angle: rng.next() * 6, axis: [0, 1, 0]),
                                           scale: [0.3, 0.16, 0.26], onSoil: k == 0))
            }
        }
        for along in [-1.5, 0.0, 1.5] {
            let p = centre + up * along - front * 0.03
            pieces.append(PropInstance(.box, at: p, orientation: lean, scale: [halfWidth * 2 + 0.08, 0.04, 0.04],
                                        color: Self.mast))
        }
        // The cairn: waist high, stones the weight of a loaf
        let cairn = site.cairn
        var height = 0.0
        for layer in 0..<7 {
            let width = 0.7 - Double(layer) * 0.07
            let count = max(1, 3 - layer / 3)
            for k in 0..<count {
                let angle = Double(k) / Double(count) * 2 * .pi + Double(layer) * 0.7
                let r = count == 1 ? 0 : width * 0.22
                let p = SIMD3(cairn.x + cos(angle) * r, cairn.y + height, cairn.z + sin(angle) * r)
                cairnPieces.append(PropInstance(.rock(layer * 4 + k), at: p,
                                                orientation: simd_quatd(angle: rng.next() * 6, axis: [0, 1, 0]),
                                                scale: [width * 0.42, 0.2, width * 0.38], onSoil: layer == 0))
            }
            height += 0.15
        }
        // Bootprints: one line west, none coming back, and trodden ground in front of the mirror
        for printStep in site.bootprints(count: 110, sampler: sampler) {
            prints += Self.footprint(at: printStep.position, yaw: printStep.yaw, sampler: sampler)
        }
        for _ in 0..<40 {
            let a = rng.next() * 2 * .pi, r = 1.5 + rng.next() * 3.5
            let x = base.x + facingDirection.x * 3 + cos(a) * r, z = base.z + facingDirection.z * 3 + sin(a) * r
            prints += Self.footprint(at: SIMD3(x, sampler.height(x, z), z), yaw: rng.next() * 6.3, sampler: sampler)
        }
    }

    /// A boot print: a heel and four tread bars across the sole, slightly darker than the soil.
    private static func footprint(at p: SIMD3<Double>, yaw: Double, sampler: TerrainHeightSampler) -> [PropInstance] {
        let q = simd_quatd(angle: -yaw, axis: [0, 1, 0])
        let along = q.act(SIMD3(1, 0, 0))
        var out = [PropInstance(.box, at: p - along * 0.10 + SIMD3(0, 0.002, 0), orientation: q,
                                scale: [0.08, 0.005, 0.10], color: Self.print, castsShadow: false)]
        for k in 0..<4 {
            let c = p + along * (0.0 + Double(k) * 0.045) + SIMD3(0, 0.002, 0)
            out.append(PropInstance(.box, at: c, orientation: q, scale: [0.026, 0.005, 0.115], color: Self.print, castsShadow: false))
        }
        return out
    }

    /// A thin rod between two points (cylinder along +y).
    private static func rod(from a: SIMD3<Double>, to b: SIMD3<Double>, radius: Double, color: SIMD3<Float>) -> PropInstance {
        let d = b - a
        let length = simd_length(d)
        let q = simd_quatd(from: SIMD3(0, 1, 0), to: d / max(length, 1e-9))
        return PropInstance(.cylinder, at: a, orientation: q, scale: [radius, length, radius], color: color)
    }

    // MARK: Queries

    /// How much `p` is in front of the foil: 1 straight in front, -1 straight behind.
    func facing(from p: SIMD3<Double>) -> Double {
        let d = SIMD3(p.x - site.mirror.x, 0, p.z - site.mirror.z)
        let length = simd_length(d)
        return length > 1e-6 ? simd_dot(d / length, facingDirection) : 0
    }

    /// Feet cannot pass through the frame or the cairn.
    func blocks(x: Double, z: Double) -> Bool {
        let rel = SIMD3(x - site.mirror.x, 0, z - site.mirror.z)
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), facingDirection))
        let across = simd_dot(rel, right), depth = simd_dot(rel, facingDirection)
        // The panels lean back, so the masts stand behind the base and the bottom row hangs in front
        let reach = 0.45 + 1.5 * max(normal.y, 0) + 0.15
        if abs(across) < 2.3 && abs(depth) < reach { return true }
        let cairn = SIMD2(x - site.cairn.x, z - site.cairn.z)
        return simd_length(cairn) < 0.45
    }

    // MARK: Drawing

    /// Adds the scenery to the scene, with the glint of any panel that reflects the Sun at the camera.
    func draw(into scene: inout SceneState, camera: Camera) {
        var all = pieces
        for panel in panels {
            let n = panel.normal
            let toEye = simd_normalize(camera.position - panel.centre)
            guard simd_dot(n, sun) > 0, simd_dot(n, toEye) > 0 else { continue }
            let reflected = 2 * simd_dot(n, sun) * n - sun
            let alignment = max(0, simd_dot(reflected, toEye))
            // A hard specular lobe (about 1.5°), a soft sheen around it, and a broad one that makes
            // each crease catch the light differently as you walk past
            let flare = pow(alignment, 3000) * 40 + pow(alignment, 80) * 0.5 + pow(alignment, 12) * 0.12
            if flare > 0.001 { all[panel.index].emissive = SIMD3<Float>(1, 0.97, 0.9) * Float(flare) }
        }
        all += cairnPieces
        // Prints only near the eye (they are tiny)
        for print in prints where simd_length_squared(print.position - camera.position) < 60 * 60 { all.append(print) }
        scene.props += all
    }
}
