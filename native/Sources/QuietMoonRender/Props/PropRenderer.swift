// Story props: things people built or left on the Moon (stakes, cairns, a mirror, a shelter, a
// second lander) placed by a game mode through SceneState.props. Each one is a primitive (box,
// cylinder, cone, sphere), one of the baked rock shapes, or the LM model, with its own transform,
// colour and emissive light. They are lit and shadowed like the rest of the surface: drawn into
// the cascades and the contact map, and they receive the sun's shadows.

import Foundation
import Metal
import QuietMoonCore
import simd

/// One prop in the scene.
public struct PropInstance: Sendable {
    public enum Shape: Hashable, Sendable {
        /// Unit cube centred on the origin (half extent 0.5).
        case box
        /// Closed cylinder, radius 1, from y = 0 to y = 1.
        case cylinder
        /// Closed cone, base radius 1 at y = 0, apex at y = 1.
        case cone
        /// Sphere of radius 1 centred on the origin.
        case sphere
        /// One of the baked rock prototypes (`index` wraps over the library). It stands on y = 0
        /// and is about 1 across, so `scale` is its size in metres.
        case rock(Int)
        /// The Apollo LM exterior model (feet on y = 0). Needs apollo-lm.glb: without it nothing is drawn.
        case lander
    }

    public var shape: Shape
    /// World position of the shape's origin.
    public var position: SIMD3<Double>
    public var orientation: simd_quatd
    public var scale: SIMD3<Double>
    /// Linear albedo. Rocks use it as a tint on the rock material (1, 1, 1 = as generated, the default
    /// for rocks; other shapes default to a mid grey).
    public var color: SIMD3<Float>
    /// Emitted radiance added on top of the lit colour (glints, lamps). Ignored by rocks and the lander.
    public var emissive: SIMD3<Float>
    public var castsShadow: Bool
    /// Rocks only: false for a stone resting on other stones, so no soil is banked against its foot.
    public var onSoil: Bool

    public init(_ shape: Shape, at position: SIMD3<Double>, orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]),
                scale: SIMD3<Double> = [1, 1, 1], color: SIMD3<Float>? = nil, emissive: SIMD3<Float> = .zero,
                castsShadow: Bool = true, onSoil: Bool = true) {
        self.shape = shape
        self.position = position
        self.orientation = orientation
        self.scale = scale
        if case .rock = shape { self.color = color ?? [1, 1, 1] } else { self.color = color ?? [0.5, 0.5, 0.5] }
        self.emissive = emissive
        self.castsShadow = castsShadow
        self.onSoil = onSoil
    }

    /// The rock shader's footing line (prototype y units): the mesh's base on soil, far below it otherwise.
    var rockSink: Float { onSoil ? 0 : -1000 }

    /// Model matrix relative to `origin` (the camera): translation, rotation, then scale.
    func model(relativeTo origin: SIMD3<Double>) -> simd_float4x4 {
        simd_float4x4(translation: (position - origin).float3) * simd_float4x4(orientation.floatQuat) * simd_float4x4(scale: scale.float3)
    }
}

/// Draws SceneState.props. Owned by the Renderer, which also hands it to the sun shadows.
final class PropRenderer {
    private let box: SimpleMesh
    private let cylinder: SimpleMesh
    private let cone: SimpleMesh
    private let sphere: SimpleMesh
    var rockLibrary: RockLibrary?
    var landerModel: LanderModel?

    /// The props of the frame being drawn.
    private(set) var props: [PropInstance] = []
    /// Changes whenever a shadow-casting prop appears, disappears or moves (the shadow maps redraw then).
    private(set) var revision = 0
    private var casterSignature = 0

    init(device: MTLDevice) {
        box = SimpleMesh.box(device: device)
        cylinder = Self.solidOfRevolution(device: device, segments: 24, profile: [(0, 0), (1, 0), (1, 1), (0, 1)])
        cone = Self.solidOfRevolution(device: device, segments: 24, profile: [(0, 0), (1, 0), (0, 1)])
        var ring: [(Float, Float)] = []
        for i in 0...12 {
            let a = Float(i) / 12 * .pi
            ring.append((sin(a), -cos(a)))
        }
        sphere = Self.solidOfRevolution(device: device, segments: 24, profile: ring, smooth: true)
    }

