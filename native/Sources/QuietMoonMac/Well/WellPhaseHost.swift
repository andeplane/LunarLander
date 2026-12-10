// The Long Quiet, phase 3 (chapters 8-12): the Well on the Mac. Kaia on foot at the pit, on the
// line, on the floor; the hoist; the clock, the bottle and the battery. The rules live in
// QuietMoonCore/Well (WellPhase); this file feeds it the keys and the mouse, mirrors its
// captions, objectives and gauges into the campaign HUD and builds the scene.
//
// Keys: W/A/S/D walk (W/S on the line), Shift runs, mouse or ←/→ looks, E does the thing the
// prompt names, H runs the hoist's wheel, ↑/↓ change its speed, L the helmet lamp, B changes
// bottles and Z sleeps at the buggy, Tab skips a caption.

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

final class WellPhaseHost: CampaignPhaseHost {
    let id = CampaignPhaseID.well

    private static let lKey: UInt16 = 37
    private static let bKey: UInt16 = 11
    private static let startClockKey = "well.startClockMinutes"
    private static let startSparesKey = "well.startSpares"
    private static let startBatteryKey = "well.startBatteryPercent"

    /// Where the Well is when phase 2 has not left its place (a phase started on its own).
    static let defaultSearchPoint = SIMD2<Double>(3200, -1400)

    private var phase: WellPhase?
    private var pilot = WellAutopilot()
    private weak var director: CampaignDirector?
    private var pending = WellInput()
    private var lastSerial = -1
    private var ended = false
    private var spin = 0.0

    func titleCard(state: CampaignState) -> CampaignCard {
        CampaignCard(style: .title, kicker: id.kicker, title: id.title.uppercased(),
                     slug: "\(CampaignState.clockText(66)) · Sun 14° · 80 km from the Porch",
                     paragraphs: [
                        "The trail ends at a hole in the ground fifty metres across. The crew's rover is parked at the lip, its arm out over the dark.",
                        "Their fuel is at the bottom, a hundred and five metres down, where the Sun has never been. Go down, find it and bring it up. Each pack is four points on the climb gauge.",
                        "One bottle lasts eight hours. The buggy's battery is low. The window will not wait.",
                     ],
                     button: "GO TO THE EDGE")
    }

