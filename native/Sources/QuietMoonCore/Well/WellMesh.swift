// Triangle meshes for the Well, built on the CPU from WellSite's functions: the walls, the floor
// and its rubble, the lip, and the crew's things. Platform-free so it can be tested; the
// renderer uploads `interleaved` as-is.
//
// Vertex: position (3 floats, metres relative to `origin`), normal (3), colour (4: linear albedo
// rgb, material id in a). Material ids match the shader in QuietMoonRender/Well/WellShaders.swift.

import Foundation
import simd

public enum WellMaterial: Float, Sendable {
    case basalt = 0, soil = 1, metal = 2, fabric = 3, foil = 4, glow = 5, line = 6
}

public struct WellMesh: Sendable {
    public var positions: [SIMD3<Float>] = []
    public var normals: [SIMD3<Float>] = []
    public var colors: [SIMD4<Float>] = []
    public var indices: [UInt32] = []
    public init() {}

    public static let floatsPerVertex = 10
    public var vertexCount: Int { positions.count }

    /// position.xyz, normal.xyz, colour.rgba per vertex.
    public var interleaved: [Float] {
        var out = [Float]()
        out.reserveCapacity(positions.count * Self.floatsPerVertex)
        for i in positions.indices {
            let p = positions[i], n = normals[i], c = colors[i]
            out += [p.x, p.y, p.z, n.x, n.y, n.z, c.x, c.y, c.z, c.w]
        }
        return out
    }

    @discardableResult
    public mutating func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ c: SIMD4<Float>) -> UInt32 {
        positions.append(p)
        normals.append(n)
        colors.append(c)
        return UInt32(positions.count - 1)
    }

    public mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) { indices += [a, b, c] }

    public mutating func append(_ other: WellMesh) {
        let base = UInt32(positions.count)
        positions += other.positions
        normals += other.normals
        colors += other.colors
        indices += other.indices.map { $0 + base }
    }

    /// A flat-shaded box: centre, full size, rotation.
    public mutating func box(_ center: SIMD3<Float>, _ size: SIMD3<Float>, _ q: simd_quatf = simd_quatf(angle: 0, axis: [0, 1, 0]),
                             _ color: SIMD3<Float>, _ material: WellMaterial) {
        let h = size / 2
        let c = SIMD4<Float>(color, material.rawValue)
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            ([1, 0, 0], [0, 1, 0], [0, 0, 1]), ([-1, 0, 0], [0, 0, 1], [0, 1, 0]),
            ([0, 1, 0], [0, 0, 1], [1, 0, 0]), ([0, -1, 0], [1, 0, 0], [0, 0, 1]),
            ([0, 0, 1], [1, 0, 0], [0, 1, 0]), ([0, 0, -1], [0, 1, 0], [1, 0, 0]),
        ]
        for (n, u, v) in faces {
            let base = center + q.act(n * h)
            let du = q.act(u * h), dv = q.act(v * h)
            let nn = q.act(n)
            let a = vertex(base - du - dv, nn, c), b = vertex(base + du - dv, nn, c)
            let d = vertex(base + du + dv, nn, c), e = vertex(base - du + dv, nn, c)
            triangle(a, b, d)
            triangle(a, d, e)
        }
    }

    /// A smooth cylinder from `a` to `b`, with caps.
    public mutating func cylinder(_ a: SIMD3<Float>, _ b: SIMD3<Float>, radius: Float, segments: Int = 12,
                                  _ color: SIMD3<Float>, _ material: WellMaterial, caps: Bool = true) {
        let axis = b - a
        let len = simd_length(axis)
        guard len > 1e-5 else { return }
        let dir = axis / len
        let helper: SIMD3<Float> = abs(dir.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
        let u = simd_normalize(simd_cross(dir, helper)), v = simd_cross(dir, u)
        let c = SIMD4<Float>(color, material.rawValue)
        let start = UInt32(positions.count)
        for i in 0...segments {
            let t = Float(i) / Float(segments) * 2 * .pi
            let n = u * cos(t) + v * sin(t)
            vertex(a + n * radius, n, c)
            vertex(b + n * radius, n, c)
        }
        for i in 0..<segments {
            let k = start + UInt32(i * 2)
            triangle(k, k + 2, k + 1)
            triangle(k + 1, k + 2, k + 3)
        }
        guard caps else { return }
        for (center, n) in [(a, -dir), (b, dir)] {
            let mid = vertex(center, n, c)
            let ring = UInt32(positions.count)
            for i in 0...segments {
                let t = Float(i) / Float(segments) * 2 * .pi
                vertex(center + (u * cos(t) + v * sin(t)) * radius, n, c)
            }
            for i in 0..<UInt32(segments) { triangle(mid, ring + i, ring + i + 1) }
        }
    }

    /// Smooth normals for a grid of `rows` x `cols` vertices laid out row-major from `start`,
    /// pointed towards `toward(p)` when given.
    mutating func gridNormals(start: Int, rows: Int, cols: Int, wrap: Bool) {
        for r in 0..<rows {
            for c in 0..<cols {
                let i = start + r * cols + c
                let cl = wrap ? (c - 1 + cols) % cols : max(c - 1, 0)
                let cr = wrap ? (c + 1) % cols : min(c + 1, cols - 1)
                let ru = max(r - 1, 0), rd = min(r + 1, rows - 1)
                let du = positions[start + r * cols + cr] - positions[start + r * cols + cl]
                let dv = positions[start + rd * cols + c] - positions[start + ru * cols + c]
                var n = simd_cross(du, dv)
                let l = simd_length(n)
                n = l > 1e-9 ? n / l : [0, 1, 0]
                normals[i] = n
            }
        }
    }

    /// Triangles for a grid laid out row-major from `start`.
    mutating func gridIndices(start: Int, rows: Int, cols: Int, wrap: Bool) {
        let span = wrap ? cols : cols - 1
        for r in 0..<(rows - 1) {
            for c in 0..<span {
                let c1 = (c + 1) % cols
                let a = UInt32(start + r * cols + c), b = UInt32(start + r * cols + c1)
                let d = UInt32(start + (r + 1) * cols + c), e = UInt32(start + (r + 1) * cols + c1)
                triangle(a, d, b)
                triangle(b, d, e)
            }
        }
    }
}

