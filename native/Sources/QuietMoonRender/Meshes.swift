// Small procedural meshes for the lander placeholder and mission markers.

import Foundation
import Metal
import simd

public struct SimpleMesh {
    public let positions: MTLBuffer
    public let normals: MTLBuffer
    public let indices: MTLBuffer
    public let indexCount: Int

    init(device: MTLDevice, positions p: [SIMD3<Float>], normals n: [SIMD3<Float>], indices i: [UInt32]) {
        // packed_float3 on the GPU: write 3 floats per vertex
        let pf = p.flatMap { [$0.x, $0.y, $0.z] }
        let nf = n.flatMap { [$0.x, $0.y, $0.z] }
        positions = device.makeBuffer(bytes: pf, length: pf.count * 4, options: .storageModeShared)!
        normals = device.makeBuffer(bytes: nf, length: nf.count * 4, options: .storageModeShared)!
        indices = device.makeBuffer(bytes: i, length: i.count * 4, options: .storageModeShared)!
        indexCount = i.count
    }

    /// From flat xyz arrays (already packed).
    init(device: MTLDevice, packedPositions pf: [Float], packedNormals nf: [Float], indices i: [UInt32]) {
        positions = device.makeBuffer(bytes: pf, length: pf.count * 4, options: .storageModeShared)!
        normals = device.makeBuffer(bytes: nf, length: nf.count * 4, options: .storageModeShared)!
        indices = device.makeBuffer(bytes: i, length: i.count * 4, options: .storageModeShared)!
        indexCount = i.count
    }

    /// Unit cube centered at the origin (half extent 0.5), flat normals.
    static func box(device: MTLDevice) -> SimpleMesh {
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], idx: [UInt32] = []
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            ([1, 0, 0], [0, 1, 0], [0, 0, 1]), ([-1, 0, 0], [0, 1, 0], [0, 0, -1]),
            ([0, 1, 0], [0, 0, 1], [1, 0, 0]), ([0, -1, 0], [0, 0, -1], [1, 0, 0]),
            ([0, 0, 1], [1, 0, 0], [0, 1, 0]), ([0, 0, -1], [-1, 0, 0], [0, 1, 0]),
        ]
        for (normal, u, v) in faces {
            let base = UInt32(p.count)
            for (su, sv) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                p.append(normal * 0.5 + u * (su * 0.5) + v * (sv * 0.5))
                n.append(normal)
            }
            // Winding chosen so faces are front-facing from outside (culling is off anyway)
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return SimpleMesh(device: device, positions: p, normals: n, indices: idx)
    }

    /// Open cylinder along +Y from 0 to 1, radius 1 at the bottom and `topRadius` at the top.
    static func cylinder(device: MTLDevice, segments: Int = 16, topRadius: Float = 1) -> SimpleMesh {
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], idx: [UInt32] = []
        for i in 0...segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            let d = SIMD3<Float>(cos(a), 0, sin(a))
            p.append(d); n.append(d)
            p.append(d * topRadius + [0, 1, 0]); n.append(d)
        }
        for i in 0..<segments {
            let b = UInt32(i * 2)
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        return SimpleMesh(device: device, positions: p, normals: n, indices: idx)
    }

    /// Flat ring in the XZ plane following the terrain: heights from `height(x, z)` (local offsets).
    static func groundRing(device: MTLDevice, inner: Float, outer: Float, segments: Int = 96,
                           height: (Float, Float) -> Float) -> SimpleMesh {
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], idx: [UInt32] = []
        for i in 0...segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            for r in [inner, outer] {
                let x = cos(a) * r, z = sin(a) * r
                p.append([x, height(x, z) + 0.08, z]); n.append([0, 1, 0])
            }
        }
        for i in 0..<segments {
            let b = UInt32(i * 2)
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        return SimpleMesh(device: device, positions: p, normals: n, indices: idx)
    }
}