    func begin(game: GameController, director: CampaignDirector, checkpoint: String?) {
        self.director = director
        ended = false
        lastSerial = -1
        pilot = WellAutopilot()
        let ground = Self.ground(game)
        let state = director.state
        let site: WellSite
        // The trail phase leaves the pit's centre, and the east-rim point where its cable comes in
        // from the shelter (heading west-north-west); the crew's rim camp is on that east side
        if let c = state.places["wellCentre"] {
            site = WellSite.centred(at: [c.x, c.z], ground: ground)
        } else if let rim = state.places["well"] {
            site = WellSite.centred(at: SIMD2(rim.x, rim.z) + simd_normalize(SIMD2<Double>(-1, -0.35)) * WellSite.mouthRadius,
                                    ground: ground)
        } else {
            site = WellSite.find(near: Self.defaultSearchPoint, ground: ground)
        }
        // Without the trail behind it, the Plover as the trail leaves it at the Porch: stripped.
        // The propellant the descent landed with stays (stripping alone turns its 78 into 84);
        // with no landing either, the story's 84.
        if !state.completed.contains(.trail), state.ploverDryKg != PloverSpec.strippedDryKg {
            director.update { s in
                s.ploverDryKg = PloverSpec.strippedDryKg
                if !s.completed.contains(.descent) { s.setTanks(84) }
            }
        }
        // What she arrives with. A restart from a checkpoint begins from these again and replays
        // the phase to the checkpoint's stage (the saved state's clock and bottles are already spent).
        let start: (clock: Double, spares: Int, battery: Double)
        if let minutes = state.counts[Self.startClockKey], let spares = state.counts[Self.startSparesKey],
           let percent = state.counts[Self.startBatteryKey] {
            start = (Double(minutes) / 60, spares, Double(percent) / 100)
        } else {
            // Without phase 2 behind it (a phase started on its own) the book's numbers: the
            // battery low after 80 km, four spare bottles
            let trail = state.completed.contains(.trail)
            start = (max(state.clockHours, 66),
                     trail ? max(state.oxygenBottles - 1, 0) : 4,
                     trail ? min(max(state.batteryPercent / 100, 0.05), 1) : 0.35)
            director.update { s in
                s.counts[Self.startClockKey] = Int((start.clock * 60).rounded())
                s.counts[Self.startSparesKey] = start.spares
                s.counts[Self.startBatteryKey] = Int((start.battery * 100).rounded())
            }
        }
        var p = WellPhase(site: site, clock: start.clock, spareBottles: start.spares, battery: start.battery, terrain: ground)
        if let checkpoint, let stage = WellStage(rawValue: checkpoint), let resumed = stage.fastForward(p, terrain: ground) {
            p = resumed
        }
        phase = p
        director.clockRate = 0
        director.setClock(hours: p.clock)
        director.objectives.set([])
        game.startOnFoot(at: p.position, yaw: p.yaw)
        game.onFoot?.pitch = p.pitch
        updateSky(game: game, phase: p)
        publish(p, director: director, game: game)
        print(String(format: "WELL begin site=(%.0f,%.0f) rim=%.1f clock=%.2f checkpoint=%@", site.center.x, site.center.y,
                     site.rimY, p.clock, checkpoint ?? "start"))
        fflush(stdout)
    }

    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool {
        guard phase != nil else { return false }
        if pressed.contains(Key.e) { pending.interact = true }
        if pressed.contains(Key.up) { pending.winchFaster = true }
        if pressed.contains(Key.down) { pending.winchSlower = true }
        if pressed.contains(Self.lKey) { pending.lampToggle = true }
        if pressed.contains(Key.z) { pending.rest = true }
        if pressed.contains(Self.bKey) { pending.changeBottle = true }
        if pressed.contains(Key.tab) { pending.skipCaption = true }
        // Every other key stays out of the mode underneath (Escape is the front end's)
        return true
    }

    func update(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool) {
        guard var p = phase else { return }
        let ground = Self.ground(game)
        if !frozen, dt > 0, !ended {
            let auto = game.options.autoplay
            var input = pending
            if auto {
                input = pilot.input(for: p, dt: dt, terrain: ground)
            } else {
                input.move.y = (game.keys.isDown(Key.w) ? 1 : 0) - (game.keys.isDown(Key.s) ? 1 : 0)
                input.move.x = (game.keys.isDown(Key.d) ? 1 : 0) - (game.keys.isDown(Key.a) ? 1 : 0)
                input.run = game.keys.isDown(Key.shift) || game.keys.isDown(Key.rightShift)
                input.haul = game.keys.isDown(Key.h)
                // The mouse turns the walker (OnFootHost); the arrows left and right turn too
                if var walker = game.onFoot {
                    let turn = 1.6 * dt
                    walker.look(dYaw: (game.keys.isDown(Key.left) ? turn : 0) - (game.keys.isDown(Key.right) ? turn : 0), dPitch: 0)
                    game.onFoot = walker
                    p.yaw = walker.yaw
                    p.pitch = walker.pitch
                }
            }
            pending = WellInput()
            // --warp N runs the autopilot N times faster (headless checks of the whole phase)
            let steps = auto ? max(1, Int(game.options.warp.rounded())) : 1
            var events: [WellEvent] = []
            for k in 0..<steps {
                var i = input
                if k > 0 { i = pilot.input(for: p, dt: dt, terrain: ground) }
                events += p.step(dt: dt, input: i, terrain: ground)
                if p.mode == .finished { break }
                if case .failed = p.mode { break }
            }
            if p.hoist.speed > 0 { spin += p.hoist.speed * dt * Double(steps) / RoverConfig.wheelRadius }
            // The walker follows the phase (position for the mouse, view for the autopilot)
            game.onFoot?.position = p.position
            game.onFoot?.yaw = p.yaw
            game.onFoot?.pitch = p.pitch
            phase = p
            handle(events, phase: p, game: game, director: director)
        }
        director.setClock(hours: p.clock)
        mirrorCaption(p, director: director)
        updateSky(game: game, phase: p)
        publish(p, director: director, game: game)
        game.campaign.prompt = prompt(p, terrain: ground)
        buildScene(&scene, phase: p, game: game, ground: ground)
    }