public enum WellMeshes {
    static let basalt = SIMD3<Float>(0.100, 0.094, 0.087)
    static let soil = SIMD3<Float>(0.122, 0.110, 0.094)

    // MARK: The pit

    /// Walls, lip, floor and rubble, relative to `site` origin (axis x/z, rim height y).
    /// `ground` is the terrain height (world) the rim must meet.
    public static func pit(site: WellSite, ground: (Double, Double) -> Double, around: Int = 288) -> WellMesh {
        var m = WellMesh()
        let rimY = site.rimY
        func rel(_ p: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>(Float(p.x - site.center.x), Float(p.y - rimY), Float(p.z - site.center.y))
        }

        // Depth levels: close together near the rim, where the light line falls
        var depths: [Double] = []
        var d = 0.0
        while d < WellSite.depth + 3 {
            depths.append(d)
            d += d < 40 ? 0.9 : 1.8
        }
        depths.append(WellSite.depth + 3)

        // Wall: a surface of revolution with bedded flows (ledges every few metres) and bumps
        let wallStart = m.vertexCount
        for depth in depths {
            for c in 0..<around {
                let a = Double(c) / Double(around) * 2 * .pi
                let r0 = WellSite.wallRadius(depth: depth, bearing: a)
                let edge = site.point(bearing: a, radius: r0, y: 0)
                let top = ground(edge.x, edge.z) + 0.05
                let blend = wellSmoothstep(0, 3, depth)
                let y = top * (1 - blend) + (rimY - depth) * blend
                let r = r0 + wallRelief(bearing: a, depth: depth, radius: r0) * wellSmoothstep(0.3, 2.5, depth)
                let p = site.point(bearing: a, radius: r, y: y)
                m.vertex(rel(p), [0, 1, 0], SIMD4(wallTint(bearing: a, depth: depth), WellMaterial.basalt.rawValue))
            }
        }
        m.gridIndices(start: wallStart, rows: depths.count, cols: around, wrap: true)
        m.gridNormals(start: wallStart, rows: depths.count, cols: around, wrap: true)
        // Face the axis
        for i in wallStart..<m.vertexCount {
            let p = m.positions[i]
            let inward = -SIMD3<Float>(p.x, 0, p.z)
            if simd_dot(m.normals[i], inward) < 0 { m.normals[i] = -m.normals[i] }
        }

        // Lip: a low rounded crest of regolith that hides the seam to the terrain
        let lipStart = m.vertexCount
        let lipRings: [(Double, Double)] = [(0.0, 0.05), (0.35, 0.16), (0.9, 0.12), (1.6, -0.05), (2.4, -0.35)]
        for (out, lift) in lipRings {
            for c in 0..<around {
                let a = Double(c) / Double(around) * 2 * .pi
                let r = WellSite.mouthRadius * WellSite.outlineScale(a) + out
                let p = site.point(bearing: a, radius: r, y: 0)
                let y = ground(p.x, p.z) + lift
                m.vertex(rel([p.x, y, p.z]), [0, 1, 0], SIMD4(soil * 1.04, WellMaterial.soil.rawValue))
            }
        }
        m.gridIndices(start: lipStart, rows: lipRings.count, cols: around, wrap: true)
        m.gridNormals(start: lipStart, rows: lipRings.count, cols: around, wrap: true)
        for i in lipStart..<m.vertexCount where m.normals[i].y < 0 { m.normals[i] = -m.normals[i] }

        // Floor: a polar grid out under the wall
        let floorStart = m.vertexCount
        let rings = 64, spokes = 144
        for ring in 0...rings {
            let t = Double(ring) / Double(rings)
            for s in 0..<spokes {
                let a = Double(s) / Double(spokes) * 2 * .pi
                let reach = WellSite.wallRadius(depth: WellSite.depth, bearing: a) + 2
                let r = reach * pow(t, 0.8)
                let p = site.point(bearing: a, radius: r, y: 0)
                let y = site.floorY(p.x, p.z)
                let rubble = wellSmoothstep(0.1, 0.5, Double(simd_length(SIMD2(p.x, p.z) - site.center - WellSite.coneOffset)) / WellSite.coneRadius)
                let tint = soil * Float(0.92 + 0.16 * WellNoise.value(SIMD2(p.x, p.z) * 0.13))
                let mix = basalt * Float(1 - rubble) + tint * Float(rubble)
                m.vertex(rel([p.x, y, p.z]), [0, 1, 0], SIMD4(mix, WellMaterial.soil.rawValue))
            }
        }
        m.gridIndices(start: floorStart, rows: rings + 1, cols: spokes, wrap: true)
        m.gridNormals(start: floorStart, rows: rings + 1, cols: spokes, wrap: true)
        for i in floorStart..<m.vertexCount where m.normals[i].y < 0 { m.normals[i] = -m.normals[i] }

        // Rubble: blocks of the fallen roof on the cone, and a few along the walls
        for k in 0..<170 {
            let h1 = WellNoise.hash(k, 11), h2 = WellNoise.hash(k, 23), h3 = WellNoise.hash(k, 37), h4 = WellNoise.hash(k, 51)
            let onCone = k < 130
            let a = h1 * 2 * .pi
            var p2: SIMD2<Double>
            if onCone {
                p2 = site.center + WellSite.coneOffset + SIMD2(cos(a), sin(a)) * (WellSite.coneRadius * 0.85 * h2.squareRoot())
            } else {
                let reach = site.floorReach(bearing: a, clearance: 1.5)
                p2 = site.center + SIMD2(cos(a), sin(a)) * reach * (0.9 + 0.1 * h2)
            }
            // Keep the crew's corner and the line's foot clear
            let foot = SIMD2(site.lineFoot.x, site.lineFoot.z)
            if simd_length(p2 - foot) < 4 || simd_length(p2 - SIMD2(site.camp.x, site.camp.z)) < 12
                || simd_length(p2 - SIMD2(site.alcove.x, site.alcove.z)) < 5 || simd_length(p2 - SIMD2(site.cache.x, site.cache.z)) < 6 { continue }
            let size = Float(0.4 + 2.4 * h3 * h3)
            let y = site.floorY(p2.x, p2.y)
            let q = simd_quatf(angle: Float(h4 * 6.28), axis: simd_normalize(SIMD3<Float>(Float(h1 - 0.5), 1, Float(h2 - 0.5))))
            let dims = SIMD3<Float>(size, size * Float(0.45 + 0.4 * h2), size * Float(0.6 + 0.5 * h4))
            m.box(rel([p2.x, y + Double(dims.y) * 0.25, p2.y]), dims, q, basalt * Float(0.85 + 0.3 * h4), .basalt)
        }
        return m
    }

