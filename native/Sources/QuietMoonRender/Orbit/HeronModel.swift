// Heron, the orbiter of The Long Quiet, built from simple solids after the
// story's design sheet (long-quiet/illustrations/sheets/heron.jpg): a white
// pressure hull with a docking collar forward, a gold-foil service section, an
// engine bell aft, two radiator panels and a dish on a truss.
//
// Model space: +Z is forward, out through the docking collar, and the origin is
// the collar's face, so the hull lies along −Z. +Y is "up" (the dish side).
// Metres.

import Metal
import simd

/// A second craft in the orbit scene: Heron, drawn by `OrbitRenderer`.
public struct OrbitCompanion {
    /// The docking collar's face, inertial metres.
    public var position: SIMD3<Double>
    /// Unit forward axis (out through the collar), inertial.
    public var forward: SIMD3<Double>
    /// A direction for the model's +Y (the dish side); made perpendicular to `forward`.
    public var up: SIMD3<Double>
    /// Main engine lit.
    public var burning = false

    public init(position: SIMD3<Double>, forward: SIMD3<Double>, up: SIMD3<Double>, burning: Bool = false) {
        self.position = position
        self.forward = forward
        self.up = up
        self.burning = burning
    }

    /// Model to inertial rotation.
    public var orientation: simd_quatd {
        let z = simd_normalize(forward)
        var y = up - simd_dot(up, z) * z
        if simd_length_squared(y) < 1e-12 {
            y = abs(z.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
            y -= simd_dot(y, z) * z
        }
        y = simd_normalize(y)
        let x = simd_cross(y, z)
        return simd_quatd(simd_double3x3(columns: (x, y, z)))
    }
}

struct HeronPart {
    let mesh: SimpleMesh
    let uvs: MTLBuffer
    let color: SIMD4<Float>
    /// Metal, roughness, crinkle (as the LM parts).
    let finish: SIMD3<Float>
}

enum HeronModel {
    /// Where the engine bell ends (model space), for the exhaust.
    static let nozzleZ: Float = -9.6
    static let nozzleRadius: Float = 0.95

    static func build(device: MTLDevice) -> [HeronPart] {
        let white = SIMD4<Float>(0.62, 0.62, 0.6, 1)
        let metal = SIMD4<Float>(0.42, 0.42, 0.42, 1)
        let gold = SIMD4<Float>(0.6, 0.38, 0.09, 1)
        let bronze = SIMD4<Float>(0.24, 0.15, 0.1, 1)
        let dark = SIMD4<Float>(0.07, 0.07, 0.07, 1)
        var parts: [HeronPart] = []
        func add(_ geometry: (p: [SIMD3<Float>], n: [SIMD3<Float>], i: [UInt32]), _ color: SIMD4<Float>, _ finish: SIMD3<Float>) {
            let mesh = SimpleMesh(device: device, positions: geometry.p, normals: geometry.n, indices: geometry.i)
            let zeros = [Float](repeating: 0, count: geometry.p.count * 2)
            let uvs = device.makeBuffer(bytes: zeros, length: max(8, zeros.count * 4), options: .storageModeShared)!
            parts.append(HeronPart(mesh: mesh, uvs: uvs, color: color, finish: finish))
        }
        // Docking collar and the tunnel behind it.
        add(lathe([(0.72, 0), (0.78, -0.05), (0.78, -0.3), (0.62, -0.35)]), metal, [0.7, 0.35, 0])
        // Forward bulkhead: a shallow cone up to the hull.
        add(lathe([(0.62, -0.35), (1.1, -0.55), (1.7, -0.95), (1.9, -1.25)]), white, [0.05, 0.55, 0])
        // Pressure hull, with two raised bands.
        add(lathe([(1.9, -1.25), (1.9, -2.4), (1.95, -2.45), (1.95, -2.6), (1.9, -2.65), (1.9, -4.6),
                   (1.95, -4.65), (1.95, -4.8), (1.9, -4.85), (1.9, -5.6)]), white, [0.05, 0.55, 0])
        // Service section in thermal foil.
        add(lathe([(1.9, -5.6), (1.97, -5.65), (1.97, -7.7), (1.9, -7.75)]), gold, [0.32, 0.38, 0.5])
        // Aft skirt.
        add(lathe([(1.9, -7.75), (1.4, -8.0), (0.7, -8.15)]), dark, [0.2, 0.5, 0.1])
        // Engine bell.
        add(lathe([(0.35, -8.15), (0.42, -8.3), (0.6, -8.8), (0.82, -9.25), (Self.nozzleRadius, -9.6)]), bronze, [0.6, 0.45, 0])
        // Radiator panels above and below the service section.
        add(box(centre: [0, 2.9, -6.6], half: [0.8, 1.0, 0.03]), white, [0.1, 0.6, 0])
        add(box(centre: [0, -2.9, -6.6], half: [0.8, 1.0, 0.03]), white, [0.1, 0.6, 0])
        add(box(centre: [0, 2.0, -6.6], half: [0.05, 0.1, 0.05]), metal, [0.6, 0.4, 0])
        add(box(centre: [0, -2.0, -6.6], half: [0.05, 0.1, 0.05]), metal, [0.6, 0.4, 0])
        // Dish on a truss, off the top of the service section.
        add(box(centre: [1.2, 2.3, -5.9], half: [0.05, 0.45, 0.05]), metal, [0.6, 0.4, 0])
        add(dish(centre: [1.2, 2.85, -5.9], radius: 0.6, depth: 0.16), white, [0.05, 0.5, 0])
        // Windows: two dark panes on the hull's side.
        add(box(centre: [1.9, 0.35, -3.3], half: [0.02, 0.3, 0.32]), dark, [0.0, 0.08, 0])
        add(box(centre: [1.9, 0.35, -4.1], half: [0.02, 0.3, 0.32]), dark, [0.0, 0.08, 0])
        return parts
    }

