// Vision Pro host: the Moon in a fully immersive space, drawn by the shared
// Metal renderer through Compositor Services (one dedicated texture per eye).
//
// Three modes share one engine, one terrain stream and one renderer:
//   lander   the player sits in the LM cockpit (the existing lander game),
//   explore  free flight (QuietMoonCore.FreeFlight), flying where you look,
//   rover    the Apollo LRV (QuietMoonCore.RoverBody), from the driver's
//            seat or a chase view.
// The head pose from ARKit world tracking is applied on top of each mode's
// rig (cockpit, flyer, rover seat), so looking around works everywhere.
// Flight and driving input come from a game controller and from the player's
// hands (pinch gestures, QuietMoonCore/Hands), which add up; the front end
// talks to the engine through MoonSession. A plain build on other platforms
// compiles to nothing.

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
/// The immersive scene content: `ImmersiveSpace { QuietMoonImmersiveContent(session: session) }`.
public struct QuietMoonImmersiveContent: ImmersiveSpaceContent {
    let session: MoonSession
    public init(session: MoonSession) { self.session = session }

    public var body: some ImmersiveSpaceContent {
        CompositorLayer(configuration: QuietMoonLayerConfiguration()) { [session] layerRenderer in
            // A look-and-pinch anywhere in the space (not on a window) opens the pause menu,
            // so there is always a way out without a controller. While the hands fly the game
            // a pinch is a control instead, and two quick pinches pause.
            layerRenderer.onSpatialEvent = { events in
                if events.contains(where: { $0.phase == .ended }), !session.handGesturesActive { session.send(.pinch) }
            }
            let thread = Thread {
                do {
                    let engine = try VisionMoonEngine(layerRenderer: layerRenderer, session: session)
                    engine.runLoop()
                } catch {
                    print("QuietMoon: could not start the renderer: \(error)")
                    session.send(.ended)
                }
            }
            thread.name = "QuietMoon render"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
    }
}

/// Owns the games, the renderer and the frame loop for one LayerRenderer.
@available(visionOS 2.0, *)
final class VisionMoonEngine {
    static let farZ: Float = 100_000
    /// Compositor Services rejects a near plane under 0.1 m (cp_drawable_set_depth_range aborts).
    static let nearZ: Float = 0.1
    /// Seconds after the last controller input before hand gestures count again.
    static let handsAfterControllerDelay = 3.0

    let layerRenderer: LayerRenderer
    let session: MoonSession
    let renderer: Renderer
    let sampler = TerrainHeightSampler()
    let game: LanderGame
    let controller = VisionControllerInput()
    let hands = VisionHandInput()
    let handControls = HandControls()
    let arSession = ARKitSession()
    let worldTracking = WorldTrackingProvider()
    private let autopilot = Autopilot()
    private var lastFrameTime = CACurrentMediaTime()
    private let startTime = CACurrentMediaTime()
    private var modeStartTime = CACurrentMediaTime()
    private var lastLogTime = 0.0
    private var lastStatusTime = 0.0
    /// Head position at the first tracked frame: the player's seated eye, mapped onto each mode's eye point.
    private var seatOrigin: SIMD3<Double>?
    /// Where the head looked last frame, in the rig's frame (explore flies that way).
    private var headForward = SIMD3<Double>(0, 0, -1)

    // Mode and front-end state
    private var mode: GameMode
    private var restartsSeen = -1
    private var settings = GameSettings()
    private var held = false
    private var controllerConnected = false
    /// Hand gestures are flying the game this frame (tracked, switched on, not on autoplay).
    private var handsOn = false
    /// When the controller was last touched: the hands stand down for a moment after, so
    /// fingers on sticks and triggers are never read as pinches.
    private var lastControllerInput = -Double.infinity
    /// What to draw by the hands, in the tracking space.
    private var handGuides: [HandGuideShape] = []

    // Explore
    private let flight = FreeFlight(position: .zero, baseSpeed: 20)
    private var snapLatched = false

    // Rover
    private lazy var roverGround = TerrainRoverGround(sampler: sampler)
    private var rover: RoverBody?
    private var roverAccumulator = 0.0
    private var roverChase = false
    private var chasePosition = SIMD3<Double>(repeating: 0)
    private var chaseYaw = 0.0
    private var chaseSnap = true

    /// Heading that puts the low sun to the side and Earth up to the right (explore and rover start).
    private var scenicHeading: Double { renderer.lighting.sunAzimuth - .pi / 2 }