    /// Radial relief of the wall (m, positive outward): bedded flows with an undercut at each
    /// contact, and broken blocks.
    static func wallRelief(bearing a: Double, depth d: Double, radius r: Double) -> Double {
        let arc = a * r
        // Flow contacts every ~4.5 m, each a little undercut
        let layer = d / 4.5 + WellNoise.value(SIMD2(arc * 0.02, 3.3)) * 0.6
        let f = layer - floor(layer)
        let undercut = wellSmoothstep(0.82, 1.0, f) * 0.55
        let blocks = WellNoise.fbm(SIMD2(arc * 0.18, d * 0.22)) * 0.55
        return undercut + blocks
    }

    static func wallTint(bearing a: Double, depth d: Double) -> SIMD3<Float> {
        let band = WellNoise.value(SIMD2(d * 0.21, 1.7 + a * 0.3))
        var c = basalt * Float(0.9 + 0.22 * band)
        // One oxidised flow, a touch redder
        let ox = wellSmoothstep(0.6, 1.0, sin(d * 0.25 + 1.1))
        c *= SIMD3<Float>(1 + 0.12 * Float(ox), 1 + 0.02 * Float(ox), 1 - 0.06 * Float(ox))
        // Dust settles on the ledges near the top
        return c
    }

    // MARK: The crew's things

