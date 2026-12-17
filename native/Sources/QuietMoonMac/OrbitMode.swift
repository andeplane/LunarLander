// Orbital descent on the Mac: the counterpart of src/orbit/main.ts and
// RotationControls.ts. Owns the flight state, the controls, time warp, the
// coast path and the two cameras, hands the renderer an OrbitScene each frame
// and publishes instrument readings for the SwiftUI HUD (OrbitHUD.swift).

import AppKit
import Combine
import Foundation
import QuietMoonAssets
import QuietMoonCore
import QuietMoonRender
import simd
import SwiftUI

/// A marker beside an orbit point in the map view (LM, AP, PE, IMPACT).
struct OrbitMapLabel: Identifiable, Equatable {
    let id: String
    /// Position in the view, 0...1 from the top-left corner.
    var x: Double
    var y: Double
    /// The sightline to the point passes through the Moon.
    var dimmed: Bool
}

/// Instrument readings, formatted the way src/orbit/main.ts updateInstruments does.
struct OrbitHUDData: Equatable {
    /// The mode is on screen (playing or paused), so the HUD shows.
    var visible = false
    /// H: instruments hidden (the web's "clean" HUD).
    var clean = false
    var met = "00:00:00"
    var mapView = false
    var warp = 1.0
    /// The warp actually running when terrain clearance limits the requested one.
    var warpLimit: Double?
    var height = "0 m"
    var vertical = "+0.0 m/s"
    var horizontal = "0.0 m/s"
    var speed = "0.0 m/s"
    var spinRate = "0.0°/s"
    var ap = "—"
    var pe = "—"
    var fuelFraction = 1.0
    var rcsFraction = 1.0
    var fuelText = ""
    var rcsText = ""
    var deltaV = ""
    var power = 0
    var lever = 0.0
    var hold = true
    var arrestingSpin = false
    var warning: String?
    var status: OrbitFlightState.Status = .flying
    var overlayTitle = ""
    var overlayBody = ""
    var autoplay = false
}

/// The navball redraws at frame rate while the craft turns; keeping it in its own
/// model stops the rest of the HUD from re-rendering with it.
final class OrbitNavModel: ObservableObject {
    @Published var frame: OrbitNavball.Frame?
}

final class OrbitMapModel: ObservableObject {
    @Published var labels: [OrbitMapLabel] = []
}

final class OrbitHUDModel: ObservableObject {
    @Published var data = OrbitHUDData()
    let nav = OrbitNavModel()
    let map = OrbitMapModel()

    // Actions for the clickable parts of the HUD, set by GameController.
    var chooseView: (OrbitCameraRig.Mode) -> Void = { _ in }
    var setThrottle: (Double) -> Void = { _ in }
    var stepWarp: (Int) -> Void = { _ in }
    var toggleHold: () -> Void = {}
    var brakeSpin: () -> Void = {}
    var focusVessel: () -> Void = {}
    var focusMoon: () -> Void = {}
    var restart: () -> Void = {}
    var toggleHUD: () -> Void = {}
    var toggleHelp: () -> Void = {}
    var pause: () -> Void = {}
    /// Hands the keyboard back to the game view after a click or drag on the HUD.
    var refocus: () -> Void = {}
}

final class OrbitMode {
    let geology: OrbitGeology
    let flight: OrbitFlight
    let hud: OrbitHUDModel
    private(set) var state: OrbitFlightState
    private var controls: OrbitControls
    private var rig = OrbitCameraRig()
    private(set) var viewMode: OrbitCameraRig.Mode = .flight
    private(set) var warp = 1.0
    private var path: OrbitPath
    private var refreshIn = 0.0
    private var lastAspect = 1.6

    /// Built-in guided descent (--autoplay): the flight computer steers and throttles.
    var autoplay = false
    /// Warp requested again after every restart (--warp N).
    var defaultWarp = 1.0
    /// Scripted runs (--orbit-skip S@R): every restart flies the guided descent to this mission
    /// time before the first frame, and the simulation then runs at `timeScale` times real time.
    var skipTo = 0.0
    var timeScale = 1.0
    /// Remember the attitude-hold choice between launches (off for scripted runs).
    var persistHold = true
    /// Fired once when the flight ends: status and touchdown speed in m/s.
    var onEnd: (OrbitFlightState.Status, Double) -> Void = { _, _ in }

