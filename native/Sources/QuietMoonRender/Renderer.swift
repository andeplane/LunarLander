// Metal renderer: sky, streamed terrain, lander and mission markers into an
// HDR multisampled target, then ACES tone mapping into the drawable.
// The scene pass takes any colour target, so the visionOS host can reuse it
// per eye.

import Foundation
import Metal
import MetalKit
#if os(macOS)
import MetalFX
#endif
import simd
import QuietMoonCore

struct FrameUniforms {
    var viewProj: simd_float4x4
    var invViewProj: simd_float4x4
    var cameraPos: SIMD4<Float>
    var sunDir: SIMD4<Float>
    var earthDir: SIMD4<Float>
    var params0: SIMD4<Float>
    var params1: SIMD4<Float>
    var skyRotation: SIMD4<Float>   // quaternion (ix, iy, iz, r): local sky -> world
    /// A pit cut out of the terrain: axis x/z, mouth radius (0 = none). See WellHoleShaders.swift.
    var hole: SIMD4<Float> = .zero
}

struct DrawUniforms {
    var model: simd_float4x4
    var color: SIMD4<Float>
    var emissive: SIMD4<Float>
    var flags: SIMD4<Float>
}

/// Everything the renderer needs to draw one frame.
public struct SceneState {
    public var camera = Camera()
    public var landerPosition: SIMD3<Double>? = nil
    public var landerOrientation = simd_quatd(angle: 0, axis: [0, 1, 0])
    /// False in the cockpit view: the lander still casts its shadow but is not drawn.
    public var drawLander = true
    /// Draw the cockpit interior shell (window frame) around the eye.
    public var drawCockpit = false
    public var engineThrottle: Double = 0
    public var padCenter: SIMD3<Double>? = nil
    /// Lander game: where the craft will touch down if it falls freely (amber ground reticle).
    public var impactPoint: SIMD3<Double>? = nil
    /// The Apollo rover, when driving.
    public var rover: RoverPose? = nil
    /// More rovers standing still (another crew's, in the story). They share the rover's moving
    /// shadow map when they are near it.
    public var parkedRovers: [RoverPose] = []
    public var padRadius: Double = 10
    public var time: Double = 0
    /// True while the game is frozen (menu, pause): dust and tracks stop where they are.
    public var paused = false
    /// Orbital descent: when set, only this scene is drawn (then the usual bloom and tone mapping).
    public var orbit: OrbitScene? = nil
    /// Story props (stakes, cairns, the mirror, a shelter, another lander): see Props/PropRenderer.swift.
    public var props: [PropInstance] = []
    /// The Well (The Long Quiet, phase 3): the pit, the crew's things, packs and lines.
    public var well: WellScene? = nil
    /// Small unlit boxes drawn over the scene (the Vision Pro hand guides).
    public var markers: [SceneMarker] = []
    public init() {}
}

/// A glowing box at a world position: `size` in metres along the axes of `orientation`.
public struct SceneMarker {
    public var position: SIMD3<Double>
    public var orientation: simd_quatd
    public var size: SIMD3<Float>
    /// Linear emissive colour.
    public var color: SIMD3<Float>
    public init(position: SIMD3<Double>, orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]),
                size: SIMD3<Float>, color: SIMD3<Float>) {
        self.position = position
        self.orientation = orientation
        self.size = size
        self.color = color
    }
}

public struct Lighting {
    public var sunAzimuth = Double.pi * 0.3
    public var sunElevation = 25 * Double.pi / 180  // web: 63°; a low sun gives the long, hard shadows of Apollo photos
    public var earthAzimuth = Double.pi * 1.15
    public var earthElevation = Double.pi * 0.25
    public var sunIntensity = 3.0
    public var earthshineMultiplier = 0.05  // web: 0.15; earthshine is faint, so sun-shadowed faces stay dark
    public var ambientFill = 0.03  // web: 0.08; darker shadows for an airless sky
    public var backscatter = 0.6
    public var oppositionSurge = 0.35
    public var starBrightness = 2.6
    public var planetRadius = 30_000.0
    /// Curvature rotation of the whole sky (sun, Earth, stars) from travel over the Moon
    /// (CelestialSystem parallel transport): 2πR of travel turns it once.
    public var skyRotation = simd_quatd(angle: 0, axis: [0, 1, 0])
    public init() {}

    /// One parallel-transport step for a horizontal move (celestialMath.applyCurvatureStep).
    public mutating func applyCurvatureStep(dx: Double, dz: Double) {
        let d = (dx * dx + dz * dz).squareRoot()
        guard d > 1e-9, planetRadius > 0 else { return }
        let step = simd_quatd(angle: d / planetRadius, axis: [-dz / d, 0, dx / d])
        skyRotation = simd_normalize(step * skyRotation)
    }

    static func direction(_ az: Double, _ el: Double) -> SIMD3<Double> {
        [sin(az) * cos(el), sin(el), cos(az) * cos(el)]
    }
    public var sunDirection: SIMD3<Double> { skyRotation.act(Self.direction(sunAzimuth, sunElevation)) }
    public var earthDirection: SIMD3<Double> { skyRotation.act(Self.direction(earthAzimuth, earthElevation)) }
}

/// src/rendering/exposure.ts
public func exposureForSun(sunElevationSin: Double, sunHorizonFade: Double) -> Double {
    func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t)
    }
    let height = smoothstep(0.08, 0.75, sunElevationSin)
    let day = 1.25 + (0.8 - 1.25) * height
    let fade = min(max(sunHorizonFade, 0), 1)
    return 1.4 + (day - 1.4) * fade
}

public final class Renderer {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let terrain: TerrainStreamer
    /// Per-pixel terrain slope and albedo around the camera (crater rims, ejecta, rays, patches).
    public let surface: SurfaceClipmap
    public var lighting = Lighting()
    public let sampleCount = 4
    public let hdrFormat: MTLPixelFormat = .rgba16Float
    public let depthFormat: MTLPixelFormat = .depth32Float