    /// Takes this frame's props and notes whether the shadow casters changed.
    func update(_ props: [PropInstance]) {
        self.props = props
        var hasher = Hasher()
        for p in props where p.castsShadow {
            hasher.combine(p.shape)
            hasher.combine(p.position.x); hasher.combine(p.position.y); hasher.combine(p.position.z)
            hasher.combine(p.orientation.vector.x); hasher.combine(p.orientation.vector.y)
            hasher.combine(p.orientation.vector.z); hasher.combine(p.orientation.vector.w)
            hasher.combine(p.scale.x); hasher.combine(p.scale.y); hasher.combine(p.scale.z)
        }
        let signature = hasher.finalize()
        if signature != casterSignature {
            casterSignature = signature
            revision += 1
        }
    }

    private func mesh(_ shape: PropInstance.Shape) -> SimpleMesh? {
        switch shape {
        case .box: return box
        case .cylinder: return cylinder
        case .cone: return cone
        case .sphere: return sphere
        case .rock, .lander: return nil
        }
    }

    /// The finest rock mesh of a shape index.
    private func rockEntry(_ index: Int) -> RockLibrary.Entry? {
        guard let library = rockLibrary, library.librarySize > 0 else { return nil }
        let shape = ((index % library.librarySize) + library.librarySize) % library.librarySize
        for detail in library.ladder.reversed() {
            if let entry = library.entry(detail: detail, shape: shape) { return entry }
        }
        return nil
    }