    /// Surface of revolution about Z through the profile (radius, z), smooth normals per ring.
    static func lathe(_ profile: [(Float, Float)], segments: Int = 40) -> (p: [SIMD3<Float>], n: [SIMD3<Float>], i: [UInt32]) {
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], idx: [UInt32] = []
        let rings = profile.count
        for k in 0..<rings {
            let (r, z) = profile[k]
            // Profile tangent from neighbours; the outward normal is perpendicular to it.
            let prev = profile[max(0, k - 1)], next = profile[min(rings - 1, k + 1)]
            let dr = next.0 - prev.0, dz = next.1 - prev.1
            var nr = -dz, nz = dr
            if nr < 0 { nr = -nr; nz = -nz }
            let len = max(1e-6, (nr * nr + nz * nz).squareRoot())
            nr /= len
            nz /= len
            for s in 0...segments {
                let a = Float(s) / Float(segments) * 2 * .pi
                p.append([r * cos(a), r * sin(a), z])
                n.append([nr * cos(a), nr * sin(a), nz])
            }
        }
        let stride = UInt32(segments + 1)
        for k in 0..<(rings - 1) {
            for s in 0..<segments {
                let a = UInt32(k) * stride + UInt32(s)
                let b = a + stride
                idx += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        return (p, n, idx)
    }

    static func box(centre c: SIMD3<Float>, half h: SIMD3<Float>) -> (p: [SIMD3<Float>], n: [SIMD3<Float>], i: [UInt32]) {
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], idx: [UInt32] = []
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            ([1, 0, 0], [0, 1, 0], [0, 0, 1]), ([-1, 0, 0], [0, 0, 1], [0, 1, 0]),
            ([0, 1, 0], [0, 0, 1], [1, 0, 0]), ([0, -1, 0], [1, 0, 0], [0, 0, 1]),
            ([0, 0, 1], [1, 0, 0], [0, 1, 0]), ([0, 0, -1], [0, 1, 0], [1, 0, 0]),
        ]
        for (normal, u, v) in faces {
            let base = UInt32(p.count)
            for (su, sv) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                p.append(c + (normal + u * su + v * sv) * h)
                n.append(normal)
            }
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return (p, n, idx)
    }

    /// A shallow dish facing +Y.
    static func dish(centre c: SIMD3<Float>, radius: Float, depth: Float) -> (p: [SIMD3<Float>], n: [SIMD3<Float>], i: [UInt32]) {
        var profile: [(Float, Float)] = []
        for k in 0...6 {
            let r = radius * Float(k) / 6
            profile.append((r, depth * (r / radius) * (r / radius)))
        }
        let shape = lathe(profile, segments: 24)
        // Lathe runs along Z; turn it to open along +Y and move it into place.
        let p = shape.p.map { SIMD3<Float>($0.x, $0.z, -$0.y) + c }
        let n = shape.n.map { SIMD3<Float>($0.x, $0.z, -$0.y) }
        return (p, n, shape.i)
    }
}
