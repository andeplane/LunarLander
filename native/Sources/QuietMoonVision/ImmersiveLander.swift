// Vision Pro host: the lander in a fully immersive space, drawn by the shared
// Metal renderer through Compositor Services (one dedicated texture per eye).
//
// The player sits in the LM cockpit: the head pose from ARKit world tracking
// is applied on top of the lander's attitude, so looking around works as in a
// real cockpit. Flight input comes from a game controller (GameController
// framework). A plain build on other platforms compiles to nothing.

#if os(visionOS)
import ARKit
import CompositorServices
import GameController
import Metal
import QuartzCore
import simd
import SwiftUI
import QuietMoonAssets
import QuietMoonCore
import QuietMoonRender

/// Layer setup: sRGB colour and reversed-Z depth, one texture per eye, no foveation yet.
public struct QuietMoonLayerConfiguration: CompositorLayerConfiguration {
    public init() {}
    public func makeConfiguration(capabilities: LayerRenderer.Capabilities,
                                  configuration: inout LayerRenderer.Configuration) {
        configuration.depthFormat = .depth32Float
        configuration.colorFormat = .bgra8Unorm_srgb
        configuration.layout = .dedicated
        configuration.isFoveationEnabled = false
    }
}

@available(visionOS 2.0, *)
/// The immersive scene content: `ImmersiveSpace { QuietMoonImmersiveContent() }`.
public struct QuietMoonImmersiveContent: ImmersiveSpaceContent {
    public init() {}
    public var body: some ImmersiveSpaceContent {
        CompositorLayer(configuration: QuietMoonLayerConfiguration()) { layerRenderer in
            let thread = Thread {
                do {
                    let engine = try VisionLanderEngine(layerRenderer: layerRenderer)
                    engine.runLoop()
                } catch {
                    print("QuietMoon: could not start the renderer: \(error)")
                }
            }
            thread.name = "QuietMoon render"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
    }
}

/// Owns the game, the renderer and the frame loop for one LayerRenderer.
@available(visionOS 2.0, *)
final class VisionLanderEngine {
    static let farZ: Float = 100_000
    /// Compositor Services rejects a near plane under 0.1 m (cp_drawable_set_depth_range aborts).
    static let nearZ: Float = 0.1

    let layerRenderer: LayerRenderer
    let renderer: Renderer
    let sampler = TerrainHeightSampler()
    let game: LanderGame
    let input = VisionControllerInput()
    let arSession = ARKitSession()
    let worldTracking = WorldTrackingProvider()
    /// `-autoplay` launch argument: the autopilot flies (simulator checks, demos).
    let autoplay = ProcessInfo.processInfo.arguments.contains("-autoplay")
    private let autopilot = Autopilot()
    private var lastFrameTime = CACurrentMediaTime()
    private let startTime = CACurrentMediaTime()
    private var lastLogTime = 0.0
    /// Head position at the first tracked frame: the player's seated eye, mapped onto the cockpit eye point.
    private var seatOrigin: SIMD3<Double>?

    init(layerRenderer: LayerRenderer) throws {
        self.layerRenderer = layerRenderer
        renderer = try Renderer(device: layerRenderer.device)
        renderer.terrainSampler = sampler
        renderer.loadStandardAssets(QuietMoonAssets.url)
        game = LanderGame(sampler: sampler)
        game.highScores = HighScoreStore()
        let session = arSession, tracking = worldTracking
        Task { try? await session.run([tracking]) }
    }

    func runLoop() {
        while true {
            switch layerRenderer.state {
            case .paused:
                layerRenderer.waitUntilRunning()
                lastFrameTime = CACurrentMediaTime()
                continue
            case .invalidated:
                arSession.stop()
                return
            default:
                autoreleasepool { renderFrame() }
            }
        }
    }