    func end(game: GameController) {
        director?.clockRate = 1.0 / 3600
        game.stopOnFoot()
        phase = nil
    }

    // MARK: Events

    private func handle(_ events: [WellEvent], phase p: WellPhase, game: GameController, director: CampaignDirector) {
        for e in events {
            switch e {
            case .checkpoint:
                // Before the floor there is nothing to come back to: a restart is the phase's start
                guard let stage = WellStage.reached(by: p) else { break }
                save(p, director: director)
                director.checkpoint(stage.rawValue)
            case .objective(let id):
                print("WELL objective \(id.rawValue) clock=\(String(format: "%.2f", p.clock))")
                fflush(stdout)
            case .strike(let pack, let cracked):
                print("WELL strike pack=\(pack) cracked=\(cracked)")
                fflush(stdout)
            case .teoPass:
                break
            case .finished:
                ended = true
                save(p, director: director)
                showResult(p, game: game, director: director)
            case .failed(let why):
                ended = true
                print("WELL failed: \(why)")
                fflush(stdout)
                game.campaign.showCard(CampaignCard(style: .warning, kicker: id.kicker, title: "THE WELL KEEPS HER",
                                                    slug: CampaignState.clockText(p.clock), paragraphs: [why],
                                                    button: "TRY AGAIN FROM THE CHECKPOINT", secondaryButton: "MAIN MENU")) { primary in
                    if primary { game.campaign.restartFromCheckpoint(game: game) } else { game.front.mainMenu() }
                }
            }
        }
    }

    /// What the next phase needs: the packs on the trailer, bottles, battery and the clock.
    private func save(_ p: WellPhase, director: CampaignDirector) {
        let r = p.result
        director.update { s in
            s.counts["fuelPacks"] = r.packs
            s.counts["crackedPacks"] = r.crackedPacks
            s.oxygenBottles = r.spareBottles + 1
            s.batteryPercent = r.battery * 100
            s.clockHours = r.clock
            if r.recordingPlayed { s.set("well.recording") }
            if r.teoHeardRecording { s.set("well.teoHeardRecording") }
            if r.coresRecovered { s.set("well.cores") }
            s.places["wellCentre"] = CampaignPlace(x: p.site.center.x, z: p.site.center.y)
        }
    }

    private func showResult(_ p: WellPhase, game: GameController, director: CampaignDirector) {
        let r = p.result
        let climb = Self.climb(director.state, packs: r.packs)
        var paragraphs = ["\(r.packs) packs on the trailer" + (r.crackedPacks > 0 ? ", \(r.crackedPacks) cracked on the way up." : ".")
                          + " Eighty kilometres west to the Porch, on a battery at \(Int(r.battery * 100)) %."]
        paragraphs.append(r.recordingPlayed ? "She has heard the crew's last recording" + (r.teoHeardRecording ? ", and so has Teo." : ". Teo has not.")
                          : "The recorder is still on its stool at the bottom, unplayed.")
        if r.coresRecovered { paragraphs.append("Amara's sample case rides in the buggy's footwell.") }
        print(String(format: "WELL finished packs=%d cracked=%d clock=%.2f climb=%.1f recording=%d cores=%d", r.packs, r.crackedPacks,
                     r.clock, climb, r.recordingPlayed ? 1 : 0, r.coresRecovered ? 1 : 0))
        fflush(stdout)
        game.campaign.showCard(CampaignCard(style: .result, kicker: id.kicker, title: "OUT OF THE WELL",
                                            slug: "\(CampaignState.clockText(r.clock)) · Sun \(Int(p.sunElevationDeg.rounded()))°",
                                            paragraphs: paragraphs, figure: ClimbGauge.text(climb),
                                            figureCaption: "CLIMB, ONCE THE PACKS ARE IN THE PLOVER", button: "ROLL WEST")) { _ in
            director.completePhase()
        }
    }

