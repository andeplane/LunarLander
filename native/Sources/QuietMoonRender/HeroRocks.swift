// Near-camera rock refinement (the web's "hero" meshes, rockPrototypes.ts
// ROCK_DETAIL_LADDER / ladderIndexForPixels): chunk meshes use a coarse tier
// per rock size, so a 1 m rock a few metres away would be a lumpy 300-triangle
// blob. Every frame the rocks of the chunks near the camera are regrouped by
// the finest ladder detail whose segments still cover `pixelsPerSegment`
// screen pixels, and drawn from one instance buffer; those chunks then skip
// their own coarse rock draws.

import Foundation
import Metal
import simd
import QuietMoonCore

final class HeroRocks {
    struct Batch {
        let detail: Int
        let shape: Int
        let start: Int
        let count: Int
    }

    /// Web: 10 CSS pixels; measured here in drawable pixels, so finer on Retina.
    var pixelsPerSegment = 10.0
    /// Chunks whose nearest point is within this distance (m) get refined.
    var radius = 220.0

    private(set) var chunks: Set<GridKey> = []
    private(set) var batches: [Batch] = []
    private(set) var buffer: MTLBuffer?
    /// Rock positions in `buffer` are relative to this point.
    private(set) var origin = SIMD3<Double>.zero
    /// Bumps on every regroup (the contact shadow map draws these very meshes).
    private(set) var revision = 0
    /// The boulders that matter most on screen, as spheres for contact occlusion (ContactShading.swift).
    private(set) var occluders: [RockOccluder] = []
    private let device: MTLDevice
    private var lastEye = SIMD3<Double>(repeating: .infinity)
    private var lastFocal = 0.0
    private var lastRevision = -1

    init(device: MTLDevice) { self.device = device }

    func update(camera: Camera, viewportHeight: Double, terrain: TerrainStreamer, library: RockLibrary) {
        let focal = viewportHeight / (2 * tan(camera.fovYRadians / 2))
        // Detail choices only change once the camera has moved a little: skip the regroup otherwise
        if simd_distance(camera.position, lastEye) < 0.25, abs(focal / max(lastFocal, 1) - 1) < 0.02,
           terrain.revision == lastRevision { return }
        lastEye = camera.position
        lastFocal = focal
        lastRevision = terrain.revision
        let cw = terrain.config.chunkWidth, cd = terrain.config.chunkDepth
        let eye = camera.position
        let ladder = library.ladder
        var groups: [Int: [RockInstanceGPU]] = [:]
        var near: Set<GridKey> = []
        var candidates: [(score: Double, rock: RockOccluder)] = []
        for chunk in terrain.chunks.values {
            guard let instances = chunk.rocks, chunk.rockCount > 0 else { continue }
            let center = SIMD3<Double>(Double(chunk.key.x) * cw, 0, Double(chunk.key.z) * cd)
            let dx = max(0, abs(eye.x - center.x) - cw / 2), dz = max(0, abs(eye.z - center.z) - cd / 2)
            if dx * dx + dz * dz > radius * radius { continue }
            near.insert(chunk.key)
            let rocks = instances.contents().bindMemory(to: RockInstanceGPU.self, capacity: chunk.rockCount)
            for group in chunk.rockGroups {
                let base = ladder.firstIndex(of: rockTiers[group.tier].detail) ?? 0
                for i in group.start..<(group.start + group.count) {
                    var rock = rocks[i]
                    let c = rock.model.columns
                    let world = center + SIMD3<Double>(Double(c.3.x), Double(c.3.y), Double(c.3.z))
                    let diameter = Double(max(simd_length(SIMD3(c.0.x, c.0.y, c.0.z)), simd_length(SIMD3(c.2.x, c.2.y, c.2.z))))
                    let distance = simd_distance(world, eye)
                    let pixels = diameter * focal / max(distance, 0.001)
                    if distance < RockOccluder.range + diameter {
                        candidates.append((diameter / max(distance, 0.5 * diameter),
                                           RockOccluder(world: world, model: rock.model, sink: rock.color.w, shape: group.shape)))
                    }
                    var index = base
                    while index + 1 < ladder.count && Double(ladder[index + 1] + 1) * pixelsPerSegment <= pixels { index += 1 }
                    let rel = world - eye
                    rock.model.columns.3 = SIMD4(Float(rel.x), Float(rel.y), Float(rel.z), 1)
                    groups[ladder[index] * 1024 + group.shape, default: []].append(rock)
                }
            }
        }
        chunks = near
        origin = eye
        revision += 1
        // The largest on screen first; the shader takes a fixed number
        candidates.sort { $0.score > $1.score }
        occluders = candidates.prefix(RockOccluder.limit).map(\.rock)
        var all: [RockInstanceGPU] = []
        var newBatches: [Batch] = []
        for key in groups.keys.sorted() {
            let list = groups[key]!
            newBatches.append(Batch(detail: key / 1024, shape: key % 1024, start: all.count, count: list.count))
            all += list
        }
        batches = newBatches
        // A fresh buffer per frame: frames still in flight keep reading the old one
        buffer = all.isEmpty ? nil : all.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    /// Depth-only draw of the refined rocks into a shadow map; the rock shadow pipeline and the
    /// library's position buffer must be bound.
    func drawShadow(enc: MTLRenderCommandEncoder, camera: SIMD3<Double>, library: RockLibrary) {
        guard let buffer, !batches.isEmpty else { return }
        var draw = DrawUniforms(model: simd_float4x4(translation: (origin - camera).float3), color: .zero, emissive: .zero,
                                flags: .zero)
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
        for batch in batches {
            guard let mesh = library.entry(detail: batch.detail, shape: batch.shape) else { continue }
            enc.setVertexBufferOffset(mesh.vertexOffset, index: 0)
            enc.setVertexBuffer(buffer, offset: batch.start * MemoryLayout<RockInstanceGPU>.stride, index: 5)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: library.indices, indexBufferOffset: mesh.indexOffset,
                                      instanceCount: batch.count)
        }
    }

    /// Draws the refined rocks; the rock pipeline and library buffers must be bound.
    func draw(enc: MTLRenderCommandEncoder, camera: SIMD3<Double>, library: RockLibrary) -> (calls: Int, triangles: Int) {
        guard let buffer, !batches.isEmpty else { return (0, 0) }
        var draw = DrawUniforms(model: simd_float4x4(translation: (origin - camera).float3), color: .zero, emissive: .zero,
                                flags: [1, 0, 0, 0])
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
        var calls = 0, triangles = 0
        for batch in batches {
            guard let mesh = library.entry(detail: batch.detail, shape: batch.shape) else { continue }
            enc.setVertexBufferOffset(mesh.vertexOffset, index: 0)
            enc.setVertexBufferOffset(mesh.vertexOffset, index: 1)
            enc.setVertexBuffer(buffer, offset: batch.start * MemoryLayout<RockInstanceGPU>.stride, index: 5)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: library.indices, indexBufferOffset: mesh.indexOffset,
                                      instanceCount: batch.count)
            calls += 1
            triangles += mesh.indexCount / 3 * batch.count
        }
        return (calls, triangles)
    }
}
