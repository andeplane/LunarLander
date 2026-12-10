// Owns the game, renderer and camera for the macOS host, and publishes HUD
// data for SwiftUI at 10 Hz.

import AppKit
import Combine
import Foundation
import MetalKit
import QuietMoonCore
import QuietMoonRender
import QuietMoonAssets
import ImageIO
import CoreImage
import simd

struct HUDData {
    var phase: LanderPhase = .briefing
    var missionIndex = 0
    var altitudeAGL = 0.0
    var verticalSpeed = 0.0
    var horizontalSpeed = 0.0
    var throttle = 0.0
    var lever = 0.0
    var hoverThrottle = 0.0
    var hoverHold = false
    var fuelFraction = 1.0
    var fuelKg = 0.0
    var tiltDeg = 0.0
    var padDistance = 0.0
    var padBearingDeg = 0.0
    var padRadius = 10.0
    var padMultiplier = 1.0
    var legContacts = 0
    var terrainReady = false
    var cameraMode: LanderCameraMode = .cockpit
    /// Drift, attitude, burn time, readiness and slope for the lander instruments.
    var lander = LanderReadouts()
    var score: ScoreBreakdown?
    var stats = TouchdownStats()
    var crashReason: String?
    var bestScore: Double?
    var bestStars = 0
    var isNewBest = false
    var previousBest: MissionBest?
    var highestUnlocked = 0
    var fps = 0.0
    var frameMs = 0.0
    var triangles = 0
    var chunks = 0
    var pendingChunks = 0
    var autoplay = false
    // Explore (free flight)
    var explore = false
    var exploreSpeed = 0.0
    var exploreAltitude = 0.0
    // Rover
    var driving = false
    var roverSpeed = 0.0
    var roverDistance = 0.0
    var roverBearingDeg = 0.0
    var roverCab = false
    var roverWheelsDown = 0
    var roverStatus = ""
    var roverMouseLook = true
    // Front end
    var hideGameHUD = false
    /// The story campaign is running: the lander's mission briefing and debrief stay hidden.
    var campaign = false
    var showFPS = false
}

final class HUDModel: ObservableObject {
    @Published var data = HUDData()
    /// Lander markers that follow the camera every frame (pad designator).
    let landerOverlay = LanderOverlayModel()
}

final class KeyState {
    private(set) var down: Set<UInt16> = []
    private var pressedThisFrame: Set<UInt16> = []
    private var blocked: Set<UInt16> = []
    func keyDown(_ code: UInt16, isRepeat: Bool) {
        if blocked.contains(code) { return }
        if !isRepeat { pressedThisFrame.insert(code) }
        down.insert(code)
    }
    func keyUp(_ code: UInt16) { down.remove(code); blocked.remove(code) }
    func isDown(_ code: UInt16) -> Bool { down.contains(code) }
    func consumePressed() -> Set<UInt16> {
        let p = pressedThisFrame
        pressedThisFrame.removeAll()
        return p
    }
    func releaseAll() { down.removeAll(); blocked.removeAll() }
    /// Keys held right now count as up until they are released and pressed again (photo mode).
    func blockHeld() { blocked.formUnion(down); down.removeAll(); pressedThisFrame.removeAll() }
}

enum Key {
    static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, h: UInt16 = 4, x: UInt16 = 7, c: UInt16 = 8, v: UInt16 = 9
    static let m: UInt16 = 46, q: UInt16 = 12, w: UInt16 = 13, e: UInt16 = 14, r: UInt16 = 15, p: UInt16 = 35
    static let returnKey: UInt16 = 36, space: UInt16 = 49, escape: UInt16 = 53, tab: UInt16 = 48
    static let shift: UInt16 = 56, rightShift: UInt16 = 60
    static let slash: UInt16 = 44, one: UInt16 = 18, two: UInt16 = 19, three: UInt16 = 20
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let f: UInt16 = 3, z: UInt16 = 6, t: UInt16 = 17, four: UInt16 = 21, five: UInt16 = 23
    /// The number row, 1 to 9 (orbit time warp).
    static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
}

final class GameController: NSObject, MTKViewDelegate {
    let renderer: Renderer
    let sampler = TerrainHeightSampler()
    let game: LanderGame
    let keys = KeyState()
    let hud = HUDModel()
    let front: FrontEndModel
    let photo = PhotoMode()
    let landerScreens = LanderScreensModel()
    /// --keys and --ui-shot (HeadlessInput.swift).
    let scripted = ScriptedInput()
    /// Gives keyboard focus back to the Metal view after a menu click.
    var focusGame: () -> Void = {}
    let options: LaunchOptions

    private var lastTime = CACurrentMediaTime()
    private let startTime = CACurrentMediaTime()
    private var frameCount = 0
    private var fpsWindowStart = CACurrentMediaTime()
    private var frameTimeSum = 0.0
    private var lastHUD = 0.0
    private var lastLog = 0.0
    /// Real time per frame since the last log line (the fps figure follows the run's clock,
    /// which --fixed-step detaches from real time).
    private var wallLogStart = CACurrentMediaTime()
    private var wallLogFrames = 0
    /// Time the GPU spent executing headless frames since the last log line
    private var gpuLogSeconds = 0.0
    /// --bench-effects: GPU seconds of the frames drawn with and without the effects since the last log line
    private var benchFrame = 0
    private var benchEffects: [Double] = []
    private var benchPlain: [Double] = []
    private var benchmarkFrames = 0
    private var benchmarkTime = 0.0
    private var autopilot = Autopilot()
    private var autoplayLaunched = false
    let audio: LanderAudioHost
    private var jolt = 0.0
    private var shakeTime = 0.0

    // Explore: free flight over the surface (web ExploreMode), started from the mode menu.
    // Its pose (position, yaw, pitch) and speed are kept for the whole app run.
    var exploring = false
    var exploreYaw = 0.0
    var explorePitch = -0.15
    /// Base flight speed in m/s; the scroll wheel scales it, Shift multiplies it by 3.
    var exploreSpeed = 50.0
    private var exploreVelocity = SIMD3<Double>(repeating: 0)
    private(set) var explorePosition = SIMD3<Double>(0, 0, 0)
    private(set) var explorePlaced = false
    /// Where the player has been since the rover was last parked: decides whether the rover
    /// stays and where a new one goes (PlayerTrail, RoverStart).
    private(set) var playerTrail = PlayerTrail()
    /// --rover-bearing, until the --drive rover it is for has been made.
    private var launchBearingDeg: Double?
    private var exploreShownSpeed = 0.0, exploreShownAltitude = 0.0

    // Rover (web RoverMode): driving the Apollo LRV, started from the mode menu.
    var driving = false
    private(set) var rover: RoverBody?
    private lazy var roverSupport = RoverSupport(sampler: sampler, renderer: renderer, options: options)
    private var roverGround: RoverRockGround { roverSupport.ground }
    private var roverAccumulator = 0.0
    var roverCab = false
    /// Chase camera orbit around the rover (drag to turn it).
    var roverAzimuth = 2.2
    var roverElevation = 0.22
    var roverTouchedOrbit = false
    private var roverCamera = SIMD3<Double>(repeating: 0)
    private var roverCameraSnap = true
    private(set) var viewAspect = 1.6

    /// Cockpit glance (V held): extra down-pitch, eased at 4/s.
    private var glance = 0.0
    private var glanceRate = 4.0 / 120
    /// Captures or releases the mouse for FPS look (set by the Metal view).
    var setMouseCapture: (Bool) -> Void = { _ in }
    /// Rover cab mouse look: target and eased angles (yaw, pitch offsets, ±15°).
    var cabLookTarget = SIMD2<Double>(0, 0)
    private var cabLook = SIMD2<Double>(0, 0)

    // The Long Quiet, phase 2: the trail by buggy (Trail/TrailMode.swift, run by Trail/TrailHost.swift)
    var trail: TrailMode?
    let trailHUD = TrailHUDModel()

    // Orbital descent (web orbit.html): see OrbitMode.swift
    var orbiting = false
    let orbitHUD = OrbitHUDModel()
    private(set) lazy var orbit: OrbitMode? = makeOrbit()
    var orbitCameraScripted = false

    // The story campaign (Campaign/CampaignController.swift). Scripted runs (headless, autoplay,
    // --campaign) never read or write the player's saved campaign, for the whole run.
    private(set) lazy var campaign = CampaignController(
        store: CampaignStore(defaults: options.offscreen || options.autoplay || options.campaign != nil ? nil : .standard))
    /// Kaia on foot (campaign phases): the walker and its camera replace the mode's camera.
    var onFoot: OnFootWalker?
    /// Phases set this while on foot so a click captures the mouse for look.
    var onFootLookEnabled: Bool { onFoot != nil && lowRoad == nil && !front.blocksGame }
    /// The Long Quiet's low road (phase 4, GettingHome/HomePhase.swift) while it flies: its own
    /// instruments, and drags and scrolls turn its camera.
    let lowRoadHUD = LowRoadHUDModel()
    weak var lowRoad: LowRoadMode?