    /// Static props: camp, graves, tally wall, listening post, cable, the alcove slab, the
    /// winch and the crew rover. Relative to the site origin.
    public static func props(site: WellSite, crewRover: SIMD3<Double>, crewRoverYaw: Double, winch: SIMD3<Double>,
                             ground: (Double, Double) -> Double) -> WellMesh {
        var m = WellMesh()
        func rel(_ p: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>(Float(p.x - site.center.x), Float(p.y - site.rimY), Float(p.z - site.center.y))
        }
        let fabric = SIMD3<Float>(0.52, 0.50, 0.46)
        let mast = SIMD3<Float>(0.36, 0.36, 0.38)
        let darkMetal = SIMD3<Float>(0.08, 0.08, 0.09)
        let paint = SIMD3<Float>(0.50, 0.50, 0.47)
        let foil = SIMD3<Float>(0.75, 0.68, 0.42)

        // Frame at a floor point facing the axis: x along the wall (tangent), z towards the axis
        func frame(_ p: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
            let a = site.bearing(p.x, p.z)
            return ([-sin(a), 0, cos(a)], [-cos(a), 0, -sin(a)])
        }
        func floorAt(_ p: SIMD3<Double>) -> SIMD3<Double> { [p.x, site.floorY(p.x, p.z), p.z] }
        func yawQ(_ t: SIMD3<Double>) -> simd_quatf { simd_quatf(angle: Float(atan2(-t.z, t.x)), axis: [0, 1, 0]) }

        // Camp: the collapsed dome over its hoops
        let camp = site.camp
        let domeR = 2.6
        let domeRings = 6, domeSegs = 28
        let domeStart = m.vertexCount
        for ring in 0...domeRings {
            let t = Double(ring) / Double(domeRings)
            for s in 0..<domeSegs {
                let a = Double(s) / Double(domeSegs) * 2 * .pi
                let fold = 0.12 * sin(a * 5 + t * 3) + 0.08 * WellNoise.value(SIMD2(a * 3, t * 4))
                let r = domeR * sin(t * .pi / 2) * (1 + fold * 0.3)
                let x = camp.x + cos(a) * r, z = camp.z + sin(a) * r
                let h = 0.75 * cos(t * .pi / 2) * (1 + fold) + 0.05
                m.vertex(rel([x, site.floorY(x, z) + h, z]), [0, 1, 0], SIMD4(fabric, WellMaterial.fabric.rawValue))
            }
        }
        m.gridIndices(start: domeStart, rows: domeRings + 1, cols: domeSegs, wrap: true)
        m.gridNormals(start: domeStart, rows: domeRings + 1, cols: domeSegs, wrap: true)
        for i in domeStart..<m.vertexCount where m.normals[i].y < 0 { m.normals[i] = -m.normals[i] }
        // Hoops poking through the fabric
        for k in 0..<3 {
            let a = Double(k) * 1.05 + 0.3
            let dir = SIMD3(cos(a), 0, sin(a))
            var last: SIMD3<Double>?
            for s in 0...8 {
                let t = Double(s) / 8 * .pi
                let p = camp + dir * (cos(t) * domeR * 0.95)
                let q = SIMD3(p.x, site.floorY(p.x, p.z) + sin(t) * 0.95 + 0.05, p.z)
                if let l = last { m.cylinder(rel(l), rel(q), radius: 0.02, segments: 6, mast, .metal, caps: false) }
                last = q
            }
        }

        // Three bunks under the overhang, framed in antenna mast, bedding rolled square at the foot
        let (tangent, inward) = frame(camp)
        for k in 0..<3 {
            let base = floorAt(camp + tangent * (Double(k) * 1.1 - 1.1) - inward * 4.2)
            let along = inward
            let side = tangent
            let legs = [(-0.95, -0.38), (0.95, -0.38), (-0.95, 0.38), (0.95, 0.38)]
            for (u, v) in legs {
                let p = base + along * u + side * v
                m.cylinder(rel(p), rel(p + SIMD3(0, 0.45, 0)), radius: 0.02, segments: 6, mast, .metal)
            }
            for v in [-0.38, 0.38] {
                let a = base + along * -0.95 + side * v + SIMD3(0, 0.42, 0)
                let b = base + along * 0.95 + side * v + SIMD3(0, 0.42, 0)
                m.cylinder(rel(a), rel(b), radius: 0.022, segments: 6, mast, .metal)
            }
            m.box(rel(base + SIMD3(0, 0.45, 0)), [1.9, 0.03, 0.76], yawQ(along), fabric * 0.55, .fabric)
            m.box(rel(base + along * 0.75 + SIMD3(0, 0.58, 0)), [0.34, 0.24, 0.7], yawQ(along), fabric * 0.8, .fabric)
        }
        // Table from a hatch cover, a stove, one mug upside down
        let table = floorAt(camp + tangent * 2.6 - inward * 2.4)
        m.box(rel(table + SIMD3(0, 0.72, 0)), [1.0, 0.05, 0.9], yawQ(tangent), paint * 0.8, .metal)
        for (u, v) in [(-0.42, -0.38), (0.42, -0.38), (-0.42, 0.38), (0.42, 0.38)] {
            let p = table + tangent * u + inward * v
            m.cylinder(rel(p), rel(p + SIMD3(0, 0.7, 0)), radius: 0.02, segments: 6, mast, .metal)
        }
        m.box(rel(table + tangent * 0.2 + SIMD3(0, 0.82, 0)), [0.3, 0.16, 0.25], yawQ(tangent), darkMetal, .metal)
        m.cylinder(rel(table - tangent * 0.25 + SIMD3(0, 0.745, 0)), rel(table - tangent * 0.25 + SIMD3(0, 0.84, 0)),
                   radius: 0.04, segments: 10, paint * 1.2, .metal)

        // The tally wall: a flat face of basalt with fourteen rows of strokes, each row closed by
        // one long stroke; the last two in one hand, the fourteenth short
        let tally = site.tallyWall
        let (tt, ti) = frame(tally)
        let face = tally + ti * 0.05
        m.box(rel(face + SIMD3(0, 1.25, 0) - ti * 0.25), [3.4, 2.4, 0.5], yawQ(tt), basalt * 0.95, .basalt)
        for row in 0..<14 {
            let strokes = row == 13 ? 17 : 30
            let y = 2.2 - Double(row) * 0.12
            let neat = row >= 12
            for s in 0..<strokes {
                let jitter = neat ? 0 : (WellNoise.hash(row * 40 + s, 7) - 0.5) * 0.02
                let x = -1.45 + Double(s) * 0.095 + jitter
                let tilt = Float(neat ? 0.05 : (WellNoise.hash(row, s) - 0.5) * 0.3)
                let p = face + tt * x + SIMD3(0, y, 0)
                m.box(rel(p), [0.012, 0.085, 0.01], yawQ(tt) * simd_quatf(angle: tilt, axis: [0, 0, 1]), basalt * 2.6, .basalt)
            }
            let close = face + tt * (-1.45 + Double(strokes - 1) * 0.0475) + SIMD3(0, y - 0.055, 0)
            m.box(rel(close), [Float(Double(strokes) * 0.095), 0.012, 0.01], yawQ(tt), basalt * 2.6, .basalt)
        }

        // Two graves: slabs of basalt levered over, a foil tag on each, and the chewed mast lever
        let graves = site.graves
        let (gt, gi) = frame(graves)
        let amara = floorAt(graves - gt * 0.9), jonah = floorAt(graves + gt * 0.9)
        m.box(rel(amara + SIMD3(0, 0.12, 0)), [0.95, 0.3, 2.0], yawQ(gt), basalt * 1.05, .basalt)
        m.box(rel(jonah + SIMD3(0, 0.15, 0)), [1.15, 0.36, 2.3], yawQ(gt), basalt * 0.98, .basalt)
        m.box(rel(amara + SIMD3(0, 0.28, 0) + gi * 0.4), [0.2, 0.01, 0.12], yawQ(gt), foil, .foil)
        m.box(rel(jonah + SIMD3(0, 0.34, 0) + gi * 0.4), [0.2, 0.01, 0.12], yawQ(gt), foil, .foil)
        let lever = floorAt(graves + gi * 1.6)
        m.cylinder(rel(lever + SIMD3(0, 0.05, 0) - gt * 1.2), rel(lever + SIMD3(0, 0.08, 0) + gt * 1.3),
                   radius: 0.025, segments: 6, mast, .metal)

        // The listening post: the grey recorder case on levelled gravel, a folding stool
        let post = site.listeningPost
        let (pt, _) = frame(post)
        m.box(rel(floorAt(post) + SIMD3(0, 0.02, 0)), [1.2, 0.04, 0.9], yawQ(pt), soil * 1.2, .soil)
        m.box(rel(floorAt(post) + SIMD3(0, 0.2, 0)), [0.5, 0.35, 0.28], yawQ(pt), paint * 0.7, .metal)
        let stool = floorAt(post + pt * 0.8)
        m.box(rel(stool + SIMD3(0, 0.42, 0)), [0.36, 0.04, 0.32], yawQ(pt), fabric * 0.6, .fabric)
        for (u, v) in [(-0.15, -0.13), (0.15, 0.13), (-0.15, 0.13), (0.15, -0.13)] {
            let p = stool + pt * u + SIMD3(0, 0, v)
            m.cylinder(rel(p), rel(p + SIMD3(0, 0.42, 0)), radius: 0.012, segments: 5, mast, .metal)
        }

        // The cable: down the west wall in clips, across the floor under flat stones, to the case
        var cable: [SIMD3<Double>] = []
        for k in 0...24 {
            let depth = Double(k) / 24 * (WellSite.depth - 1)
            let r = WellSite.wallRadius(depth: depth, bearing: .pi) + wallRelief(bearing: .pi, depth: depth, radius: 50) - 0.12
            cable.append(site.point(bearing: .pi, radius: max(r, 0), y: site.rimY - depth))
        }
        let foot = site.cableFoot
        for k in 1...30 {
            let t = Double(k) / 30
            let p = foot + (post - foot) * t
            cable.append([p.x, site.floorY(p.x, p.z) + 0.04, p.z])
        }
        for k in 1..<cable.count {
            m.cylinder(rel(cable[k - 1]), rel(cable[k]), radius: 0.015, segments: 5, darkMetal, .metal, caps: false)
            if k > 25, k % 5 == 0 {
                m.box(rel(cable[k] + SIMD3(0, 0.02, 0)), [0.3, 0.06, 0.25],
                      simd_quatf(angle: Float(k), axis: [0, 1, 0]), basalt, .basalt)
            }
        }

        // The cold wall: a slab twice Kaia's height leaning on the north wall, shelves behind it
        let alcove = site.alcove
        let (at, ai) = frame(alcove)
        let slabBase = floorAt(alcove + ai * 0.2 + at * 1.4)
        let lean = simd_quatf(angle: Float(-0.2), axis: SIMD3<Float>(Float(at.x), 0, Float(at.z)))
        m.box(rel(slabBase + SIMD3(0, 1.75, 0) - ai * 0.45), [2.4, 3.6, 0.55], lean * yawQ(at), basalt * 0.9, .basalt)
        let shelf = floorAt(alcove - ai * 0.9)
        for h in [0.5, 1.0, 1.5] {
            m.box(rel(shelf + SIMD3(0, h, 0)), [0.9, 0.03, 0.4], yawQ(at), foil * 0.7, .foil)
        }
        m.box(rel(shelf + SIMD3(0, 0.62, 0) + at * 0.2), [0.3, 0.2, 0.25], yawQ(at), paint * 0.9, .metal)
        m.box(rel(shelf + SIMD3(0, 0.62, 0) - at * 0.2), [0.3, 0.2, 0.25], yawQ(at), paint * 0.9, .metal)

        // The peg the spare line hangs from
        let peg = site.sparePeg
        let (_, pegIn) = frame(peg)
        m.cylinder(rel(peg + SIMD3(0, 1.4, 0) - pegIn * 0.4), rel(peg + SIMD3(0, 1.45, 0) + pegIn * 0.1),
                   radius: 0.025, segments: 6, mast, .metal)

        m.append(winchMesh(site: site, winch: winch, ground: ground))
        m.append(crewRoverMesh(site: site, at: crewRover, yaw: crewRoverYaw, ground: ground))
        return m
    }