    /// Draws every prop in the main pass. Expects the surface pass's fragment bindings (shadow
    /// maps, detail maps, contact uniforms) to be set; leaves the cull mode at .back.
    func draw(enc: MTLRenderCommandEncoder, camera: SIMD3<Double>, frame: inout FrameUniforms,
              mesh meshPipeline: MTLRenderPipelineState, rock rockPipeline: MTLRenderPipelineState,
              model modelPipeline: MTLRenderPipelineState) -> (calls: Int, triangles: Int) {
        guard !props.isEmpty else { return (0, 0) }
        var calls = 0, triangles = 0
        // Thin panels (foil, mirror) must show from both sides
        enc.setCullMode(.none)
        enc.setRenderPipelineState(meshPipeline)
        for p in props {
            guard let mesh = mesh(p.shape) else { continue }
            var draw = DrawUniforms(model: p.model(relativeTo: camera), color: SIMD4(p.color, 1), emissive: SIMD4(p.emissive, 0),
                                    flags: [1, 0, 0, 0])
            drawMesh(enc, mesh, &draw)
            calls += 1
            triangles += mesh.indexCount / 3
        }
        if let library = rockLibrary {
            enc.setRenderPipelineState(rockPipeline)
            enc.setVertexBuffer(library.positions, offset: 0, index: 0)
            enc.setVertexBuffer(library.normals, offset: 0, index: 1)
            var draw = DrawUniforms(model: matrix_identity_float4x4, color: .zero, emissive: .zero, flags: [1, 0, 0, 0])
            enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            for p in props {
                guard case let .rock(index) = p.shape, let entry = rockEntry(index) else { continue }
                var instance = RockInstanceGPU(model: p.model(relativeTo: camera), color: SIMD4(p.color, p.rockSink))
                enc.setVertexBufferOffset(entry.vertexOffset, index: 0)
                enc.setVertexBufferOffset(entry.vertexOffset, index: 1)
                enc.setVertexBytes(&instance, length: MemoryLayout<RockInstanceGPU>.stride, index: 5)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: entry.indexCount, indexType: .uint32,
                                          indexBuffer: library.indices, indexBufferOffset: entry.indexOffset)
                calls += 1
                triangles += entry.indexCount / 3
            }
        }
        if let model = landerModel {
            enc.setRenderPipelineState(modelPipeline)
            for p in props where p.shape == .lander {
                let base = p.model(relativeTo: camera) * model.mount
                for part in model.parts {
                    var draw = DrawUniforms(model: base, color: part.color, emissive: .zero,
                                            flags: [1, 0, part.texture == nil ? 0 : 1, 0])
                    enc.setVertexBuffer(part.uvs, offset: 0, index: 6)
                    enc.setFragmentTexture(part.texture, index: 8)
                    drawMesh(enc, part.mesh, &draw)
                    calls += 1
                    triangles += part.mesh.indexCount / 3
                }
            }
        }
        enc.setCullMode(.back)
        return (calls, triangles)
    }

    /// Draws the shadow casters into a shadow pass (cascade or contact map). `plain` is the pass's
    /// own pipeline (shadow_vertex), `rock` its instanced rock pipeline; ends with `plain` bound.
    func drawShadow(enc: MTLRenderCommandEncoder, camera: SIMD3<Double>,
                    plain: MTLRenderPipelineState, rock: MTLRenderPipelineState) {
        guard props.contains(where: { $0.castsShadow }) else { return }
        enc.setRenderPipelineState(plain)
        for p in props where p.castsShadow {
            switch p.shape {
            case .rock: continue
            case .lander:
                guard let model = landerModel else { continue }
                let base = p.model(relativeTo: camera) * model.mount
                for part in model.parts {
                    var draw = DrawUniforms(model: base, color: .zero, emissive: .zero, flags: .zero)
                    drawMesh(enc, part.mesh, &draw, fragment: false)
                }
            default:
                guard let mesh = mesh(p.shape) else { continue }
                var draw = DrawUniforms(model: p.model(relativeTo: camera), color: .zero, emissive: .zero, flags: .zero)
                drawMesh(enc, mesh, &draw, fragment: false)
            }
        }
        if let library = rockLibrary, props.contains(where: { if case .rock = $0.shape { return $0.castsShadow } else { return false } }) {
            enc.setRenderPipelineState(rock)
            enc.setVertexBuffer(library.positions, offset: 0, index: 0)
            var draw = DrawUniforms(model: matrix_identity_float4x4, color: .zero, emissive: .zero, flags: .zero)
            enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            for p in props where p.castsShadow {
                guard case let .rock(index) = p.shape, let entry = rockEntry(index) else { continue }
                var instance = RockInstanceGPU(model: p.model(relativeTo: camera), color: SIMD4(p.color, p.rockSink))
                enc.setVertexBufferOffset(entry.vertexOffset, index: 0)
                enc.setVertexBytes(&instance, length: MemoryLayout<RockInstanceGPU>.stride, index: 5)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: entry.indexCount, indexType: .uint32,
                                          indexBuffer: library.indices, indexBufferOffset: entry.indexOffset)
            }
            enc.setRenderPipelineState(plain)
        }
    }

    private func drawMesh(_ enc: MTLRenderCommandEncoder, _ mesh: SimpleMesh, _ draw: inout DrawUniforms, fragment: Bool = true) {
        enc.setVertexBuffer(mesh.positions, offset: 0, index: 0)
        enc.setVertexBuffer(mesh.normals, offset: 0, index: 1)
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
        if fragment { enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3) }
        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                  indexBuffer: mesh.indices, indexBufferOffset: 0)
    }

    /// A closed solid made by turning `profile` (radius, height) about the Y axis. Flat-shaded
    /// bands (each profile segment gets its own normal) unless `smooth`.
    static func solidOfRevolution(device: MTLDevice, segments: Int, profile: [(Float, Float)], smooth: Bool = false) -> SimpleMesh {
        var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], idx: [UInt32] = []
        for k in 0..<(profile.count - 1) {
            let (r0, y0) = profile[k], (r1, y1) = profile[k + 1]
            // Outward normal of this band in the (radius, height) plane
            let dr = r1 - r0, dy = y1 - y0
            let len = max((dr * dr + dy * dy).squareRoot(), 1e-6)
            let bandNormal = SIMD2<Float>(dy / len, -dr / len)
            let base = UInt32(p.count)
            for i in 0...segments {
                let a = Float(i) / Float(segments) * 2 * .pi
                let c = cos(a), s = sin(a)
                for (r, y) in [(r0, y0), (r1, y1)] {
                    p.append([c * r, y, s * r])
                    if smooth {
                        // A sphere's profile point is its own normal
                        let v = SIMD3<Float>(c * r, y, s * r)
                        n.append(simd_length(v) > 1e-6 ? simd_normalize(v) : [0, y < 0 ? -1 : 1, 0])
                    } else {
                        n.append([c * bandNormal.x, bandNormal.y, s * bandNormal.x])
                    }
                }
            }
            for i in 0..<segments {
                let b = base + UInt32(i * 2)
                // Outward-facing, like SimpleMesh
                idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
            }
        }
        return SimpleMesh(device: device, positions: p, normals: n, indices: idx)
    }
}
