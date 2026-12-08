// Cascaded sun shadow maps (port of src/rendering/SunShadows.ts, simplified).
//
// Three terrain cascades anchored in world space (40 m, 280 m, 1960 m half
// extents at low altitude, growing with altitude). A cascade is re-rendered
// only when the camera has moved 30 % of its half extent or the terrain
// meshes changed, and at most one cascade per frame. Curvature is applied
// around each cascade's own centre so the map stays valid while the camera
// moves. A small "moving" map around the lander carries its own shadow.

import Foundation
import Metal
import simd
import QuietMoonCore

struct ShadowFrame {
    var m0: simd_float4x4, m1: simd_float4x4, m2: simd_float4x4, m3: simd_float4x4
    var w0: SIMD4<Float>, w1: SIMD4<Float>, w2: SIMD4<Float>, w3: SIMD4<Float>
    var texel: SIMD4<Float>
}

extension ShadowFrame {
    /// The same shadow maps sampled from a camera `offset` away (all matrices take
    /// camera-relative positions).
    func shifted(by offset: SIMD3<Float>) -> ShadowFrame {
        if offset == .zero { return self }
        let t = simd_float4x4(translation: offset)
        var f = self
        f.m0 = m0 * t; f.m1 = m1 * t; f.m2 = m2 * t; f.m3 = m3 * t
        let shift = SIMD4<Float>(offset.x, offset.z, 0, 0)
        f.w0 = w0 - shift; f.w1 = w1 - shift; f.w2 = w2 - shift
        return f
    }
}

struct ShadowPassUniforms {
    var lightViewProj: simd_float4x4
    var warp: SIMD4<Float>
}

final class SunShadows {
    let mapSize = 4096  // web: 2048; sharper rock and pebble shadows on the Mac
    let movingMapSize = 2048
    let baseHalfExtent = 40.0
    let cascadeRatio = 7.0
    let maxHalfExtent = 4000.0
    let relief: [Double] = [20, 80, 300]
    let refreshFrames = [20, 45, 90]
    let lightDistance = 6000.0
    let movingHalfExtent = 12.0

    private struct Cascade {
        var rendered = false
        var center = SIMD3<Double>(repeating: 0)   // world
        var halfExtent = 0.0
        var revision = -1
        var framesSince = 0
        var sun = SIMD3<Double>(repeating: 0)
    }

    private var cascades = [Cascade](repeating: Cascade(), count: 3)
    let maps: [MTLTexture]
    let movingMap: MTLTexture
    private let pipeline: MTLRenderPipelineState
    private let rockPipeline: MTLRenderPipelineState
    var rockLibrary: RockLibrary?
    var pebbles: PebbleRenderer?
    private let pebblePipeline: MTLRenderPipelineState
    private var pebbleRevision = -1
    /// Cascades that also draw rocks (the far one leaves them out, as in the web game).
    let rockCascades = 2
    private let depthState: MTLDepthStencilState
    let compareSampler: MTLSamplerState
    private(set) var movingActive = false
    private var movingCenter = SIMD3<Double>(repeating: 0)

