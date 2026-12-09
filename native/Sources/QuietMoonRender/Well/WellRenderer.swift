// Draws the Well (The Long Quiet, phase 3) inside the surface pass: the pit's walls, floor and
// rubble, the crew's things, and whatever moves (packs, lines, the trailer). The terrain over
// the mouth is cut away by the terrain shader (FrameUniforms.hole, WellHoleShaders.swift).

import Foundation
import Metal
import simd
import QuietMoonCore

/// What the renderer needs to draw the Well this frame. Hosts build it with `init(phase:...)`.
public struct WellScene {
    public var site: WellSite
    /// Where the static props go (they depend on the phase's layout of the rim).
    public var crewRover: SIMD3<Double>
    public var crewRoverYaw: Double
    public var winch: SIMD3<Double>
    public var pieces: [WellPiece]
    /// Helmet lamp: direction (world) and intensity (0 = off).
    public var lampDirection: SIMD3<Double>
    public var lampIntensity: Double
    /// Multiplies the exposure: eyes adapt to the dark at the bottom.
    public var exposureBoost: Double
    /// Faint light bounced off the sunlit band of wall, at the bottom of the pit.
    public var bounce: Double

    public init(phase: WellPhase, look: SIMD3<Double>, sunIntensity: Double, terrain: (Double, Double) -> Double) {
        site = phase.site
        crewRover = phase.crewRover
        crewRoverYaw = WellPhase.crewRoverYaw
        winch = phase.winch
        pieces = phase.pieces(terrain: terrain)
        lampDirection = look
        lampIntensity = phase.lampOn ? 26 : 0
        let depth = max(0, phase.site.rimY - phase.eye.y)
        exposureBoost = 1 + 2.2 * wellSmooth(8, 70, depth)
        // The lit band of the far wall is what lights the bottom: its depth over the pit's
        let band = phase.site.lightLineDepth(bearing: 0.3, sun: phase.sunDirection) ?? 0
        bounce = sunIntensity * 0.10 * 0.5 * min(band / WellSite.depth, 1) * 0.35
    }
}

@inline(__always) func wellSmooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

struct WellUniforms {
    var axis: SIMD4<Float>
    var lamp: SIMD4<Float>
    var params: SIMD4<Float>
}

final class WellRenderer {
    private struct GPUMesh {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
    }

    let pipeline: MTLRenderPipelineState
    private let device: MTLDevice
    private var pit: GPUMesh?
    private var props: GPUMesh?
    private var builtFor: (SIMD2<Double>, Double)?
    private let pack: GPUMesh
    private let cylinder: GPUMesh
    private let box: GPUMesh
    private let coil: GPUMesh

    init(device: MTLDevice, library: MTLLibrary, sampleCount: Int, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        self.device = device
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "well_vertex")
        d.fragmentFunction = library.makeFunction(name: "well_fragment")
        d.colorAttachments[0].pixelFormat = colorFormat
        d.depthAttachmentPixelFormat = depthFormat
        d.rasterSampleCount = sampleCount
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        pack = Self.upload(WellMeshes.pack(), device: device)
        cylinder = Self.upload(WellMeshes.unitCylinder(), device: device)
        box = Self.upload(WellMeshes.unitBox(), device: device)
        coil = Self.upload(WellMeshes.coil(), device: device)
        let expected = wellOutlineExpression(WellSite.outlineTerms)
        if !wellHoleShaderSource.contains(expected) {
            print("WELL: the terrain cut-out in WellHoleShaders.swift no longer matches WellSite.outlineTerms: \(expected)")
        }
    }

    private static func upload(_ m: WellMesh, device: MTLDevice) -> GPUMesh {
        let v = m.interleaved
        let vb = device.makeBuffer(bytes: v, length: max(v.count, 1) * MemoryLayout<Float>.stride, options: .storageModeShared)!
        let ib = device.makeBuffer(bytes: m.indices, length: max(m.indices.count, 1) * MemoryLayout<UInt32>.stride,
                                   options: .storageModeShared)!
        return GPUMesh(vertices: vb, indices: ib, indexCount: m.indices.count)
    }

    /// Builds the static meshes the first time (and if the site moves).
    private func prepare(_ well: WellScene, ground: (Double, Double) -> Double) {
        if let b = builtFor, b.0 == well.site.center, b.1 == well.site.rimY { return }
        let start = CFAbsoluteTimeGetCurrent()
        let pitMesh = WellMeshes.pit(site: well.site, ground: ground)
        let propMesh = WellMeshes.props(site: well.site, crewRover: well.crewRover, crewRoverYaw: well.crewRoverYaw,
                                        winch: well.winch, ground: ground)
        pit = Self.upload(pitMesh, device: device)
        props = Self.upload(propMesh, device: device)
        builtFor = (well.site.center, well.site.rimY)
        print(String(format: "WELL meshes: pit %d tris, props %d tris, %.0f ms", pitMesh.indices.count / 3,
                     propMesh.indices.count / 3, (CFAbsoluteTimeGetCurrent() - start) * 1000))
    }

    /// Draws everything into the surface pass. The frame (index 2) and the shadow maps are bound already.
    func draw(enc: MTLRenderCommandEncoder, camera: SIMD3<Double>, well: WellScene, frame: inout FrameUniforms,
              time: Double, depth: MTLDepthStencilState, ground: (Double, Double) -> Double) -> (calls: Int, triangles: Int) {
        prepare(well, ground: ground)
        var calls = 0, triangles = 0
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depth)
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        let lamp = simd_normalize(well.lampDirection)
        var uniforms = WellUniforms(
            axis: [Float(well.site.center.x), Float(well.site.center.y), Float(well.site.rimY), Float(WellSite.mouthRadius)],
            lamp: [Float(lamp.x), Float(lamp.y), Float(lamp.z), Float(well.lampIntensity)],
            params: [Float(well.bounce), Float(WellSite.shaftDepth), Float(time), 0])
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<WellUniforms>.stride, index: 8)

        func draw(_ mesh: GPUMesh, _ model: simd_float4x4, color: SIMD3<Float> = [1, 1, 1], material: WellMaterial? = nil,
                  emissive: SIMD3<Float> = .zero) {
            var u = DrawUniforms(model: model, color: SIMD4(color, 1), emissive: SIMD4(emissive, 0),
                                 flags: [1, material == nil ? 0 : 1, material?.rawValue ?? 0, 0])
            enc.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: mesh.indices, indexBufferOffset: 0)
            calls += 1
            triangles += mesh.indexCount / 3
        }

        let origin = SIMD3(well.site.center.x, well.site.rimY, well.site.center.y)
        let base = simd_float4x4(translation: (origin - camera).float3)
        if let pit { draw(pit, base) }
        if let props { draw(props, base) }
        for piece in well.pieces {
            let mesh: GPUMesh
            switch piece.kind {
            case .pack: mesh = pack
            case .cylinder: mesh = cylinder
            case .box: mesh = box
            case .coil: mesh = coil
            }
            let model = simd_float4x4(translation: (piece.position - camera).float3)
                * simd_float4x4(piece.rotation.floatQuat) * simd_float4x4(scale: piece.scale.float3)
            draw(mesh, model, color: piece.color, material: piece.material, emissive: piece.emissive)
        }
        enc.setCullMode(.back)
        return (calls, triangles)
    }
}
