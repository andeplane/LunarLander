// The low road on the Mac (The Long Quiet, chapter 15): the Plover's launch
// from the Porch in the dark, the coast on "an orbit that is not one", and
// Heron's catch. Owns the LowRoad simulation (QuietMoonCore/GettingHome),
// the camera, time warp and the keys; hands the renderer an OrbitScene with
// Heron in it and publishes the instruments for LowRoadHUD.swift.
//
// Keys: Space or Return lights the engine (on Teo's mark), W / S pitch the nose
// over / back up (or ↑ / ↓), 1-6 time warp on the coast, C or M the map.

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd
import SwiftUI

struct LowRoadHUDData: Equatable {
    var visible = false
    /// The caption strip is drawn here (standalone runs); in the campaign the shared HUD shows them.
    var showCaptions = true
    var stage = ""
    var countdown: String?
    var climb = 0.0
    var climbText = "0"
    var height = ""
    var speed = ""
    var vertical = ""
    /// Pitch from vertical, degrees: where the nose is, and the flight director's cue.
    var pitch = 0.0
    var command = 0.0
    var cue: Double?
    var arc: String?
    var arcWarning = false
    var heron: String?
    /// Heron on screen, 0...1 from the top-left; nil when behind the camera or off screen.
    var heronMarker: SIMD2<Double>?
    var heronMarkerLabel = ""
    var warp = 1.0
    var caption: StoryLine?
    var overlayTitle = ""
    var overlayBody = ""
    var mapView = false
    /// The mirror-flash signal at the Porch (HomePhase), drawn whether or not the flight instruments are.
    var signal: SignalHUDData?
}

/// The three flashes: where Heron and the mirror's beam are on screen (0...1 from the top-left).
struct SignalHUDData: Equatable {
    var heron: SIMD2<Double>?
    var beam: SIMD2<Double>?
    var onTarget = false
    var flashes = 0
    var hint = ""
}

final class LowRoadHUDModel: ObservableObject {
    @Published var data = LowRoadHUDData()
}

final class LowRoadMode {
    let road: LowRoad
    let hud: LowRoadHUDModel
    private var rig = OrbitCameraRig()
    private(set) var viewMode: OrbitCameraRig.Mode = .flight
    private(set) var warp = 1.0
    /// The guidance cue flies the Plover and the engine lights on the mark (--autoplay).
    var autopilot = false
    /// Not part of the campaign: the HUD draws its own captions.
    var standalone = true
    /// Set when a campaign card covers the screen: the result panel would sit under its kicker.
    var hideOverlay = false {
        didSet { if hideOverlay { hud.data.overlayTitle = ""; hud.data.overlayBody = "" } }
    }
    /// Each line of radio and narration as it happens (the campaign forwards them to its captions).
    var onLine: (StoryLine) -> Void = { _ in }
    /// Fired once when the run ends: home, impacted, crashed or gone round.
    var onEnd: (LowRoad.Phase) -> Void = { _ in }

    private var path = OrbitPath()
    private var pathIn = 0.0
    private var publishIn = 0.0
    private var lastAspect = 1.6
    private var ended = false
    private var captions: [StoryLine] = []
    private var captionLeft = 0.0
    private var logIn = 0.0

    /// Pitch rate of a held key, degrees per second.
    static let pitchRate = 12.0
    static let warpLevels: [Double] = [1, 2, 4, 8, 16, 32]

    init(geology: OrbitGeology, config: LowRoadConfig, hud: LowRoadHUDModel) {
        road = LowRoad(geology: geology, config: config)
        self.hud = hud
        rig.reset()
        rig.flightRange = 22
        rig.flightPitch = 0.12
    }

    /// Story hours at the moment (the low road is lit at L+110 on Teo's mark).
    var storyHours: Double { HomeClock.lowRoad + (road.time - road.markTime) / 3600 }

    /// Where the Sun is: just set in the west at the Porch.
    var sunDirection: SIMD3<Double> { road.site.sunDirection(elevation: HomeClock.porchSun(hours: storyHours)) }

    /// Earth: low in the west, a thin crescent about 26° round from the Sun (as at the Porch).
    var earthDirection: SIMD3<Double> { road.site.sunDirection(elevation: 6, azimuth: 34) }

    var finished: Bool { [.home, .impacted, .crashed, .goneRound].contains(road.phase) }

    // MARK: Input