    init(device: MTLDevice, library: MTLLibrary) throws {
        func depthTexture(_ size: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)!
        }
        maps = (0..<3).map { _ in depthTexture(4096) }
        movingMap = depthTexture(2048)
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = library.makeFunction(name: "shadow_vertex")
        pd.fragmentFunction = nil
        pd.depthAttachmentPixelFormat = .depth32Float
        pipeline = try device.makeRenderPipelineState(descriptor: pd)
        pd.vertexFunction = library.makeFunction(name: "rock_shadow_vertex")
        rockPipeline = try device.makeRenderPipelineState(descriptor: pd)
        pd.vertexFunction = library.makeFunction(name: "pebble_shadow_vertex")
        pebblePipeline = try device.makeRenderPipelineState(descriptor: pd)
        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .lessEqual
        dd.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: dd)!
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear
        sd.compareFunction = .lessEqual
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        compareSampler = device.makeSamplerState(descriptor: sd)!
    }

    func halfExtents(altitude: Double) -> [Double] {
        let steps = min(4, max(0, Int(ceil(log2(max(altitude, 1) / 30)))))
        let near = baseHalfExtent * pow(2, Double(steps))
        return [min(near, maxHalfExtent), min(near * cascadeRatio, maxHalfExtent), min(near * cascadeRatio * cascadeRatio, maxHalfExtent)]
    }

    /// Light view-projection in camera-relative space plus the texture-space matrix.
    private func matrices(centerRel: SIMD3<Double>, sun: SIMD3<Double>, halfExtent h: Double, depthRange: Double)
        -> (clip: simd_float4x4, texture: simd_float4x4) {
        let eye = centerRel + sun * lightDistance
        let f = -sun
        let upHint: SIMD3<Double> = abs(f.y) > 0.99 ? [1, 0, 0] : [0, 1, 0]
        let r = simd_normalize(simd_cross(f, upHint))
        let u = simd_cross(r, f)
        // View: rows r, u, f (depth positive along f)
        let view = simd_double4x4(rows: [
            SIMD4(r.x, r.y, r.z, -simd_dot(r, eye)),
            SIMD4(u.x, u.y, u.z, -simd_dot(u, eye)),
            SIMD4(f.x, f.y, f.z, -simd_dot(f, eye)),
            SIMD4(0, 0, 0, 1),
        ])
        let near = lightDistance - depthRange, far = lightDistance + depthRange
        let proj = simd_double4x4(rows: [
            SIMD4(1 / h, 0, 0, 0),
            SIMD4(0, 1 / h, 0, 0),
            SIMD4(0, 0, 1 / (far - near), -near / (far - near)),
            SIMD4(0, 0, 0, 1),
        ])
        let clip = proj * view
        let bias = simd_double4x4(rows: [
            SIMD4(0.5, 0, 0, 0.5),
            SIMD4(0, -0.5, 0, 0.5),
            SIMD4(0, 0, 1, 0),
            SIMD4(0, 0, 0, 1),
        ])
        return (Self.float(clip), Self.float(bias * clip))
    }

    private static func float(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    /// Renders whatever cascades need it and returns the uniforms for this frame.
    func update(cmd: MTLCommandBuffer, cameraPosition cam: SIMD3<Double>, groundHeight: Double, sun: SIMD3<Double>,
                planetRadius: Double, terrain: TerrainStreamer,
                lander: (SIMD3<Double>, [(SimpleMesh, simd_float4x4)])?) -> ShadowFrame {
        let extents = halfExtents(altitude: cam.y - groundHeight)
        let focus = SIMD3<Double>(cam.x, groundHeight, cam.z)
        let invTwoR = 1 / (2 * planetRadius)

        // Pick the most urgent cascade (nearest first) and re-render it.
        var chosen: Int?
        for i in 0..<3 {
            cascades[i].framesSince += 1
            let c = cascades[i]
            let moved = simd_length(SIMD2(focus.x - c.center.x, focus.z - c.center.z))
            let stale = !c.rendered || abs(c.halfExtent - extents[i]) > 1e-6 || moved > 0.3 * c.halfExtent
                || simd_length(c.sun - sun) > 0.003
                || (c.revision != terrain.revision && c.framesSince >= refreshFrames[i])
            if stale { chosen = i; break }
        }
        // Moving pebbles refresh the near cascade, but never ahead of a cascade that is stale
        // (at most every 3rd frame: the stones move a few centimetres per frame at most)
        if chosen == nil, let pebbles, pebbles.shadowRevision != pebbleRevision, cascades[0].framesSince >= 3 { chosen = 0 }
        if let i = chosen, sun.y > 0.01 {
            cascades[i].center = focus
            cascades[i].halfExtent = extents[i]
            cascades[i].revision = terrain.revision
            cascades[i].framesSince = 0
            cascades[i].sun = sun
            let h = extents[i]
            let depthRange = relief[i] + h * 1.5 + h * h * invTwoR
            let centerRel = focus - cam
            let m = matrices(centerRel: centerRel, sun: sun, halfExtent: h, depthRange: depthRange)
            var pass = ShadowPassUniforms(lightViewProj: m.clip, warp: [Float(centerRel.x), Float(centerRel.z), Float(invTwoR), 0])
            encodePass(cmd: cmd, target: maps[i]) { enc in
                enc.setVertexBytes(&pass, length: MemoryLayout<ShadowPassUniforms>.stride, index: 2)
                let cw = terrain.config.chunkWidth, cd = terrain.config.chunkDepth
                let reach = h + 0.5 * cw + 300
                for chunk in terrain.chunks.values {
                    let center = SIMD3<Double>(Double(chunk.key.x) * cw, 0, Double(chunk.key.z) * cd)
                    if abs(center.x - focus.x) > reach || abs(center.z - focus.z) > reach { continue }
                    var draw = DrawUniforms(model: simd_float4x4(translation: (center - cam).float3), color: .zero, emissive: .zero, flags: .zero)
                    enc.setVertexBuffer(chunk.positions, offset: 0, index: 0)
                    enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: chunk.indexCount, indexType: .uint32,
                                              indexBuffer: chunk.indexBuffer, indexBufferOffset: 0)
                }
                // Pebbles only matter in the nearest cascade (NEAR_SHADOW_CASTER_LAYER)
                if i == 0, let pebbles, pebbles.instanceCount > 0 {
                    pebbleRevision = pebbles.shadowRevision
                    enc.setRenderPipelineState(pebblePipeline)
                    var pu = pebbles.uniforms
                    enc.setVertexBytes(&pu, length: MemoryLayout<PebbleUniforms>.stride, index: 7)
                    var draw = DrawUniforms(model: simd_float4x4(translation: (-cam).float3), color: .zero, emissive: .zero, flags: .zero)
                    enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
                    for batch in pebbles.batches {
                        let mesh = pebbles.meshes[batch.key]
                        enc.setVertexBuffer(mesh.positions, offset: 0, index: 0)
                        enc.setVertexBuffer(mesh.normals, offset: 0, index: 1)
                        enc.setVertexBuffer(batch.buffer, offset: 0, index: 5)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                                  indexBuffer: mesh.indices, indexBufferOffset: 0, instanceCount: batch.count)
                    }
                    enc.setRenderPipelineState(pipeline)
                } else if i == 0, let pebbles {
                    pebbleRevision = pebbles.shadowRevision
                }
                if let rocks = rockLibrary, i < rockCascades {
                    enc.setRenderPipelineState(rockPipeline)
                    enc.setVertexBuffer(rocks.positions, offset: 0, index: 0)
                    for chunk in terrain.chunks.values {
                        guard let instances = chunk.rocks else { continue }
                        let center = SIMD3<Double>(Double(chunk.key.x) * cw, 0, Double(chunk.key.z) * cd)
                        if abs(center.x - focus.x) > reach || abs(center.z - focus.z) > reach { continue }
                        var draw = DrawUniforms(model: simd_float4x4(translation: (center - cam).float3), color: .zero, emissive: .zero, flags: .zero)
                        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
                        for group in chunk.rockGroups {
                            guard let mesh = rocks.entry(tier: group.tier, shape: group.shape) else { continue }
                            enc.setVertexBufferOffset(mesh.vertexOffset, index: 0)
                            enc.setVertexBuffer(instances, offset: group.start * MemoryLayout<RockInstanceGPU>.stride, index: 5)
                            enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                                      indexBuffer: rocks.indices, indexBufferOffset: mesh.indexOffset,
                                                      instanceCount: group.count)
                        }
                    }
                }
            }
            cascades[i].rendered = true
        }

        // Moving map around the lander, every frame.
        var movingTexture = matrix_identity_float4x4
        movingActive = false
        if let (center, parts) = lander, sun.y > 0.01 {
            let centerRel = center - cam
            let m = matrices(centerRel: centerRel, sun: sun, halfExtent: movingHalfExtent, depthRange: 64)
            var pass = ShadowPassUniforms(lightViewProj: m.clip, warp: .zero)
            encodePass(cmd: cmd, target: movingMap) { enc in
                enc.setVertexBytes(&pass, length: MemoryLayout<ShadowPassUniforms>.stride, index: 2)
                for (mesh, model) in parts {
                    var draw = DrawUniforms(model: model, color: .zero, emissive: .zero, flags: .zero)
                    enc.setVertexBuffer(mesh.positions, offset: 0, index: 0)
                    enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                              indexBuffer: mesh.indices, indexBufferOffset: 0)
                }
            }
            movingTexture = m.texture
            movingActive = true
        }

        // Uniforms for sampling, rebuilt every frame relative to the current camera.
        var mats = [simd_float4x4](repeating: matrix_identity_float4x4, count: 3)
        var warps = [SIMD4<Float>](repeating: .zero, count: 3)
        var texels = SIMD4<Float>(repeating: 0)
        for i in 0..<3 where cascades[i].rendered {
            let c = cascades[i]
            let centerRel = c.center - cam
            let depthRange = relief[i] + c.halfExtent * 1.5 + c.halfExtent * c.halfExtent * invTwoR
            mats[i] = matrices(centerRel: centerRel, sun: c.sun, halfExtent: c.halfExtent, depthRange: depthRange).texture
            warps[i] = [Float(centerRel.x), Float(centerRel.z), Float(invTwoR), sun.y > 0.01 ? 1 : 0]
            texels[i] = Float(2 * c.halfExtent / Double(mapSize))
        }
        texels.w = Float(2 * movingHalfExtent / Double(movingMapSize))
        return ShadowFrame(m0: mats[0], m1: mats[1], m2: mats[2], m3: movingTexture,
                           w0: warps[0], w1: warps[1], w2: warps[2], w3: [0, 0, 0, movingActive ? 1 : 0],
                           texel: texels)
    }

    private func encodePass(cmd: MTLCommandBuffer, target: MTLTexture, _ body: (MTLRenderCommandEncoder) -> Void) {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = target
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.none)
        enc.setDepthBias(0, slopeScale: 1.5, clamp: 0.002)
        body(enc)
        enc.endEncoding()
    }
}
