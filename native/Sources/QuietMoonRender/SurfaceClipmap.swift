// GPU side of the surface map (QuietMoonCore/SurfaceMap.swift): keeps the
// clipmap levels centred on the camera, generating them on a background
// queue, and hands the terrain shader their textures and placement.

import Foundation
import Metal
import simd
import QuietMoonCore

/// Matches SurfaceMapUniforms in SurfaceShaders.swift.
struct SurfaceMapUniforms {
    /// Per level: xy = min corner relative to the camera (m), z = 1 / width, w = metres per texel (0 = not loaded).
    var level0 = SIMD4<Float>(repeating: 0)
    var level1 = SIMD4<Float>(repeating: 0)
    var level2 = SIMD4<Float>(repeating: 0)
    var level3 = SIMD4<Float>(repeating: 0)
    var level4 = SIMD4<Float>(repeating: 0)
    /// x = slope range, y = tone strength, z = ejecta brightness, w = slope darkening.
    var params = SIMD4<Float>(repeating: 0)
    /// x = hash craterlets larger than this many (effective) texels give way to the map's real craters.
    var params2 = SIMD4<Float>(repeating: 0)
}

public final class SurfaceClipmap {
    public static let firstTextureIndex = 20
    public static let uniformBufferIndex = 12

    /// Off: the terrain shades exactly as it did before the surface map existed.
    public var enabled = true
    /// Scales the baked tone (dark patches, highland, old crater floors).
    public var toneStrength: Float = 1
    /// How much brighter than mature soil the freshest ejecta is (0.7 = 1.7x; young lunar ejecta
    /// runs about 1.3-2x its surroundings, and more read as chalky white at the default sun).
    public var ejectaBrightness: Float = 0.7
    /// Albedo lost on steep slopes.
    public var slopeDarkening: Float = 0.16
    /// The shader's hash craterlets bigger than this many texels fade where the map supplies real ones.
    public var craterletCut: Float = 12

    public let config: SurfaceMapConfig
    /// Changing this regenerates every level.
    public var variety = SurfaceVariety.default {
        didSet { if variety != oldValue { generation += 1 } }
    }

    private struct Level {
        var texture: MTLTexture?
        var minX = 0.0, minZ = 0.0
        /// What is being generated (or was last requested).
        var targetX = Double.nan, targetZ = Double.nan
        var targetGeneration = -1
        var pending = false
    }

    private let device: MTLDevice
    private let terrain: TerrainConfig
    private var levels: [Level]
    private var generation = 0
    private let queue = DispatchQueue(label: "surface.map", qos: .utility)
    private let lock = NSLock()
    private var finished: [(level: Int, generation: Int, minX: Double, minZ: Double, texture: MTLTexture)] = []
    private let placeholder: MTLTexture

    /// Levels that hold a texture (for the frame-rate overlay and tests).
    public var loadedLevels: Int { levels.reduce(0) { $0 + ($1.texture == nil ? 0 : 1) } }
    /// Levels being generated right now (0 = the map is up to date for the last camera it was given).
    public var pendingLevels: Int { levels.reduce(0) { $0 + ($1.pending ? 1 : 0) } }

