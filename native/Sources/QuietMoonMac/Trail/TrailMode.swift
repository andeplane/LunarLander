// The Long Quiet, phase 2 on the Mac: the trail by buggy (QuietMoonCore/Campaign/Trail).
// GameController owns one of these while the phase runs (--trail, or the campaign). It turns key
// presses into the phase's input, caps the rover's throttle with the phase's speed limit, steers
// for the autopilot, sets the sky from the story clock, builds the props and feeds the trail HUD.

import AppKit
import Foundation
import QuietMoonAssets
import QuietMoonCore
import QuietMoonRender
import simd

final class TrailMode {
    let phase: TrailPhase
    let hud: TrailHUDModel
    /// Plays the phase on its own (--autoplay).
    let pilot: TrailAutopilot?
    /// Where the buggy starts (on the line east of the Plover, or at the checkpoint) and its compass bearing.
    let spawn: SIMD2<Double>
    let spawnBearing: Double
    private let fixedProps: [PropInstance]
    private var input = TrailInput()
    private var dismissRequested = false
    private var hudClock = 0.0
    private var clickFlash = 0.0
    private var lastClues: [String] = []
    /// Clue ids opened so far, with the run time they opened at (headless snapshots).
    private(set) var clueLog: [(id: String, time: Double)] = []

    init(plover: SIMD2<Double>, sampler: TerrainHeightSampler, autoplay: Bool, checkpoint: TrailPhase.Checkpoint = .start,
         hud: TrailHUDModel) {
        self.hud = hud
        let height: (Double, Double) -> Double = { sampler.height($0, $1) }
        let route = TrailRoute(plover: plover, height: height)
        if checkpoint == .start {
            phase = TrailPhase(route: route, height: height)
            spawn = route.points[0]
            spawnBearing = 90
        } else {
            let at = TrailPhase.progress(at: checkpoint, route: route)
            phase = TrailPhase(route: route, progress: at.progress, height: height)
            spawn = at.spawn
            spawnBearing = at.bearing
        }
        pilot = autoplay ? TrailAutopilot() : nil
        fixedProps = TrailProps.fixed(route: route, height: height)
            + [PropInstance(.lander, at: SIMD3(plover.x, sampler.height(plover.x, plover.y), plover.y), orientation: simd_quatd(angle: 0.4, axis: [0, 1, 0]))]
        hud.data.mapRoute = stride(from: 0, to: route.points.count, by: 4).map { route.points[$0] } + [route.points.last!]
        hud.data.sites = TrailHUDData.knownSites(route: route)
        print(String(format: "TRAIL route %.0f m, plover %.0f,%.0f, gnomon %.0f,%.0f, well rim %.0f,%.0f",
                     route.worldLength, plover.x, plover.y, route.site(.gnomon).position.x, route.site(.gnomon).position.y,
                     route.site(.wellRim).position.x, route.site(.wellRim).position.y))
        fflush(stdout)
    }

    /// Seconds the autopilot leaves a clue card open.
    var cardSeconds: Double { pilot?.cardSeconds ?? 3 }

    // MARK: Input

    /// E, B and Z this frame; Return or Space closes a clue card. True when a key was used.
    @discardableResult
    func handleKeys(_ pressed: Set<UInt16>) -> Bool {
        var used = false
        if phase.openClue != nil, pressed.contains(Key.returnKey) || pressed.contains(Key.space) || pressed.contains(Key.e) {
            dismissRequested = true
            return true
        }
        if pressed.contains(Key.e) { input.interact = true; used = true }
        if pressed.contains(Key.b) { input.bearing = true; used = true }
        if pressed.contains(Key.z) { input.rest = true; used = true }
        if pressed.contains(Key.n) { hud.data.showNotes.toggle(); used = true }
        return used
    }

    /// The rover's controls this frame: the player's (or the autopilot's), within the phase's limit.
    func controls(rover: RoverBody, throttle: Double, steer: Double, brake: Bool, dt: Double)
        -> (throttle: Double, steer: Double, brake: Bool, recover: Bool) {
        var t = throttle, s = steer, b = brake, recover = false
        if let pilot {
            let f = rover.forward
            let c = pilot.controls(phase: phase, rover: state(rover), forward: SIMD2(f.x, f.z), dt: dt)
            (t, s, b, recover) = (c.throttle, c.steer, c.brake, c.recover)
            if c.dismiss { dismissRequested = true }
            input.interact = input.interact || c.interact
            input.bearing = input.bearing || c.bearing
            input.rest = input.rest || c.rest
        }
        let limit = phase.speedLimit
        if limit == 0 { return (0, s, true, recover) }
        if t > 0 { t = min(t, limit) }
        // A single press of space still brakes; the phase never holds the buggy otherwise
        return (t, s, b, recover)
    }

