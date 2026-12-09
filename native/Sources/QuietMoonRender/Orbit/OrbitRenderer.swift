// Orbital descent scene: the Moon from orbit down to touchdown, the LM, its
// descent plume and RCS jets, and the coast path of the orbit map. A port of
// src/orbit/FlightTerrain.ts, LunarBackdrop.ts, DescentPlume.ts, RCSJets.ts and
// the drawing half of OrbitView.ts.
//
// Unlike the web version everything shares one reversed-Z depth buffer (near
// 0.08 m, infinite far), so there are no depth clears between the terrain, the
// craft and the chart. Positions reach the GPU relative to the eye; the
// subtraction happens in doubles on the CPU.
//
// Renderer draws this instead of the surface scene whenever SceneState.orbit
// is set, into the same HDR target, so bloom and tone mapping are shared.

import Foundation
import Metal
import MetalKit
import simd
import QuietMoonCore

/// Everything the renderer needs for one frame of the orbital descent mode.
public struct OrbitScene {
    public var view: OrbitView
    /// The landing-feet contact point (OrbitFlightState.position), inertial metres.
    public var craftPosition: SIMD3<Double>
    /// Body axes to inertial (OrbitFlightState.orientation).
    public var craftOrientation: simd_quatd
    public var drawCraft = true
    /// Plume power; 0 unless flying with fuel.
    public var throttle = 0.0
    /// Sixteen jet duties (empty or zeros = no jets).
    public var rcsFiring: [Float] = []
    /// Simulation seconds (jet pulsing, plume flow).
    public var elapsed = 0.0
    /// Unit vector to the sun, inertial.
    public var sunDirection: SIMD3<Double>
    /// max(0, flight.groundClearance(view.eye)).
    public var eyeClearance = 0.0
    /// Height of the landing feet above the ground under them (engine light and dust on the ground).
    public var craftClearance = 1e9
    /// Map view coast path (inertial metres); empty hides it.
    public var trajectory: [SIMD3<Double>] = []
    public var trajectoryOpacity = 1.0
    /// A second craft (Heron, The Long Quiet's orbiter); nil draws none.
    public var heron: OrbitCompanion?

    public init(view: OrbitView, craftPosition: SIMD3<Double>, craftOrientation: simd_quatd, sunDirection: SIMD3<Double>) {
        self.view = view
        self.craftPosition = craftPosition
        self.craftOrientation = craftOrientation
        self.sunDirection = sunDirection
    }

    /// The web game's fixed sun (LunarBackdrop.ts SUN_DIRECTION).
    public static let sunDirection: SIMD3<Double> = simd_normalize(SIMD3<Double>(0.4, 0.68, -0.62))
}

struct OrbitFrameUniforms {
    var viewProj: simd_float4x4
    var camRight: SIMD4<Float>
    var camUp: SIMD4<Float>
    var camBack: SIMD4<Float>
    var sunDir: SIMD4<Float>
    var earthDir: SIMD4<Float>
    var craftUp: SIMD4<Float>
    var params: SIMD4<Float>
    var viewport: SIMD4<Float>
    var shadow: simd_float4x4
    var shadowInfo: SIMD4<Float>
    var ground: SIMD4<Float>
}

struct OrbitTerrainUniforms {
    var patchToClip: simd_float4x4
    var axisRight: SIMD4<Float>
    var axisUp: SIMD4<Float>
    var axisForward: SIMD4<Float>
    var grid: SIMD4<Float>
    var eye: SIMD4<Float>
    var sun: SIMD4<Float>
    var earth: SIMD4<Float>
    var phase: SIMD4<Float>
    var craft: SIMD4<Float>
    var tune: SIMD4<Float>
    var tune2: SIMD4<Float>
    var craftShadow: simd_float4x4
    var shadowInfo: SIMD4<Float>
    var glow: SIMD4<Float>
    var blast: SIMD4<Float>
    var time: SIMD4<Float>
}

struct OrbitDrawUniforms {
    var model: simd_float4x4
    var color: SIMD4<Float>
    var params: SIMD4<Float>
}

struct OrbitPlumeUniforms {
    var model: simd_float4x4
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var eye: SIMD4<Float>
    var params: SIMD4<Float>
    var tune: SIMD4<Float>
}

struct OrbitLineUniforms {
    var color: SIMD4<Float>
    var params: SIMD4<Float>
}

struct OrbitRendererError: Error, CustomStringConvertible {
    let description: String
}

extension ShadowFrame {
    /// Stand-in while the orbit scene is drawn: nothing samples the sun shadow maps.
    static var neutral: ShadowFrame {
        let i = matrix_identity_float4x4
        return ShadowFrame(m0: i, m1: i, m2: i, m3: i, m4: i, w0: .zero, w1: .zero, w2: .zero, w3: .zero, w4: .zero,
                           texel: .zero, contact: .zero)
    }
}

public final class OrbitRenderer {
    // MARK: Tunables (linear HDR, same radiometric scale as the surface game)