    public init(device: MTLDevice, terrain: TerrainConfig, config: SurfaceMapConfig = .default) {
        self.device = device
        self.terrain = terrain
        var c = config
        c.texelSizes = Array(c.texelSizes.prefix(SurfaceMapConfig.maxLevels))
        self.config = c
        levels = [Level](repeating: Level(), count: c.texelSizes.count)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Snorm, width: 1, height: 1, mipmapped: false)
        placeholder = device.makeTexture(descriptor: d)!
        var zero = [Int16](repeating: 0, count: 4)
        placeholder.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 8)
    }

    /// Adopts finished levels and starts regenerating the ones the camera has left behind.
    public func update(camera: SIMD3<Double>, groundHeight: Double) {
        lock.lock()
        let done = finished
        finished.removeAll()
        lock.unlock()
        for item in done {
            levels[item.level].pending = false
            guard item.generation == generation else { continue }
            levels[item.level].texture = item.texture
            levels[item.level].minX = item.minX
            levels[item.level].minZ = item.minZ
        }
        guard enabled else { return }

        let altitude = max(camera.y - groundHeight, 0)
        // Coarsest first: on start-up the whole view gets a map before the near field sharpens
        for index in levels.indices.reversed() {
            if levels[index].pending { continue }
            let texel = config.texelSizes[index]
            // From high up a fine level's texels are far smaller than a pixel: leave it where it is
            if altitude > 3000 * texel && index < levels.count - 1 { continue }
            let extent = config.extent(level: index)
            let l = levels[index]
            let stale = l.targetGeneration != generation || l.targetX.isNaN
                || abs(camera.x - (l.targetX + extent / 2)) > config.recenterFraction * extent
                || abs(camera.z - (l.targetZ + extent / 2)) > config.recenterFraction * extent
            if !stale { continue }
            let origin = config.origin(level: index, cameraX: camera.x, cameraZ: camera.z)
            if l.targetGeneration == generation && l.targetX == origin.x && l.targetZ == origin.z { continue }
            levels[index].targetX = origin.x
            levels[index].targetZ = origin.z
            levels[index].targetGeneration = generation
            levels[index].pending = true
            let terrain = self.terrain, config = self.config, variety = self.variety, generation = self.generation
            let device = self.device
            queue.async { [weak self] in
                // A discarded clipmap (a menu preview's renderer) skips the levels still queued
                if self == nil { return }
                let map = generateSurfaceMapLevel(terrain: terrain, map: config, variety: variety, level: index,
                                                  minX: origin.x, minZ: origin.z)
                let texture = SurfaceClipmap.upload(map, device: device)
                guard let self else { return }
                self.lock.lock()
                self.finished.append((index, generation, origin.x, origin.z, texture))
                self.lock.unlock()
            }
        }
    }

    /// A mipmapped texture of the level (mips averaged on the CPU: slopes and tones filter linearly).
    private static func upload(_ map: SurfaceMapLevel, device: MTLDevice) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Snorm, width: map.resolution,
                                                         height: map.resolution, mipmapped: true)
        d.usage = [.shaderRead]
        let texture = device.makeTexture(descriptor: d)!
        var size = map.resolution
        var texels = map.texels
        var mip = 0
        while true {
            texels.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: mip,
                                withBytes: $0.baseAddress!, bytesPerRow: size * 8)
            }
            if size == 1 || mip + 1 >= texture.mipmapLevelCount { break }
            texels = surfaceMapMip(texels, size: size)
            size = max(1, size / 2)
            mip += 1
        }
        return texture
    }

    /// Placement of every loaded level relative to `camera` (the eye the terrain is drawn from).
    func uniforms(camera: SIMD3<Double>) -> SurfaceMapUniforms {
        var u = SurfaceMapUniforms()
        guard enabled else { return u }
        var placed = [SIMD4<Float>](repeating: .zero, count: SurfaceMapConfig.maxLevels)
        for (i, l) in levels.enumerated() where l.texture != nil {
            placed[i] = [Float(l.minX - camera.x), Float(l.minZ - camera.z),
                         Float(1 / config.extent(level: i)), Float(config.texelSizes[i])]
        }
        u.level0 = placed[0]; u.level1 = placed[1]; u.level2 = placed[2]; u.level3 = placed[3]; u.level4 = placed[4]
        u.params = [Float(config.slopeRange), toneStrength, ejectaBrightness, slopeDarkening]
        u.params2 = [craterletCut, 0, 0, 0]
        return u
    }

    /// Binds the level textures and their placement for the terrain fragment shader.
    func bind(_ enc: MTLRenderCommandEncoder, camera: SIMD3<Double>) {
        var u = uniforms(camera: camera)
        enc.setFragmentBytes(&u, length: MemoryLayout<SurfaceMapUniforms>.stride, index: Self.uniformBufferIndex)
        for i in 0..<SurfaceMapConfig.maxLevels {
            let texture = enabled && i < levels.count ? levels[i].texture : nil
            enc.setFragmentTexture(texture ?? placeholder, index: Self.firstTextureIndex + i)
        }
    }
}