    private func renderFrame() {
        guard let frame = layerRenderer.queryNextFrame() else { return }

        // Update: advance the simulation with the controller state
        frame.startUpdate()
        let now = CACurrentMediaTime()
        let dt = min(now - lastFrameTime, 0.1)
        lastFrameTime = now
        var frameInput = input.read(phase: game.phase)
        if autoplay {
            let restart = frameInput.restart
            frameInput = game.phase == .flying ? autopilot.input(for: game) : LanderInput()
            frameInput.confirm = game.phase == .briefing && now - startTime > 3
            frameInput.restart = restart
        }
        if game.phase == .briefing,
           !renderer.terrain.isReady(at: game.body.position.x, game.body.position.z) {
            frameInput.confirm = false
        }
        _ = game.update(frameDt: dt, input: frameInput)
        _ = game.drainEvents()   // sound and jolts arrive with the audio milestone
        frame.endUpdate()

        guard let timing = frame.predictTiming() else { return }
        LayerRenderer.Clock().wait(until: timing.optimalInputTime)

        frame.startSubmission()
        guard let drawable = frame.queryDrawable() else { return }
        let presentation = LayerRenderer.Clock.Instant.epoch.duration(to: drawable.frameTiming.presentationTime).timeInterval
        let anchor = worldTracking.queryDeviceAnchor(atTimestamp: presentation)
        drawable.deviceAnchor = anchor
        drawable.depthRange = SIMD2(Self.farZ, Self.nearZ)
        let head = anchor?.originFromAnchorTransform ?? matrix_identity_float4x4

        // The cockpit eye of the lander is the immersive origin's anchor point
        let alpha = 1.0
        let (landerPos, landerRot) = game.body.interpolated(alpha: alpha)
        let cockpit = landerPos + landerRot.act(LanderConfig.eyeOffset)
        // Map the head's first tracked position onto the cockpit eye. Assuming a fixed head height
        // put the eye outside the cockpit shell whenever the tracked height differed (the simulator reports ~0 m).
        if seatOrigin == nil, anchor != nil {
            seatOrigin = SIMD3(Double(head.columns.3.x), Double(head.columns.3.y), Double(head.columns.3.z))
        }
        let seat = seatOrigin ?? SIMD3(0, 1.2, 0)

        var scene = SceneState()
        scene.landerPosition = landerPos
        scene.landerOrientation = landerRot
        scene.drawLander = false
        scene.drawCockpit = true
        scene.engineThrottle = game.phase == .flying ? game.body.lastEffectiveThrottle : 0
        scene.padCenter = SIMD3(game.pad.x, game.pad.y, game.pad.z)
        scene.padRadius = game.mission.padRadius
        scene.time = now - startTime

        var views: [Renderer.RenderView] = []
        for (index, view) in drawable.views.enumerated() {
            let eyeFromOrigin = head * view.transform           // tracking origin <- eye
            let local = SIMD3<Double>(Double(eyeFromOrigin.columns.3.x),
                                      Double(eyeFromOrigin.columns.3.y),
                                      Double(eyeFromOrigin.columns.3.z)) - seat
            var camera = Camera()
            camera.position = cockpit + landerRot.act(local)
            let eyeRotation = simd_quatf(simd_float3x3(
                SIMD3(eyeFromOrigin.columns.0.x, eyeFromOrigin.columns.0.y, eyeFromOrigin.columns.0.z),
                SIMD3(eyeFromOrigin.columns.1.x, eyeFromOrigin.columns.1.y, eyeFromOrigin.columns.1.z),
                SIMD3(eyeFromOrigin.columns.2.x, eyeFromOrigin.columns.2.y, eyeFromOrigin.columns.2.z)))
            camera.orientation = landerRot * simd_quatd(vector: SIMD4<Double>(eyeRotation.vector))
            camera.near = Double(Self.nearZ)
            camera.projectionOverride = drawable.computeProjection(viewIndex: index)
            views.append(Renderer.RenderView(camera: camera, color: drawable.colorTextures[index],
                                             depth: drawable.depthTextures[index]))
        }
        // Streaming, LOD and shadows follow the head centre
        scene.camera = views.first?.camera ?? Camera()
        if views.count == 2 {
            scene.camera.position = (views[0].camera.position + views[1].camera.position) / 2
        }

        guard let cmd = renderer.commandQueue.makeCommandBuffer() else { frame.endSubmission(); return }
        if autoplay, now - lastLogTime > 2 {
            lastLogTime = now
            let c = scene.camera.position
            NSLog("QuietMoon t=%.1f phase=%@ lander=(%.1f, %.1f, %.1f) ground=%.1f camera=(%.1f, %.1f, %.1f) anchor=%@",
                  now - startTime, "\(game.phase)", landerPos.x, landerPos.y, landerPos.z,
                  sampler.height(landerPos.x, landerPos.z), c.x, c.y, c.z, anchor == nil ? "none" : "tracked")
        }
        renderer.encode(scene: scene, views: views, groundHeight: sampler.height(landerPos.x, landerPos.z), into: cmd)
        drawable.encodePresent(commandBuffer: cmd)
        cmd.commit()
        frame.endSubmission()
    }
}

/// Maps an extended game controller onto LanderInput (sticks tilt and yaw,
/// triggers throttle, A confirm, B hover hold, X cut, Y restart).
final class VisionControllerInput {
    private var previous: Set<String> = []

    func read(phase: LanderPhase) -> LanderInput {
        var input = LanderInput()
        guard let pad = GCController.current?.extendedGamepad else { return input }
        input.tiltXAxis = Double(pad.leftThumbstick.xAxis.value)
        input.tiltYAxis = Double(pad.leftThumbstick.yAxis.value)
        input.yawAxis = -Double(pad.rightThumbstick.xAxis.value)
        input.throttleUp = pad.rightTrigger.value > 0.2
        input.throttleDown = pad.leftTrigger.value > 0.2
        input.fullThrust = pad.rightShoulder.isPressed && phase == .flying
        var down: Set<String> = []
        if pad.buttonA.isPressed { down.insert("A") }
        if pad.buttonB.isPressed { down.insert("B") }
        if pad.buttonX.isPressed { down.insert("X") }
        if pad.buttonY.isPressed { down.insert("Y") }
        let pressed = down.subtracting(previous)
        previous = down
        input.confirm = pressed.contains("A")
        input.hoverToggle = pressed.contains("B")
        input.cut = pressed.contains("X")
        input.restart = pressed.contains("Y")
        return input
    }
}

private extension Duration {
    /// Seconds as TimeInterval (Apple's samples define this helper; the SDK has none).
    var timeInterval: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) * 1e-18
    }
}
#endif