    /// Sunlight on the ground and the craft (surface game: 3).
    public var sunIntensity: Float = 3.0
    /// Light from the Earth on ground facing it.
    public var earthshine: Float = 0.15
    /// Fill on the ground everywhere, so the night side keeps a trace of relief (web: 0.045 of 1.82).
    public var ambient: Float = 0.06
    /// Multiplies the LROC albedo map.
    public var albedoGain: Float = 1.0
    /// Lommel-Seeliger weight (0 = Lambert) and opposition surge of the regolith.
    public var backscatter: Float = 0.6
    public var oppositionSurge: Float = 0.35
    /// Ceiling of the Seeliger term: how much brighter ground seen edge-on (the limb) may get.
    public var seeligerCap: Float = 2.2
    /// Regolith grain and its bump close to the eye (0 turns it off).
    public var grainStrength: Float = 1.0
    public var starBrightness: Float = 0.9
    /// Extra gain on the faintest parts of the star map, so the Milky Way shows beside the sunlit Moon.
    public var milkyWay: Float = 2.5
    /// Direction to the Earth, inertial. Low over the horizon ahead of the opening camera.
    public var earthDirection: SIMD3<Double> = simd_normalize(SIMD3<Double>(0.122, 0.591, 0.798))
    /// Flat fill on the craft, and the radiance of the sunlit ground below it (it lights the
    /// underside and shows in the foil).
    public var craftAmbient: Float = 0.07
    public var moonshine: Float = 0.38
    /// Descent plume: the faint wide haze of the web game and the bright core at the bell.
    public var plumeGain: Float = 1.6
    public var plumeCoreGain: Float = 0.9
    public var rcsGain: Float = 2.2
    /// Light the engine throws on the ground near touchdown, and the dust it drives along the surface.
    public var engineGlow: Float = 70
    public var dustBlast: Float = 1.0
    /// Crinkle of the thermal blankets (0 = smooth panels).
    public var foilCrinkle: Float = 1.0
    /// Coast path brightness and width (device pixels per web CSS pixel).
    public var lineGain: Float = 1.0
    public var lineScale: Float = 2.0
    /// Render pixels per output pixel (below 1 when the scene is rendered small and upscaled),
    /// so the coast path keeps its width on screen. Set by the host renderer.
    public var renderScale: Float = 1.0

    // MARK: Resources

    private static let sectors = 160
    private static let rings = 128
    private static let indicesPerSector = 3 + 6 * (rings - 1)
    private static let plumeSlices = 64
    /// Half the side of the craft's own shadow map, in metres, and its resolution.
    private static let shadowExtent = 6.8
    private static let shadowSize = 2048
    /// Inner lip of the descent engine bell in LM model space, and its radius (LanderVisuals.ts).
    private static let descentExitY: Float = 0.407138
    private static let descentNozzleRadius: Float = 0.454
    /// The sixteen RCS nozzle mouths in body space (RCSJets.ts MOUTHS): per quad up, down, outward X, outward Z.
    private static let mouths: [SIMD3<Float>] = [
        [-1.037, 0.226, -0.995], [-1.037, -0.13, -0.995], [-1.195, 0.043, -1.007], [-1.053, 0.047, -1.16],
        [-0.966, 0.285, 1.095], [-0.966, -0.262, 1.095], [-1.115, 0.019, 1.089], [-0.871, 0.017, 1.211],
        [0.999, 0.226, -0.985], [0.999, -0.13, -0.985], [1.15, 0.053, -1.026], [0.983, 0.049, -1.15],
        [0.944, 0.285, 1.095], [0.944, -0.262, 1.095], [1.093, 0.003, 1.089], [0.849, 0.006, 1.211],
    ]

    private let device: MTLDevice
    private let backdropPipeline: MTLRenderPipelineState
    private let terrainPipeline: MTLRenderPipelineState
    private let modelPipeline: MTLRenderPipelineState
    private let plumePipeline: MTLRenderPipelineState
    private let jetPipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let shadowPipeline: MTLRenderPipelineState
    private let shadowDepth: MTLDepthStencilState
    private let shadowMap: MTLTexture
    private let shadowCompare: MTLSamplerState
    private let shadowPoint: MTLSamplerState
    /// Craft-relative inertial metres -> shadow clip space, when this frame's map was drawn.
    private var shadowFromCraft: simd_float4x4?
    private let depthWrite: MTLDepthStencilState
    private let depthRead: MTLDepthStencilState
    private let depthOff: MTLDepthStencilState
    private let geoSampler: MTLSamplerState
    private let globeSampler: MTLSamplerState
    private let repeatSampler: MTLSamplerState
    private let atlas: MTLTexture
    private var albedo: MTLTexture?
    private var regolith: MTLTexture?
    private let grey: MTLTexture
    private let black: MTLTexture
    private let gridPositions: MTLBuffer
    private let gridIndices: MTLBuffer
    private let plumePositions: MTLBuffer
    private let plumeIndices: MTLBuffer
    private let jetMesh: SimpleMesh
    private lazy var heronParts: [HeronPart] = HeronModel.build(device: device)
    private var lineBuffers: [MTLBuffer?] = [nil, nil, nil]
    private var lineBufferIndex = 0

    // MARK: Per-frame state

    /// Parallel-transported patch frame (FlightTerrain.ts lastUp / forward).
    private var lastUp = SIMD3<Double>(1, 0, 0)
    private var patchForward = SIMD3<Double>(0, 0, 1)
    private var lastEye: SIMD3<Double>?
    private var groundTravel = SIMD2<Double>(0, 0)
    private var plumePower = 0.0
    private var plumeFlow = 0.0
    private var plumeLastElapsed = -1.0