    func handleKeys(pressed: Set<UInt16>, keys: KeyState) {
        if pressed.contains(Key.space) || pressed.contains(Key.returnKey) { road.ignite() }
        for (index, code) in Key.digits.prefix(Self.warpLevels.count).enumerated() where pressed.contains(code) {
            warp = Self.warpLevels[index]
        }
        if pressed.contains(Key.c) || pressed.contains(Key.m) { viewMode = viewMode == .map ? .flight : .map }
    }

    func drag(dx: Double, dy: Double) { rig.drag(dx: dx, dy: dy, mode: viewMode) }
    func scroll(pixels: Double) { rig.zoom(pixels: pixels, mode: viewMode, aspect: lastAspect) }

    // MARK: Frame

    func update(dt frameDt: Double, keys: KeyState, frozen: Bool) {
        let dt = min(0.25, max(0, frameDt))
        if frozen || dt == 0 { return }
        if autopilot {
            road.autopilot = true
            if road.phase == .countdown && road.countdownRemaining <= 0 { road.ignite() }
            if road.phase == .coasting || road.phase == .transfer { warp = 16 }
        } else if road.phase == .burning {
            var input = 0.0
            if keys.isDown(Key.w) || keys.isDown(Key.up) { input += 1 }
            if keys.isDown(Key.s) || keys.isDown(Key.down) { input -= 1 }
            road.pitchCommand = max(0, min(110, road.pitchCommand + input * Self.pitchRate * dt))
        }
        let events = road.step(seconds: dt, warp: warp)
        for event in events {
            for line in GettingHomeScript.lowRoad(event) { say(line) }
            if case .engineStop = event { warp = 1 }
        }
        if finished && !ended {
            ended = true
            warp = 1
            onEnd(road.phase)
        }
        advanceCaptions(dt)
        pathIn -= dt
        if pathIn <= 0 {
            pathIn = 0.25
            path = road.ploverFlight.predictPath(road.plover)
        }
        publishIn -= dt
        if publishIn <= 0 {
            publishIn = 0.1
            publish()
        }
        logIn -= dt
        if logIn <= 0 {
            logIn = 2
            print(String(format: "LOWROAD t=%.1f phase=%@ h=%.0f v=%.1f fuel=%.1f pitch=%.1f cue=%@ impact=%@ heron=%.0f",
                         road.time, "\(road.phase)", road.heightAboveMean, road.speed, road.plover.fuel, road.pitchCommand,
                         road.cuePitch.map { String(format: "%.1f", $0) } ?? "-",
                         road.timeToImpact.map { String(format: "%.0f", $0) } ?? "-",
                         simd_distance(road.heron.position, road.plover.position)))
            fflush(stdout)
        }
    }

    private func say(_ line: StoryLine) {
        onLine(line)
        if standalone { captions.append(line) }
    }

    private func advanceCaptions(_ dt: Double) {
        guard standalone else { return }
        captionLeft -= dt
        if captionLeft <= 0 {
            if captions.isEmpty {
                if hud.data.caption != nil { hud.data.caption = nil }
            } else {
                let line = captions.removeFirst()
                captionLeft = line.displaySeconds
                hud.data.caption = line
            }
        }
    }

    // MARK: Scene

    func scene(aspect: Double) -> OrbitScene {
        lastAspect = aspect
        let s = road.plover
        rig.track(s)
        let view = rig.view(mode: viewMode, state: s, aspect: aspect, flight: road.ploverFlight)
        var scene = OrbitScene(view: view, craftPosition: s.position, craftOrientation: s.orientation,
                               sunDirection: sunDirection)
        scene.throttle = road.phase == .burning && s.fuel > 0 ? s.throttle : 0
        scene.rcsFiring = road.phase == .burning ? s.rcsFiring : []
        scene.elapsed = road.time
        scene.eyeClearance = max(0, road.ploverFlight.groundClearance(view.eye))
        scene.craftClearance = max(0, road.ploverFlight.groundClearance(s.position))
        let up = simd_normalize(road.heron.position)
        scene.heron = OrbitCompanion(position: road.heron.position, forward: road.heronFacing, up: up,
                                     burning: road.heronBurning)
        if viewMode == .map {
            scene.trajectory = path.points
        }
        // Heron's marker for the HUD.
        var marker: SIMD2<Double>?
        if let ndc = view.project(road.heron.position, aspect: aspect),
           abs(ndc.x) <= 1, abs(ndc.y) <= 1, !view.occulted(road.heron.position) {
            marker = SIMD2((ndc.x + 1) / 2, (1 - ndc.y) / 2)
        }
        let range = simd_distance(road.heron.position, road.plover.position)
        let shown = range > 60 ? marker : nil
        let label = shown == nil ? hud.data.heronMarkerLabel : Self.distance(range)
        if hud.data.heronMarker != shown || hud.data.heronMarkerLabel != label || hud.data.mapView != (viewMode == .map) {
            hud.data.heronMarker = shown
            hud.data.heronMarkerLabel = label
            hud.data.mapView = viewMode == .map
        }
        return scene
    }

