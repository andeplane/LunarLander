// The renderer as the rover's rock source (RoverRockSource in QuietMoonCore).
//
// The rover collides with exactly what is drawn: placements are read back
// from the chunks' instance buffers (the same RockInstanceGPU matrices the
// chunk draws and HeroRocks use, in whatever LOD each chunk currently has),
// and the collision shape of a prototype is fitted to its baked mesh in the
// rock library. With rocks switched off, or no library, nothing is solid.

import Foundation
import Metal
import QuietMoonCore
import simd

extension Renderer: RoverRockSource {
    public var rockRevision: Int { drawRocks && rockLibrary != nil ? terrain.revision + 1 : 0 }

    public func rockPlacements(x: Double, z: Double, reach: Double) -> [RoverRockPlacement] {
        guard drawRocks, rockLibrary != nil else { return [] }
        return terrain.rockPlacements(x: x, z: z, reach: reach)
    }

    public func rockShape(_ shape: Int) -> RockShapeMesh? { rockLibrary?.collisionMesh(shape: shape) }
}

extension TerrainStreamer {
    /// Every rock instance of the loaded chunks within `reach` metres (horizontally) of (x, z).
    func rockPlacements(x: Double, z: Double, reach: Double) -> [RoverRockPlacement] {
        let cw = config.chunkWidth, cd = config.chunkDepth
        var out: [RoverRockPlacement] = []
        for gx in Int(jsRound((x - reach) / cw))...Int(jsRound((x + reach) / cw)) {
            for gz in Int(jsRound((z - reach) / cd))...Int(jsRound((z + reach) / cd)) {
                guard let chunk = chunks[GridKey(x: gx, z: gz)], let instances = chunk.rocks, chunk.rockCount > 0 else { continue }
                let center = SIMD3<Double>(Double(gx) * cw, 0, Double(gz) * cd)
                let rocks = instances.contents().bindMemory(to: RockInstanceGPU.self, capacity: chunk.rockCount)
                for group in chunk.rockGroups {
                    for i in group.start..<(group.start + group.count) {
                        let c = rocks[i].model.columns
                        let origin = center + SIMD3<Double>(Double(c.3.x), Double(c.3.y), Double(c.3.z))
                        let dx = origin.x - x, dz = origin.z - z
                        if dx * dx + dz * dz > reach * reach { continue }
                        func axis(_ v: SIMD4<Float>) -> SIMD3<Double> { SIMD3(Double(v.x), Double(v.y), Double(v.z)) }
                        out.append(RoverRockPlacement(origin: origin, basis: simd_double3x3(columns: (axis(c.0), axis(c.1), axis(c.2))),
                                                      shape: group.shape))
                    }
                }
            }
        }
        return out
    }
}

extension RockLibrary {
    /// Detail whose triangles give the collision faces, and the finer one they are fitted to.
    /// The near-camera meshes only add small relief on top of these.
    static let collisionFaceDetail = 7, collisionFitDetail = 15

    /// The prototype's mesh for collision, read back from the shared buffers.
    func collisionMesh(shape: Int) -> RockShapeMesh? {
        guard let faces = ladder.last(where: { $0 <= Self.collisionFaceDetail }) ?? ladder.first,
              let fit = ladder.last(where: { $0 <= Self.collisionFitDetail }),
              let coarse = mesh(detail: faces, shape: shape) else { return nil }
        let fine = fit == faces ? nil : mesh(detail: fit, shape: shape)
        return RockShapeMesh(positions: coarse.positions, indices: coarse.indices, finePositions: fine?.positions ?? [])
    }

    private func mesh(detail: Int, shape: Int) -> (positions: [SIMD3<Float>], indices: [UInt32])? {
        guard let entry = entry(detail: detail, shape: shape), entry.indexCount > 0 else { return nil }
        let index = (indices.contents() + entry.indexOffset).bindMemory(to: UInt32.self, capacity: entry.indexCount)
        let list = Array(UnsafeBufferPointer(start: index, count: entry.indexCount))
        // Indices are relative to the entry's first vertex
        let count = Int(list.max() ?? 0) + 1
        guard entry.vertexOffset + count * 12 <= positions.length else { return nil }
        let floats = (positions.contents() + entry.vertexOffset).bindMemory(to: Float.self, capacity: count * 3)
        let points = (0..<count).map { SIMD3(floats[$0 * 3], floats[$0 * 3 + 1], floats[$0 * 3 + 2]) }
        return (points, list)
    }
}