    init(device: MTLDevice, queue: MTLCommandQueue, geology: OrbitGeology, albedo albedoURL: URL?, regolith regolithURL: URL?,
         sampleCount: Int = 4) throws {
        self.device = device
        let lib = try device.makeLibrary(source: orbitShaderSource(geology: geology), options: nil)

        enum Blend { case opaque, additive, alpha }
        func pipeline(_ vs: String, _ fs: String, _ blend: Blend) throws -> MTLRenderPipelineState {
            guard let vertexFunction = lib.makeFunction(name: vs), let fragmentFunction = lib.makeFunction(name: fs) else {
                throw OrbitRendererError(description: "orbit shader function missing: \(vs) / \(fs)")
            }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = vertexFunction
            d.fragmentFunction = fragmentFunction
            let c = d.colorAttachments[0]!
            c.pixelFormat = .rgba16Float
            switch blend {
            case .opaque: break
            case .additive:
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .zero
                c.destinationAlphaBlendFactor = .one
            case .alpha:
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .zero
                c.destinationAlphaBlendFactor = .one
            }
            d.depthAttachmentPixelFormat = .depth32Float
            d.rasterSampleCount = sampleCount
            return try device.makeRenderPipelineState(descriptor: d)
        }
        backdropPipeline = try pipeline("orbit_fullscreen_vertex", "orbit_backdrop_fragment", .opaque)
        terrainPipeline = try pipeline("orbit_terrain_vertex", "orbit_terrain_fragment", .opaque)
        modelPipeline = try pipeline("orbit_model_vertex", "orbit_model_fragment", .opaque)
        plumePipeline = try pipeline("orbit_plume_vertex", "orbit_plume_fragment", .additive)
        jetPipeline = try pipeline("orbit_jet_vertex", "orbit_jet_fragment", .additive)
        linePipeline = try pipeline("orbit_line_vertex", "orbit_line_fragment", .alpha)

        // The craft's own shadow map: depth only, seen from the sun
        guard let shadowVertex = lib.makeFunction(name: "orbit_shadow_vertex") else {
            throw OrbitRendererError(description: "orbit shader function missing: orbit_shadow_vertex")
        }
        let spd = MTLRenderPipelineDescriptor()
        spd.vertexFunction = shadowVertex
        spd.depthAttachmentPixelFormat = .depth32Float
        shadowPipeline = try device.makeRenderPipelineState(descriptor: spd)
        let std = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: Self.shadowSize,
                                                           height: Self.shadowSize, mipmapped: false)
        std.usage = [.renderTarget, .shaderRead]
        std.storageMode = .private
        guard let shadowTexture = device.makeTexture(descriptor: std) else {
            throw OrbitRendererError(description: "could not create the orbit shadow map")
        }
        shadowMap = shadowTexture
        let sdd = MTLDepthStencilDescriptor()
        sdd.depthCompareFunction = .less
        sdd.isDepthWriteEnabled = true
        shadowDepth = device.makeDepthStencilState(descriptor: sdd)!
        let ssd = MTLSamplerDescriptor()
        ssd.minFilter = .nearest; ssd.magFilter = .nearest
        ssd.sAddressMode = .clampToEdge; ssd.tAddressMode = .clampToEdge
        shadowPoint = device.makeSamplerState(descriptor: ssd)!
        ssd.minFilter = .linear; ssd.magFilter = .linear
        ssd.compareFunction = .lessEqual
        shadowCompare = device.makeSamplerState(descriptor: ssd)!

        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .greater   // reversed Z
        dd.isDepthWriteEnabled = true
        depthWrite = device.makeDepthStencilState(descriptor: dd)!
        dd.isDepthWriteEnabled = false
        depthRead = device.makeDepthStencilState(descriptor: dd)!
        dd.depthCompareFunction = .always
        depthOff = device.makeDepthStencilState(descriptor: dd)!

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .repeat; sd.tAddressMode = .repeat
        geoSampler = device.makeSamplerState(descriptor: sd)!
        sd.maxAnisotropy = 8
        repeatSampler = device.makeSamplerState(descriptor: sd)!
        sd.tAddressMode = .clampToEdge
        globeSampler = device.makeSamplerState(descriptor: sd)!