    /// The climb gauge with this many 40 kg packs in the Plover's tanks.
    static func climb(_ state: CampaignState, packs: Int) -> Double {
        ClimbGauge.tanks(propellantKg: state.ploverPropellantKg + Double(packs) * PloverSpec.packKg, dryKg: state.ploverDryKg)
    }

    // MARK: HUD

    /// The phase's captions go through the campaign's caption line, one at a time, as it shows them.
    private func mirrorCaption(_ p: WellPhase, director: CampaignDirector) {
        guard p.captionSerial != lastSerial else { return }
        lastSerial = p.captionSerial
        director.clearCaptions()
        guard let c = p.caption else { return }
        let speaker: Speaker = c.speaker == .kaia ? .narration : Speaker(c.speaker.label ?? "")
        director.say(StoryLine(speaker, c.text, duration: max(0.5, c.seconds - p.captionAge)))
    }

    private func publish(_ p: WellPhase, director: CampaignDirector, game: GameController) {
        // Objectives: what is done, the next one needed, and the optional ones once she is on the floor
        var items: [Objective] = []
        var activeSet = false
        for o in p.objectives {
            var state = ObjectiveState.pending
            if o.done {
                state = .done
            } else if o.optional {
                state = p.reachedFloor ? .active : .pending
            } else if !activeSet {
                state = .active
                activeSet = true
            }
            items.append(Objective(id: o.id.rawValue, title: o.title, detail: o.optional ? "Optional" : nil, state: state,
                                   progress: o.progress))
        }
        if director.objectives.items != items { director.objectives.set(items) }

        // Gauges
        let bottleMinutes = Int((p.bottle * 60).rounded(.down))
        director.setReadout(CampaignReadout(id: "o2", label: "O₂ · \(p.spareBottles) SPARE",
                                            value: String(format: "%d:%02d", bottleMinutes / 60, bottleMinutes % 60),
                                            level: p.bottle < 1 ? .warning : (p.bottle < 2 ? .caution : .normal),
                                            fraction: p.bottle / WellPhase.bottleHours))
        director.setReadout(CampaignReadout(id: "battery", label: "BUGGY BATTERY", value: "\(Int((p.battery * 100).rounded())) %",
                                            level: p.battery < 0.1 ? .warning : (p.battery < WellPhase.rollBattery ? .caution : .normal),
                                            fraction: p.battery, mark: WellPhase.rollBattery))
        let climb = Self.climb(director.state, packs: p.intactTrailerPacks)
        director.setReadout(CampaignReadout(id: "tanks", label: "CLIMB · \(p.intactTrailerPacks)/\(WellPhase.trailerSlots) PACKS",
                                            value: ClimbGauge.text(climb), level: climb < 100 ? .caution : .normal,
                                            fraction: min(1, climb / 120), mark: 100.0 / 120))
        let depth = p.site.depth(ofY: p.position.y)
        if depth > 2 {
            director.setReadout(CampaignReadout(id: "depth", label: "DEPTH", value: "\(Int(depth.rounded())) m",
                                                fraction: min(1, depth / WellSite.depth)))
        } else {
            director.removeReadout("depth")
        }
        if p.hoist.rigged {
            let names = ["SLOW", "MEDIUM", "FAST"]
            var swing = 0.0
            for j in p.hoist.clips.indices { swing = max(swing, abs(p.hoist.swingOffset(ofClip: j))) }
            let f = swing / WellHoist.clearance
            director.setReadout(CampaignReadout(id: "wheel", label: "WHEEL \(names[p.hoist.speedSetting]) · SWING",
                                                value: "\(Int((f * 100).rounded())) %",
                                                level: f > 0.8 ? .warning : (f > 0.5 ? .caution : .normal), fraction: min(1, f), mark: 1))
        } else {
            director.removeReadout("wheel")
        }
        if p.heronOverhead {
            director.setReadout(CampaignReadout(id: "heron", label: "HERON", value: "OVERHEAD", level: .caution))
        } else if let next = p.nextPass {
            let m = Int(((next - p.clock) * 60).rounded(.up))
            director.setReadout(CampaignReadout(id: "heron", label: "HERON PASS", value: String(format: "%d:%02d", m / 60, m % 60)))
        } else {
            director.removeReadout("heron")
        }
    }