    // MARK: Instruments

    static func distance(_ metres: Double) -> String {
        metres >= 1000 ? String(format: "%.1f km", metres / 1000) : "\(Int(metres.rounded())) m"
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func publish() {
        var d = hud.data
        d.visible = true
        d.showCaptions = standalone
        let s = road.plover
        let tanks = ClimbGauge.tanks(propellantKg: s.fuel, dryKg: road.config.ploverDryMass)
        d.climb = tanks
        d.climbText = "\(Int(max(0, tanks).rounded(.down)))"
        d.height = String(format: "%.1f km", road.heightAboveMean / 1000)
        d.speed = String(format: "%.0f m/s", road.speed)
        let radial = simd_dot(s.velocity, simd_normalize(s.position))
        d.vertical = (radial >= 0 ? "+" : "") + String(format: "%.1f m/s", radial)
        let up = simd_normalize(s.position)
        d.pitch = acos(max(-1, min(1, simd_dot(s.thrustAxis, up)))) * 180 / .pi
        d.command = road.pitchCommand
        d.cue = road.cuePitch
        d.warp = road.allowedWarp(warp)
        d.countdown = road.phase == .countdown
            ? (road.countdownRemaining > 0 ? String(format: "T−%.0f", road.countdownRemaining.rounded(.up)) : "LIGHT IT")
            : nil
        switch road.phase {
        case .countdown: d.stage = "ON THE PAD · LIGHT ON TEO'S MARK"
        case .burning: d.stage = "ASCENT · BURN IT DRY"
        case .coasting, .transfer: d.stage = road.impactTime == nil ? "ORBIT" : "THE LOW ROAD · COASTING"
        case .approach: d.stage = "HERON CLOSING"
        case .docked, .climbing: d.stage = "HARD DOCK · CLIMBING OUT"
        case .home: d.stage = "HOME"
        case .impacted, .crashed: d.stage = "LOST"
        case .goneRound: d.stage = "NO FLAME"
        }
        // Once Heron has the stack the coast arc's impact time no longer applies (it goes negative).
        if let left = road.timeToImpact, left > 0, ![.docked, .climbing, .home, .impacted, .crashed].contains(road.phase) {
            d.arc = "GROUND IN " + Self.clock(left)
            d.arcWarning = left < 6 * 60
        } else {
            d.arc = nil
            d.arcWarning = false
        }
        if road.phase != .countdown && road.phase != .burning && road.phase != .home {
            let range = simd_distance(road.heron.position, road.plover.position)
            d.heron = "HERON " + Self.distance(range)
            if let plan = road.plan, road.time < plan.dockTime {
                d.heron! += " · DOCK IN " + Self.clock(plan.dockTime - road.time)
            }
        } else {
            d.heron = nil
        }
        switch road.phase {
        case .home:
            d.overlayTitle = "CAUGHT"
            let minutes = road.dockedAt.flatMap { dock in road.cutoffTime.map { (dock - $0) / 60 } }
            let spare = road.impactTime.flatMap { impact in road.dockedAt.map { (impact - $0) / 60 } }
            var body = minutes.map { String(format: "Hard dock %.0f minutes after engine stop", $0) } ?? "Heron has you"
            if let spare { body += String(format: ", %.0f minutes before the ground.", spare) } else { body += "." }
            d.overlayBody = body
        case .impacted, .crashed:
            d.overlayTitle = road.plan == nil ? "TOO SHORT" : "THE GROUND ARRIVED"
            d.overlayBody = road.plan == nil
                ? "The arc came down before Heron could reach it. Fly the cue: flat, ugly, and on time."
                : "Heron could not get there in time."
        case .goneRound:
            d.overlayTitle = "NO FLAME"
            d.overlayBody = "Teo goes round again. Light the engine on his mark."
        default:
            d.overlayTitle = ""
            d.overlayBody = ""
        }
        if hideOverlay {
            d.overlayTitle = ""
            d.overlayBody = ""
        }
        if d != hud.data { hud.data = d }
    }
}