        // Geology atlas: height, slopes and tint as half floats, with a full mip chain for shading.
        let size = OrbitGeology.size
        guard geology.texels.count == size * size * 4 else {
            throw OrbitRendererError(description: "orbit geology atlas has \(geology.texels.count) values, expected \(size * size * 4)")
        }
        let ad = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size, height: size, mipmapped: true)
        ad.usage = [.shaderRead, .renderTarget]
        ad.storageMode = .shared
        guard let atlasTexture = device.makeTexture(descriptor: ad) else {
            throw OrbitRendererError(description: "could not create the orbit geology texture")
        }
        geology.texels.withUnsafeBytes { raw in
            atlasTexture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                                 withBytes: raw.baseAddress!, bytesPerRow: size * 8)
        }
        if let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: atlasTexture)
            blit.endEncoding()
            cmd.commit()
        }
        atlas = atlasTexture

        func texel(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            let t = device.makeTexture(descriptor: d)!
            var bytes: [UInt8] = [r, g, b, 255]
            t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &bytes, bytesPerRow: 4)
            return t
        }
        grey = texel(128, 128, 128)
        black = texel(0, 0, 0)

        let loader = MTKTextureLoader(device: device)
        func load(_ url: URL?, srgb: Bool) -> MTLTexture? {
            guard let url else { return nil }
            let options: [MTKTextureLoader.Option: Any] = [.SRGB: srgb, .generateMipmaps: true,
                                                           .textureStorageMode: MTLStorageMode.private.rawValue]
            return try? loader.newTexture(URL: url, options: options)
        }
        let albedoTexture = load(albedoURL, srgb: true)
        let regolithTexture = load(regolithURL, srgb: false)
        if albedoTexture == nil { print("orbit: lunar albedo map not found, the Moon is drawn in flat grey") }
        if regolithTexture == nil { print("orbit: regolith grain map not found, the ground loses its fine grain") }
        albedo = albedoTexture
        regolith = regolithTexture

        // Polar grid (FlightTerrain.ts createGrid): each vertex is (cos, ring / rings, sin).
        // Every azimuth wedge is a contiguous index range, so wedges behind the camera are skipped.
        let sectors = Self.sectors, rings = Self.rings
        var vertices = [Float](repeating: 0, count: (1 + rings * sectors) * 3)
        for ring in 1...rings {
            let first = 1 + (ring - 1) * sectors
            for i in 0..<sectors {
                let angle = Double(i) * 2 * Double.pi / Double(sectors)
                let index = (first + i) * 3
                vertices[index] = Float(cos(angle))
                vertices[index + 1] = Float(Double(ring) / Double(rings))
                vertices[index + 2] = Float(sin(angle))
            }
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(sectors * Self.indicesPerSector)
        for i in 0..<sectors {
            for ring in 1...rings {
                let first = 1 + (ring - 1) * sectors
                let index = UInt32(first + i), next = UInt32(first + (i + 1) % sectors)
                if ring == 1 {
                    indices += [0, next, index]
                } else {
                    let s = UInt32(sectors)
                    indices += [index - s, next, index, index - s, next - s, next]
                }
            }
        }
        gridPositions = device.makeBuffer(bytes: vertices, length: vertices.count * 4, options: .storageModeShared)!
        gridIndices = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared)!

        // Plume: camera-facing unit sections, expanded in the vertex shader (DescentPlume.ts volumeSlices).
        var plumeVertices: [Float] = []
        var plumeIndexList: [UInt32] = []
        for slice in 0..<Self.plumeSlices {
            let depth = Float(2 * (Double(slice) + 0.5) / Double(Self.plumeSlices) - 1)
            let first = UInt32(plumeVertices.count / 3)
            plumeVertices += [-1, -1, depth, 1, -1, depth, 1, 1, depth, -1, 1, depth]
            plumeIndexList += [first, first + 1, first + 2, first, first + 2, first + 3]
        }
        plumePositions = device.makeBuffer(bytes: plumeVertices, length: plumeVertices.count * 4, options: .storageModeShared)!
        plumeIndices = device.makeBuffer(bytes: plumeIndexList, length: plumeIndexList.count * 4, options: .storageModeShared)!

        // RCS jet: an open cone along +Y, 0.038 m at the mouth widening to 0.2 m over 1.15 m.
        let jetSegments = 16
        let jetHeight: Float = 1.15, mouthRadius: Float = 0.038, endRadius: Float = 0.2
        let slope = (mouthRadius - endRadius) / jetHeight
        var jp: [SIMD3<Float>] = [], jn: [SIMD3<Float>] = [], ji: [UInt32] = []
        for i in 0...jetSegments {
            let a = Float(i) / Float(jetSegments) * 2 * .pi
            let n = simd_normalize(SIMD3<Float>(sin(a), slope, cos(a)))
            jp.append([mouthRadius * sin(a), 0, mouthRadius * cos(a)]); jn.append(n)
            jp.append([endRadius * sin(a), jetHeight, endRadius * cos(a)]); jn.append(n)
        }
        for i in 0..<jetSegments {
            let b = UInt32(i * 2)
            ji += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        jetMesh = SimpleMesh(device: device, positions: jp, normals: jn, indices: ji)
    }

    // MARK: Drawing

    /// Where the body centre sits: gearHeight above the feet along the local vertical (web: vehicle.position.y).
    private static func bodyCentre(_ scene: OrbitScene) -> SIMD3<Double> {
        let radial = scene.craftPosition / max(simd_length(scene.craftPosition), 1)
        return scene.craftPosition + radial * LanderConfig.gearHeight
    }

    /// Draws the craft's shadow map for this frame. Call before the scene pass, once per frame.
    func prepare(cmd: MTLCommandBuffer, scene: OrbitScene, lander: LanderModel?) {
        shadowFromCraft = nil
        guard scene.drawCraft, let lander else { return }
        let sun = simd_normalize(scene.sunDirection)
        let radial = scene.craftPosition / max(simd_length(scene.craftPosition), 1)
        var x = simd_cross(sun, radial)
        if simd_length_squared(x) < 1e-6 { x = simd_cross(sun, abs(sun.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)) }
        x = simd_normalize(x)
        let y = simd_cross(sun, x)
        let extent = Self.shadowExtent
        // The box is centred a little above the body centre so the legs and the antennas both fit
        let lift = (radial * 0.6).float3
        let fx = (x / extent).float3, fy = (y / extent).float3, fz = (sun / (-2 * extent)).float3
        let rotation = simd_float4x4(columns: (SIMD4<Float>(fx.x, fy.x, fz.x, 0), SIMD4<Float>(fx.y, fy.y, fz.y, 0),
                                               SIMD4<Float>(fx.z, fy.z, fz.z, 0), SIMD4<Float>(0, 0, 0.5, 1)))
        let fromCraft = rotation * simd_float4x4(translation: -lift)

        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = shadowMap
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(shadowPipeline)
        enc.setDepthStencilState(shadowDepth)
        enc.setCullMode(.none)
        enc.setDepthBias(1, slopeScale: 1.5, clamp: 0.002)
        var draw = OrbitDrawUniforms(model: fromCraft * simd_float4x4(scene.craftOrientation.floatQuat) * lander.mount,
                                     color: .zero, params: .zero)
        enc.setVertexBytes(&draw, length: MemoryLayout<OrbitDrawUniforms>.stride, index: 4)
        for part in lander.parts {
            enc.setVertexBuffer(part.mesh.positions, offset: 0, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: part.mesh.indexCount, indexType: .uint32,
                                      indexBuffer: part.mesh.indices, indexBufferOffset: 0)
        }
        enc.endEncoding()
        shadowFromCraft = fromCraft
    }

    /// Surface finish of an LM part, guessed from its colour (the model only carries flat colours):
    /// amber and gold are thermal foil, the dark parts black blankets, the rest painted aluminium.
    private func finish(of part: LanderModelPart) -> (metal: Float, rough: Float, crinkle: Float) {
        if part.texture != nil { return (0, 0.6, 0) }
        let c = part.color
        let high = max(c.x, c.y, c.z), low = min(c.x, c.y, c.z)
        if high > 0.05, (high - low) / high > 0.35 { return (0.32, 0.38, 0.5 * foilCrinkle) }
        if high < 0.06 { return (0.1, 0.42, 0.22 * foilCrinkle) }
        if high < 0.25 { return (0.25, 0.5, 0.1 * foilCrinkle) }
        return (0.3, 0.5, 0.05 * foilCrinkle)
    }

    /// Draws the whole orbit scene into an open scene pass (rgba16Float, depth32Float reversed Z, MSAA).
    func draw(_ enc: MTLRenderCommandEncoder, scene: OrbitScene, width: Int, height: Int,
              lander: LanderModel?, stars: MTLTexture?, earth: MTLTexture?, detail: MTLTexture? = nil) -> (calls: Int, triangles: Int) {
        var calls = 0, triangles = 0
        let moonRadius = OrbitConstants.moonRadius
        let view = scene.view
        let eye = view.eye
        let aspect = Double(width) / Double(max(height, 1))
        let tanHalf = tan(view.fovY / 2)
        let projection = simd_float4x4.perspectiveReversedZ(fovY: Float(view.fovY), aspect: Float(aspect), near: Float(OrbitView.near))
        let viewProj = projection * simd_float4x4(view.orientation.floatQuat.inverse)
        let camRight = view.orientation.act(SIMD3<Double>(1, 0, 0))
        let camUp = view.orientation.act(SIMD3<Double>(0, 1, 0))
        let camBack = view.orientation.act(SIMD3<Double>(0, 0, 1))
        let sun = simd_normalize(scene.sunDirection)
        let earthDir = simd_normalize(earthDirection)

        // Light reaching the craft: direct sun unless the Moon is in the way, and the glow of sunlit ground below
        let craftRadius = max(simd_length(scene.craftPosition), 1)
        let craftRadial = scene.craftPosition / craftRadius
        let alongSun = simd_dot(scene.craftPosition, sun)
        let offAxis = simd_length(scene.craftPosition - sun * alongSun)
        let craftSun = alongSun >= 0 ? 1.0 : smoothstepD(moonRadius - 500, moonRadius + 500, offAxis)
        let groundGlow = Double(moonshine) * max(simd_dot(craftRadial, sun), 0) * pow(moonRadius / craftRadius, 2)
        let centre = Self.bodyCentre(scene)
        let shadowTexel = 1 / Float(Self.shadowSize), shadowMetres = Float(2 * Self.shadowExtent)
        let shadowFromEye = shadowFromCraft.map { $0 * simd_float4x4(translation: (eye - centre).float3) }

        var frame = OrbitFrameUniforms(
            viewProj: viewProj,
            camRight: SIMD4<Float>(camRight.float3, Float(tanHalf * aspect)),
            camUp: SIMD4<Float>(camUp.float3, Float(tanHalf)),
            camBack: SIMD4<Float>(camBack.float3, 0),
            sunDir: SIMD4<Float>(sun.float3, sunIntensity),
            earthDir: SIMD4<Float>(earthDir.float3, earthshine),
            craftUp: SIMD4<Float>(craftRadial.float3, Float(groundGlow)),
            params: [Float(scene.elapsed.truncatingRemainder(dividingBy: 1000)), starBrightness, craftAmbient, Float(craftSun)],
            viewport: [Float(width), Float(height), 0, 0],
            shadow: shadowFromEye ?? matrix_identity_float4x4,
            shadowInfo: [shadowFromEye == nil ? 0 : 1, shadowTexel, shadowMetres, 0],
            ground: SIMD4<Float>(SIMD3<Float>(1.0, 0.97, 0.92) * Float(groundGlow), milkyWay))
        let frameSize = MemoryLayout<OrbitFrameUniforms>.stride

        // Backdrop: stars, sun and Earth
        enc.setRenderPipelineState(backdropPipeline)
        enc.setDepthStencilState(depthOff)
        enc.setCullMode(.none)
        enc.setFragmentBytes(&frame, length: frameSize, index: 0)
        enc.setFragmentTexture(stars ?? black, index: 0)
        enc.setFragmentTexture(earth ?? black, index: 1)
        enc.setFragmentSamplerState(globeSampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        calls += 1

        // Terrain patch centred beneath the eye. Transport its rings smoothly through
        // poles as well as the date line (FlightTerrain.ts draw).
        let eyeRadius = max(simd_length(eye), 1)
        let eyeAltitude = eyeRadius - moonRadius
        let up = eye / eyeRadius
        patchForward = simd_quatd(from: lastUp, to: up).act(patchForward)
        var right = simd_cross(up, patchForward)
        if !(simd_length_squared(right) > 1e-12) {
            // Lost the transported axis (first frame from a pole, or a NaN): pick any horizontal
            right = simd_cross(up, abs(up.z) < 0.9 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(1, 0, 0))
        }
        right = simd_normalize(right)
        patchForward = simd_normalize(simd_cross(right, up))
        lastUp = up
        let forward = patchForward
        // Distance travelled over the ground in the patch frame, which never spins about the
        // vertical: it anchors the near-ground detail to the surface. Kept modulo its 64 m repeat.
        if let last = lastEye, simd_length(eye - last) < 20_000 {
            let step = eye - last
            groundTravel.x = (groundTravel.x + simd_dot(step, right)).truncatingRemainder(dividingBy: 64)
            groundTravel.y = (groundTravel.y + simd_dot(step, forward)).truncatingRemainder(dividingBy: 64)
        }
        lastEye = eye

        // Bound the horizontal bearings of all screen rays by the view's diagonal cone.
        // When it contains the nadir every sector can contribute a pixel.
        let sight = -camBack
        let dx = simd_dot(sight, right), dz = simd_dot(sight, forward)
        let horizontal = (dx * dx + dz * dz).squareRoot()
        let halfDiagonal = atan(tanHalf * (1 + aspect * aspect).squareRoot())
        let sinHalf = sin(halfDiagonal)
        let sectorAngle = 2 * Double.pi / Double(Self.sectors)
        var firstSector = 0.0
        var sectorCount = Self.sectors
        if horizontal > sinHalf {
            let spread = asin(sinHalf / horizontal)
            firstSector = floor((atan2(dz, dx) - spread) / sectorAngle) * sectorAngle
            sectorCount = min(Self.sectors, Int(ceil(2 * spread / sectorAngle)) + 2)
        }

        // Include mountains rising past the datum horizon even when the eye is down in a valley.
        let innerRadius = moonRadius + OrbitGeology.minHeight
        let mountainHorizon = acos(innerRadius / (moonRadius + OrbitGeology.maxHeight))
        let clearance = max(0, scene.eyeClearance)
        let horizon = acos(min(1, innerRadius / eyeRadius))
        let outer = moonRadius * min(Double.pi, horizon + mountainHorizon + 0.005)
        let gridScale = max(4, clearance * 0.28)
        let gridExponent = log1p(outer / gridScale)

        let patch = simd_float4x4(columns: (SIMD4<Float>(right.float3, 0), SIMD4<Float>(up.float3, 0),
                                            SIMD4<Float>(forward.float3, 0), SIMD4<Float>(0, 0, 0, 1)))
        func inPatch(_ v: SIMD3<Double>) -> SIMD3<Float> {
            SIMD3<Float>(Float(simd_dot(v, right)), Float(simd_dot(v, up)), Float(simd_dot(v, forward)))
        }
        var craftInPatch = inPatch(scene.craftPosition - eye)
        craftInPatch.y += 1.8
        // Engine light and dust on the ground during the last metres of a powered descent
        let power = scene.drawCraft ? min(max(scene.throttle, 0), 1) : 0
        let bodyUp = scene.craftOrientation.act(SIMD3<Double>(0, 1, 0))
        let glowAt = inPatch(scene.craftPosition - bodyUp * 0.6 - eye)
        let nearGround = 1 - smoothstepD(6, 34, scene.craftClearance)
        let groundBelow = inPatch(scene.craftPosition - craftRadial * max(scene.craftClearance, 0) - eye)
        var terrain = OrbitTerrainUniforms(
            patchToClip: viewProj * patch,
            axisRight: SIMD4<Float>(right.float3, 0),
            axisUp: SIMD4<Float>(up.float3, 0),
            axisForward: SIMD4<Float>(forward.float3, 0),
            grid: [Float(cos(firstSector)), Float(sin(firstSector)), Float(gridScale), Float(gridExponent)],
            eye: [Float(eyeAltitude), Float(moonRadius), 0, 0],
            sun: SIMD4<Float>(inPatch(sun), sunIntensity),
            earth: SIMD4<Float>(inPatch(earthDir), earthshine),
            phase: [Float(eye.x.truncatingRemainder(dividingBy: 64)), Float(eye.y.truncatingRemainder(dividingBy: 64)),
                    Float(eye.z.truncatingRemainder(dividingBy: 64)), 0],
            craft: SIMD4<Float>(craftInPatch, scene.drawCraft ? 1 : 0),
            tune: [ambient, albedoGain, backscatter, oppositionSurge],
            tune2: [albedo == nil ? 0 : 1, grainStrength, shadowFromEye == nil ? 0 : 1, seeligerCap],
            craftShadow: (shadowFromEye ?? matrix_identity_float4x4) * patch,
            shadowInfo: [0, shadowTexel, shadowMetres, 0],
            glow: SIMD4<Float>(glowAt, engineGlow * Float(power * (1 - smoothstepD(30, 120, scene.craftClearance)))),
            blast: SIMD4<Float>(groundBelow, dustBlast * Float(power.squareRoot() * nearGround)),
            time: [Float(scene.elapsed.truncatingRemainder(dividingBy: 1000)), detail == nil ? 0 : 1,
                   Float(groundTravel.x), Float(groundTravel.y)])
        let terrainSize = MemoryLayout<OrbitTerrainUniforms>.stride
        enc.setRenderPipelineState(terrainPipeline)
        enc.setDepthStencilState(depthWrite)
        enc.setFrontFacing(.counterClockwise)
        enc.setCullMode(.back)
        enc.setVertexBuffer(gridPositions, offset: 0, index: 0)
        enc.setVertexBytes(&terrain, length: terrainSize, index: 1)
        enc.setFragmentBytes(&terrain, length: terrainSize, index: 1)
        enc.setVertexTexture(atlas, index: 0)
        enc.setVertexSamplerState(geoSampler, index: 0)
        enc.setFragmentTexture(atlas, index: 0)
        enc.setFragmentTexture(albedo ?? grey, index: 1)
        enc.setFragmentTexture(regolith ?? grey, index: 2)
        enc.setFragmentTexture(shadowMap, index: 3)
        enc.setFragmentTexture(detail ?? grey, index: 4)
        enc.setFragmentSamplerState(geoSampler, index: 0)
        enc.setFragmentSamplerState(globeSampler, index: 1)
        enc.setFragmentSamplerState(repeatSampler, index: 2)
        enc.setFragmentSamplerState(shadowPoint, index: 3)
        let terrainIndices = sectorCount * Self.indicesPerSector
        enc.drawIndexedPrimitives(type: .triangle, indexCount: terrainIndices, indexType: .uint32,
                                  indexBuffer: gridIndices, indexBufferOffset: 0)
        calls += 1
        triangles += terrainIndices / 3

        // Everything below reads the frame block at index 3
        enc.setVertexBytes(&frame, length: frameSize, index: 3)
        enc.setFragmentBytes(&frame, length: frameSize, index: 3)
        enc.setCullMode(.none)
        let drawSize = MemoryLayout<OrbitDrawUniforms>.stride

        updatePlume(throttle: scene.drawCraft ? scene.throttle : 0, elapsed: scene.elapsed)
        if scene.drawCraft {
            let body = simd_float4x4(translation: (centre - eye).float3) * simd_float4x4(scene.craftOrientation.floatQuat)
            let mount = lander?.mount ?? Self.fallbackMount

            if let lander {
                enc.setRenderPipelineState(modelPipeline)
                enc.setDepthStencilState(depthWrite)
                enc.setFragmentSamplerState(repeatSampler, index: 0)
                enc.setFragmentTexture(shadowMap, index: 1)
                enc.setFragmentSamplerState(shadowCompare, index: 1)
                for part in lander.parts {
                    let finish = finish(of: part)
                    var draw = OrbitDrawUniforms(model: body * mount, color: part.color,
                                                 params: [part.texture == nil ? 0 : 1, finish.metal, finish.rough, finish.crinkle])
                    enc.setVertexBuffer(part.mesh.positions, offset: 0, index: 0)
                    enc.setVertexBuffer(part.mesh.normals, offset: 0, index: 1)
                    enc.setVertexBuffer(part.uvs, offset: 0, index: 2)
                    enc.setVertexBytes(&draw, length: drawSize, index: 4)
                    enc.setFragmentBytes(&draw, length: drawSize, index: 4)
                    enc.setFragmentTexture(part.texture ?? grey, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: part.mesh.indexCount, indexType: .uint32,
                                              indexBuffer: part.mesh.indices, indexBufferOffset: 0)
                    calls += 1
                    triangles += part.mesh.indexCount / 3
                }
            }

            // Descent plume from the engine bell (local aft is -Y)
            if plumePower > 1e-4 {
                let nozzle = body * mount * simd_float4x4(translation: [0, Self.descentExitY, 0])
                let axes = simd_float3x3(columns: (Self.xyz(nozzle.columns.0), Self.xyz(nozzle.columns.1), Self.xyz(nozzle.columns.2))).transpose
                func local(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4<Float>(simd_normalize(axes * v.float3), 0) }
                var plume = OrbitPlumeUniforms(
                    model: nozzle, right: local(camRight), up: local(camUp), eye: local(camBack),
                    params: [Self.descentNozzleRadius, Float(13 * plumePower.squareRoot()), Float(plumePower),
                             Float(plumeFlow.truncatingRemainder(dividingBy: 2000 * Double.pi))],
                    tune: [plumeGain, plumeCoreGain, Float(Self.plumeSlices), 0])
                let plumeSize = MemoryLayout<OrbitPlumeUniforms>.stride
                enc.setRenderPipelineState(plumePipeline)
                enc.setDepthStencilState(depthRead)
                enc.setVertexBuffer(plumePositions, offset: 0, index: 0)
                enc.setVertexBytes(&plume, length: plumeSize, index: 4)
                enc.setFragmentBytes(&plume, length: plumeSize, index: 4)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: Self.plumeSlices * 6, indexType: .uint32,
                                          indexBuffer: plumeIndices, indexBufferOffset: 0)
                calls += 1
            }

            // RCS jets. Small correction impulses pulse the valves; a full command burns steadily.
            if scene.rcsFiring.count >= Self.mouths.count {
                var bound = false
                for i in 0..<Self.mouths.count {
                    let duty = Double(scene.rcsFiring[i])
                    guard duty > 0 else { continue }
                    let pulse = (scene.elapsed * 12 + Double(i) * 0.37).truncatingRemainder(dividingBy: 1)
                    guard pulse <= min(1, 4 * duty) else { continue }
                    if !bound {
                        enc.setRenderPipelineState(jetPipeline)
                        enc.setDepthStencilState(depthRead)
                        enc.setVertexBuffer(jetMesh.positions, offset: 0, index: 0)
                        enc.setVertexBuffer(jetMesh.normals, offset: 0, index: 1)
                        bound = true
                    }
                    let strength = Float(duty.squareRoot())
                    let girth = 0.65 + 0.35 * strength
                    let direction = i < OrbitRCS.nozzles.count ? OrbitRCS.nozzles[i].float3 : SIMD3<Float>(0, 1, 0)
                    let model = body * simd_float4x4(translation: Self.mouths[i]) * simd_float4x4(Self.rotation(fromUpTo: direction))
                        * simd_float4x4(scale: [girth, 0.35 + 0.65 * strength, girth])
                    var draw = OrbitDrawUniforms(model: model, color: [1, 1, 1, 1], params: [rcsGain, 0, 0, 0])
                    enc.setVertexBytes(&draw, length: drawSize, index: 4)
                    enc.setFragmentBytes(&draw, length: drawSize, index: 4)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: jetMesh.indexCount, indexType: .uint32,
                                              indexBuffer: jetMesh.indices, indexBufferOffset: 0)
                    calls += 1
                }
            }
        }

        if let heron = scene.heron {
            let drawn = drawHeron(enc, heron: heron, eye: eye, camRight: camRight, camUp: camUp, camBack: camBack)
            calls += drawn.calls
            triangles += drawn.triangles
        }

        // Coast path: a dim pass that shows through the Moon, then the bright depth-tested one
        let opacity = Float(min(max(scene.trajectoryOpacity, 0), 1))
        if scene.trajectory.count >= 2, opacity > 0.001, let points = lineBuffer(count: scene.trajectory.count) {
            let pointer = points.contents().bindMemory(to: SIMD4<Float>.self, capacity: scene.trajectory.count)
            for (i, p) in scene.trajectory.enumerated() {
                pointer[i] = SIMD4<Float>((p - eye).float3, 1)
            }
            let segments = scene.trajectory.count - 1
            let lineSize = MemoryLayout<OrbitLineUniforms>.stride
            enc.setRenderPipelineState(linePipeline)
            enc.setVertexBuffer(points, offset: 0, index: 0)
            func pass(_ color: SIMD3<Float>, alpha: Float, width: Float, depth: MTLDepthStencilState) {
                var line = OrbitLineUniforms(color: SIMD4<Float>(color * lineGain, alpha), params: [max(width * lineScale * renderScale, 1), 0, 0, 0])
                enc.setDepthStencilState(depth)
                enc.setVertexBytes(&line, length: lineSize, index: 4)
                enc.setFragmentBytes(&line, length: lineSize, index: 4)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: segments)
                calls += 1
            }
            pass(Self.linear(0x30, 0x4b, 0x50), alpha: 0.42 * opacity, width: 3.3, depth: depthOff)
            pass(Self.linear(0x77, 0xe4, 0xce), alpha: opacity, width: 2.4, depth: depthRead)
        }
        return (calls, triangles)
    }

    /// Heron: its parts with the craft shader, and a steady exhaust when its engine is lit.
    private func drawHeron(_ enc: MTLRenderCommandEncoder, heron: OrbitCompanion, eye: SIMD3<Double>,
                           camRight: SIMD3<Double>, camUp: SIMD3<Double>, camBack: SIMD3<Double>) -> (calls: Int, triangles: Int) {
        var calls = 0, triangles = 0
        let drawSize = MemoryLayout<OrbitDrawUniforms>.stride
        let model = simd_float4x4(translation: (heron.position - eye).float3) * simd_float4x4(heron.orientation.floatQuat)
        enc.setRenderPipelineState(modelPipeline)
        enc.setDepthStencilState(depthWrite)
        enc.setFragmentSamplerState(repeatSampler, index: 0)
        enc.setFragmentTexture(shadowMap, index: 1)
        enc.setFragmentSamplerState(shadowCompare, index: 1)
        enc.setFragmentTexture(grey, index: 0)
        for part in heronParts {
            var draw = OrbitDrawUniforms(model: model, color: part.color,
                                         params: [0, part.finish.x, part.finish.y, part.finish.z * foilCrinkle])
            enc.setVertexBuffer(part.mesh.positions, offset: 0, index: 0)
            enc.setVertexBuffer(part.mesh.normals, offset: 0, index: 1)
            enc.setVertexBuffer(part.uvs, offset: 0, index: 2)
            enc.setVertexBytes(&draw, length: drawSize, index: 4)
            enc.setFragmentBytes(&draw, length: drawSize, index: 4)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: part.mesh.indexCount, indexType: .uint32,
                                      indexBuffer: part.mesh.indices, indexBufferOffset: 0)
            calls += 1
            triangles += part.mesh.indexCount / 3
        }
        if heron.burning {
            // The jet cone, scaled up to the bell and pointing aft (−Z in model space).
            let nozzle = model * simd_float4x4(translation: [0, 0, HeronModel.nozzleZ])
                * simd_float4x4(Self.rotation(fromUpTo: [0, 0, -1]))
                * simd_float4x4(scale: [HeronModel.nozzleRadius / 0.2 * 0.9, 5, HeronModel.nozzleRadius / 0.2 * 0.9])
            var draw = OrbitDrawUniforms(model: nozzle, color: [1, 1, 1, 1], params: [rcsGain * 0.6, 0, 0, 0])
            enc.setRenderPipelineState(jetPipeline)
            enc.setDepthStencilState(depthRead)
            enc.setVertexBuffer(jetMesh.positions, offset: 0, index: 0)
            enc.setVertexBuffer(jetMesh.normals, offset: 0, index: 1)
            enc.setVertexBytes(&draw, length: drawSize, index: 4)
            enc.setFragmentBytes(&draw, length: drawSize, index: 4)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: jetMesh.indexCount, indexType: .uint32,
                                      indexBuffer: jetMesh.indices, indexBufferOffset: 0)
            calls += 1
        }
        return (calls, triangles)
    }

    /// DescentPlume.ts update: the plume eases towards the throttle and its ribbons flow with burn time.
    private func updatePlume(throttle: Double, elapsed: Double) {
        let dt = plumeLastElapsed < 0 ? 1.0 / 60 : min(max(elapsed - plumeLastElapsed, 0), 0.1)
        if elapsed < plumeLastElapsed { plumePower = 0 }
        plumeLastElapsed = elapsed
        guard throttle > 0 else {
            plumePower = 0
            plumeFlow = 0
            return
        }
        plumePower += (min(max(throttle, 0), 1) - plumePower) * (1 - exp(-16 * dt))
        plumeFlow += dt * (6 + plumePower * 3)
    }

    /// A shared buffer for this frame's path points; three in rotation so in-flight frames keep theirs.
    private func lineBuffer(count: Int) -> MTLBuffer? {
        lineBufferIndex = (lineBufferIndex + 1) % lineBuffers.count
        let needed = count * MemoryLayout<SIMD4<Float>>.stride
        if let buffer = lineBuffers[lineBufferIndex], buffer.length >= needed { return buffer }
        let buffer = device.makeBuffer(length: max(needed, 512 * MemoryLayout<SIMD4<Float>>.stride), options: .storageModeShared)
        lineBuffers[lineBufferIndex] = buffer
        return buffer
    }

    // MARK: Helpers

    /// LM model space to body space when the model itself is missing (same as LanderModel.mount).
    private static var fallbackMount: simd_float4x4 {
        let scale = Float(LanderConfig.gearHeight + LanderConfig.bodyHalfExtents.y + 0.3) / LanderModel.height
        return simd_float4x4(translation: [0, Float(-LanderConfig.gearHeight) - LanderModel.footY * scale, 0])
            * simd_float4x4(rotationY: .pi)
            * simd_float4x4(scale: [scale, scale, scale])
    }

    private static func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3<Float>(v.x, v.y, v.z) }

    /// Shortest rotation taking +Y to a unit direction (three.js setFromUnitVectors).
    private static func rotation(fromUpTo direction: SIMD3<Float>) -> simd_quatf {
        if direction.y < -0.9999 { return simd_quatf(angle: .pi, axis: [1, 0, 0]) }
        return simd_quatf(from: [0, 1, 0], to: simd_normalize(direction))
    }

    /// An sRGB colour as linear light.
    private static func linear(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> SIMD3<Float> {
        func decode(_ byte: UInt8) -> Float {
            let c = Float(byte) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return SIMD3<Float>(decode(r), decode(g), decode(b))
    }
}