    private func state(_ rover: RoverBody) -> TrailRover {
        TrailRover(position: rover.position, velocity: rover.velocity, speed: rover.speed)
    }

    // MARK: Per frame

    /// Steps the phase once per frame (after the rover has moved). Returns the phase's events.
    func update(rover: RoverBody?, dt: Double, time: Double) -> [TrailEvent] {
        if dismissRequested { phase.dismissClue(); dismissRequested = false }
        guard let rover else { return [] }
        let events = phase.step(dt: dt, rover: state(rover), input: input)
        input = TrailInput()
        for e in events {
            switch e {
            case .click: clickFlash = 0.25
            case let .clue(clue):
                clueLog.append((clue.id, time))
                print(String(format: "TRAIL-CLUE %@ t=%.1f L+%.2f", clue.id, time, phase.hours))
            case let .say(line):
                print("TRAIL-SAY \(line.speaker.rawValue): \(line.text)")
            case .completed:
                print(String(format: "TRAIL-COMPLETE t=%.1f L+%.2f battery=%.0f air=%.1f", time, phase.hours,
                             phase.progress.supplies.battery, phase.progress.supplies.airHours))
            case let .failed(reason):
                print("TRAIL-FAILED \(reason)")
            case let .checkpoint(id):
                print(String(format: "TRAIL-CHECKPOINT %@ t=%.1f L+%.2f", id, time, phase.hours))
            default: break
            }
        }
        if !events.isEmpty { fflush(stdout) }
        clickFlash = max(0, clickFlash - dt)
        return events
    }

    /// The buggy was put back on its wheels.
    func recovered() { _ = phase.recovered() }

    func props(rover: RoverBody?) -> [PropInstance] {
        fixedProps + TrailProps.dynamic(phase: phase, rover: rover?.position, roverBearing: rover?.bearing ?? 0)
    }

    /// The Sun from the story clock; Earth sinking behind the Porch.
    func light(_ lighting: inout Lighting, at p: SIMD3<Double>, sunOverride: Double?) {
        lighting.sunElevation = (sunOverride ?? phase.sunElevationDeg) * .pi / 180
        lighting.sunAzimuth = phase.sunAzimuth
        lighting.earthAzimuth = .pi * 1.5
        lighting.earthElevation = phase.earthElevationDeg(at: SIMD2(p.x, p.z)) * .pi / 180
    }

    // MARK: HUD

    /// Publishes the HUD ten times a second (and at once when something changed).
    func publishHUD(rover: RoverBody?, dt: Double, force: Bool = false) {
        hudClock += dt
        guard force || hudClock >= 0.1 || clickFlash > 0 else { return }
        hudClock = 0
        var d = hud.data
        d.visible = true
        d.objectives = phase.objectives.filter { $0.state != .pending }
        d.caption = phase.currentCaption
        d.prompt = phase.prompt
        d.clue = phase.openClue
        if let id = d.clue?.image, d.clueImageName != id {
            d.clueImageName = id
            d.clueImage = QuietMoonAssets.url(id).flatMap { NSImage(contentsOf: $0) }
        } else if d.clue?.image == nil {
            d.clueImageName = nil
            d.clueImage = nil
        }
        d.clock = TrailClock.label(phase.hours)
        d.sun = String(format: "%.0f°", phase.sunElevationDeg)
        d.tanks = phase.progress.tanks
        d.air = phase.progress.supplies.bottlesLabel
        d.airHours = phase.progress.supplies.airHours
        d.battery = phase.progress.supplies.battery
        d.radio = phase.radioStatus
        d.hearing = phase.hearing != nil
        d.click = clickFlash > 0
        d.resting = phase.resting
        d.bogged = phase.bogged > 0
        d.notes = phase.progress.notes
        d.bearings = phase.progress.bearings.map { ($0.station, $0.degrees) }
        d.fixes = Array(phase.progress.fixes.values)
        if let rover {
            let p = SIMD2(rover.position.x, rover.position.z)
            d.rover = p
            d.roverBearing = rover.bearing * 180 / .pi
            d.storyKm = phase.route.storyKm(at: p)
            if let w = phase.waypoint(from: p) {
                d.waypointLabel = w.label
                d.waypointDistance = simd_distance(p, w.target)
                d.waypointBearing = TrailPinger.bearing(from: p, to: w.target)
                d.waypoint = w.target
            } else {
                d.waypointLabel = nil
                d.waypoint = nil
            }
        }
        d.completed = phase.completed
        d.failure = phase.failure
        hud.data = d
    }
}