    /// The crew's winch at the east lip: base, drum, motor, control box, and a frame whose arm
    /// reaches out over the drop with two pulleys.
    static func winchMesh(site: WellSite, winch: SIMD3<Double>, ground: (Double, Double) -> Double) -> WellMesh {
        var m = WellMesh()
        func rel(_ p: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>(Float(p.x - site.center.x), Float(p.y - site.rimY), Float(p.z - site.center.y))
        }
        let steel = SIMD3<Float>(0.42, 0.42, 0.44)
        let paint = SIMD3<Float>(0.55, 0.42, 0.18)
        let g = ground(winch.x, winch.z)
        let base = SIMD3(winch.x, g, winch.z)
        m.box(rel(base + SIMD3(0.3, 0.05, 0)), [1.8, 0.1, 1.4], simd_quatf(angle: 0, axis: [0, 1, 0]), steel * 0.7, .metal)
        m.cylinder(rel(base + SIMD3(0.5, 0.45, -0.4)), rel(base + SIMD3(0.5, 0.45, 0.4)), radius: 0.26, segments: 16, paint, .metal)
        m.box(rel(base + SIMD3(0.5, 0.45, 0.62)), [0.4, 0.4, 0.3], simd_quatf(angle: 0, axis: [0, 1, 0]), paint * 0.8, .metal)
        m.box(rel(base + SIMD3(1.05, 0.55, -0.55)), [0.22, 0.32, 0.16], simd_quatf(angle: 0, axis: [0, 1, 0]), steel * 0.5, .metal)
        let lip = site.lipPoint
        let armY = site.rimY + WellSite.armHeight
        for z in [-0.42, 0.42] {
            let post = SIMD3(winch.x - 0.1, g, winch.z + z)
            m.cylinder(rel(post), rel([post.x, armY, post.z]), radius: 0.06, segments: 8, steel, .metal)
            m.cylinder(rel([post.x + 0.9, armY, post.z]), rel([lip.x - WellSite.armReach - 0.15, armY, post.z]),
                       radius: 0.055, segments: 8, steel, .metal)
            m.cylinder(rel(post + SIMD3(0.9, 0, 0)), rel([post.x + 0.9, armY, post.z]), radius: 0.05, segments: 8, steel, .metal)
            // Strut from the post's foot to under the arm's end
            m.cylinder(rel(post + SIMD3(0, 0.3, 0)), rel([lip.x - WellSite.armReach * 0.55, armY - 0.05, post.z]),
                       radius: 0.04, segments: 6, steel, .metal)
        }
        for p in [site.descentPulley, site.hoistPulley] {
            m.cylinder(rel(p + SIMD3(0, 0, -0.04)), rel(p + SIMD3(0, 0, 0.04)), radius: 0.13, segments: 16, steel * 1.2, .metal)
        }
        return m
    }