    private static let holdKey = "quiet-moon.attitude-hold"
    private var attitudeHold: Bool
    private var clean = false

    // RotationControls.ts: a held thruster key adds spin; a short tap still fires for 0.12 s.
    private static let turnKeys: [UInt16] = [Key.w, Key.s, Key.a, Key.d, Key.q, Key.e]
    private var held: Set<UInt16> = []
    private var pulses: [UInt16: Double] = [:]
    /// Up/Down auto-repeat while held (the web gets this from keydown repeats).
    private var throttleRepeat: [UInt16: Double] = [:]

    // Menu backdrop: a second craft coasting in the parking orbit.
    private var showState = OrbitFlight.launch()
    private var showRig = OrbitCameraRig()
    private var showStarted = false

    private var logIn = 0.0

    /// `readSavedHold` is false in headless runs, which start from the default (hold on) and
    /// leave the player's saved choice unread.
    init?(assets url: (String) -> URL?, hud: OrbitHUDModel, readSavedHold: Bool = true) {
        guard let atlasURL = url("geology-atlas.bin"), let data = try? Data(contentsOf: atlasURL),
              let geology = OrbitGeology(atlas: data) else { return nil }
        let flight = OrbitFlight(geology: geology)
        let start = OrbitFlight.launch()
        let hold = !readSavedHold || UserDefaults.standard.string(forKey: Self.holdKey) != "off"
        self.geology = geology
        self.hud = hud
        self.flight = flight
        state = start
        attitudeHold = hold
        controls = OrbitControls(attitude: .inertial, lever: 0, hold: hold)
        path = flight.predictPath(start)
    }

    // MARK: Commands (main.ts)

    var isFlying: Bool { state.status == .flying }

    func setWarp(_ rate: Double) {
        warp = rate
        refreshIn = 0
    }

    /// Moves the requested warp one slot up or down the 1×…256× ladder.
    func stepWarp(_ step: Int) {
        guard isFlying else { return }
        let levels = OrbitFlight.warpLevels
        let current = levels.lastIndex(where: { $0.rate <= warp }) ?? 0
        setWarp(levels[min(max(current + step, 0), levels.count - 1)].rate)
    }

    /// Any manual steering drops out of time warp.
    private func engageManualControl() -> Bool {
        guard isFlying, !autoplay else { return false }
        setWarp(1)
        return true
    }

    func brakeSpin() {
        guard engageManualControl() else { return }
        clearRotation()
        OrbitFlight.killRotation(&state)
        refreshIn = 0
    }

    func setAttitudeHold(_ on: Bool) {
        attitudeHold = on
        controls.hold = on
        if persistHold { UserDefaults.standard.set(on ? "on" : "off", forKey: Self.holdKey) }
        refreshIn = 0
    }

    func toggleAttitudeHold() { setAttitudeHold(!attitudeHold) }

    func chooseView(_ next: OrbitCameraRig.Mode) {
        viewMode = next
        refreshIn = 0
    }

    func setThrottle(_ value: Double) {
        guard isFlying, !autoplay else { return }
        controls.lever = max(0, min(1, value))
        refreshIn = 0
    }

    func toggleHUD() {
        clean.toggle()
        refreshIn = 0
    }

    /// Scripted camera (--camera flight:yaw,pitch,range or map:yaw,pitch,range): angles in radians;
    /// the flight range is in metres, the map range relative to the whole-Moon view.
    func setCamera(_ mode: OrbitCameraRig.Mode, yaw: Double, pitch: Double, range: Double?) {
        chooseView(mode)
        switch mode {
        case .flight:
            rig.flightYaw = yaw
            rig.flightPitch = pitch
            if let range { rig.flightRange = range }
        case .map:
            rig.mapYaw = yaw
            rig.mapPitch = pitch
            if let range { rig.mapRange = range }
        }
    }

    func focusVessel() { rig.focusVessel(aspect: lastAspect) }
    func focusMoon() { rig.focusMoon() }

    /// Back to the 18 km parking orbit.
    func restart() {
        state = OrbitFlight.launch()
        controls = OrbitControls(attitude: autoplay ? .guided : .inertial, lever: 0, hold: attitudeHold)
        clearRotation()
        setWarp(defaultWarp)
        if autoplay, skipTo > 0 {
            let guided = OrbitControls(attitude: .guided, lever: 0, hold: attitudeHold)
            while isFlying, state.elapsed < skipTo {
                flight.advance(&state, controls: guided, seconds: 1.0 / 60, requestedWarp: 1)
            }
        }
        path = flight.predictPath(state)
        rig.reset()
        rig.focusMoon()
        chooseView(.flight)
        logIn = 0
        publish()
        publishNav()
    }

