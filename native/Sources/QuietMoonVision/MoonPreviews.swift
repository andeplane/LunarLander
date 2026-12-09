// Menu pictures: one still of the Moon per mode, rendered offscreen by the
// shared Metal renderer (the same terrain, rocks, lander and rover the game
// draws), then cached on disk so later launches show them at once.

#if os(visionOS)
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers
import QuietMoonAssets
import QuietMoonCore
import QuietMoonRender

public final class MoonPreviewLoader: @unchecked Sendable {
    /// Bump when a showcase changes so cached pictures are rendered again.
    public static let version = 6
    public let width: Int
    public let height: Int
    private let lock = NSLock()
    private var cancelled = false
    private var running = false

    public init(width: Int = 1920, height: Int = 1152) {
        self.width = width
        self.height = height
    }

    public static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MoonPreviews")
    }

    func cacheURL(_ mode: GameMode) -> URL {
        Self.cacheDirectory.appendingPathComponent("v\(Self.version)-\(mode.rawValue)-\(width)x\(height).png")
    }

    /// Cached pictures, if any (fast; call from anywhere).
    public func cached(_ mode: GameMode) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(cacheURL(mode) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Renders the modes in `modes` on a background thread, one at a time; `deliver` runs on the main queue.
    /// Returns false when an earlier (perhaps cancelled) render is still winding down: ask again shortly.
    @discardableResult
    public func render(_ modes: [GameMode], deliver: @escaping @MainActor (GameMode, CGImage) -> Void) -> Bool {
        lock.lock()
        guard !modes.isEmpty else { lock.unlock(); return true }
        guard !running else { lock.unlock(); return false }
        running = true
        cancelled = false
        lock.unlock()
        let thread = Thread { [self] in
            defer { lock.lock(); running = false; lock.unlock() }
            guard let device = MTLCreateSystemDefaultDevice(), let studio = try? Studio(device: device, width: width, height: height)
            else { return }
            for mode in modes {
                if isCancelled { return }
                guard let image = studio.render(mode, cancelled: { self.isCancelled }) else { return }
                write(image, to: cacheURL(mode))
                DispatchQueue.main.async { MainActor.assumeIsolated { deliver(mode, image) } }
            }
        }
        thread.name = "QuietMoon previews"
        thread.qualityOfService = .userInitiated
        thread.start()
        return true
    }

    /// Stops after the current frame (the immersive space wants the GPU).
    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    private func write(_ image: CGImage, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}

/// A renderer, a terrain and the landing site of mission 1, posed per mode.
private final class Studio {
    let renderer: Renderer
    let sampler = TerrainHeightSampler()
    let target: MTLTexture
    let pad: SIMD3<Double>
    let heading: Double

    init(device: MTLDevice, width: Int, height: Int) throws {
        renderer = try Renderer(device: device)
        renderer.terrainSampler = sampler
        renderer.loadStandardAssets(QuietMoonAssets.url)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw CocoaError(.featureUnsupported) }
        target = texture
        let game = LanderGame(sampler: sampler)
        pad = SIMD3(game.pad.x, game.pad.y, game.pad.z)
        // Low sun from the side, as the immersive modes start
        heading = renderer.lighting.sunAzimuth - .pi / 2
    }

    private static func look(_ d: SIMD3<Double>) -> simd_quatd {
        let n = simd_normalize(d)
        return simd_quatd(angle: atan2(-n.x, -n.z), axis: [0, 1, 0]) * simd_quatd(angle: asin(min(max(n.y, -1), 1)), axis: [1, 0, 0])
    }

    private func ground(_ p: SIMD3<Double>) -> Double { sampler.height(p.x, p.z) }

    /// A camera at `c` aimed so that `subject` sits `shift` metres right of the picture's centre
    /// line and `lift` metres above it.
    private static func frame(_ subject: SIMD3<Double>, from c: SIMD3<Double>, shift: Double, lift: Double = 0,
                              fovDeg: Double) -> Camera {
        let d = subject - c
        let flat = simd_normalize(SIMD3(d.x, 0, d.z))
        let right = SIMD3(-flat.z, 0, flat.x)
        var cam = Camera()
        cam.near = 0.1
        cam.position = c
        cam.orientation = look(subject - right * shift - SIMD3(0, lift, 0) - c)
        cam.fovYRadians = fovDeg * .pi / 180
        return cam
    }

    /// The scene and sun height for a mode's picture. The subject sits right of centre and in the
    /// upper middle: the menu's title is top left and the cards cover the bottom.
    private func showcase(_ mode: GameMode) -> (SceneState, Double) {
        let f = SIMD3(-sin(heading), 0, -cos(heading)), r = SIMD3(cos(heading), 0, -sin(heading))
        let sunAz = renderer.lighting.sunAzimuth
        var scene = SceneState()
        scene.drawCockpit = false
        scene.time = 12
        switch mode {
        case .lander:
            // The LM coming down over the landing site, from a little above it, black sky over the horizon
            var lm = pad + f * 4
            lm.y = ground(lm) + LanderConfig.gearHeight + 10
            var c = lm - f * 17 + r * 7
            c.y = lm.y + 1.5
            scene.landerPosition = lm
            scene.landerOrientation = simd_quatd(angle: heading + 0.35, axis: [0, 1, 0]) * simd_quatd(angle: 0.05, axis: [1, 0, 0])
            scene.drawLander = true
            scene.camera = Self.frame(lm, from: c, shift: 5.0, lift: 2.9, fovDeg: 44)
            return (scene, 17)
        case .explore:
            // High over the crater field with the sun behind the shoulder: lit rims, long shadows, and
            // the parked LM far below for scale
            let lm = SIMD3(pad.x, pad.y + LanderConfig.gearHeight, pad.z)
            scene.landerPosition = lm
            scene.landerOrientation = simd_quatd(angle: heading + 0.9, axis: [0, 1, 0])
            scene.drawLander = true
            let yaw = sunAz + 0.9
            let look = SIMD3(-sin(yaw), 0, -cos(yaw))
            var c = lm - look * 240
            c.y = ground(c) + 55
            scene.camera = Self.frame(lm, from: c, shift: 40, lift: 28, fovDeg: 54)
            return (scene, 14)
        case .rover:
            // The LRV parked by the LM, from low and close; the LM stands behind it
            let lm = SIMD3(pad.x, pad.y + LanderConfig.gearHeight, pad.z)
            scene.landerPosition = lm
            scene.landerOrientation = simd_quatd(angle: heading + 0.9, axis: [0, 1, 0])
            scene.drawLander = true
            let near = pad - f * 9 + r * 7
            let spot = RoverParking.spot(nearX: near.x, z: near.z) { [sampler] x, z in sampler.height(x, z) }
            // Facing across the view, a little toward the camera
            var away = SIMD3(spot.x - lm.x, 0, spot.z - lm.z)
            away = simd_normalize(away)
            let yaw = atan2(-away.x, -away.z) + 2.1
            let rover = RoverBody(ground: TerrainRoverGround(sampler: sampler), spawn: spot, yaw: yaw)
            for _ in 0..<150 { rover.step(dt: 1.0 / 60) }
            scene.rover = RoverPose(position: rover.position, orientation: rover.orientation, lengths: rover.lengths,
                                    angles: rover.angles, spins: rover.spins, drawCrew: true)
            // Swing round so the LM stands off to the left of the rover
            let toCamera = simd_quatd(angle: 0.62, axis: [0, 1, 0]).act(away)
            var c = rover.position + toCamera * 8.5
            c.y = ground(c) + 2.2
            scene.camera = Self.frame(rover.position + SIMD3(0, 0.4, 0), from: c, shift: 2.0, lift: 1.1, fovDeg: 48)
            return (scene, 24)
        }
    }

    /// Renders until the terrain and the surface map around the camera have loaded (the map takes
    /// seconds per level, so without the wait the preview shows soft, even grey ground), then reads
    /// the picture back.
    func render(_ mode: GameMode, cancelled: () -> Bool) -> CGImage? {
        var (scene, sunDeg) = showcase(mode)
        renderer.lighting.sunElevation = sunDeg * .pi / 180
        let groundHeight = ground(scene.camera.position)
        var settled = 0
        for _ in 0..<1200 {
            if cancelled() { return nil }
            renderer.render(scene: scene, target: target, groundHeight: groundHeight)?.waitUntilCompleted()
            let c = scene.camera.position
            let mapReady = !renderer.surface.enabled
                || (renderer.surface.pendingLevels == 0 && renderer.surface.loadedLevels > 0)
            if renderer.terrain.pendingCount == 0 && renderer.terrain.isReady(at: c.x, c.z) && mapReady {
                settled += 1
            } else {
                settled = 0
            }
            if settled >= 12 { break }
            Thread.sleep(forTimeInterval: 0.004)
        }
        scene.time += 0.001
        renderer.render(scene: scene, target: target, groundHeight: groundHeight)?.waitUntilCompleted()
        return readBack()
    }

    private func readBack() -> CGImage? {
        let w = target.width, h = target.height, rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        target.getBytes(&bytes, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                       bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
#endif