    /// The crew's rover: an older, boxier programme vehicle, parked square to the edge.
    static func crewRoverMesh(site: WellSite, at p: SIMD3<Double>, yaw: Double, ground: (Double, Double) -> Double) -> WellMesh {
        var m = WellMesh()
        let q = simd_quatd(angle: yaw, axis: [0, 1, 0])
        let qf = simd_quatf(angle: Float(yaw), axis: [0, 1, 0])
        let g = ground(p.x, p.z)
        func w(_ local: SIMD3<Double>) -> SIMD3<Float> {
            let world = SIMD3(p.x, g, p.z) + q.act(local)
            return SIMD3<Float>(Float(world.x - site.center.x), Float(world.y - site.rimY), Float(world.z - site.center.y))
        }
        let white = SIMD3<Float>(0.52, 0.52, 0.50)
        let dark = SIMD3<Float>(0.07, 0.07, 0.08)
        let dust = SIMD3<Float>(0.20, 0.18, 0.15)
        m.box(w([0, 0.62, 0]), [1.7, 0.22, 2.9], qf, white, .metal)
        m.box(w([0, 0.95, 1.15]), [1.6, 0.45, 0.5], qf, white * 0.9, .metal)
        for x in [-0.4, 0.4] {
            m.box(w([x, 0.82, 0.1]), [0.5, 0.12, 0.5], qf, dust, .fabric)
            m.box(w([x, 1.1, 0.33]), [0.5, 0.5, 0.08], qf, dust, .fabric)
        }
        // Console with the radio and its little screen
        m.box(w([0, 1.0, -0.75]), [0.9, 0.42, 0.3], qf, white * 0.8, .metal)
        m.box(w([0.25, 1.12, -0.6]), [0.3, 0.2, 0.06], qf, dark, .metal)
        // Wheels: wire-mesh grey drums
        for (x, z) in [(-0.95, -1.05), (0.95, -1.05), (-0.95, 1.05), (0.95, 1.05)] {
            m.cylinder(w([x - 0.12, 0.42, z]), w([x + 0.12, 0.42, z]), radius: 0.42, segments: 18, white * 0.6, .metal)
        }
        // Whip antenna and a small dish
        m.cylinder(w([-0.7, 0.75, 1.3]), w([-0.7, 2.6, 1.3]), radius: 0.012, segments: 5, white, .metal)
        m.cylinder(w([0.65, 1.2, 1.25]), w([0.65, 1.62, 1.25]), radius: 0.02, segments: 6, white, .metal)
        m.cylinder(w([0.65, 1.62, 1.25]), w([0.65, 1.7, 1.15]), radius: 0.28, segments: 16, white * 1.1, .metal)
        return m
    }