    // MARK: Input

    func clearRotation() {
        held.removeAll()
        pulses.removeAll()
        throttleRepeat.removeAll()
    }

    private func pressTurn(_ code: UInt16) {
        guard engageManualControl() else { return }
        held.insert(code)
        pulses[code] = 0.12
    }

    /// Key presses of this frame (main.ts keydown). Esc and ? are handled by the front end.
    func handleKeys(pressed: Set<UInt16>, keys: KeyState) {
        let shift = keys.isDown(Key.shift) || keys.isDown(Key.rightShift)
        if !shift, isFlying {
            for (index, code) in Key.digits.enumerated() where pressed.contains(code) {
                setWarp(OrbitFlight.warpLevels[index].rate)
            }
        }
        if pressed.contains(Key.c) || pressed.contains(Key.m) { chooseView(viewMode == .map ? .flight : .map) }
        if pressed.contains(Key.h) { toggleHUD() }
        if pressed.contains(Key.r) { restart(); return }
        guard isFlying else { return }
        for code in Self.turnKeys where pressed.contains(code) { pressTurn(code) }
        if pressed.contains(Key.z) { brakeSpin() }
        if pressed.contains(Key.t) { toggleAttitudeHold() }
        for (code, step) in [(Key.up, 0.05), (Key.down, -0.05)] where pressed.contains(code) {
            setThrottle(controls.lever + step)
            throttleRepeat[code] = 0.4
        }
        if pressed.contains(Key.x) { setThrottle(0) }
        if pressed.contains(Key.f) { setThrottle(1) }
    }

    /// RotationControls.sample plus the throttle key repeat, from the keys still held.
    private func sampleInput(_ dt: Double, keys: KeyState) {
        held = held.filter { keys.isDown($0) }
        var active = held
        for (code, duration) in pulses {
            active.insert(code)
            if duration <= dt { pulses[code] = nil } else { pulses[code] = duration - dt }
        }
        func axis(_ plus: UInt16, _ minus: UInt16) -> Double {
            (active.contains(plus) ? 1 : 0) - (active.contains(minus) ? 1 : 0)
        }
        controls.pitchInput = axis(Key.w, Key.s)
        controls.yawInput = axis(Key.d, Key.a)
        controls.rollInput = axis(Key.e, Key.q)
        for (code, step) in [(Key.up, 0.05), (Key.down, -0.05)] {
            guard keys.isDown(code), var wait = throttleRepeat[code] else { throttleRepeat[code] = nil; continue }
            wait -= dt
            while wait <= 0 {
                setThrottle(controls.lever + step)
                wait += 0.05
            }
            throttleRepeat[code] = wait
        }
    }

    func drag(dx: Double, dy: Double) { rig.drag(dx: dx, dy: dy, mode: viewMode) }
    func scroll(pixels: Double) { rig.zoom(pixels: pixels, mode: viewMode, aspect: lastAspect) }

    // MARK: Frame (main.ts frame)

    /// Advances the flight by one display frame. `frozen`: a menu, the pause screen or the intro is up.
    func update(dt frameDt: Double, keys: KeyState, frozen: Bool) {
        if frozen {
            clearRotation()
            return
        }
        let dt = min(0.3, max(0, frameDt)) * timeScale
        let flying = isFlying
        if flying {
            if autoplay {
                controls.attitude = .guided
                controls.lever = 0
                controls.pitchInput = 0
                controls.yawInput = 0
                controls.rollInput = 0
            } else {
                controls.attitude = .inertial
                sampleInput(dt, keys: keys)
            }
            flight.advance(&state, controls: controls, seconds: dt, requestedWarp: warp)
        }
        if flying && !isFlying {
            refreshIn = 0
            clearRotation()
            let v = OrbitFlight.velocities(state)
            onEnd(state.status, abs(v.radial))
            logStatus()
        }
        refreshIn -= dt
        if refreshIn <= 0 {
            if viewMode == .map { path = flight.predictPath(state) }
            publish()
            refreshIn = 0.12
        }
        publishNav()
        logIn -= dt
        if logIn <= 0 {
            logIn = 2
            logStatus()
        }
    }