    private func prompt(_ p: WellPhase, terrain: (Double, Double) -> Double) -> String? {
        switch p.mode {
        case .walk:
            var parts: [String] = []
            if let a = p.availableAction(terrain: terrain) { parts.append("E  \(a.prompt)") }
            if p.haulAvailable { parts.append("H  run the wheel") }
            if p.canChangeBottle { parts.append("B  change bottles (\(p.spareBottles) spare)") }
            if p.canRest, p.battery < 1 { parts.append("Z  sleep in the bivvy (3 h)") }
            return parts.isEmpty ? nil : parts.joined(separator: "    ")
        case .rope:
            return "W  climb    S  rappel"
        case .knot(let step, let up, let busy):
            return busy > 0 ? WellPhase.knotStep(step, up: up) : "E  \(WellPhase.knotStep(step, up: up))"
        case .task(let action, let elapsed, _):
            return "\(action.prompt)  \(Int(min(1, elapsed / action.task.seconds) * 100)) %"
        case .listening:
            return "Listening.    Tab  next line"
        case .resting:
            return "Sleeping. The panels take what light there is."
        case .finished, .failed:
            return nil
        }
    }

    // MARK: World

    private static func ground(_ game: GameController) -> (Double, Double) -> Double {
        let sampler = game.sampler
        return { x, z in sampler.height(x, z) }
    }

    /// The story's Sun (low in the west-north-west, setting over the phase) and no Earth: this is the far side.
    private func updateSky(game: GameController, phase p: WellPhase) {
        let local = game.renderer.lighting.skyRotation.inverse.act(p.sunDirection)
        let el = asin(min(max(local.y, -1), 1)) * 180 / .pi
        let az = atan2(local.x, local.z)
        game.campaign.setSky(game: game, sunElevationDeg: el, sunAzimuth: az, earthAzimuth: az + .pi, earthElevationDeg: -40)
    }

    private func buildScene(_ scene: inout SceneState, phase p: WellPhase, game: GameController, ground: @escaping (Double, Double) -> Double) {
        var cam = Camera()
        cam.fovYRadians = 70 * .pi / 180
        cam.near = 0.05
        cam.position = p.eye
        cam.orientation = simd_quatd(angle: p.yaw, axis: [0, 1, 0]) * simd_quatd(angle: p.pitch, axis: [1, 0, 0])
        scene.camera = cam
        scene.landerPosition = nil
        scene.drawLander = false
        scene.drawCockpit = false
        scene.engineThrottle = 0
        scene.padCenter = nil
        scene.impactPoint = nil
        scene.well = WellScene(phase: p, look: p.lookDirection, sunIntensity: game.renderer.lighting.sunIntensity, terrain: ground)

        // The buggy (the trailer and the jacked wheel's line are Well pieces)
        let b = p.buggyPosition
        let q = simd_quatd(angle: p.buggy.z, axis: [0, 1, 0])
        var lengths = [Double](repeating: 0.24, count: 4)
        var spins = [Double](repeating: 0, count: 4)
        if p.hoist.rigged {
            lengths[3] = 0.12
            spins[3] = spin
        }
        let y = ground(b.x, b.y) + RoverConfig.wheelRadius + 0.24
        scene.rover = RoverPose(position: [b.x, y, b.y], orientation: q, lengths: lengths, angles: [0, 0, 0, 0], spins: spins,
                                drawCrew: false, crewAboard: false)
        // The crew's rover, parked square to the edge where they left it, seats empty
        let c = p.crewRover
        scene.parkedRovers = [RoverPose(position: [c.x, ground(c.x, c.z) + RoverConfig.wheelRadius + 0.24, c.z],
                                        orientation: simd_quatd(angle: WellPhase.crewRoverYaw, axis: [0, 1, 0]),
                                        lengths: [Double](repeating: 0.24, count: 4), angles: [0, 0, 0, 0], spins: [0, 0, 0, 0],
                                        drawCrew: false, crewAboard: false)]
    }
}