    // MARK: Pieces drawn many times

    /// A fuel pack: twin cylinders strapped in a pair, fittings capped. Base at y = 0, 0.62 m tall.
    public static func pack() -> WellMesh {
        var m = WellMesh()
        let body = SIMD3<Float>(0.60, 0.60, 0.57)
        let strap = SIMD3<Float>(0.15, 0.14, 0.12)
        let brass = SIMD3<Float>(0.6, 0.48, 0.22)
        for x: Float in [-0.11, 0.11] {
            m.cylinder([x, 0, 0], [x, 0.56, 0], radius: 0.105, segments: 16, body, .metal)
            m.cylinder([x, 0.56, 0], [x, 0.62, 0], radius: 0.03, segments: 8, brass, .metal)
        }
        for y: Float in [0.15, 0.42] {
            m.box([0, y, 0], [0.46, 0.05, 0.23], simd_quatf(angle: 0, axis: [0, 1, 0]), strap, .fabric)
        }
        // Gauge on the neck: a small green-faced dial
        m.box([0, 0.5, 0.11], [0.08, 0.08, 0.02], simd_quatf(angle: 0, axis: [0, 1, 0]), [0.1, 0.35, 0.12], .glow)
        return m
    }

    /// Unit cylinder along +y from 0 to 1, radius 1 (lines, struts).
    public static func unitCylinder(segments: Int = 8) -> WellMesh {
        var m = WellMesh()
        m.cylinder([0, 0, 0], [0, 1, 0], radius: 1, segments: segments, [1, 1, 1], .line, caps: false)
        return m
    }

    /// Unit box centred on the origin.
    public static func unitBox() -> WellMesh {
        var m = WellMesh()
        m.box([0, 0, 0], [1, 1, 1], simd_quatf(angle: 0, axis: [0, 1, 0]), [1, 1, 1], .metal)
        return m
    }

    /// A coil of line, flat on the ground or hanging on its peg (axis +z), radius 0.25.
    public static func coil() -> WellMesh {
        var m = WellMesh()
        let color = SIMD3<Float>(0.62, 0.55, 0.30)
        for turn in 0..<4 {
            var last: SIMD3<Float>?
            let r = 0.25 - Float(turn) * 0.012
            for s in 0...20 {
                let a = Float(s) / 20 * 2 * .pi
                let p = SIMD3<Float>(cos(a) * r, sin(a) * r, Float(turn) * 0.02)
                if let l = last { m.cylinder(l, p, radius: 0.011, segments: 5, color, .line, caps: false) }
                last = p
            }
        }
        return m
    }
}

@inline(__always) func wellSmoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}