    init(layerRenderer: LayerRenderer, session: MoonSession) throws {
        self.layerRenderer = layerRenderer
        self.session = session
        renderer = try Renderer(device: layerRenderer.device)
        renderer.terrainSampler = sampler
        renderer.loadStandardAssets(QuietMoonAssets.url)
        game = LanderGame(sampler: sampler)
        // Autoplay runs leave the player's best scores alone
        if !session.autoplay { game.highScores = HighScoreStore() }
        mode = session.currentMode
        // The session outlives the space: a flag left on by an earlier space would swallow the pause pinch
        session.setHandGestures(active: false)
        let ar = arSession, tracking = worldTracking
        Task { try? await ar.run([tracking]) }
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
                hands.stop()
                session.setHandGestures(active: false)
                session.send(.ended)
                return
            default:
                autoreleasepool { renderFrame() }
            }
        }
    }

    // MARK: Modes

    /// The LM standing on this mission's landing site: scenery for explore and the rover.
    private var parkedLander: (SIMD3<Double>, simd_quatd) {
        (SIMD3(game.pad.x, game.pad.y + LanderConfig.gearHeight, game.pad.z),
         simd_quatd(angle: scenicHeading + 0.9, axis: [0, 1, 0]))
    }

    private func enter(_ newMode: GameMode, now: Double) {
        mode = newMode
        modeStartTime = now
        handControls.reset()
        hands.restartScript()
        switch newMode {
        case .lander:
            game.startMission(game.missionIndex)
            renderer.effects.reset()
        case .explore:
            placeExplorer()
        case .rover:
            let heading = scenicHeading
            let forward = SIMD3(-sin(heading), 0, -cos(heading)), right = SIMD3(cos(heading), 0, -sin(heading))
            // Parked behind and to the right of the LM, facing past it
            let near = parkedLander.0 - forward * 9 + right * 7
            let spot = RoverParking.spot(nearX: near.x, z: near.z) { [sampler] x, z in sampler.height(x, z) }
            if let rover {
                rover.reset(spawn: spot, yaw: heading)
            } else {
                rover = RoverBody(ground: roverGround, spawn: spot, yaw: heading)
            }
            roverAccumulator = 0
            roverChase = settings.roverChaseView
            chaseSnap = true
        }
    }

    private func placeExplorer() {
        flight.baseSpeed = settings.flightSpeed
        flight.place(behind: parkedLander.0, heading: scenicHeading, distance: 46, height: 11)
        snapLatched = false
    }

    // MARK: Frame

    private func renderFrame() {
        guard let frame = layerRenderer.queryNextFrame() else { return }

        // Update: front-end state, controller, simulation
        frame.startUpdate()
        let now = CACurrentMediaTime()
        let dt = min(now - lastFrameTime, 0.1)
        lastFrameTime = now
        let state = session.snapshot()
        settings = state.settings
        renderer.drawRocks = settings.drawRocks
        renderer.drawPebbles = settings.drawPebbles
        renderer.lighting.sunElevation = settings.sunElevationDeg * .pi / 180
        if state.restarts != restartsSeen || state.mode != mode {
            restartsSeen = state.restarts
            enter(state.mode, now: now)
        }
        held = state.held
        let pad = controller.poll()
        controllerConnected = pad.connected
        if pad.pressed.contains(.menu) { session.send(.menuButton) }
        if held && pad.pressed.contains(.a) { session.send(.confirm) }
        if pad.isActive { lastControllerInput = now }
        let handsNow = settings.handControls && !session.autoplay && hands.isRunning
            && now - lastControllerInput > Self.handsAfterControllerDelay
        if handsNow != handsOn {
            handsOn = handsNow
            session.setHandGestures(active: handsNow)
        }
        handControls.swapHands = settings.swapHands
        handGuides = []
        var handsFrame: HandsFrame?
        if handsOn && !held {
            handsFrame = hands.read(mode: mode, dt: dt, head: seatOrigin ?? SIMD3(0, 1.2, 0),
                                    flying: game.phase == .flying)
        } else {
            // Behind a panel the hands press buttons: forget the grabs, and make them open up before the next one
            handControls.reset()
        }
        let t = now - modeStartTime
        var roverAlpha = 1.0
        if !held {
            switch mode {
            case .lander: updateLander(pad, handsFrame, dt: dt, t: t)
            case .explore: updateExplore(pad, handsFrame, dt: dt, t: t)
            case .rover: roverAlpha = updateRover(pad, handsFrame, dt: dt, t: t)
            }
        }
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
        // Map the head's first tracked position onto the rig's eye point. Assuming a fixed head height
        // put the eye outside the cockpit shell whenever the tracked height differed (the simulator reports ~0 m).
        if seatOrigin == nil, anchor != nil {
            seatOrigin = SIMD3(Double(head.columns.3.x), Double(head.columns.3.y), Double(head.columns.3.z))
        }
        let seat = seatOrigin ?? SIMD3(0, 1.2, 0)
        headForward = -SIMD3(Double(head.columns.2.x), Double(head.columns.2.y), Double(head.columns.2.z))

        var scene = SceneState()
        scene.time = now - startTime
        scene.paused = held   // dust and tracks freeze with the game
        let rig = makeRig(&scene, roverAlpha: roverAlpha, dt: held ? 0 : dt)
        // The hand guides ride the same rig as the eyes, so they sit at the player's real hands
        scene.markers = handGuides.map { shape in
            SceneMarker(position: rig.position + rig.orientation.act(shape.center - seat),
                        orientation: rig.orientation * shape.orientation,
                        size: SIMD3(Float(shape.size.x), Float(shape.size.y), Float(shape.size.z)), color: shape.color)
        }

        var views: [Renderer.RenderView] = []
        for (index, view) in drawable.views.enumerated() {
            let eyeFromOrigin = head * view.transform           // tracking origin <- eye
            let local = SIMD3<Double>(Double(eyeFromOrigin.columns.3.x),
                                      Double(eyeFromOrigin.columns.3.y),
                                      Double(eyeFromOrigin.columns.3.z)) - seat
            var camera = Camera()
            camera.position = rig.position + rig.orientation.act(local)
            let eyeRotation = simd_quatf(simd_float3x3(
                SIMD3(eyeFromOrigin.columns.0.x, eyeFromOrigin.columns.0.y, eyeFromOrigin.columns.0.z),
                SIMD3(eyeFromOrigin.columns.1.x, eyeFromOrigin.columns.1.y, eyeFromOrigin.columns.1.z),
                SIMD3(eyeFromOrigin.columns.2.x, eyeFromOrigin.columns.2.y, eyeFromOrigin.columns.2.z)))
            camera.orientation = rig.orientation * simd_quatd(vector: SIMD4<Double>(eyeRotation.vector))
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
        let ground = sampler.height(scene.camera.position.x, scene.camera.position.z)
        log(now: now, scene: scene, ground: ground, tracked: anchor != nil)
        publishStatus(now: now)
        renderer.encode(scene: scene, views: views, groundHeight: ground, into: cmd)
        drawable.encodePresent(commandBuffer: cmd)
        cmd.commit()
        frame.endSubmission()
    }

    // MARK: Lander

    private func updateLander(_ pad: ControllerFrame, _ handsFrame: HandsFrame?, dt: Double, t: Double) {
        var input = VisionControllerInput.landerInput(pad, phase: game.phase, invertTilt: settings.invertY)
        if let handsFrame {
            // The hands add to the controller: tilt and twist steer, the lever hand sets the throttle
            let engine = game.body.engine
            let command = handControls.lander(handsFrame, dt: dt, flying: game.phase == .flying,
                                              throttle: engine.hoverHold ? game.body.lastEffectiveThrottle : engine.lever,
                                              steering: settings.handSteering)
            input.tiltXAxis += command.tiltX
            input.tiltYAxis += command.tiltY
            input.yawAxis += command.yaw
            if let throttle = command.throttle { input.throttleAbsolute = throttle }
            input.confirm = input.confirm || command.confirm
            input.hoverToggle = input.hoverToggle || command.hoverToggle
            if command.pause { session.send(.menuButton) }
            handGuides = handControls.landerGuides(command)
        }
        if session.autoplay {
            let restart = input.restart
            input = game.phase == .flying ? autopilot.input(for: game) : LanderInput()
            input.confirm = game.phase == .briefing && t > 3
            input.restart = restart
        }
        if game.phase == .briefing,
           !renderer.terrain.isReady(at: game.body.position.x, game.body.position.z) {
            input.confirm = false
        }
        let previous = (game.missionIndex, game.phase)
        _ = game.update(frameDt: dt, input: input)
        // A restart or a new mission starts at the pad again: last attempt's dust, swept ground and tracks go
        if game.phase == .briefing && (previous.1 != .briefing || previous.0 != game.missionIndex) {
            renderer.effects.reset()
        }
        _ = game.drainEvents()   // sound and jolts arrive with the audio milestone
    }

    // MARK: Explore

    /// Smooth (about 80°/s) or 30° snap turns from a stick's x axis. Returns the yaw change.
    private func turn(_ x: Double, dt: Double) -> Double {
        if settings.snapTurn {
            if abs(x) > 0.6, !snapLatched {
                snapLatched = true
                return -(x > 0 ? 1 : -1) * 30 * .pi / 180
            }
            if abs(x) < 0.3 { snapLatched = false }
            return 0
        }
        return -x * 1.4 * dt
    }

    private func updateExplore(_ pad: ControllerFrame, _ handsFrame: HandsFrame?, dt: Double, t: Double) {
        let height: (Double, Double) -> Double = { [sampler] x, z in sampler.height(x, z) }
        if session.autoplay {
            // A slow, level cruise with a gentle turn, climbing to about 30 m
            flight.yaw += 0.05 * dt
            var move = flight.forward * (t > 2 ? 0.5 : 0)
            move.y = flight.altitude < 30 ? 0.25 : 0
            flight.step(dt: dt, move: move, ground: height)
            return
        }
        var hand = ExploreHandCommand()
        if let handsFrame {
            hand = handControls.explore(handsFrame, dt: dt)
            if hand.pause { session.send(.menuButton) }
            handGuides = handControls.exploreGuides(hand)
        }
        let turnAxis = pad.rightStick.x + hand.turn
        flight.yaw += turn(min(max(turnAxis, -1), 1), dt: dt)
        if pad.pressed.contains(.dpadUp) { flight.scaleSpeed(by: 1.5) }
        if pad.pressed.contains(.dpadDown) { flight.scaleSpeed(by: 1 / 1.5) }
        if pad.pressed.contains(.y) { placeExplorer() }
        // Fly where you look: the stick's forward follows the gaze, sideways stays level
        let look = flight.orientation.act(headForward)
        var flat = SIMD3(look.x, 0, look.z)
        flat = simd_length(flat) > 1e-3 ? simd_normalize(flat) : flight.forward
        let right = SIMD3(-flat.z, 0, flat.x)
        var move = look * pad.leftStick.y + right * pad.leftStick.x
        move.y += pad.rightTrigger - pad.leftTrigger
        // A pushed hand flies the way it was pushed, in the flyer's frame
        move += flight.orientation.act(hand.move)
        flight.step(dt: dt, move: move, boost: pad.rightShoulder || hand.boost, ground: height)
    }

    // MARK: Rover

    private func recoverRover() {
        guard let rover else { return }
        let p = rover.position
        let spot = RoverParking.spot(nearX: p.x, z: p.z) { [sampler] x, z in sampler.height(x, z) }
        rover.reset(spawn: spot, yaw: -rover.bearing)
        chaseSnap = true
    }

    /// Steps the rover at 60 Hz; returns the interpolation alpha.
    private func updateRover(_ pad: ControllerFrame, _ handsFrame: HandsFrame?, dt: Double, t: Double) -> Double {
        guard let rover else { return 1 }
        var hand = RoverHandCommand()
        if let handsFrame {
            hand = handControls.rover(handsFrame, dt: dt)
            if hand.pause { session.send(.menuButton) }
            handGuides = handControls.roverGuides(hand)
        }
        var throttle = min(max(pad.rightTrigger - pad.leftTrigger + hand.throttle, -1), 1)
        var steer = min(max(-pad.leftStick.x + hand.steer, -1), 1)
        var brake = pad.held.contains(.buttonB)
        if pad.pressed.contains(.x) || hand.toggleView {
            roverChase.toggle()
            chaseSnap = true
        }
        if pad.pressed.contains(.y) { recoverRover() }
        if session.autoplay {
            // Unattended runs: an easy slalom once the ground under the rover has streamed in
            let ready = renderer.terrain.isReady(at: rover.position.x, rover.position.z)
            throttle = ready && t > 3 ? 1 : 0
            steer = sin(t * 0.35) * 0.6
            brake = !ready
        }
        rover.throttle = throttle
        rover.steer = steer
        rover.brake = brake
        let step = 1.0 / 60
        roverAccumulator = min(roverAccumulator + dt, step * 6)
        while roverAccumulator >= step {
            rover.step(dt: step)
            roverAccumulator -= step
        }
        if rover.position.y < sampler.height(rover.position.x, rover.position.z) - 2 { recoverRover() }
        return roverAccumulator / step
    }

    // MARK: Rig and scene

    /// Fills the mode's scene and returns the rig the head pose is applied to (eye point and frame).
    private func makeRig(_ scene: inout SceneState, roverAlpha: Double, dt: Double) -> (position: SIMD3<Double>, orientation: simd_quatd) {
        scene.drawCockpit = false
        scene.engineThrottle = 0
        switch mode {
        case .lander:
            let (landerPos, landerRot) = game.body.interpolated(alpha: 1)
            scene.landerPosition = landerPos
            scene.landerOrientation = landerRot
            scene.drawLander = false
            scene.drawCockpit = true
            scene.engineThrottle = game.phase == .flying ? game.body.lastEffectiveThrottle : 0
            scene.padCenter = SIMD3(game.pad.x, game.pad.y, game.pad.z)
            scene.padRadius = game.mission.padRadius
            return (landerPos + landerRot.act(LanderConfig.eyeOffset), landerRot)
        case .explore:
            let (lm, lmRot) = parkedLander
            scene.landerPosition = lm
            scene.landerOrientation = lmRot
            scene.drawLander = true
            return (flight.position, flight.orientation)
        case .rover:
            let (lm, lmRot) = parkedLander
            scene.landerPosition = lm
            scene.landerOrientation = lmRot
            scene.drawLander = true
            guard let rover else { return (flight.position, flight.orientation) }
            let position = rover.interpolatedPosition(roverAlpha), orientation = rover.interpolatedOrientation(roverAlpha)
            scene.rover = RoverPose(position: position, orientation: orientation, lengths: rover.lengths,
                                    angles: rover.angles, spins: rover.spins, drawCrew: roverChase)
            if !roverChase {
                return (position + orientation.act(RoverConfig.driverEye), orientation)
            }
            // Chase view: level (yaw only, easier on the stomach), easing behind the rover
            let wantYaw = -rover.bearing
            var delta = wantYaw - chaseYaw
            delta = atan2(sin(delta), cos(delta))
            chaseYaw = chaseSnap ? wantYaw : chaseYaw + delta * (1 - exp(-2.5 * dt))
            let back = SIMD3(sin(chaseYaw), 0, cos(chaseYaw))
            var goal = position + SIMD3(0, 0.6, 0) + back * 6.5 + SIMD3(0, 1.9, 0)
            goal.y = max(goal.y, sampler.height(goal.x, goal.z) + 1.6)
            chasePosition = chaseSnap ? goal : chasePosition + (goal - chasePosition) * (1 - exp(-5 * dt))
            chaseSnap = false
            return (chasePosition, simd_quatd(angle: chaseYaw, axis: [0, 1, 0]))
        }
    }

    private func publishStatus(now: Double) {
        guard now - lastStatusTime > 0.25 else { return }
        lastStatusTime = now
        var s = MoonStatus()
        s.mode = mode
        s.controllerConnected = controllerConnected
        s.handGestures = handsOn
        s.landerPhase = game.phase
        s.missionIndex = game.missionIndex
        switch mode {
        case .lander:
            s.altitude = game.body.altitudeAGL
            s.speed = -game.body.velocity.y
        case .explore:
            s.altitude = flight.position.y - sampler.height(flight.position.x, flight.position.z)
            s.speed = flight.speed
        case .rover:
            s.speed = abs(rover?.speed ?? 0)
            s.distance = rover?.distance ?? 0
        }
        session.publish(s)
    }

    private func log(now: Double, scene: SceneState, ground: Double, tracked: Bool) {
        guard session.autoplay || MoonHands.scripted, now - lastLogTime > 2 else { return }
        lastLogTime = now
        let c = scene.camera.position
        NSLog("QuietMoon t=%.1f mode=%@ held=%d phase=%@ camera=(%.1f, %.1f, %.1f) agl=%.1f chunks=%d pending=%d anchor=%@ hands=%d guides=%d lever=%.2f rover=%.1fm",
              now - startTime, mode.rawValue, held ? 1 : 0, "\(game.phase)", c.x, c.y, c.z, c.y - ground,
              renderer.terrain.chunks.count, renderer.terrain.pendingCount, tracked ? "tracked" : "none",
              handsOn ? 1 : 0, scene.markers.count, game.body.engine.lever, rover?.distance ?? 0)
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