    private let terrainPipeline: MTLRenderPipelineState
    /// The same with the Well's mouth cut out (WELL_HOLE): only used while a pit is in the scene.
    private let terrainHolePipeline: MTLRenderPipelineState
    private var wellRenderer: WellRenderer?
    private let rockPipeline: MTLRenderPipelineState
    private(set) var rockLibrary: RockLibrary?
    private lazy var heroRocks = HeroRocks(device: device)
    private var landerModel: LanderModel?
    private var roverModel: RoverModel?
    private var lastSkyObserver: SIMD3<Double>?
    private let roverPipeline: MTLRenderPipelineState
    private var pebbles: PebbleRenderer?
    private let pebblePipeline: MTLRenderPipelineState
    /// Raised regolith pebbles near the camera.
    public var drawPebbles = true
    /// Contact shading (ContactShading.swift): a millimetre-sharp shadow map near the camera
    /// and dust banked against the feet of stones.
    public var contactShading = true
    private let modelPipeline: MTLRenderPipelineState
    private var regolithDetail: MTLTexture?
    private var stoneDetail: MTLTexture?
    private let detailSampler: MTLSamplerState
    /// Neutral 1x1 detail texel (no slope, mid tone) used until the maps load.
    private lazy var flatDetail: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let t = device.makeTexture(descriptor: d)!
        var texel: [UInt8] = [128, 128, 128, 140]
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &texel, bytesPerRow: 4)
        return t
    }()
    /// Black 1x1 texel for Earth maps that are missing (no city lights, clouds or water).
    private lazy var flatBlack: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let t = device.makeTexture(descriptor: d)!
        var texel: [UInt8] = [0, 0, 0, 255]
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &texel, bytesPerRow: 4)
        return t
    }()
    /// Draw the boulder fields (when the prototype library is loaded).
    public var drawRocks = true
    private let meshPipeline: MTLRenderPipelineState
    private let transparentPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private var tonemapPipeline: MTLRenderPipelineState?
    private var tonemapFormat: MTLPixelFormat = .invalid
    private let depthWrite: MTLDepthStencilState
    private let depthReadOnly: MTLDepthStencilState
    private let depthOff: MTLDepthStencilState
    private let sampler: MTLSamplerState
    private let library: MTLLibrary
    private var shadows: SunShadows!
    /// Dust, tyre tracks and the exhaust plume.
    public let effects: SurfaceEffects

    private var starsTexture: MTLTexture?
    private var earthTexture: MTLTexture?
    /// Surface sky: the Milky Way with its stars removed, the stars as points, Earth's other maps.
    private var skyGlowTexture: MTLTexture?
    private var earthNightTexture: MTLTexture?
    private var earthCloudsTexture: MTLTexture?
    private var earthWaterTexture: MTLTexture?
    private var starField: StarField?
    private let box: SimpleMesh
    private let cylinder: SimpleMesh
    private let propRenderer: PropRenderer
    private let beaconMesh: SimpleMesh
    private var padRing: SimpleMesh?
    private var padRingCenter: SIMD3<Double>?
    private var impactRing: SimpleMesh?

    private var hdrMSAA: MTLTexture?
    private var hdrResolved: MTLTexture?
    private var depthMSAA: MTLTexture?
    private var bloomLevels: [MTLTexture] = []
    private var bloomPrefilter: MTLRenderPipelineState!
    private var bloomDown: MTLRenderPipelineState!
    private var bloomUp: MTLRenderPipelineState!
    public var bloomThreshold: Float = 0.85

    // MARK: Output (HDR and upscaling)

    /// Brightest level the target can show, in multiples of SDR white. Above 1 (an EDR
    /// rgba16Float target) highlights keep their range up to this peak instead of rolling off to white.
    public var hdrHeadroom: Float = 1
    /// Extra exposure applied to HDR output (the host derives it from the HDR brightness
    /// setting with ToneCurve.hdrExposureBoost). Ignored on SDR targets.
    public var hdrExposure: Float = 1
    /// Fraction of the target resolution the 3D scene renders at (0.25...1); the finished
    /// image is upscaled to the target.
    public var renderScale: Float = 1
    public enum Upscaler: String { case bilinear, metalFX = "metalfx" }
    /// How a scaled-down render reaches the target size. MetalFX falls back to bilinear where it is missing.
    public var upscaler: Upscaler = .metalFX
    /// What the last frame did, for logs: "none", "bilinear" or "metalfx".
    public private(set) var lastUpscaler = "none"
    public private(set) var lastRenderSize = (width: 0, height: 0)

    private var postTarget: MTLTexture?
    private var upscaledTarget: MTLTexture?
    private var copyPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    #if os(macOS)
    private var spatialScaler: MTLFXSpatialScaler?
    private var spatialScalerKey = ""
    #endif

    public private(set) var lastDrawCalls = 0
    public private(set) var lastTriangles = 0

    /// Orbital descent scene (see loadOrbit); its lighting tunables live on it.
    public private(set) var orbitRenderer: OrbitRenderer?
    /// Tone mapping exposure while SceneState.orbit is set.
    public var orbitExposure: Float = 1.0

    /// Eye adaptation to the view (QuietMoonCore/ViewAdaptation): darker towards the Sun and
    /// Earth, stars washed out while the eye is light adapted. Set `viewAdaptation.enabled`
    /// to turn it off. Eased on SceneState.time once per frame, from the head camera.
    public var viewAdaptation = ViewAdaptation()
    private var lastAdaptationTime: Double?

    public init(device: MTLDevice, terrainConfig: TerrainConfig = .default) throws {
        self.device = device
        commandQueue = device.makeCommandQueue()!
        terrain = TerrainStreamer(device: device, config: terrainConfig)
        #if os(visionOS)
        surface = SurfaceClipmap(device: device, terrain: terrainConfig, config: SurfaceMapConfig(resolution: 1024))
        #else
        surface = SurfaceClipmap(device: device, terrain: terrainConfig)
        #endif
        let lib = try device.makeLibrary(source: shaderSource + surfaceEffectsShaderSource + wellShaderSource, options: nil)
        library = lib
        effects = try SurfaceEffects(device: device, library: lib, colorFormat: hdrFormat, depthFormat: depthFormat,
                                     sampleCount: sampleCount)

        func pipeline(_ vs: String, _ fs: String, blend: Bool = false, depth: Bool = true,
                      constants: MTLFunctionConstantValues? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs)
            d.fragmentFunction = try constants.map { try lib.makeFunction(name: fs, constantValues: $0) } ?? lib.makeFunction(name: fs)
            d.colorAttachments[0].pixelFormat = .rgba16Float
            if blend {
                let c = d.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = .one   // additive glow for markers
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            d.depthAttachmentPixelFormat = .depth32Float
            d.rasterSampleCount = 4
            return try device.makeRenderPipelineState(descriptor: d)
        }
        // terrain_fragment declares a function constant, so both variants are made with values for it
        let holeOff = MTLFunctionConstantValues(), holeOn = MTLFunctionConstantValues()
        var off = false, on = true
        holeOff.setConstantValue(&off, type: .bool, index: 20)
        holeOn.setConstantValue(&on, type: .bool, index: 20)
        terrainPipeline = try pipeline("mesh_vertex", "terrain_fragment", constants: holeOff)
        terrainHolePipeline = try pipeline("mesh_vertex", "terrain_fragment", constants: holeOn)
        meshPipeline = try pipeline("mesh_vertex", "mesh_fragment")
        rockPipeline = try pipeline("rock_vertex", "rock_fragment")
        modelPipeline = try pipeline("model_vertex", "model_fragment")
        roverPipeline = try pipeline("model_vertex", "rover_fragment")
        pebblePipeline = try pipeline("pebble_vertex", "pebble_fragment")
        transparentPipeline = try pipeline("mesh_vertex", "mesh_fragment", blend: true)
        skyPipeline = try pipeline("fullscreen_vertex", "sky_fragment")

        let dw = MTLDepthStencilDescriptor()
        dw.depthCompareFunction = .greater   // reversed Z
        dw.isDepthWriteEnabled = true
        depthWrite = device.makeDepthStencilState(descriptor: dw)!
        dw.isDepthWriteEnabled = false
        depthReadOnly = device.makeDepthStencilState(descriptor: dw)!
        dw.depthCompareFunction = .always
        depthOff = device.makeDepthStencilState(descriptor: dw)!

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .repeat; sd.tAddressMode = .clampToEdge
        sd.maxAnisotropy = 16  // web: 8; crisper regolith at grazing angles
        sampler = device.makeSamplerState(descriptor: sd)!
        sd.tAddressMode = .repeat
        detailSampler = device.makeSamplerState(descriptor: sd)!

        box = SimpleMesh.box(device: device)
        propRenderer = PropRenderer(device: device)
        shadows = try SunShadows(device: device, library: lib)
        func post(_ fs: String, additive: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "fullscreen_vertex")
            d.fragmentFunction = lib.makeFunction(name: fs)
            d.colorAttachments[0].pixelFormat = .rgba16Float
            if additive {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = .one
                d.colorAttachments[0].destinationRGBBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        bloomPrefilter = try post("bloom_prefilter", additive: false)
        bloomDown = try post("bloom_down", additive: false)
        bloomUp = try post("bloom_up", additive: true)
        cylinder = SimpleMesh.cylinder(device: device)
        beaconMesh = SimpleMesh.cylinder(device: device, segments: 12, topRadius: 0.5 / 0.9)
        shadows.props = propRenderer
        wellRenderer = try WellRenderer(device: device, library: lib, sampleCount: sampleCount, colorFormat: hdrFormat,
                                        depthFormat: depthFormat)
    }

    /// Loads every game asset by file name (see QuietMoonAssets).
    public func loadStandardAssets(_ url: (String) -> URL?, rocks: Bool = true, pebbles: Bool = true) {
        loadTextures(stars: url("8k_stars_milky_way.jpg"), earth: url("2k_earth_daymap.jpg"))
        loadSkyAssets(glow: url("milky-way-glow.jpg"), stars: url("star-points.bin"), earthNight: url("2k_earth_nightmap.jpg"),
                      earthClouds: url("2k_earth_clouds.jpg"), earthWater: url("2k_earth_specular_map.jpg"))
        loadDetailMaps(regolith: url("regolith-detail.bin"), stone: url("stone-detail.bin"))
        loadLanderModel(url: url("apollo-lm.glb"))
        loadRoverModel(url: url("rover.json"))
        if rocks { loadRocks(url: url("rocks.bin")) }
        if pebbles { loadPebbles(url: url("pebbles.bin")) }
    }

    /// Loads sky textures (equirectangular Milky Way, Earth day map).
    public func loadTextures(stars: URL?, earth: URL?) {
        let loader = MTKTextureLoader(device: device)
        let opts: [MTKTextureLoader.Option: Any] = [.SRGB: false, .generateMipmaps: true,
                                                    .textureStorageMode: MTLStorageMode.private.rawValue]
        if let stars { starsTexture = try? loader.newTexture(URL: stars, options: opts) }
        if let earth { earthTexture = try? loader.newTexture(URL: earth, options: opts) }
    }

    /// Loads the surface sky (see StarField and sky_fragment): Milky Way glow, point stars and
    /// Earth's night, cloud and water maps. Without them the sky falls back to the photo's stars.
    public func loadSkyAssets(glow: URL?, stars: URL?, earthNight: URL?, earthClouds: URL?, earthWater: URL?) {
        let loader = MTKTextureLoader(device: device)
        let opts: [MTKTextureLoader.Option: Any] = [.SRGB: false, .generateMipmaps: true,
                                                    .textureStorageMode: MTLStorageMode.private.rawValue]
        func load(_ url: URL?) -> MTLTexture? { url.flatMap { try? loader.newTexture(URL: $0, options: opts) } }
        earthNightTexture = load(earthNight)
        earthCloudsTexture = load(earthClouds)
        earthWaterTexture = load(earthWater)
        if let stars, let field = StarField(device: device, url: stars, colorFormat: hdrFormat, depthFormat: depthFormat,
                                            sampleCount: sampleCount) {
            starField = field
            skyGlowTexture = load(glow)
        }
    }

    /// Loads the regolith and stone detail maps baked by scripts/bake-detail.ts.
    public func loadDetailMaps(regolith: URL?, stone: URL?) {
        regolithDetail = regolith.flatMap { loadDetailMap(device: device, queue: commandQueue, url: $0) }
        stoneDetail = stone.flatMap { loadDetailMap(device: device, queue: commandQueue, url: $0) }
        if regolithDetail == nil || stoneDetail == nil { print("detail: detail maps not found, surfaces lose fine relief") }
    }

    /// Loads the baked pebble stamps and chip meshes (scripts/bake-pebbles.ts).
    public func loadPebbles(url: URL?) {
        guard let url, let data = PebbleData(url: url) else {
            print("pebbles: data not found, the ground stays flat-textured close up")
            return
        }
        let p = PebbleRenderer(device: device, data: data)
        pebbles = p
        shadows.pebbles = p
    }

    /// Loads the Apollo LM exterior (falls back to the primitive placeholder).
    public func loadLanderModel(url: URL?) {
        landerModel = url.flatMap { LanderModel(device: device, url: $0) }
        propRenderer.landerModel = landerModel
        if landerModel == nil { print("lander: model not found, drawing the placeholder") }
    }

    /// Loads the Apollo rover baked by scripts/bake-rover.cjs.
    public func loadRoverModel(url: URL?) {
        roverModel = url.flatMap { RoverModel(device: device, url: $0) }
        if roverModel == nil { print("rover: model not found, rover mode draws nothing") }
    }

    /// Loads the baked rock prototypes and starts placing rocks on terrain chunks.
    public func loadRocks(url: URL?) {
        guard let url, let library = RockLibrary(device: device, url: url) else {
            print("rocks: prototype library not found, drawing no rocks")
            return
        }
        rockLibrary = library
        shadows.rockLibrary = library
        propRenderer.rockLibrary = library
        shadows.heroRocks = heroRocks
        terrain.rockPlacer = RockPlacer(terrainSeed: terrain.config.seed, librarySize: library.librarySize)
    }

    /// Prepares the orbital descent scene: geology atlas, lunar albedo and regolith grain. Safe to call again.
    public func loadOrbit(geology: OrbitGeology, assets url: (String) -> URL?) {
        guard orbitRenderer == nil else { return }
        do {
            orbitRenderer = try OrbitRenderer(device: device, queue: commandQueue, geology: geology,
                                              albedo: url("moon-lroc-2k.jpg"), regolith: url("surface-high-detail.png"),
                                              sampleCount: sampleCount)
        } catch {
            print("orbit: could not set up the orbital scene: \(error)")
        }
    }

    private func ensureTargets(width: Int, height: Int) {
        if let t = hdrResolved, t.width == width, t.height == height { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: hdrFormat, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        hdrResolved = device.makeTexture(descriptor: d)
        d.textureType = .type2DMultisample
        d.sampleCount = sampleCount
        d.usage = [.renderTarget]
        d.storageMode = .memoryless
        hdrMSAA = device.makeTexture(descriptor: d)
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: depthFormat, width: width, height: height, mipmapped: false)
        dd.textureType = .type2DMultisample
        dd.sampleCount = sampleCount
        dd.usage = [.renderTarget]
        dd.storageMode = .memoryless
        depthMSAA = device.makeTexture(descriptor: dd)
        bloomLevels = (1...5).map { level in
            let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: hdrFormat, width: max(1, width >> level),
                                                              height: max(1, height >> level), mipmapped: false)
            bd.usage = [.renderTarget, .shaderRead]
            bd.storageMode = .private
            return device.makeTexture(descriptor: bd)!
        }
    }

    private func makeTonemapPipeline(format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
        d.fragmentFunction = library.makeFunction(name: "tonemap_fragment")
        d.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor: d)
    }

    /// Eases the eye adaptation towards what the head camera sees (src/rendering/viewAdaptation.ts).
    private func updateViewAdaptation(scene: SceneState, aspect: Double) {
        let sun = lighting.sunDirection
        // A clock that jumps back (a restarted run, the next Vision preview) or far ahead (a stall),
        // or the first surface frame after orbit, is a cut: adapt to this view at once
        var dt = 0.0
        if let last = lastAdaptationTime, scene.time >= last, scene.time - last < 1 {
            dt = scene.time - last
        } else {
            viewAdaptation.reset()
        }
        lastAdaptationTime = scene.time
        viewAdaptation.update(ViewAdaptation.View(forward: scene.camera.forward, fovY: scene.camera.fovYRadians, aspect: aspect,
                                                  sunDirection: sun, sunHorizonFade: smoothstepD(-0.1, 0.1, sun.y),
                                                  earthDirection: lighting.earthDirection), dt: dt)
    }

    private func frameUniforms(scene: SceneState, aspect: Float) -> FrameUniforms {
        let cam = scene.camera
        let viewProj = cam.projection(aspect: aspect) * cam.viewRotation
        let sun = lighting.sunDirection
        // Sun elevation relative to the local horizon (curvature tilts the sky as you travel)
        let fade = smoothstepD(-0.1, 0.1, sun.y)
        let adapted = viewAdaptation.output
        var exposure = exposureForSun(sunElevationSin: sun.y, sunHorizonFade: fade) * adapted.exposureScale
        // Eyes open to the dark at the bottom of the Well
        if let well = scene.well { exposure *= well.exposureBoost }
        var f = FrameUniforms(
            viewProj: viewProj,
            invViewProj: viewProj.inverse,
            cameraPos: SIMD4<Float>(cam.position.float3, 0),
            sunDir: SIMD4<Float>(sun.float3, Float(lighting.sunIntensity * fade)),
            earthDir: SIMD4<Float>(lighting.earthDirection.float3, Float(lighting.sunIntensity * lighting.earthshineMultiplier)),
            params0: [Float(lighting.planetRadius), Float(lighting.ambientFill), Float(lighting.backscatter), Float(lighting.oppositionSurge)],
            params1: [Float(exposure), Float(scene.time), Float(fade), Float(lighting.starBrightness * adapted.starVisibility)],
            skyRotation: [Float(lighting.skyRotation.imag.x), Float(lighting.skyRotation.imag.y),
                          Float(lighting.skyRotation.imag.z), Float(lighting.skyRotation.real)])
        if let well = scene.well {
            f.hole = [Float(well.site.center.x), Float(well.site.center.y), Float(WellSite.mouthRadius), 0]
        }
        return f
    }

    /// Updates streaming and renders one frame into `drawable`.
    public func render(scene: SceneState, drawable: CAMetalDrawable, groundHeight: Double) {
        guard let cmd = encodeFrame(scene: scene, target: drawable.texture, groundHeight: groundHeight) else { return }
        cmd.present(drawable)
        cmd.commit()
    }

    /// Renders one frame into an arbitrary colour texture (offscreen / headless runs).
    /// Returns the committed command buffer so callers can wait on it.
    @discardableResult
    public func render(scene: SceneState, target: MTLTexture, groundHeight: Double) -> MTLCommandBuffer? {
        guard let cmd = encodeFrame(scene: scene, target: target, groundHeight: groundHeight) else { return nil }
        cmd.commit()
        return cmd
    }

    private func encodeFrame(scene: SceneState, target: MTLTexture, groundHeight: Double) -> MTLCommandBuffer? {
        guard let cmd = commandQueue.makeCommandBuffer() else { return nil }
        encode(scene: scene, views: [RenderView(camera: scene.camera, color: target, depth: nil)],
               groundHeight: groundHeight, into: cmd)
        return cmd
    }

    /// One view of a frame: its camera (position, orientation, optional fixed projection) and
    /// the textures to fill. `depth` (single-sample, depth32Float) receives the resolved
    /// reversed-Z scene depth when given, as headset compositors want for reprojection.
    public struct RenderView {
        public var camera: Camera
        public var color: MTLTexture
        public var depth: MTLTexture?
        public init(camera: Camera, color: MTLTexture, depth: MTLTexture?) {
            self.camera = camera; self.color = color; self.depth = depth
        }
    }

    /// Encodes a whole frame into `cmd`: streaming, pebbles and shadow maps are updated once
    /// from `scene.camera` (the head), then every view is drawn, bloomed and tone mapped.
    /// The caller commits (and presents) the command buffer.
    public func encode(scene: SceneState, views: [RenderView], groundHeight: Double, into cmd: MTLCommandBuffer) {
        guard let first = views.first else { return }
        // The scene renders at the render scale; the tone-mapped image is upscaled to the target
        let (width, height) = ToneCurve.renderSize(output: (first.color.width, first.color.height), scale: Double(renderScale))
        let scaled = width != first.color.width || height != first.color.height
        lastRenderSize = (width, height)
        if !scaled { lastUpscaler = "none" }
        // Level of detail follows the output size, so a scaled-down render keeps the full
        // geometry (rock and pebble shapes) for the upscaler to work with
        let lodHeight = Double(first.color.height)
        // The sky turns as the observer travels over the curved Moon
        // The orbital descent scene replaces the surface: leave its streaming, sky and shadows untouched
        let surface = scene.orbit == nil
        let cp = scene.camera.position
        if surface, let last = lastSkyObserver { lighting.applyCurvatureStep(dx: cp.x - last.x, dz: cp.z - last.z) }
        if surface { lastSkyObserver = cp }
        if surface {
            terrain.update(camera: scene.camera, groundHeight: groundHeight, screenHeight: lodHeight)
            self.surface.update(camera: scene.camera.position, groundHeight: groundHeight)
        }
        if surface, let rocks = rockLibrary, drawRocks {
            heroRocks.update(camera: scene.camera, viewportHeight: lodHeight, terrain: terrain, library: rocks)
        }
        if surface {
            updateViewAdaptation(scene: scene, aspect: Double(first.color.width) / Double(max(first.color.height, 1)))
        } else {
            lastAdaptationTime = nil
        }
        ensureTargets(width: width, height: height)
        if tonemapPipeline == nil || tonemapFormat != first.color.pixelFormat {
            tonemapPipeline = try? makeTonemapPipeline(format: first.color.pixelFormat)
            tonemapFormat = first.color.pixelFormat
        }
        guard let tonemapPipeline else { return }

        if surface, let pebbles, drawPebbles {
            pebbles.update(camera: scene.camera, aspect: Double(first.color.width) / Double(max(first.color.height, 1)), viewportHeight: lodHeight,
                           time: scene.time, terrain: terrain)
        }
        var landerShadow: (SIMD3<Double>, [(SimpleMesh, simd_float4x4)])?
        if surface, let lp = scene.landerPosition {
            let base = simd_float4x4(translation: (lp - scene.camera.position).float3) * simd_float4x4(scene.landerOrientation.floatQuat)
            var casters = landerParts(throttle: 0).map { ($0.mesh, base * $0.model) }
            if let model = landerModel { casters += model.parts.map { ($0.mesh, base * model.mount) } }
            landerShadow = (lp, casters)
        }
        // The rover takes the moving shadow map while driving (the parked lander is far away).
        if surface, let rover = scene.rover, let model = roverModel {
            // Parked rovers close enough share the map (it covers 24 m), centred between them
            let near = scene.parkedRovers.filter { simd_distance($0.position, rover.position) < 14 }
            let center = (near.reduce(rover.position) { $0 + $1.position }) / Double(near.count + 1)
            var casters: [(SimpleMesh, simd_float4x4)] = []
            for pose in [rover] + near {
                let base = simd_float4x4(translation: (pose.position - scene.camera.position).float3) * simd_float4x4(pose.orientation.floatQuat)
                casters += model.instances(pose, includeCrew: pose.crewAboard).map { ($0.0.mesh, base * $0.1) }
            }
            landerShadow = (center, casters)
        }
        if surface { effects.update(scene: scene, terrain: terrain, sampler: terrainSampler, cmd: cmd) }
        propRenderer.update(surface ? scene.props : [])
        shadows.contactEnabled = contactShading
        shadows.hole = scene.well.map { SIMD3($0.site.center.x, $0.site.center.y, WellSite.mouthRadius) }
        let shadowFrame = !surface ? ShadowFrame.neutral : shadows.update(cmd: cmd, cameraPosition: scene.camera.position,
                                         cameraForward: scene.camera.orientation.act(SIMD3<Double>(0, 0, -1)), groundHeight: groundHeight,
                                         sun: lighting.sunDirection, planetRadius: lighting.planetRadius,
                                         terrain: terrain, lander: landerShadow)

        if let orbit = scene.orbit {
            orbitRenderer?.renderScale = Float(width) / Float(max(first.color.width, 1))
            orbitRenderer?.prepare(cmd: cmd, scene: orbit, lander: landerModel)
        }
        for view in views {
            var eyeScene = scene
            eyeScene.camera = view.camera
            var frame = frameUniforms(scene: eyeScene, aspect: Float(view.color.width) / Float(max(view.color.height, 1)))
            if !surface { frame.params1.x = orbitExposure }
            // Shadow matrices are relative to the head camera: shift them to this eye
            var eyeShadow = shadowFrame.shifted(by: (view.camera.position - scene.camera.position).float3)
            encodeScene(cmd: cmd, scene: eyeScene, frame: &frame, shadow: &eyeShadow, depthOut: view.depth)
            encodeBloom(cmd: cmd)

            // Only a float target can show levels above SDR white
            let peak = view.color.pixelFormat == .rgba16Float ? max(hdrHeadroom, 1) : 1
            var post = SIMD4<Float>(peak, peak > 1 ? hdrExposure : 1, 0, 0)
            let toneTarget = scaled ? ensurePostTarget(width: width, height: height, format: view.color.pixelFormat) : view.color
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = toneTarget
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: pass) {
                enc.setRenderPipelineState(tonemapPipeline)
                enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
                enc.setFragmentBytes(&post, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                enc.setFragmentTexture(hdrResolved, index: 0)
                enc.setFragmentTexture(bloomLevels.first, index: 1)
                enc.setFragmentSamplerState(sampler, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            if scaled, let toneTarget { encodeUpscale(cmd: cmd, source: toneTarget, target: view.color) }
        }
    }

    private func ensurePostTarget(width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        if let t = postTarget, t.width == width, t.height == height, t.pixelFormat == format { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        postTarget = device.makeTexture(descriptor: d)
        return postTarget
    }

    /// Brings the tone-mapped image up to the target size: MetalFX spatial upscaling into an
    /// intermediate when available, then one pass into the target (which may be framebuffer-only).
    private func encodeUpscale(cmd: MTLCommandBuffer, source: MTLTexture, target: MTLTexture) {
        var image = source
        lastUpscaler = "bilinear"
        #if os(macOS)
        if upscaler == .metalFX, let scaler = ensureSpatialScaler(source: source, target: target), let out = upscaledTarget {
            scaler.colorTexture = source
            scaler.outputTexture = out
            scaler.encode(commandBuffer: cmd)
            image = out
            lastUpscaler = "metalfx"
        }
        #endif
        let format = target.pixelFormat
        if copyPipelines[format] == nil {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
            d.fragmentFunction = library.makeFunction(name: "copy_fragment")
            d.colorAttachments[0].pixelFormat = format
            copyPipelines[format] = try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let pipeline = copyPipelines[format] else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        // MetalFX sharpening over- and undershoots at hard edges: keep the result inside the display's range
        var limit = SIMD4<Float>(format == .rgba16Float ? max(hdrHeadroom, 1) : 1, 0, 0, 0)
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&limit, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.setFragmentTexture(image, index: 0)
        enc.setFragmentSamplerState(clampSampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    #if os(macOS)
    /// The MetalFX scaler for this size and format pair (rebuilt when either changes), or nil
    /// when the device or format has no MetalFX support.
    private func ensureSpatialScaler(source: MTLTexture, target: MTLTexture) -> MTLFXSpatialScaler? {
        let key = "\(source.width)x\(source.height)>\(target.width)x\(target.height)@\(target.pixelFormat.rawValue)"
        if key == spatialScalerKey { return spatialScaler }
        spatialScalerKey = key
        spatialScaler = nil
        upscaledTarget = nil
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        let d = MTLFXSpatialScalerDescriptor()
        d.inputWidth = source.width
        d.inputHeight = source.height
        d.outputWidth = target.width
        d.outputHeight = target.height
        d.colorTextureFormat = source.pixelFormat
        d.outputTextureFormat = target.pixelFormat
        // Float targets hold extended-range linear light. MetalFX takes sRGB formats only in
        // its perceptual mode, where it works on the encoded values
        d.colorProcessingMode = target.pixelFormat == .rgba16Float ? .hdr : .perceptual
        guard let scaler = d.makeSpatialScaler(device: device) else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width,
                                                          height: target.height, mipmapped: false)
        td.usage = scaler.outputTextureUsage.union(.shaderRead)
        td.storageMode = .private
        guard let out = device.makeTexture(descriptor: td) else { return nil }
        spatialScaler = scaler
        upscaledTarget = out
        return scaler
    }
    #endif

    /// Threshold + downsample chain, then tent upsample adding each level into the next larger one.
    private func encodeBloom(cmd: MTLCommandBuffer) {
        guard let hdrResolved, !bloomLevels.isEmpty else { return }
        func pass(_ target: MTLTexture, _ pipeline: MTLRenderPipelineState, _ source: MTLTexture, load: MTLLoadAction,
                  params: SIMD4<Float>) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target
            d.colorAttachments[0].loadAction = load
            d.colorAttachments[0].storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            var p = params
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentTexture(source, index: 0)
            enc.setFragmentSamplerState(clampSampler, index: 0)
            enc.setFragmentBytes(&p, length: 16, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        pass(bloomLevels[0], bloomPrefilter, hdrResolved, load: .dontCare, params: [bloomThreshold, 0, 0, 0])
        for i in 1..<bloomLevels.count {
            pass(bloomLevels[i], bloomDown, bloomLevels[i - 1], load: .dontCare, params: .zero)
        }
        // Radius 0.4: larger levels weigh a little less as they climb back up
        for i in stride(from: bloomLevels.count - 1, to: 0, by: -1) {
            pass(bloomLevels[i - 1], bloomUp, bloomLevels[i], load: .load, params: [0.8, 0, 0, 0])
        }
    }

    private lazy var clampSampler: MTLSamplerState = {
        let d = MTLSamplerDescriptor()
        d.minFilter = .linear; d.magFilter = .linear
        d.sAddressMode = .clampToEdge; d.tAddressMode = .clampToEdge
        return device.makeSamplerState(descriptor: d)!
    }()

    private func encodeScene(cmd: MTLCommandBuffer, scene: SceneState, frame: inout FrameUniforms, shadow: inout ShadowFrame,
                             depthOut: MTLTexture? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = hdrMSAA
        pass.colorAttachments[0].resolveTexture = hdrResolved
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depthMSAA
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        if let depthOut {
            // Nearest sample wins under reversed Z
            pass.depthAttachment.resolveTexture = depthOut
            pass.depthAttachment.storeAction = .multisampleResolve
            pass.depthAttachment.depthResolveFilter = .max
        }
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let orbit = scene.orbit {
            // Orbital descent: the Moon from orbit, the LM and the coast path, nothing of the surface scene
            let stats = orbitRenderer?.draw(enc, scene: orbit, width: hdrResolved?.width ?? 1, height: hdrResolved?.height ?? 1,
                                            lander: landerModel, stars: starsTexture, earth: earthTexture, detail: regolithDetail)
            enc.endEncoding()
            lastDrawCalls = stats?.calls ?? 0
            lastTriangles = stats?.triangles ?? 0
            return
        }
        var drawCalls = 0, triangles = 0

        // Sky
        enc.setRenderPipelineState(skyPipeline)
        enc.setDepthStencilState(depthOff)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        // The Milky Way glow when the point stars are there to go with it, else the photo with its stars
        enc.setFragmentTexture(skyGlowTexture ?? starsTexture, index: 0)
        enc.setFragmentTexture(earthTexture, index: 1)
        enc.setFragmentTexture(earthNightTexture ?? flatBlack, index: 2)
        enc.setFragmentTexture(earthCloudsTexture ?? flatBlack, index: 3)
        enc.setFragmentTexture(earthWaterTexture ?? flatBlack, index: 4)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawCalls += 1
        if let starField, skyGlowTexture != nil {
            starField.draw(enc, viewProj: frame.viewProj, skyRotation: frame.skyRotation,
                           earthDirection: SIMD3<Float>(frame.earthDir.x, frame.earthDir.y, frame.earthDir.z), earthAngularRadius: StarField.earthAngularRadius,
                           visibility: frame.params1.w / StarField.referenceBrightness, renderHeight: hdrResolved?.height ?? 900)
            drawCalls += 1
        }

        // Shadow maps for every lit pass
        enc.setFragmentBytes(&shadow, length: MemoryLayout<ShadowFrame>.stride, index: 4)
        for (i, map) in shadows.maps.enumerated() { enc.setFragmentTexture(map, index: 2 + i) }
        enc.setFragmentTexture(shadows.movingMap, index: 5)
        enc.setFragmentTexture(shadows.contactMap, index: 10)
        enc.setFragmentSamplerState(shadows.compareSampler, index: 1)
        let contact = contactUniforms(footing: contactShading ? 1 : 0)
        enc.setFragmentBytes(contact, length: contact.count * MemoryLayout<SIMD4<Float>>.stride, index: 6)
        enc.setFragmentTexture(regolithDetail ?? flatDetail, index: 6)
        enc.setFragmentTexture(stoneDetail ?? flatDetail, index: 7)
        enc.setFragmentSamplerState(detailSampler, index: 2)

        // Terrain
        enc.setRenderPipelineState(scene.well == nil ? terrainPipeline : terrainHolePipeline)
        enc.setDepthStencilState(depthWrite)
        enc.setFrontFacing(.counterClockwise)
        enc.setCullMode(.back)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        let cam = scene.camera
        let viewProj = frame.viewProj
        let cw = terrain.config.chunkWidth
        surface.bind(enc, camera: cam.position)
        for chunk in terrain.chunks.values {
            let center = SIMD3<Double>(Double(chunk.key.x) * cw, 0, Double(chunk.key.z) * terrain.config.chunkDepth)
            let rel = (center - cam.position).float3
            if !chunkVisible(rel: rel, halfSize: Float(cw / 2), minY: chunk.minHeight, maxY: chunk.maxHeight,
                             viewProj: viewProj, planetRadius: Float(lighting.planetRadius)) { continue }
            // flags.z: vertex spacing, so the shader knows where the surface map out-resolves the mesh
            let spacing = Float(cw / Double(terrain.lodLevels[chunk.lod]))
            var draw = DrawUniforms(model: simd_float4x4(translation: rel), color: .zero, emissive: .zero, flags: [1, 0, spacing, 0])
            enc.setVertexBuffer(chunk.positions, offset: 0, index: 0)
            enc.setVertexBuffer(chunk.normals, offset: 0, index: 1)
            enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: chunk.indexCount, indexType: .uint32,
                                      indexBuffer: chunk.indexBuffer, indexBufferOffset: 0)
            drawCalls += 1
            triangles += chunk.indexCount / 3
        }
        // Far terrain out to the horizon (its own skirt walls hide the seam to the chunks)
        if let far = terrain.far, let farIndices = far.indexBuffer, far.indexCount > 0 {
            let rel = (SIMD3<Double>(far.centerX, 0, far.centerZ) - cam.position).float3
            var draw = DrawUniforms(model: simd_float4x4(translation: rel), color: .zero, emissive: .zero,
                                    flags: [1, 0, Float(terrain.farConfig.spacing), 0])
            enc.setVertexBuffer(far.positions, offset: 0, index: 0)
            enc.setVertexBuffer(far.normals, offset: 0, index: 1)
            enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: far.indexCount, indexType: .uint32,
                                      indexBuffer: farIndices, indexBufferOffset: 0)
            drawCalls += 1
            triangles += far.indexCount / 3
        }

        // Rocks: one instanced draw per (chunk, prototype)
        if let rocks = rockLibrary, drawRocks {
            enc.setRenderPipelineState(rockPipeline)
            enc.setVertexBuffer(rocks.positions, offset: 0, index: 0)
            enc.setVertexBuffer(rocks.normals, offset: 0, index: 1)
            for chunk in terrain.chunks.values {
                guard let instances = chunk.rocks, !heroRocks.chunks.contains(chunk.key) else { continue }
                let center = SIMD3<Double>(Double(chunk.key.x) * cw, 0, Double(chunk.key.z) * terrain.config.chunkDepth)
                let rel = (center - cam.position).float3
                if !chunkVisible(rel: rel, halfSize: Float(cw / 2) + 8, minY: chunk.minHeight - 4, maxY: chunk.maxHeight + 14,
                                 viewProj: viewProj, planetRadius: Float(lighting.planetRadius)) { continue }
                var draw = DrawUniforms(model: simd_float4x4(translation: rel), color: .zero, emissive: .zero, flags: [1, 0, 0, 0])
                enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
                for group in chunk.rockGroups {
                    guard let mesh = rocks.entry(tier: group.tier, shape: group.shape) else { continue }
                    enc.setVertexBufferOffset(mesh.vertexOffset, index: 0)
                    enc.setVertexBufferOffset(mesh.vertexOffset, index: 1)
                    enc.setVertexBuffer(instances, offset: group.start * MemoryLayout<RockInstanceGPU>.stride, index: 5)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                              indexBuffer: rocks.indices, indexBufferOffset: mesh.indexOffset,
                                              instanceCount: group.count)
                    drawCalls += 1
                    triangles += mesh.indexCount / 3 * group.count
                }
            }
            // Near chunks: every rock at the detail its screen size calls for
            let hero = heroRocks.draw(enc: enc, camera: cam.position, library: rocks)
            drawCalls += hero.calls
            triangles += hero.triangles
        }

        // Raised pebbles: one instanced draw per (shape, detail)
        if let pebbles, drawPebbles, pebbles.instanceCount > 0 {
            enc.setRenderPipelineState(pebblePipeline)
            var pu = pebbles.uniforms
            enc.setVertexBytes(&pu, length: MemoryLayout<PebbleUniforms>.stride, index: 7)
            var draw = DrawUniforms(model: matrix_identity_float4x4, color: .zero, emissive: .zero, flags: [1, 0, 0, 0])
            enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
            for batch in pebbles.batches {
                let mesh = pebbles.meshes[batch.key]
                enc.setVertexBuffer(mesh.positions, offset: 0, index: 0)
                enc.setVertexBuffer(mesh.normals, offset: 0, index: 1)
                enc.setVertexBuffer(batch.buffer, offset: 0, index: 5)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                          indexBuffer: mesh.indices, indexBufferOffset: 0, instanceCount: batch.count)
                drawCalls += 1
                triangles += mesh.indexCount / 3 * batch.count
            }
        }

        // Lander
        if let lp = scene.landerPosition, scene.drawLander, let model = landerModel {
            let base = simd_float4x4(translation: (lp - cam.position).float3) * simd_float4x4(scene.landerOrientation.floatQuat)
            enc.setRenderPipelineState(modelPipeline)
            enc.setCullMode(.none)
            for part in model.parts {
                var draw = DrawUniforms(model: base * model.mount, color: part.color, emissive: .zero,
                                        flags: [1, 0, part.texture == nil ? 0 : 1, 0])
                enc.setVertexBuffer(part.uvs, offset: 0, index: 6)
                enc.setFragmentTexture(part.texture, index: 8)
                drawMesh(enc, part.mesh, &draw, &frame)
                drawCalls += 1
                triangles += part.mesh.indexCount / 3
            }
            enc.setCullMode(.back)
        }
        // Rover
        if let model = roverModel, !(scene.rover == nil && scene.parkedRovers.isEmpty) {
            enc.setRenderPipelineState(roverPipeline)
            enc.setCullMode(.none)
            for rover in (scene.rover.map { [$0] } ?? []) + scene.parkedRovers {
                let base = simd_float4x4(translation: (rover.position - cam.position).float3) * simd_float4x4(rover.orientation.floatQuat)
                for (part, local) in model.instances(rover, includeCrew: rover.drawCrew && rover.crewAboard) {
                    var draw = DrawUniforms(model: base * local, color: part.color, emissive: .zero,
                                            flags: [1, 0, part.map == nil ? 0 : 1, 0])
                    var material = part.material
                    enc.setFragmentBytes(&material, length: MemoryLayout<RoverMaterialUniforms>.stride, index: 5)
                    enc.setVertexBuffer(part.uvs, offset: 0, index: 6)
                    enc.setFragmentTexture(part.map, index: 8)
                    enc.setFragmentTexture(part.alphaMap, index: 9)
                    drawMesh(enc, part.mesh, &draw, &frame)
                    drawCalls += 1
                    triangles += part.mesh.indexCount / 3
                }
            }
            enc.setCullMode(.back)
        }
        // Story props
        let propStats = propRenderer.draw(enc: enc, camera: cam.position, frame: &frame, mesh: meshPipeline,
                                          rock: rockPipeline, model: modelPipeline)
        drawCalls += propStats.calls
        triangles += propStats.triangles
        // The Well: walls, floor, the crew's things, packs and lines
        if let well = scene.well, let wellRenderer {
            let ts = terrainSampler
            let stats = wellRenderer.draw(enc: enc, camera: cam.position, well: well, frame: &frame, time: scene.time,
                                          depth: depthWrite, ground: { ts.height($0, $1) })
            drawCalls += stats.calls
            triangles += stats.triangles
        }
        enc.setRenderPipelineState(meshPipeline)
        if let lp = scene.landerPosition, scene.drawLander {
            let base = simd_float4x4(translation: (lp - cam.position).float3) * simd_float4x4(scene.landerOrientation.floatQuat)
            for part in landerParts(throttle: scene.engineThrottle) {
                var draw = DrawUniforms(model: base * part.model, color: part.color, emissive: part.emissive, flags: [1, 0, 0, 0])
                drawMesh(enc, part.mesh, &draw, &frame)
                drawCalls += 1
            }
        }

        // Cockpit shell: unlit dark panels and window struts (LanderVisuals.buildCockpit)
        if let lp = scene.landerPosition, scene.drawCockpit {
            let base = simd_float4x4(translation: (lp - cam.position).float3) * simd_float4x4(scene.landerOrientation.floatQuat)
                * simd_float4x4(translation: LanderConfig.eyeOffset.float3)
                * simd_float4x4(rotationX: Float(-LanderConfig.cockpitViewPitchRad))
            for part in cockpitParts() {
                var draw = DrawUniforms(model: base * part.model, color: [0, 0, 0, 1], emissive: part.emissive, flags: [0, 1, 0, 0])
                drawMesh(enc, part.mesh, &draw, &frame)
                drawCalls += 1
            }
        }

        // Markers: unlit boxes, no curvature (they sit within arm's reach of the camera)
        if !scene.markers.isEmpty { enc.setCullMode(.none) }
        for marker in scene.markers {
            let model = simd_float4x4(translation: (marker.position - cam.position).float3)
                * simd_float4x4(marker.orientation.floatQuat) * simd_float4x4(scale: marker.size)
            var draw = DrawUniforms(model: model, color: [0, 0, 0, 1], emissive: SIMD4(marker.color, 0), flags: [0, 1, 0, 0])
            drawMesh(enc, box, &draw, &frame)
            drawCalls += 1
        }

        // Tyre tracks, engine blast, exhaust plume and dust (blended, no depth write)
        let fx = effects.draw(enc: enc, scene: scene, frame: &frame, terrain: terrain, depthReadOnly: depthReadOnly,
                              viewportWidth: hdrResolved?.width ?? 1, viewportHeight: hdrResolved?.height ?? 1)
        drawCalls += fx.calls
        triangles += fx.triangles
        enc.setCullMode(.back)

        // Pad ring + beacon (transparent, no depth write)
        if let pc = scene.padCenter {
            if padRingCenter != pc {
                padRing = SimpleMesh.groundRing(device: device, inner: Float(scene.padRadius * 0.82),
                                                outer: Float(scene.padRadius)) { [terrainSampler = self.terrainSampler] x, z in
                    Float(terrainSampler.height(pc.x + Double(x), pc.z + Double(z)) - pc.y)
                }
                padRingCenter = pc
            }
            enc.setRenderPipelineState(transparentPipeline)
            enc.setDepthStencilState(depthReadOnly)
            enc.setCullMode(.none)
            let rel = (pc - cam.position).float3
            if let ring = padRing {
                var draw = DrawUniforms(model: simd_float4x4(translation: rel), color: [0, 0, 0, 0.95],
                                        emissive: [0.18 * 3, 1.0 * 3, 0.48 * 3, 0], flags: [1, 1, 0, 0])
                drawMesh(enc, ring, &draw, &frame)
            }
            let pulse = Float(1.6 + 0.9 * sin(scene.time * 3.5))
            // Fade the beacon out on final approach so it never fills the view
            let horizontal = Float(((pc.x - cam.position.x) * (pc.x - cam.position.x) + (pc.z - cam.position.z) * (pc.z - cam.position.z)).squareRoot())
            let beaconAlpha = 0.55 * Float(smoothstepD(20, 90, Double(horizontal)))
            var beacon = DrawUniforms(model: simd_float4x4(translation: rel) * simd_float4x4(scale: [0.9, 130, 0.9]),
                                      color: [0, 0, 0, beaconAlpha], emissive: [0.33 * pulse, 1.0 * pulse, 0.63 * pulse, 0],
                                      flags: [1, 1, 0, 0])
            if beaconAlpha > 0.001 { drawMesh(enc, beaconMesh, &beacon, &frame) }
            drawCalls += 2
        }
        // Impact reticle: a small amber ring lying on the ground (transparent, no depth write)
        if let ip = scene.impactPoint {
            let ring = impactRing ?? SimpleMesh.groundRing(device: device, inner: 0.55, outer: 0.75, segments: 48) { _, _ in 0.04 }
            impactRing = ring
            enc.setRenderPipelineState(transparentPipeline)
            enc.setDepthStencilState(depthReadOnly)
            enc.setCullMode(.none)
            // Tilted to the ground's slope, so the whole ring stays on top of sloping terrain
            let h = 0.5
            let ts = terrainSampler
            let normal = simd_normalize(SIMD3<Double>(ts.height(ip.x - h, ip.z) - ts.height(ip.x + h, ip.z), 2 * h,
                                                      ts.height(ip.x, ip.z - h) - ts.height(ip.x, ip.z + h)))
            let tilt = simd_float4x4(simd_quatf(from: [0, 1, 0], to: normal.float3))
            var draw = DrawUniforms(model: simd_float4x4(translation: (ip - cam.position).float3) * tilt, color: [0, 0, 0, 0.9],
                                    emissive: [1.0 * 1.3, 0.70 * 1.3, 0.28 * 1.3, 0], flags: [1, 1, 0, 0])
            drawMesh(enc, ring, &draw, &frame)
            drawCalls += 1
        }
        enc.endEncoding()
        lastDrawCalls = drawCalls
        lastTriangles = triangles
    }

    /// Height sampler for markers (set by the host).
    public var terrainSampler = TerrainHeightSampler()

    private func drawMesh(_ enc: MTLRenderCommandEncoder, _ mesh: SimpleMesh, _ draw: inout DrawUniforms, _ frame: inout FrameUniforms) {
        enc.setVertexBuffer(mesh.positions, offset: 0, index: 0)
        enc.setVertexBuffer(mesh.normals, offset: 0, index: 1)
        enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
        enc.setFragmentBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                  indexBuffer: mesh.indices, indexBufferOffset: 0)
    }

    private struct Part { let mesh: SimpleMesh; let model: simd_float4x4; let color: SIMD4<Float>; let emissive: SIMD4<Float> }

    /// Placeholder lander built from primitives when the LM model is missing.
    private func landerParts(throttle: Double) -> [Part] {
        var parts: [Part] = []
        let gold: SIMD4<Float> = [0.55, 0.42, 0.16, 1]
        let gray: SIMD4<Float> = [0.45, 0.45, 0.46, 1]
        let dark: SIMD4<Float> = [0.12, 0.12, 0.13, 1]
        let h = LanderConfig.bodyHalfExtents.float3
        if landerModel == nil {
        // Descent stage (gold foil) and ascent stage (gray)
        parts.append(Part(mesh: box, model: simd_float4x4(translation: [0, -0.35, 0]) * simd_float4x4(scale: [h.x * 2, 1.5, h.z * 2]),
                          color: gold, emissive: .zero))
        parts.append(Part(mesh: box, model: simd_float4x4(translation: [0, 0.75, 0.1]) * simd_float4x4(scale: [2.4, 1.1, 2.2]),
                          color: gray, emissive: .zero))
        // Engine bell
        parts.append(Part(mesh: cylinder, model: simd_float4x4(translation: [0, -2.35, 0]) * simd_float4x4(scale: [0.7, 1.25, 0.7]),
                          color: dark, emissive: .zero))
        // Legs and feet
        for i in 0..<4 {
            let foot = LanderPhysics.footOffset(i).float3
            let hip = SIMD3<Float>(foot.x * 0.55, -0.2, foot.z * 0.55)
            parts.append(Part(mesh: box, model: Self.beam(from: hip, to: foot, thickness: 0.14), color: gold, emissive: .zero))
            parts.append(Part(mesh: box, model: simd_float4x4(translation: foot) * simd_float4x4(scale: [0.5, 0.12, 0.5]),
                              color: gray, emissive: .zero))
        }
        }
        // The exhaust itself is drawn by SurfaceEffects (plume_fragment)
        return parts
    }

    /// The cockpit interior of src/lander/LanderVisuals.ts, in eye space (window at -Z).
    private func cockpitParts() -> [Part] {
        let shell: SIMD4<Float> = [0.0030, 0.0030, 0.0037, 0]     // 0x0a0a0c, linear
        let strut: SIMD4<Float> = [0.0103, 0.0116, 0.0144, 0]     // 0x1a1c20
        let glow: SIMD4<Float> = [0.0091 * 0.85, 0.0319 * 0.85, 0.0685 * 0.85, 0]   // 0x18324a at 85 %
        let d: Float = 0.75, w: Float = 1.7, h: Float = 1.3
        let winW: Float = 1.15, winH: Float = 0.78, winCY: Float = 0.02
        var parts: [Part] = []
        func panel(_ pw: Float, _ ph: Float, _ x: Float, _ y: Float, _ z: Float, ry: Float = 0, rx: Float = 0,
                   color: SIMD4<Float>? = nil) {
            let m = simd_float4x4(translation: [x, y, z]) * simd_float4x4(rotationX: rx) * simd_float4x4(rotationY: ry)
                * simd_float4x4(scale: [pw, ph, 0.004])
            parts.append(Part(mesh: box, model: m, color: .zero, emissive: color ?? shell))
        }
        let sideW = (w - winW) / 2
        panel(w, h / 2 - (winCY + winH / 2), 0, (h / 2 + winCY + winH / 2) / 2, -d)
        panel(w, h / 2 + (winCY - winH / 2), 0, (winCY - winH / 2 - h / 2) / 2, -d)
        panel(sideW, winH, -(winW + sideW) / 2, winCY, -d)
        panel(sideW, winH, (winW + sideW) / 2, winCY, -d)
        panel(2 * d, h, -w / 2, 0, 0, ry: .pi / 2)
        panel(2 * d, h, w / 2, 0, 0, ry: -.pi / 2)
        panel(w, 2 * d, 0, -h / 2, 0, rx: -.pi / 2)
        panel(w, 2 * d, 0, h / 2, 0, rx: .pi / 2)
        panel(w, h, 0, 0, d, ry: .pi)
        for x in [-winW / 6, winW / 6] {
            parts.append(Part(mesh: box, model: simd_float4x4(translation: [x, winCY, -d + 0.005]) * simd_float4x4(scale: [0.025, winH, 0.02]),
                              color: .zero, emissive: strut))
        }
        parts.append(Part(mesh: box, model: simd_float4x4(translation: [0, winCY - winH / 2 + 0.015, -d + 0.01]) * simd_float4x4(scale: [winW, 0.03, 0.04]),
                          color: .zero, emissive: strut))
        panel(winW * 0.9, 0.18, 0, winCY - winH / 2 - 0.14, -d + 0.02, rx: 0.5, color: glow)
        return parts
    }

    private static func beam(from a: SIMD3<Float>, to b: SIMD3<Float>, thickness: Float) -> simd_float4x4 {
        let d = b - a
        let len = simd_length(d)
        let y = d / len
        let x = simd_normalize(simd_cross(y, abs(y.z) < 0.9 ? [0, 0, 1] : [1, 0, 0]))
        let z = simd_cross(x, y)
        let rot = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(0, 0, 0, 1)))
        return simd_float4x4(translation: (a + b) / 2) * rot * simd_float4x4(scale: [thickness, len, thickness])
    }

    /// Conservative frustum test of a chunk's box (with curvature drop applied).
    private func chunkVisible(rel: SIMD3<Float>, halfSize: Float, minY: Float, maxY: Float,
                              viewProj: simd_float4x4, planetRadius: Float) -> Bool {
        var corners: [SIMD4<Float>] = []
        for sx in [-1, 1] as [Float] {
            for sz in [-1, 1] as [Float] {
                let x = rel.x + sx * halfSize, z = rel.z + sz * halfSize
                let drop = (x * x + z * z) / (2 * planetRadius)
                // The drop is largest at the far corner; use the nearest-point drop as the upper bound
                let nx = max(rel.x - halfSize, min(rel.x + halfSize, 0)), nz = max(rel.z - halfSize, min(rel.z + halfSize, 0))
                let nearDrop = (nx * nx + nz * nz) / (2 * planetRadius)
                for y in [rel.y + minY - drop - 1, rel.y + maxY - nearDrop + 1] {
                    corners.append(viewProj * SIMD4<Float>(x, y, z, 1))
                }
            }
        }
        // Reject if all corners lie outside one clip plane (left/right/bottom/top/near).
        if corners.allSatisfy({ $0.x < -$0.w }) { return false }
        if corners.allSatisfy({ $0.x > $0.w }) { return false }
        if corners.allSatisfy({ $0.y < -$0.w }) { return false }
        if corners.allSatisfy({ $0.y > $0.w }) { return false }
        if corners.allSatisfy({ $0.w < 0 }) { return false }
        return true
    }
}

@inline(__always) func smoothstepD(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}