    // Orbit camera
    var orbitYawOffset = 0.0
    var orbitPitch = 0.35
    var orbitDistance = 16.0

    init(device: MTLDevice, options: LaunchOptions) throws {
        self.options = options
        // Headless runs never read or write the player's saved settings, tips-seen counts or mute:
        // they start from the defaults, in a store that is only memory
        let store: PreferenceStore = options.offscreen ? InMemoryPreferenceStore() : DefaultsStore()
        front = FrontEndModel(store: store)
        // Headless and benchmark runs stay silent (they often run unattended)
        audio = LanderAudioHost(enabled: !options.offscreen && options.benchmarkSeconds == 0 && !options.noAudio, store: store)
        renderer = try Renderer(device: device)
        renderer.terrainSampler = sampler
        renderer.effects.enabled = !options.noEffects
        game = LanderGame(sampler: sampler)
        // Autoplay and headless runs leave the player's best scores alone
        if !options.autoplay && !options.offscreen { game.highScores = HighScoreStore() }
        if options.mission > 0 { game.startMission(options.mission) }
        exploring = options.explore
        super.init()
        // --rover-bearing turns the --drive rover only, not one the campaign or the menu makes later
        launchBearingDeg = options.drive ? options.roverBearingDeg : nil
        if options.drive { toggleDriving() }
        if options.orbit { _ = startOrbit() }
        setUpFrontEnd()
        setUpLanderScreens()
        renderer.loadStandardAssets(QuietMoonAssets.url, rocks: !options.noRocks, pebbles: !options.noPebbles)
        if let deg = options.sunElevationDeg { renderer.lighting.sunElevation = deg * .pi / 180 }
        applySurfaceOptions()
        hud.data.autoplay = options.autoplay
        // After the renderer and the Sun options, so the lighting it restores later is the run's own
        if options.campaign != nil {
            campaign.autoCards = options.autoplay ? 1.5 : nil
            campaign.logStory = options.offscreen || options.autoplay
            enterCampaign()
            campaign.start(game: self, newGame: true, phase: options.campaignPhase, checkpoint: options.campaignCheckpoint)
            syncMode()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func gatherInput() -> LanderInput {
        // ↑/↓/Tab and Return on the menus (MenuKeys.swift); the rest are the shortcuts below
        var pressed = menuKeys(keys.consumePressed())
        if pressed.contains(Key.escape) { handleEscape() }
        switch front.screen {
        case .menu:
            if front.menuPage == .main {
                if pressed.contains(Key.returnKey) || pressed.contains(Key.space) { front.menuPage = .modes }
            } else {
                if pressed.contains(Key.one) { front.start(.explore) }
                if pressed.contains(Key.two) { front.start(.lander) }
                if pressed.contains(Key.three) { front.start(.orbit) }
                if pressed.contains(Key.four) { front.start(.rover) }
                if pressed.contains(Key.five) { front.startCampaign(front.hasSavedCampaign ? false : true) }
            }
            return LanderInput()
        case .paused, .settings:
            if front.screen == .paused, !orbiting, pressed.contains(Key.p) { enterPhotoMode() }
            return LanderInput()
        case .photo:
            photoKeys(pressed)
            return LanderInput()
        case .playing:
            if front.intro {
                if pressed.contains(Key.returnKey) || pressed.contains(Key.space) { front.beginMode() }
                return LanderInput()
            }
            // Story cards take Return; a phase may take keys (E to interact) before the mode sees them
            if campaign.handleKeys(&pressed, game: self) || front.storyCard { return LanderInput() }
        }
        if pressed.contains(Key.slash) { front.showControls.toggle() }
        if missionPickerActive { handleMissionPickerKeys(pressed); return LanderInput() }
        if !orbiting, pressed.contains(Key.p) { enterPhotoMode(); return LanderInput() }

        if orbiting {
            orbit?.handleKeys(pressed: pressed, keys: keys)
            return LanderInput()
        }
        if driving && !exploring {
            if pressed.contains(Key.c) { toggleRoverCab() }
            if pressed.contains(Key.r) { recoverRover(); trail?.recovered() }
            return LanderInput()
        }
        if exploring || onFoot != nil { return LanderInput() }
        // V: glance down at the instruments (hold), eased like LanderMode
        let glanceTarget = keys.isDown(Key.v) ? 1.0 : 0.0
        glance += max(-glanceRate, min(glanceRate, glanceTarget - glance))
        if pressed.contains(Key.m) { audio.toggleMuted(); front.muted = audio.muted }
        // Mission select on the briefing: ←/→ through the unlocked missions
        if game.phase == .briefing, pressed.contains(Key.left) || pressed.contains(Key.right) {
            let unlocked = (game.highScores?.highestCompletedMission() ?? 98) + 1
            let next = game.missionIndex + (pressed.contains(Key.right) ? 1 : -1)
            if next >= 0 && next <= unlocked {
                game.startMission(next)
                renderer.effects.reset()
            }
        }
        var input = LanderInput()
        input.tiltForward = keys.isDown(Key.w)
        input.tiltBack = keys.isDown(Key.s)
        input.tiltLeft = keys.isDown(Key.a)
        input.tiltRight = keys.isDown(Key.d)
        input.yawLeft = keys.isDown(Key.q) || keys.isDown(Key.left)
        input.yawRight = keys.isDown(Key.e) || keys.isDown(Key.right)
        input.throttleUp = keys.isDown(Key.up)
        input.throttleDown = keys.isDown(Key.down)
        input.fullThrust = keys.isDown(Key.space) && game.phase == .flying
        input.cut = pressed.contains(Key.x)
        input.hoverToggle = pressed.contains(Key.h)
        input.cameraCycle = pressed.contains(Key.c)
        input.restart = pressed.contains(Key.r)
        input.confirm = pressed.contains(Key.returnKey) || (pressed.contains(Key.space) && game.phase != .flying)
        applyLanderScreenClicks(to: &input)
        // A single tap of up/down nudges the lever by one 5% step (holding slews it)
        if pressed.contains(Key.up) && input.throttleAbsolute == nil {
            input.throttleAbsolute = min(game.body.engine.lever + LanderConfig.throttleStep, 1)
        } else if pressed.contains(Key.down) {
            input.throttleAbsolute = max(game.body.engine.lever - LanderConfig.throttleStep, 0)
        }
        return input
    }

    // MARK: Front end (menu, pause, settings, intros, tips)

    private func setUpFrontEnd() {
        front.muted = audio.muted
        if exploring { playerTrail.entered(.explore) }
        // Scripted and headless runs go straight into play
        let scripted = options.autoplay || options.explore || options.drive || options.orbit || options.mission > 0 || options.offscreen
            || options.campaign != nil
            || options.benchmarkSeconds > 0 || !options.poses.isEmpty
        front.screen = scripted && options.menuScript == nil ? .playing : .menu
        if options.menuScript != nil { front.menuPage = .modes }
        syncMode()
        front.start = { [weak self] mode in self?.startMode(mode) }
        front.beginMode = { [weak self] in
            guard let self else { return }
            front.intro = false
            front.queueTips(for: front.mode)
            focusGame()
            // START FLYING doubles as the pointer-lock click
            if exploring { setMouseCapture(true) }
        }
        front.resume = { [weak self] in
            guard let self else { return }
            front.screen = .playing
            focusGame()
            // Like ExploreMode.resumeMouseLook
            if exploring && !front.intro { setMouseCapture(true) }
        }
        front.mainMenu = { [weak self] in
            guard let self else { return }
            setMouseCapture(false)
            front.screen = .menu
            front.intro = false
            front.showControls = false
            front.clearTips()
            leaveCampaign()
            exploring = false
            driving = false
            orbiting = false
            audio.synth?.silence()
            front.hasSavedCampaign = campaign.resumable
            focusGame()
        }
        front.hasSavedCampaign = campaign.resumable
        front.startCampaign = { [weak self] newGame in
            guard let self else { return }
            setMouseCapture(false)
            front.hoverMode = nil
            front.menuPage = .main
            front.clearTips()
            front.showControls = false
            front.intro = false
            front.screen = .playing
            exploring = false
            driving = false
            orbiting = false
            enterCampaign()
            campaign.start(game: self, newGame: newGame)
            syncMode()
            focusGame()
        }
        front.restartCheckpoint = { [weak self] in
            guard let self else { return }
            front.screen = .playing
            campaign.restartFromCheckpoint(game: self)
            syncMode()
            focusGame()
        }
        front.enterPhoto = { [weak self] in self?.enterPhotoMode() }
        front.toggleMute = { [weak self] in
            guard let self else { return }
            audio.toggleMuted()
            front.muted = audio.muted
        }
    }

    func syncMode() {
        front.mode = orbiting ? .orbit : (exploring ? .explore : (driving ? .rover : .lander))
    }

    private func startMode(_ mode: PlayMode) {
        leaveCampaign()
        onFoot = nil
        setMouseCapture(false)
        front.hoverMode = nil
        front.menuPage = .main
        front.clearTips()
        front.showControls = false
        front.screen = .playing
        orbiting = false
        switch mode {
        case .orbit:
            exploring = false
            driving = false
            if startOrbit() {
                front.intro = true
            } else {
                front.screen = .menu
            }
        case .explore:
            driving = false
            exploring = true
            // The pose is kept from the last visit; only the momentum is dropped
            exploreVelocity = .zero
            playerTrail.entered(.explore)
            front.intro = true
        case .lander:
            exploring = false
            driving = false
            game.startMission(game.missionIndex)
            openMissionPicker(reset: false)
            renderer.effects.reset()
            playerTrail.entered(.lander)
            front.intro = false
            front.queueTips(for: .lander)
        case .rover:
            exploring = false
            // Back from somewhere else: the rover is parked afresh where the player last was
            if !playerTrail.keepsRover(landerOnGround: landerOnGround) { rover = nil; driving = false }
            if !driving { toggleDriving() }
            // Every drive from the menu starts a new trip (the web builds a new rover each time)
            rover?.beginTrip()
            playerTrail.parked()
            roverCameraSnap = true
            front.intro = true
        }
        syncMode()
        focusGame()
    }

    private func handleEscape() {
        switch front.screen {
        case .menu:
            if front.menuPage == .modes { front.hoverMode = nil; front.menuPage = .main }
        case .settings: front.screen = front.settingsReturn
        case .paused: front.resume()
        case .photo: exitPhotoMode()
        case .playing:
            if closeMissionPickerToMenu() { return }
            if front.intro { front.mainMenu() }
            else if front.showControls { front.showControls = false }
            else { pauseGame() }
        }
    }

    // MARK: Menu backdrop: a slow flight over the Moon from night into day; hovering a mode shows it.

    private var menuStart = 0.0
    private var wasInMenu = false
    private var menuCam: Camera?
    private var menuHeight = 0.0
    private var showcase: (anchor: SIMD3<Double>, yaw: Double, mode: PlayMode, since: Double)?
    private var showcaseRover: RoverPose?

    private func menuFlight(_ t: Double) -> Camera {
        let heading = 0.6
        let d = SIMD3(-sin(heading), 0, -cos(heading))
        let side = SIMD3(cos(heading), 0, -sin(heading))
        let start = SIMD3(game.pad.x, 0, game.pad.z) - d * 260
        var p = start + d * (9 * t) + side * (45 * sin(t * 0.045))
        // Follow the ground smoothly: look ahead and average
        let ahead = p + d * 60
        let ground = max(sampler.height(p.x, p.z), (sampler.height(ahead.x, ahead.z) + sampler.height(p.x, p.z)) / 2)
        let want = ground + 22 + 8 * sin(t * 0.06)
        menuHeight = menuHeight == 0 ? want : menuHeight + (want - menuHeight) * 0.02
        p.y = menuHeight
        var cam = Camera()
        cam.fovYRadians = 60 * .pi / 180
        cam.position = p
        cam.orientation = simd_quatd(angle: heading + 0.3 * sin(t * 0.035), axis: [0, 1, 0])
            * simd_quatd(angle: -0.11 + 0.04 * sin(t * 0.05), axis: [1, 0, 0])
        cam.near = 0.1
        return cam
    }

    /// Camera for the hovered mode, framed around a spot just ahead of the flight.
    private func showcaseCamera(_ s: (anchor: SIMD3<Double>, yaw: Double, mode: PlayMode, since: Double), time: Double) -> Camera {
        var cam = Camera()
        cam.fovYRadians = 55 * .pi / 180
        cam.near = 0.1
        let a = s.anchor
        let orbit = s.yaw + (time - s.since) * 0.08
        switch s.mode {
        case .explore:
            // High over the plains, looking out to the horizon
            var p = a + SIMD3(sin(orbit), 0, cos(orbit)) * 120
            p.y = sampler.height(p.x, p.z) + 650
            cam.position = p
            // Pitched well down so the crater field below gives the height away
            cam.orientation = simd_quatd(angle: orbit, axis: [0, 1, 0]) * simd_quatd(angle: -0.55, axis: [1, 0, 0])
            cam.fovYRadians = 65 * .pi / 180
        case .lander:
            let target = a + SIMD3(0, LanderConfig.gearHeight + 0.5, 0)
            var p = a + SIMD3(sin(orbit), 0, cos(orbit)) * 17
            p.y = max(sampler.height(p.x, p.z) + 1.6, target.y - 1.5)
            cam.position = p
            cam.orientation = Self.lookRotation(target - p)
        case .orbit:
            // Drawn by the orbit renderer (menuScene); keep the surface camera where it is
            return menuCam ?? cam
        case .rover:
            let target = a + SIMD3(0, 0.9, 0)
            var p = a + SIMD3(sin(orbit), 0, cos(orbit)) * 5.6
            p.y = sampler.height(p.x, p.z) + 1.7
            cam.position = p
            cam.orientation = Self.lookRotation(target - p)
        }
        return cam
    }

    /// Menu scene: night-to-day flight, or the hovered mode; eases between them.
    private func menuScene(_ scene: inout SceneState, time: Double, dt: Double) {
        if !wasInMenu { menuStart = time; menuCam = nil; menuHeight = 0; showcase = nil }
        let t = time - menuStart
        // Sunrise: from below the horizon up to the chosen sun height over ~40 s
        let day = (options.sunElevationDeg ?? front.settings.sunElevationDeg)
        let k = min(max((t - 2) / 38, 0), 1)
        let ease = k * k * (3 - 2 * k)
        renderer.lighting.sunElevation = (-9 + (day + 9) * ease) * .pi / 180

        let flight = menuFlight(t)
        if let hover = front.hoverMode {
            if showcase?.mode != hover {
                // Put the subject on the ground a little ahead of where we are
                let f = flight.forward
                var a = flight.position + SIMD3(f.x, 0, f.z) * 40
                a.y = sampler.height(a.x, a.z)
                let yaw = atan2(flight.position.x - a.x, flight.position.z - a.z)
                showcase = (a, yaw, hover, time)
                if hover == .rover {
                    showcaseRover = RoverPose(position: a + SIMD3(0, RoverConfig.wheelRadius + 0.2, 0),
                                              orientation: simd_quatd(angle: yaw + 2.2, axis: [0, 1, 0]),
                                              lengths: [Double](repeating: 0.2, count: 4), angles: [0, 0, 0, 0], spins: [0, 0, 0, 0])
                }
            }
        } else {
            showcase = nil
        }
        let target = showcase.map { showcaseCamera($0, time: time) } ?? flight
        if var cam = menuCam {
            let rate = 1 - exp(-1.6 * dt)
            cam.position += (target.position - cam.position) * rate
            cam.orientation = simd_slerp(cam.orientation, target.orientation, rate)
            cam.fovYRadians += (target.fovYRadians - cam.fovYRadians) * rate
            let floor = sampler.height(cam.position.x, cam.position.z) + 1
            cam.position.y = max(cam.position.y, floor)
            menuCam = cam
        } else {
            menuCam = target
        }
        scene.camera = menuCam!
        scene.padCenter = nil
        scene.drawCockpit = false
        scene.engineThrottle = 0
        scene.rover = nil
        scene.landerPosition = nil
        if let s = showcase {
            switch s.mode {
            case .lander:
                scene.landerPosition = s.anchor + SIMD3(0, LanderConfig.gearHeight, 0)
                scene.landerOrientation = simd_quatd(angle: s.yaw + 0.8, axis: [0, 1, 0])
                scene.drawLander = true
            case .rover:
                scene.rover = showcaseRover
            case .orbit:
                // The Orbital descent card: the module coasting in its parking orbit
                scene.orbit = orbit?.showcaseScene(dt: dt, aspect: viewAspect)
            case .explore: break
            }
        }
    }

    /// --no-surface-map and --surface-tune.
    private func applySurfaceOptions() {
        let surface = renderer.surface
        surface.enabled = !options.noSurfaceMap
        var variety = surface.variety
        for (key, value) in options.surfaceTune {
            switch key {
            case "tone": surface.toneStrength = Float(value)
            case "ejecta": surface.ejectaBrightness = Float(value)
            case "slope": surface.slopeDarkening = Float(value)
            case "cut": surface.craterletCut = Float(value)
            case "young": variety.youngStart = value
            case "full": variety.youngFull = value
            case "large": variety.largeBonus = value
            case "bowl": variety.floorShare = value
            case "halo": variety.haloExtent = value
            case "rayYouth": variety.rayYouth = value
            case "rayShare": variety.rayShare = value
            case "rayLength": variety.rayLength = value
            case "dark": variety.darkPatch = value
            case "highland": variety.highland = value
            case "floor": variety.oldFloor = value
            default: print("surface-tune: unknown key \(key)")
            }
        }
        surface.variety = variety
    }

    /// Applies saved settings to the renderer (cheap, every frame).
    private func applySettings() {
        let s = front.settings
        renderer.drawRocks = !options.noRocks && s.drawRocks
        renderer.drawPebbles = !options.noPebbles && s.drawPebbles
        // Headless runs take the render scale from the command line only, so stills are repeatable
        renderer.renderScale = Float(options.renderScale ?? (options.offscreen ? 1 : s.renderScale))
        renderer.upscaler = options.upscaler ?? (s.metalFXOn ? .metalFX : .bilinear)
        renderer.contactShading = !options.noContact
        // Headless runs ignore the saved setting (on unless --no-adaptation), so stills are repeatable
        renderer.viewAdaptation.enabled = !options.noAdaptation && (options.offscreen || s.eyeAdaptationOn)
        if front.screen != .menu && !campaign.ownsLighting {
            renderer.lighting.sunElevation = (options.sunElevationDeg ?? s.sunElevationDeg) * .pi / 180
        }
    }

    // MARK: Rover

    private func toggleDriving() {
        driving.toggle()
        guard driving else { return }
        exploring = false
        audio.synth?.silence()
        roverCameraSnap = true
        if rover == nil {
            // Park where the player last was: Explore's spot, beside the landed lander, or else
            // by the landing site (RoverStart, PlayerPlace.swift)
            let start = roverStart()
            let p = start.origin, h = start.yaw
            let side = start.offset
            let spot = findParking(p.x + side.x, p.z + side.z) ?? SIMD3(p.x + side.x, sampler.height(p.x + side.x, p.z + side.z) + 0.9, p.z + side.z)
            let yaw = launchBearingDeg.map { -$0 * .pi / 180 } ?? h
            launchBearingDeg = nil
            rover = RoverBody(ground: roverGround, spawn: spot, yaw: yaw)
            roverSupport.placed(at: spot)
            playerTrail.parked()
        }
    }

    /// The campaign drives a buggy of its own and leaves the lander on its own route: the
    /// player's rover is dropped when it starts and the campaign's when it ends.
    func enterCampaign() {
        rover = nil
        driving = false
        playerTrail.entered(.campaign)
    }

    /// Stops the campaign if it runs (main menu, another mode).
    private func leaveCampaign() {
        let wasActive = campaign.active
        campaign.stop(game: self)
        if wasActive { enterCampaign() }
    }

    /// Drives (or stops driving) the rover, creating it beside the lander the first time.
    func setDriving(_ on: Bool) { if driving != on { toggleDriving() } }

    /// Puts the rover down at `spot`, facing `yaw`, once its ground has streamed in.
    func placeRover(at spot: SIMD3<Double>, yaw: Double) {
        rover?.reset(spawn: spot, yaw: yaw)
        roverSupport.placed(at: spot)
        roverCameraSnap = true
    }

    /// Adds a headless snapshot at run time `time`.
    func queueSnapshot(at time: Double) {
        pendingSnapshots.append(time)
        pendingSnapshots.sort()
    }

    private func toggleRoverCab() {
        roverCab.toggle()
        roverCameraSnap = true
        roverAzimuth = 0.38
        roverElevation = 0.22
        roverTouchedOrbit = false
        cabLookTarget = .zero
        cabLook = .zero
    }

    /// Flattest nearby patch under all four wheels that no boulder stands on (RoverMode.findParking).
    private func findParking(_ x: Double, _ z: Double) -> SIMD3<Double>? {
        roverSupport.findParking(x, z)
    }

    private func recoverRover() {
        guard let rover, roverSupport.recover(rover) else { return }
        roverCameraSnap = true
    }

    private func updateRover(dt: Double, time: Double) -> Double {
        guard let rover else { return 1 }
        // A new rover waits for its ground to stream in, then is parked clear of the boulders
        if roverSupport.preparing { return 1 }
        roverGround.update(x: rover.position.x, z: rover.position.z)
        var throttle = (keys.isDown(Key.w) || keys.isDown(Key.up) ? 1.0 : 0) - (keys.isDown(Key.s) || keys.isDown(Key.down) ? 1.0 : 0)
        var steer = (keys.isDown(Key.a) || keys.isDown(Key.left) ? 1.0 : 0) - (keys.isDown(Key.d) || keys.isDown(Key.right) ? 1.0 : 0)
        var brake = keys.isDown(Key.space)
        if options.autoplay {
            // Unattended runs: an easy slalom once the ground under the rover has streamed in
            let ready = renderer.terrain.isReady(at: rover.position.x, rover.position.z)
            throttle = ready && time > 3 ? 1 : 0
            steer = sin(time * 0.35) * 0.6
            brake = !ready
        }
        if let script = roverSupport.script(rover, time: time) { (throttle, steer, brake) = (script.throttle, script.steer, script.brake) }
        if let orbit = roverSupport.orbit(time: time) { (roverAzimuth, roverElevation, roverTouchedOrbit) = (orbit.x, orbit.y, true) }
        if let trail {
            let c = trail.controls(rover: rover, throttle: throttle, steer: steer, brake: brake, dt: dt)
            (throttle, steer, brake) = (c.throttle, c.steer, c.brake)
            if c.recover {
                if let at = c.recoverAt {
                    // The autopilot lifts it a little way on, past what held it
                    let spot = RoverParking.spot(nearX: at.x, z: at.y) { [sampler] in sampler.height($0, $1) }
                    placeRover(at: spot, yaw: -rover.bearing)
                } else {
                    recoverRover()
                }
                trail.recovered()
            }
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

    private func roverPose(alpha: Double) -> RoverPose? {
        guard let rover else { return nil }
        // Parked once its ground loads, also behind the intro panel, but never while paused or in
        // photo mode, where nothing in the game may move
        if front.screen == .playing, roverSupport.prepare(rover) { roverCameraSnap = true }
        return RoverPose(position: rover.interpolatedPosition(alpha), orientation: rover.interpolatedOrientation(alpha),
                         lengths: rover.lengths, angles: rover.angles, spins: rover.spins, drawCrew: !roverCab,
                         panel: roverSupport.panelReading(rover))
    }

    private static func lookRotation(_ d: SIMD3<Double>) -> simd_quatd {
        let n = simd_normalize(d)
        return simd_quatd(angle: atan2(-n.x, -n.z), axis: [0, 1, 0]) * simd_quatd(angle: asin(min(max(n.y, -1), 1)), axis: [1, 0, 0])
    }

    /// Chase and cab cameras (RoverMode.updateCamera).
    private func roverCameraFor(_ pose: RoverPose, speed: Double, dt: Double) -> Camera {
        var cam = Camera()
        cam.fovYRadians = 60 * .pi / 180
        cam.near = 0.05
        let q = pose.orientation
        if roverCab {
            cam.position = pose.position + q.act(RoverConfig.driverEye)
            if !front.settings.cockpitLook { cabLookTarget = .zero }
            cabLook += (cabLookTarget - cabLook) * (1 - exp(-10 * dt))
            cam.orientation = q * simd_quatd(angle: -cabLook.x, axis: [0, 1, 0])
                * simd_quatd(angle: RoverConfig.cabRestPitch + cabLook.y, axis: [1, 0, 0])
            roverCamera = cam.position
            roverCameraSnap = false
            return cam
        }
        let fwd = q.act(SIMD3<Double>(0, 0, -1))
        let bearing = atan2(fwd.x, -fwd.z)
        if !roverTouchedOrbit && abs(speed) > 0.35 {
            roverAzimuth += (0.21 - roverAzimuth) * (1 - exp(-1.25 * dt))
        }
        let distance = 4.15 * max(1, 0.95 / viewAspect)
        let az = roverAzimuth - bearing
        let target = pose.position + SIMD3(0, 0.46, 0)
        let dir = SIMD3(sin(az) * cos(roverElevation), sin(roverElevation), cos(az) * cos(roverElevation))
        var goal = target + dir * distance
        // Shorten the boom at hills or boulders instead of putting the camera inside them
        if let hit = roverGround.raycast(origin: target, direction: dir, maxDistance: distance) {
            goal = target + dir * max(0.35, hit.t - 0.22)
        }
        roverCamera = roverCameraSnap ? goal : roverCamera + (goal - roverCamera) * (1 - exp(-7 * dt))
        roverCamera.y = max(roverCamera.y, sampler.height(roverCamera.x, roverCamera.z) + 0.2)
        roverCameraSnap = false
        cam.position = roverCamera
        cam.orientation = Self.lookRotation(target - roverCamera)
        return cam
    }

    /// Free-flight camera, a port of src/camera/FlightController.ts: click captures the mouse for
    /// FPS look (0.002 rad/px), W/S fly along the heading, A/D strafe, E/Q up/down, Shift ×3,
    /// scroll scales the 50 m/s base speed (1 to 1000 m/s, ExploreSpeed), all speed shrinks near the ground
    /// (FreeFlight.groundSpeedFactor), velocity eases in (rate 5), descent slows further near the
    /// ground and stops 0.5 m above it. The arrow keys turn the head.
    private func exploreCamera(dt: Double) -> Camera {
        if !explorePlaced {
            // First entry of the app run: near the ground beside the landing site, looking at it
            let start = exploreStart()
            exploreYaw = start.yaw
            explorePitch = start.pitch
            explorePosition = start.position
            exploreVelocity = .zero
            explorePlaced = true
        }
        // Arrow keys: turn and tilt the head
        let turn = 1.6 * dt, tilt = 1.2 * dt
        if keys.isDown(Key.left) { exploreYaw += turn }
        if keys.isDown(Key.right) { exploreYaw -= turn }
        if keys.isDown(Key.up) { explorePitch += tilt }
        if keys.isDown(Key.down) { explorePitch -= tilt }
        explorePitch = min(max(explorePitch, -.pi / 2 + 0.01), .pi / 2 - 0.01)

        var cam = Camera()
        cam.fovYRadians = 70 * .pi / 180
        cam.orientation = simd_quatd(angle: exploreYaw, axis: [0, 1, 0]) * simd_quatd(angle: explorePitch, axis: [1, 0, 0])
        // Movement follows the heading only (pitch does not tilt it)
        let forward = SIMD3(-sin(exploreYaw), 0, -cos(exploreYaw))
        let right = SIMD3(cos(exploreYaw), 0, -sin(exploreYaw))
        var move = SIMD3<Double>.zero
        if keys.isDown(Key.w) { move += forward }
        if keys.isDown(Key.s) { move -= forward }
        if keys.isDown(Key.d) { move += right }
        if keys.isDown(Key.a) { move -= right }
        if keys.isDown(Key.e) { move.y += 1 }
        if keys.isDown(Key.q) { move.y -= 1 }
        if simd_length(move) > 0 { move = simd_normalize(move) }
        let boost = keys.isDown(Key.shift) || keys.isDown(Key.rightShift) ? 3.0 : 1.0
        let speed = exploreSpeed * boost
        // Descending slows near the ground: 100% at 50 m, 50% at 5 m, 25% at 1 m, 0 at 0.5 m
        var ySpeed = 1.0
        let ground = sampler.height(explorePosition.x, explorePosition.z)
        if move.y < 0 {
            let agl = explorePosition.y - ground
            let minAGL = 0.5
            if agl <= minAGL { ySpeed = 0 }
            else if agl <= 1 { ySpeed = 0.25 * (agl - minAGL) / (1 - minAGL) }
            else if agl <= 5 { ySpeed = 0.25 + 0.25 * (agl - 1) / 4 }
            else if agl <= 50 { ySpeed = 0.5 + 0.5 * (agl - 5) / 45 }
        }
        // Speed shrinks near the ground (3 m/s at the floor, full from ~300 m), direction kept
        let scaled = speed * FreeFlight.groundSpeedFactor(altitude: explorePosition.y - ground)
        let target = SIMD3(move.x * scaled, move.y * scaled * ySpeed, move.z * scaled)
        exploreVelocity += (target - exploreVelocity) * (1 - exp(-5 * dt))
        explorePosition.y = max(explorePosition.y, ground + 0.5)
        var next = explorePosition + exploreVelocity * dt
        let nextGround = sampler.height(next.x, next.z)
        if next.y < nextGround + 0.5 {
            next.y = nextGround + 0.5
            if exploreVelocity.y < 0 { exploreVelocity.y = 0 }
        }
        explorePosition = next
        cam.position = explorePosition
        cam.near = 0.05
        exploreShownSpeed = simd_length(exploreVelocity)
        exploreShownAltitude = explorePosition.y - nextGround
        return cam
    }

    /// Mouse look while the pointer is captured (FlightController.handleMouseLook).
    func exploreLook(dx: Double, dy: Double) {
        let k = 0.002 * front.settings.mouseSensitivity
        exploreYaw -= dx * k
        explorePitch -= dy * k * (front.settings.invertY ? -1 : 1)
        explorePitch = min(max(explorePitch, -.pi / 2 + 0.01), .pi / 2 - 0.01)
    }

    func draw(in view: MTKView) {
        if options.offscreen { return }
        // The drawable follows the window's backing size; the render scale setting is applied
        // inside the renderer, which upscales its image to the drawable (MetalFX)
        let backing = view.window?.backingScaleFactor ?? 2
        let want = CGSize(width: (view.bounds.width * backing).rounded(), height: (view.bounds.height * backing).rounded())
        if want.width > 0, want.height > 0, view.drawableSize != want { view.drawableSize = want }
        if view.drawableSize.height > 0 { viewAspect = Double(view.drawableSize.width / view.drawableSize.height) }
        configureOutput(view)
        tick { scene, ground in
            if let drawable = view.currentDrawable {
                renderer.render(scene: scene, drawable: drawable, groundHeight: ground)
            }
        }
        logOutputIfChanged()
    }

    // MARK: HDR (EDR) output

    private var hdrOutput: Bool?
    private var loggedOutput = ""
    /// Headroom the HDR exposure boost follows: eased, so the picture never pumps when the
    /// system changes the headroom (HDR switching on, brightness keys, battery).
    private var exposureHeadroom = 1.0
    private var lastOutputTime = CACurrentMediaTime()
    private var hdrBrightnessSetting: Double {
        options.hdrBrightness ?? (options.offscreen ? PlayerSettings().hdrBrightnessValue : front.settings.hdrBrightnessValue)
    }

    /// Switches the view between SDR and EDR output and tracks the display's current headroom.
    /// On an XDR display the layer takes linear float pixels where 1 is SDR white and values
    /// up to the headroom are brighter; the tone curve fills that range.
    private func configureOutput(_ view: MTKView) {
        let screen = view.window?.screen
        let potential = Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
        let available = potential > 1.05
        if front.hdrAvailable != available { front.hdrAvailable = available }
        let wantHDR = available && front.settings.hdrOn && !options.noHDR
        if hdrOutput != wantHDR {
            hdrOutput = wantHDR
            view.colorPixelFormat = wantHDR ? .rgba16Float : .bgra8Unorm_srgb
            // The scene is lit in sRGB primaries: tag it so the display's wider gamut does not oversaturate it
            view.colorspace = CGColorSpace(name: wantHDR ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)
            (view.layer as? CAMetalLayer)?.wantsExtendedDynamicRangeContent = wantHDR
        }
        // The system raises the headroom over a second or so once EDR content is on screen,
        // and changes it with the brightness setting; follow it every frame
        let headroom = wantHDR ? max(Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1), 1) : 1
        renderer.hdrHeadroom = Float(headroom)
        // Highlights follow the headroom at once; the overall exposure eases after it
        let now = CACurrentMediaTime()
        let dt = min(now - lastOutputTime, 0.1)
        lastOutputTime = now
        exposureHeadroom = wantHDR ? exposureHeadroom + (headroom - exposureHeadroom) * (1 - exp(-dt / 0.8)) : 1
        renderer.hdrExposure = Float(ToneCurve.hdrExposureBoost(brightness: hdrBrightnessSetting, peak: exposureHeadroom))
    }

    /// One log line whenever the output path changes (HDR on or off, render size, upscaler).
    private func logOutputIfChanged() {
        let size = renderer.lastRenderSize
        let hdr = renderer.hdrHeadroom > 1 ? "on" : "off"
        let line = "OUTPUT hdr=\(hdr) render=\(size.width)x\(size.height) upscaler=\(renderer.lastUpscaler)"
        guard line != loggedOutput, size.width > 0 else { return }
        loggedOutput = line
        print(line + String(format: " headroom=%.2f", renderer.hdrHeadroom))
        fflush(stdout)
    }

    // MARK: Headless (offscreen) runs: work with the screen locked or the display asleep.

    private var offscreenTarget: MTLTexture?
    private var headlessTimer: Timer?
    private var pendingSnapshots: [Double] = []
    private var headlessActivity: NSObjectProtocol?
    /// --settle: when the terrain and surface map last had work pending, and the last snapshot.
    private var lastUnsettled = 0.0
    private var lastSnapshotAt = -Double.infinity
    /// --fixed-step: the run's own clock, advanced a fixed amount per frame (nil = real time).
    private var steppedClock: Double?
    private func clockNow() -> Double { steppedClock ?? CACurrentMediaTime() }
    /// Seconds since the run started (the clock headless snapshots are timed on).
    var runTime: Double { clockNow() - startTime }
    private var gpuTimeSum = 0.0
    private var gpuFrames = 0
    private var lastGPULog = 0.0

    func startHeadless() {
        // --hdr: the float format an EDR layer uses, tone mapped for the given display peak
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: options.hdrPeak == nil ? .bgra8Unorm_srgb : .rgba16Float,
                                                         width: options.offscreenWidth, height: options.offscreenHeight, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        offscreenTarget = renderer.device.makeTexture(descriptor: d)
        if let peak = options.hdrPeak {
            renderer.hdrHeadroom = Float(peak)
            renderer.hdrExposure = Float(ToneCurve.hdrExposureBoost(brightness: hdrBrightnessSetting, peak: peak))
        }
        viewAspect = Double(options.offscreenWidth) / Double(max(options.offscreenHeight, 1))
        pendingSnapshots = options.snapshotTimes.sorted()
        if options.fixedStepHz > 0 {
            steppedClock = startTime
            lastTime = startTime
        }
        // Without a visible window macOS App Naps the process and throttles the timer to a few Hz.
        headlessActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled],
                                                                 reason: "Headless render")
        print("HEADLESS \(options.offscreenWidth)x\(options.offscreenHeight) snapshots=\(pendingSnapshots)")
        fflush(stdout)
        let timer = Timer(timeInterval: 1.0 / 240, repeats: true) { [weak self] _ in self?.headlessFrame() }
        RunLoop.main.add(timer, forMode: .common)
        headlessTimer = timer
    }

    private func headlessFrame() {
        guard let target = offscreenTarget else { return }
        if let clock = steppedClock {
            steppedClock = clock + (clock - startTime < options.fastUntil ? 0.1 : 1 / options.fixedStepHz)
        }
        let time = clockNow() - startTime
        tick { scene, ground in
            if options.benchEffects {
                // Frames alternate plain, with effects, plain, ...: each frame with the effects pairs
                // with the plain frame drawn just before it. Only rendered frames advance the count,
                // so a dropped frame cannot shift the pairing.
                renderer.effects.hidden = benchFrame % 2 == 0
            }
            guard let cmd = renderer.render(scene: scene, target: target, groundHeight: ground) else { return }
            cmd.waitUntilCompleted()
            let gpu = cmd.gpuEndTime - cmd.gpuStartTime
            gpuLogSeconds += gpu
            if options.benchEffects {
                benchFrame += 1
                if renderer.effects.hidden { benchPlain.append(gpu) } else { benchEffects.append(gpu) }
            }
            gpuTimeSum += gpu
            gpuFrames += 1
        }
        // GPU time per frame: unlike fps it does not depend on how busy the CPU is
        if time - lastGPULog >= 2, gpuFrames > 0 {
            print(String(format: "GPU gpu_ms=%.2f frames=%d", gpuTimeSum / Double(gpuFrames) * 1000, gpuFrames))
            fflush(stdout)
            lastGPULog = time
            gpuTimeSum = 0
            gpuFrames = 0
        }
        let terrain = renderer.terrain
        if terrain.pendingCount > 0 || terrain.farPending || renderer.surface.pendingLevels > 0 {
            lastUnsettled = time
        }
        // --settle: a snapshot also waits until a second has passed since the previous one and nothing
        // has been loading for half a second (a busy machine streams far slower than the timeline
        // assumes). The game keeps running meanwhile, so the SNAPSHOT line gives the actual capture
        // time; a moving camera can keep streaming forever, so the wait is capped.
        let settleCap = 20.0
        var settled = !options.settle || (time - lastSnapshotAt >= 1 && time - lastUnsettled >= 0.5)
        if !settled, let next = pendingSnapshots.first, time >= next + settleCap {
            print(String(format: "SETTLE gave up after %.0f s for snapshot %.1f (terrain=%d map=%d pending)",
                         settleCap, next, renderer.terrain.pendingCount, renderer.surface.pendingLevels))
            settled = true
        }
        if let next = pendingSnapshots.first, time >= next, settled {
            pendingSnapshots.removeFirst()
            lastSnapshotAt = time
            let url = URL(fileURLWithPath: options.snapshotDir).appendingPathComponent(String(format: "qm_%03.0f.png", next))
            // The Metal target holds only the 3D view: lay the orbit instruments over it
            writeFrame(target, to: url, overlay: orbitHUDImage(width: target.width, height: target.height))
            finishSnapshot(url)
            print("SNAPSHOT \(url.path) t=\(String(format: "%.1f", time)) phase=\(game.phase.rawValue) agl=\(String(format: "%.1f", game.body.altitudeAGL))")
            fflush(stdout)
        }
        for url in dueLanderSnapshots() {
            writeFrame(target, to: url)
            finishSnapshot(url)
            print("SNAPSHOT \(url.path) phase=\(game.phase.rawValue) agl=\(String(format: "%.1f", game.body.altitudeAGL))")
            fflush(stdout)
        }
        logOutputIfChanged()
        writeUIShots(target, time: time)
        if options.quitAfter > 0 && time > options.quitAfter && !(options.settle && !pendingSnapshots.isEmpty) {
            headlessTimer?.invalidate()
            NSApp.terminate(nil)
        }
    }

    /// Writes a rendered frame: an SDR target as a PNG, an EDR (rgba16Float) target through
    /// writeHDRSnapshot, which tone-clips it to a PNG and adds the HDR files beside it.
    func writeFrame(_ texture: MTLTexture, to url: URL, overlay: CGImage? = nil) {
        // --snapshot-dir may not exist yet: without this the first frames were dropped silently
        // until something else (photo mode) happened to create the folder
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if texture.pixelFormat == .rgba16Float {
            writeHDRSnapshot(texture, png: url, overlay: overlay)
        } else {
            writePNG(texture, to: url, overlay: overlay)
        }
    }

    func writePNG(_ texture: MTLTexture, to url: URL, overlay: CGImage? = nil) {
        let w = texture.width, h = texture.height, rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        texture.getBytes(&bytes, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        writePNG(bgra: bytes, width: w, height: h, to: url, overlay: overlay)
    }

    private func writePNG(bgra bytes: [UInt8], width w: Int, height h: Int, to url: URL, overlay: CGImage? = nil) {
        let rowBytes = w * 4
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                                  bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        var output = image
        if let overlay, let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                                                bitmapInfo: info.rawValue) {
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            context.draw(image, in: rect)
            context.interpolationQuality = .high
            context.draw(overlay, in: rect)
            if let combined = context.makeImage() { output = combined }
        }
        CGImageDestinationAddImage(dest, output, nil)
        CGImageDestinationFinalize(dest)
    }

    /// Snapshot of an EDR (rgba16Float, 1 = SDR white) frame: a PNG clipped at SDR white, a
    /// second PNG scaled down by the display peak (so nothing clips and the highlights can be
    /// inspected), an HDR .heic to open on an HDR display, and the levels as a log line.
    private func writeHDRSnapshot(_ texture: MTLTexture, png url: URL, overlay: CGImage? = nil) {
        let w = texture.width, h = texture.height
        var halfs = [UInt16](repeating: 0, count: w * h * 4)
        texture.getBytes(&halfs, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let peak = max(renderer.hdrHeadroom, 1)
        var clipped = [UInt8](repeating: 255, count: w * h * 4)
        var scaledDown = [UInt8](repeating: 255, count: w * h * 4)
        var maxLevel: Float = 0
        var above = 0, aboveDouble = 0
        func encode(_ linear: Float) -> UInt8 {
            let c = min(max(linear, 0), 1)
            let e = c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
            return UInt8((e * 255).rounded())
        }
        for i in 0..<(w * h) {
            let r = halfToFloat(halfs[i * 4]), g = halfToFloat(halfs[i * 4 + 1]), b = halfToFloat(halfs[i * 4 + 2])
            let level = max(r, g, b)
            maxLevel = max(maxLevel, level)
            if level > 1 { above += 1 }
            if level > 2 { aboveDouble += 1 }
            clipped[i * 4] = encode(b); clipped[i * 4 + 1] = encode(g); clipped[i * 4 + 2] = encode(r)
            scaledDown[i * 4] = encode(b / peak); scaledDown[i * 4 + 1] = encode(g / peak); scaledDown[i * 4 + 2] = encode(r / peak)
        }
        writePNG(bgra: clipped, width: w, height: h, to: url, overlay: overlay)
        let base = url.deletingPathExtension()
        writePNG(bgra: scaledDown, width: w, height: h, to: URL(fileURLWithPath: base.path + "_range.png"))
        let heic = base.appendingPathExtension("heic")
        if let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB), let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ),
           let image = CIImage(mtlTexture: texture, options: [.colorSpace: linear]) {
            // Core Image writes linear 1.0 as 100 nits in PQ, but PQ files are shown (and read back)
            // with 203 nits as SDR white, so scale to keep 1.0 at SDR white
            let k = CGFloat(203.0 / 100.0)
            let scaled = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0)])
            // Metal textures start at the top row, Core Image at the bottom
            try? CIContext(mtlDevice: renderer.device).writeHEIF10Representation(of: scaled.oriented(.downMirrored), to: heic,
                                                                                colorSpace: pq, options: [:])
        }
        let total = Float(w * h)
        print(String(format: "HDR peak=%.2f max=%.3f aboveWhite=%.3f%% above2x=%.3f%% heic=%@", peak, maxLevel,
                     Float(above) / total * 100, Float(aboveDouble) / total * 100, heic.path))
    }

    /// IEEE half float to Float (Float16 is not available on every Mac architecture).
    func halfToFloat(_ h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let exponent = Int((h >> 10) & 0x1F), mantissa = Float(h & 0x3FF)
        if exponent == 0 { return sign * mantissa * 0x1p-24 }
        if exponent == 31 { return mantissa == 0 ? sign * .infinity : .nan }
        return sign * (1 + mantissa / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
    }

    /// The --poses entry last drawn (a change resets the eye adaptation).
    private var lastPoseIndex = -1

    /// The --poses entry for this run time: pose i covers the time up to snapshot i.
    private func currentPose(time: Double) -> CameraPose? {
        guard !options.poses.isEmpty else { return nil }
        // Hold pose i until snapshot i is written (it is taken after this frame renders)
        let index = options.snapshotTimes.count - pendingSnapshots.count
        return options.poses[min(index, options.poses.count - 1)]
    }

    /// Advances the game one display frame and hands the scene to `render`.
    private func tick(_ render: (SceneState, Double) -> Void) {
        let now = clockNow()
        let dt = min(now - lastTime, 0.1)
        lastTime = now
        let time = now - startTime

        glanceRate = 4 * dt
        runInputScript(time: time)
        var input = gatherInput()
        applySettings()
        if let script = options.menuScript, !script.isEmpty, front.screen == .menu {
            // --menu MODE@T,...: hover the mode cards on a timeline (headless checks)
            let current = script.last(where: { time >= $0.1 })?.0
            let mode = current.flatMap { PlayMode(rawValue: $0) }
            if front.hoverMode != mode { front.hoverMode = mode }
        }
        let frozen = front.blocksGame
        // Tips wait while the mission picker is up (it does not block the game, but hides it)
        if !missionPickerActive { front.updateTips(dt: dt) }
        let terrainReady = renderer.terrain.isReady(at: game.body.position.x, game.body.position.z)
        if options.autoplay && !driving && onFoot == nil {
            var auto = game.phase == .flying ? autopilot.input(for: game) : LanderInput()
            if game.phase == .briefing && terrainReady && time > 2 && !autoplayLaunched {
                auto.confirm = true
                autoplayLaunched = true
            }
            if game.phase == .debrief, input.restart == false, time > 0 {
                // Stay on the debrief in autoplay; R restarts
            }
            auto.cameraCycle = input.cameraCycle
            if let name = options.camera, time >= options.cameraAt,
               let wanted = LanderCameraMode.allCases.first(where: { "\($0)" == name }), game.cameraMode != wanted {
                auto.cameraCycle = true
            }
            auto.restart = input.restart
            if input.restart { autoplayLaunched = false }
            input = auto
        }
        applyLanderStage(&input, time: time)
        if game.phase == .briefing && !terrainReady { input.confirm = false }
        let previousMission = (game.missionIndex, game.phase)
        // The lander game pauses while exploring or driving
        let walking = onFoot != nil
        let alpha = exploring || driving || orbiting || walking || frozen ? 1 : game.update(frameDt: dt, input: input)
        // A restart or a new mission starts at the pad again: last attempt's dust, swept ground and tracks go
        if game.phase == .briefing && (previousMission.1 != .briefing || previousMission.0 != game.missionIndex) {
            renderer.effects.reset()
        }
        if !exploring && !driving && !orbiting && !walking && !frozen { updateAudioAndFeel(dt: dt, previous: previousMission) }
        let roverAlpha = driving && !exploring && !frozen ? updateRover(dt: dt, time: time) : 1

        let (pos, rot) = game.body.interpolated(alpha: alpha)
        var scene = SceneState()
        scene.camera = camera(landerPosition: pos, landerOrientation: rot)
        scene.landerPosition = pos
        scene.drawLander = game.cameraMode != .cockpit
        scene.drawCockpit = game.cameraMode == .cockpit
        scene.landerOrientation = rot
        scene.engineThrottle = game.phase == .flying ? game.body.lastEffectiveThrottle : 0
        scene.padCenter = SIMD3<Double>(game.pad.x, game.pad.y, game.pad.z)
        scene.padRadius = game.mission.padRadius
        scene.time = time
        scene.paused = frozen
        if driving, let pose = roverPose(alpha: roverAlpha) {
            scene.rover = pose
            if options.camera == "cab", time >= options.cameraAt, !roverCab { toggleRoverCab() }
            scene.camera = roverCameraFor(pose, speed: rover?.speed ?? 0, dt: frozen ? 0 : dt)
            // The lander stays where it is; only draw it once it is on the ground
            scene.drawLander = game.body.altitudeAGL < 1.5
            if !scene.drawLander { scene.landerPosition = nil }
            scene.drawCockpit = false
            scene.engineThrottle = 0
        }
        if exploring {
            scene.camera = exploreCamera(dt: frozen ? 0 : dt)
            // Like the rover: a lander still in the air is not part of this mode
            scene.drawLander = landerOnGround
            if !scene.drawLander { scene.landerPosition = nil }
            scene.drawCockpit = false
            scene.engineThrottle = 0
        }
        // The landing-pad beacon only means something in the lander game
        if driving || exploring { scene.padCenter = nil }
        if front.screen == .menu { menuScene(&scene, time: time, dt: dt) }
        wasInMenu = front.screen == .menu
        if orbiting && front.screen != .menu {
            orbitFrame(&scene, dt: dt, time: time, frozen: frozen, aspect: viewAspect)
        }
        if front.screen != .menu { campaign.frame(game: self, scene: &scene, dt: dt, frozen: frozen) }
        let showOrbitHUD = orbiting && front.screen != .menu && !front.intro && !front.storyCard
        if orbitHUD.data.visible != showOrbitHUD { orbitHUD.data.visible = showOrbitHUD }
        if let pose = currentPose(time: time) {
            // Each pose is a camera cut: stills show the view's own exposure, not one easing from the last pose
            let poseIndex = options.snapshotTimes.count - pendingSnapshots.count
            if poseIndex != lastPoseIndex { renderer.viewAdaptation.reset(); lastPoseIndex = poseIndex }
            var cam = Camera()
            cam.position = SIMD3(pose.x, sampler.height(pose.x, pose.z) + pose.height, pose.z)
            // three.js Euler order YXZ: yaw about +Y, then pitch about the camera's X
            cam.orientation = simd_quatd(angle: pose.yawDeg * .pi / 180, axis: [0, 1, 0])
                * simd_quatd(angle: pose.pitchDeg * .pi / 180, axis: [1, 0, 0])
            cam.fovYRadians = pose.fovDeg * .pi / 180
            scene.camera = cam
            scene.drawLander = false
            scene.drawCockpit = false
            scene.padCenter = nil
        }

        if options.propDemo {
            scene.props = PropDemo.props(pad: game.pad, sampler: sampler, time: time)
            scene.camera = PropDemo.camera(pad: game.pad, sampler: sampler)
            scene.drawCockpit = false
        }
        scene.impactPoint = landerImpactPoint()
        photoFrame(&scene, dt: dt, time: time)
        updateLanderOverlay(camera: scene.camera, aspect: viewAspect)
        render(scene, sampler.height(scene.camera.position.x, scene.camera.position.z))

        // Stats
        frameCount += 1
        frameTimeSum += dt
        if now - fpsWindowStart >= 1 {
            hud.data.fps = Double(frameCount) / (now - fpsWindowStart)
            hud.data.frameMs = frameTimeSum / Double(frameCount) * 1000
            frameCount = 0
            frameTimeSum = 0
            fpsWindowStart = now
        }
        if options.benchmarkSeconds > 0 && time > 3 {
            benchmarkFrames += 1
            benchmarkTime += dt
            if time > 3 + options.benchmarkSeconds {
                let fps = Double(benchmarkFrames) / benchmarkTime
                print(String(format: "BENCHMARK fps=%.1f frame_ms=%.2f triangles=%d chunks=%d pending=%d phase=%@",
                             fps, 1000 / fps, renderer.lastTriangles, renderer.terrain.chunks.count,
                             renderer.terrain.pendingCount, game.phase.rawValue))
                fflush(stdout)
                NSApp.terminate(nil)
            }
        }
        wallLogFrames += 1
        if now - lastLog >= 2 {
            lastLog = now
            let wallNow = CACurrentMediaTime()
            let wallMs = (wallNow - wallLogStart) / Double(wallLogFrames) * 1000
            let gpuMs = gpuLogSeconds / Double(wallLogFrames) * 1000
            wallLogStart = wallNow
            wallLogFrames = 0
            gpuLogSeconds = 0
            // GPU time is only measured in headless runs (they wait for each frame)
            let gpuText = options.offscreen ? String(format: " gpu_ms=%.2f", gpuMs) : ""
            print(String(format: "fps=%.1f frame_ms=%.2f tris=%d draws=%d chunks=%d pending=%d map=%d+%d phase=%@ agl=%.1f vs=%.2f wall_ms=%.2f",
                         hud.data.fps, hud.data.frameMs, renderer.lastTriangles, renderer.lastDrawCalls,
                         renderer.terrain.chunks.count, renderer.terrain.pendingCount,
                         renderer.surface.loadedLevels, renderer.surface.pendingLevels, game.phase.rawValue,
                         game.body.altitudeAGL, game.body.velocity.y, wallMs) + gpuText)
            if options.benchEffects, !benchEffects.isEmpty, !benchPlain.isEmpty {
                // Each frame with the effects is compared with the plain frame just before it, and
                // the medians taken: other programs' GPU work comes and goes within a second and
                // lands on single frames, which would swamp a difference of means
                let median: ([Double]) -> Double = { $0.sorted()[$0.count / 2] * 1000 }
                let extra = zip(benchEffects, benchPlain).map { $0 - $1 }
                // As a share of the plain frame: a busy GPU stretches both frames of a pair alike
                let share = zip(benchEffects, benchPlain).map { $0 / max($1, 1e-6) - 1 }
                print(String(format: "BENCH gpu_plain_ms=%.2f gpu_plain_min_ms=%.2f effects_extra_ms=%.2f effects_extra_pct=%.1f pairs=%d",
                             median(benchPlain), (benchPlain.min() ?? 0) * 1000, median(extra),
                             median(share) / 10, extra.count))
                benchEffects.removeFirst(extra.count)
                benchPlain.removeFirst(extra.count)
            }
            if let s = game.score {
                print("SCORE grade=\(s.grade.rawValue) total=\(Int(s.total)) stars=\(s.stars) crash=\(game.crashReason ?? "-")")
            }
            fflush(stdout)
        }
        if driving, let rover, now - lastLog < dt {
            print(String(format: "ROVER pos=%.1f,%.1f,%.1f speed=%.2f wheels=%d chassis=%d dist=%.1f bearing=%.0f",
                         rover.position.x, rover.position.y, rover.position.z, rover.speed, rover.grounded,
                         rover.chassisContact ? 1 : 0, rover.distance, rover.bearing * 180 / .pi))
            fflush(stdout)
        }
        if now - lastHUD >= 0.1 || game.phase != hud.data.phase || exploring != hud.data.explore || (driving && !exploring) != hud.data.driving
            || (front.hidesGameHUD || orbiting || onFoot != nil || front.storyCard) != hud.data.hideGameHUD
            || campaign.active != hud.data.campaign {
            lastHUD = now
            publishHUD(terrainReady: terrainReady)
        }
    }

    /// Engine/RCS sound, touchdown thud, crash, and the cockpit camera feel (LanderMode.ts).
    private func updateAudioAndFeel(dt: Double, previous: (Int, LanderPhase)) {
        if game.phase == .briefing && (previous.1 != .briefing || previous.0 != game.missionIndex) {
            audio.synth?.silence()
        }
        for event in game.drainEvents() {
            switch event {
            case let .touchdown(speed):
                audio.synth?.touchdown(impactSpeed: speed)
                jolt = min(1, max(0, speed) / 3)
            case .crash:
                audio.synth?.crash()
            }
        }
        let flying = game.phase == .flying
        audio.synth?.update(throttle: flying ? game.body.lastEffectiveThrottle : 0,
                            rcs: flying ? game.attitudeCommandMagnitude : 0)
        if flying { shakeTime += dt }
        jolt = max(0, jolt - dt * 2.5)
    }

    private func camera(landerPosition p: SIMD3<Double>, landerOrientation q: simd_quatd) -> Camera {
        var cam = Camera()
        cam.fovYRadians = LanderConfig.cockpitFovDeg * .pi / 180
        switch game.cameraMode {
        case .cockpit:
            cam.position = p + q.act(LanderConfig.eyeOffset)
            cam.orientation = q * simd_quatd(angle: -LanderConfig.cockpitViewPitchRad - glance * 0.85, axis: [1, 0, 0])
            cam.near = 0.05
            // Cockpit feel: throttle vibration, touchdown seat drop, FOV widening at full thrust
            let throttle = game.phase == .flying ? game.body.lastEffectiveThrottle : 0
            let t = shakeTime
            let nx = sin(t * 31.0) * 0.6 + sin(t * 17.3) * 0.4
            let ny = sin(t * 27.1) * 0.6 + sin(t * 13.7) * 0.4
            let amp = 0.0035 * throttle + 0.012 * jolt
            if amp > 0 {
                cam.orientation = cam.orientation * simd_quatd(angle: nx * amp, axis: [1, 0, 0])
                    * simd_quatd(angle: ny * amp, axis: [0, 1, 0])
            }
            if jolt > 0 { cam.position += q.act(SIMD3(0, -0.06 * jolt * sin(jolt * .pi), 0)) }
            cam.fovYRadians = (LanderConfig.cockpitFovDeg + 1.5 * throttle) * .pi / 180
        case .belly:
            let heading = eulerYXZ(q).y
            cam.position = p + SIMD3(0, -LanderConfig.gearHeight - 0.3, 0)
            cam.orientation = simd_quatd(angle: heading, axis: [0, 1, 0]) * simd_quatd(angle: -.pi / 2, axis: [1, 0, 0])
            cam.near = 0.05
        case .orbit:
            let yaw = eulerYXZ(q).y + orbitYawOffset
            cam.orientation = simd_quatd(angle: yaw, axis: [0, 1, 0]) * simd_quatd(angle: -orbitPitch, axis: [1, 0, 0])
            cam.position = p - cam.forward * orbitDistance
            let ground = sampler.height(cam.position.x, cam.position.z) + 1.5
            if cam.position.y < ground { cam.position.y = ground }
            cam.near = 0.1
        }
        return cam
    }

    private func publishHUD(terrainReady: Bool) {
        var d = hud.data
        let body = game.body
        d.phase = game.phase
        d.missionIndex = game.missionIndex
        let best = game.highScores?.best(mission: game.missionIndex)
        d.bestScore = best?.score
        d.bestStars = best?.stars ?? 0
        d.isNewBest = game.isNewBest
        d.previousBest = game.previousBest
        d.highestUnlocked = (game.highScores?.highestCompletedMission() ?? 98) + 1
        d.altitudeAGL = body.altitudeAGL
        d.verticalSpeed = body.velocity.y
        d.horizontalSpeed = (body.velocity.x * body.velocity.x + body.velocity.z * body.velocity.z).squareRoot()
        d.throttle = game.phase == .flying ? body.lastEffectiveThrottle : 0
        d.lever = body.engine.lever
        d.hoverThrottle = body.hoverThrottleNow
        d.hoverHold = body.engine.hoverHold
        d.fuelFraction = body.engine.fuelFraction
        d.fuelKg = body.engine.fuelKg
        d.tiltDeg = body.tiltDeg
        let dx = game.pad.x - body.position.x, dz = game.pad.z - body.position.z
        d.padDistance = (dx * dx + dz * dz).squareRoot()
        // Bearing relative to heading: 0 = ahead, + = right
        let h = body.heading
        let rel = atan2(dx * cos(h) - dz * sin(h), -dx * sin(h) - dz * cos(h))
        d.padBearingDeg = rel * 180 / .pi
        d.padRadius = game.mission.padRadius
        d.padMultiplier = game.mission.padMultiplier
        d.legContacts = body.legContactCount
        d.terrainReady = terrainReady
        d.cameraMode = game.cameraMode
        d.lander = game.readouts
        d.score = game.score
        d.stats = game.stats
        d.crashReason = game.crashReason
        d.triangles = renderer.lastTriangles
        d.chunks = renderer.terrain.chunks.count
        d.pendingChunks = renderer.terrain.pendingCount
        d.explore = exploring
        d.exploreSpeed = exploreShownSpeed
        d.exploreAltitude = exploreShownAltitude
        d.driving = driving && !exploring
        if let rover {
            d.roverSpeed = rover.speed
            d.roverDistance = rover.distance
            var b = rover.bearing * 180 / .pi
            if b < 0 { b += 360 }
            d.roverBearingDeg = b
            d.roverWheelsDown = rover.grounded
        }
        d.roverCab = roverCab
        d.roverStatus = driving ? roverSupport.status : ""
        d.roverMouseLook = front.settings.cockpitLook
        d.hideGameHUD = front.hidesGameHUD || orbiting || onFoot != nil || front.storyCard
        d.campaign = campaign.active
        d.showFPS = front.settings.showFPS && front.screen != .photo
        hud.data = d
    }
}