    /// Engine and thruster loudness for the lander synth.
    var engineSound: Double { isFlying && state.fuel > 0 ? state.throttle : 0 }
    var rcsSound: Double { isFlying ? min(1, Double(state.rcsFiring.max() ?? 0)) : 0 }

    private func logStatus() {
        let v = OrbitFlight.velocities(state)
        print(String(format: "ORBIT t=%.1f alt=%.0f clearance=%.1f v_r=%.2f v_t=%.2f fuel=%.0f warp=%.0f status=%@",
                     state.elapsed, OrbitFlight.altitude(state.position), flight.groundClearance(state.position),
                     v.radial, v.tangent, state.fuel, flight.safeWarp(state, requested: warp), state.status.rawValue))
        fflush(stdout)
    }

    // MARK: Scene (OrbitView.ts draw / drawChart)

    private static func smoothstep(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        let t = min(max((x - lo) / (hi - lo), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func makeScene(view: OrbitView, of s: OrbitFlightState) -> OrbitScene {
        var scene = OrbitScene(view: view, craftPosition: s.position, craftOrientation: s.orientation,
                               sunDirection: OrbitScene.sunDirection)
        let flying = s.status == .flying
        scene.throttle = flying && s.fuel > 0 ? s.throttle : 0
        scene.rcsFiring = flying ? s.rcsFiring : []
        scene.elapsed = s.elapsed
        scene.eyeClearance = max(0, flight.groundClearance(view.eye))
        scene.craftClearance = max(0, flight.groundClearance(s.position))
        return scene
    }

    /// The frame's scene for the renderer; also places the map labels.
    func scene(aspect: Double) -> OrbitScene {
        lastAspect = aspect
        rig.track(state)
        let view = rig.view(mode: viewMode, state: state, aspect: aspect, flight: flight)
        var scene = makeScene(view: view, of: state)
        var labels: [OrbitMapLabel] = []
        if viewMode == .map {
            let vesselRange = simd_length(view.eye - state.position)
            scene.trajectory = path.points
            scene.trajectoryOpacity = Self.smoothstep(vesselRange, 80, 400)
            scene.drawCraft = vesselRange < 4500
            func place(_ id: String, _ point: SIMD3<Double>?) {
                guard let point, let ndc = view.project(point, aspect: aspect),
                      abs(ndc.x) <= 1.2, abs(ndc.y) <= 1.2 else { return }
                labels.append(OrbitMapLabel(id: id, x: (ndc.x + 1) / 2, y: (1 - ndc.y) / 2, dimmed: view.occulted(point)))
            }
            if vesselRange > 450 { place("LM", state.position) }
            place("AP", path.apoapsis)
            place("PE", path.periapsis)
            place("IMPACT", path.impact)
        }
        if hud.map.labels != labels { hud.map.labels = labels }
        return scene
    }

    /// Menu backdrop for the Orbital descent card: the LM coasting in its parking orbit
    /// while the camera drifts slowly around it.
    func showcaseScene(dt: Double, aspect: Double) -> OrbitScene {
        if !showStarted {
            showStarted = true
            showRig.flightRange = 19
            showRig.flightPitch = 0.24
        }
        let step = min(max(dt, 0), 0.1)
        flight.advance(&showState, controls: OrbitControls(attitude: .inertial, lever: 0, hold: true), seconds: step)
        if showState.status != .flying {
            showState = OrbitFlight.launch()
            showRig.reset()
        }
        showRig.flightYaw += step * 0.08
        showRig.track(showState)
        var view = showRig.view(mode: .flight, state: showState, aspect: aspect, flight: flight)
        // Look a little to the left of the module, so it sits to the right of the menu cards
        view.orientation = view.orientation * simd_quatd(angle: 0.36, axis: SIMD3<Double>(0, 1, 0))
        return makeScene(view: view, of: showState)
    }

    // MARK: Instruments (main.ts updateInstruments / updateOverlay)

    private static func metres(_ value: Double) -> String {
        abs(value) >= 1000 ? String(format: "%.1f km", value / 1000) : "\(Int(value.rounded())) m"
    }

    private func publish() {
        var d = hud.data
        let v = OrbitFlight.velocities(state)
        let clock = Int(max(0, state.elapsed))
        d.met = String(format: "%02d:%02d:%02d", clock / 3600, (clock / 60) % 60, clock % 60)
        d.height = Self.metres(max(0, flight.groundClearance(state.position)))
        d.speed = String(format: "%.1f m/s", simd_length(state.velocity))
        d.spinRate = String(format: "%.1f°/s", simd_length(state.angularVelocity) * 180 / .pi)
        d.vertical = (v.radial >= 0 ? "+" : "") + String(format: "%.1f m/s", v.radial)
        d.horizontal = String(format: "%.1f m/s", v.tangent)
        let terminal = state.status == .landed || state.status == .crashed
        if terminal {
            d.ap = "—"
            d.pe = "—"
        } else {
            d.ap = path.apoAltitude.map { Self.metres($0) } ?? "Unbound"
            d.pe = Self.metres(path.periAltitude)
        }
        d.fuelFraction = state.fuel / OrbitConstants.fuelCapacity
        d.rcsFraction = state.rcsFuel / OrbitConstants.rcsCapacity
        d.fuelText = "\(Int(state.fuel.rounded())) kg"
        d.rcsText = String(format: "%.1f kg", state.rcsFuel)
        d.deltaV = "Δv \(Int(OrbitFlight.deltaV(fuel: state.fuel, rcsFuel: state.rcsFuel).rounded())) m/s"
        d.power = Int((state.throttle * 100).rounded())
        d.lever = controls.lever
        d.hold = attitudeHold
        d.arrestingSpin = state.arrestingSpin
        let activeWarp = flight.safeWarp(state, requested: warp)
        d.warp = warp
        d.warpLimit = activeWarp < warp ? activeWarp : nil
        if state.status != .flying {
            d.warning = nil
        } else if state.rcsFuel <= 0 {
            d.warning = "RCS empty · rotation thrusters unavailable"
        } else if state.fuel <= 0 {
            d.warning = "Descent engine fuel depleted"
        } else {
            d.warning = nil
        }
        d.status = state.status
        switch state.status {
        case .flying:
            d.overlayTitle = ""
            d.overlayBody = ""
        case .escaped:
            d.overlayTitle = "Escaped lunar orbit"
            d.overlayBody = "The module is on an outbound escape trajectory."
        case .landed, .crashed:
            d.overlayTitle = state.status == .landed ? "Touchdown confirmed" : "Lunar impact"
            d.overlayBody = String(format: "%.1f m/s vertical · %.1f m/s horizontal. ", abs(v.radial), v.tangent)
                + (state.status == .landed ? "Landing gear secure."
                    : "Touch down upright below 3 m/s vertical and 1.5 m/s horizontal.")
        }
        d.mapView = viewMode == .map
        d.clean = clean
        d.autoplay = autoplay
        if d != hud.data { hud.data = d }
    }

    private func publishNav() {
        let next = OrbitNavball.instrumentFrame(state)
        if let old = hud.nav.frame {
            func same(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool { simd_length_squared(a - b) < 1e-9 }
            var unchanged = same(old.up, next.up) && same(old.east, next.east) && same(old.north, next.north)
            switch (old.prograde, next.prograde) {
            case let (a?, b?): unchanged = unchanged && same(a, b)
            case (nil, nil): break
            default: unchanged = false
            }
            if unchanged { return }
        }
        hud.nav.frame = next
    }
}

// MARK: GameController glue

extension GameController {
    /// Loads the orbital geology and its renderer on first use.
    func makeOrbit() -> OrbitMode? {
        guard let mode = OrbitMode(assets: QuietMoonAssets.url, hud: orbitHUD, readSavedHold: !options.offscreen) else {
            print("orbit: geology-atlas.bin is missing from the game data")
            return nil
        }
        renderer.loadOrbit(geology: mode.geology, assets: QuietMoonAssets.url)
        mode.autoplay = options.autoplay && options.orbit
        mode.defaultWarp = max(1, options.warp)
        mode.skipTo = max(0, options.orbitSkip)
        mode.timeScale = max(0, options.orbitRate)
        // Scripted and headless runs leave the player's saved attitude-hold choice alone
        mode.persistHold = !options.offscreen && !options.autoplay
        mode.onEnd = { [weak self] status, speed in
            switch status {
            case .landed: self?.audio.synth?.touchdown(impactSpeed: speed)
            case .crashed: self?.audio.synth?.crash()
            case .flying, .escaped: break
            }
        }
        let hud = orbitHUD
        // Clicks on HUD buttons hand the keyboard back to the game view
        func action(_ body: @escaping (OrbitMode) -> Void) -> () -> Void {
            return { [weak self, weak mode] in
                guard let self, let mode, self.orbiting, !self.front.blocksGame else { return }
                body(mode)
                self.focusGame()
            }
        }
        hud.chooseView = { [weak self, weak mode] next in
            guard let self, let mode, self.orbiting, !self.front.blocksGame else { return }
            mode.chooseView(next)
            self.focusGame()
        }
        hud.setThrottle = { [weak self, weak mode] value in
            guard let self, let mode, self.orbiting, !self.front.blocksGame else { return }
            mode.setThrottle(value)
        }
        hud.stepWarp = { [weak self, weak mode] step in
            guard let self, let mode, self.orbiting, !self.front.blocksGame else { return }
            mode.stepWarp(step)
            self.focusGame()
        }
        hud.refocus = { [weak self] in self?.focusGame() }
        hud.toggleHold = action { $0.toggleAttitudeHold() }
        hud.brakeSpin = action { $0.brakeSpin() }
        hud.focusVessel = action { $0.focusVessel() }
        hud.focusMoon = action { $0.focusMoon() }
        hud.restart = action { $0.restart() }
        hud.toggleHUD = action { $0.toggleHUD() }
        hud.toggleHelp = { [weak self] in
            guard let self, self.orbiting, !self.front.blocksGame else { return }
            self.front.showControls.toggle()
            self.focusGame()
        }
        hud.pause = { [weak self] in
            guard let self, self.orbiting, self.front.screen == .playing, !self.front.intro else { return }
            self.setMouseCapture(false)
            self.front.screen = .paused
            self.audio.synth?.silence()
        }
        return mode
    }

    /// Switches to the orbital descent from the 18 km parking orbit. False when the game data is missing.
    func startOrbit() -> Bool {
        guard let orbit else { return false }
        orbiting = true
        audio.synth?.silence()
        orbit.restart()
        return true
    }

    /// One frame of the mode: keys were already handled in gatherInput.
    func orbitFrame(_ scene: inout SceneState, dt: Double, time: Double, frozen: Bool, aspect: Double) {
        guard let orbit else { return }
        if let name = options.camera, time >= options.cameraAt, !orbitCameraScripted {
            orbitCameraScripted = true
            let parts = name.split(separator: ":")
            let numbers = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
            if numbers.count >= 2, let mode = OrbitCameraRig.Mode(rawValue: String(parts[0])) {
                // --camera flight:yaw,pitch[,range] or map:yaw,pitch[,range] poses the camera for a screenshot
                orbit.setCamera(mode, yaw: numbers[0], pitch: numbers[1], range: numbers.count > 2 ? numbers[2] : nil)
            } else if name.hasPrefix("map") {
                // --camera map[@T] opens the orbit map; map-lm also zooms in on the module
                orbit.chooseView(.map)
                if name == "map-lm" { orbit.focusVessel() }
            }
        }
        orbit.update(dt: dt, keys: keys, frozen: frozen)
        if frozen { audio.synth?.silence() } else { audio.synth?.update(throttle: orbit.engineSound, rcs: orbit.rcsSound) }
        scene.orbit = orbit.scene(aspect: aspect)
    }

    /// The orbit HUD as an image, laid out for a 1440-point-wide window, to lay over an
    /// offscreen snapshot (the Metal target only holds the 3D view). On the mode menu it is the
    /// menu itself, so headless runs can check the mode cards.
    func orbitHUDImage(width: Int, height: Int) -> CGImage? {
        let menu = front.screen == .menu
        guard orbiting || menu, width > 0, height > 0 else { return nil }
        let points = 1440.0
        let scale = Double(width) / points
        let model = orbitHUD
        let front = self.front
        return MainActor.assumeIsolated {
            let size = CGSize(width: points, height: Double(height) / scale)
            let content: AnyView = menu
                ? AnyView(FrontEndView(model: front).frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
                : AnyView(OrbitHUDView(model: model, front: front).frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark))
            let renderer = ImageRenderer(content: content)
            renderer.scale = scale
            renderer.isOpaque = false
            return renderer.cgImage
        }
    }
}
