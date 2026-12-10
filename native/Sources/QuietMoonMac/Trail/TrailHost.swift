// The Long Quiet, phase 2 in the campaign: the trail by buggy (chapters 4 to 7). Plugs TrailMode
// (the phase's logic, props and sky) into the campaign framework: captions, objectives, gauges
// and the clue cards go through the director and the shared campaign HUD; the trail's own HUD
// (TrailHUD.swift) adds the map, the pinger, the radio and the fender notes.

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

final class TrailPhaseHost: CampaignPhaseHost {
    let id = CampaignPhaseID.trail
    private var mode: TrailMode?
    /// Run time of the last clue card a headless snapshot was taken for.
    private var shotLogged = -1.0
    private var ended = false
    private weak var director: CampaignDirector?
    private var savedClockRate = 1.0 / 3600

    func titleCard(state: CampaignState) -> CampaignCard {
        let intro = TrailStory.intro
        return CampaignCard(style: .title, kicker: id.kicker, title: id.title.uppercased(), slug: intro.slug,
                            paragraphs: intro.body, button: "DRIVE")
    }

    func begin(game: GameController, director: CampaignDirector, checkpoint: String?) {
        let state = director.state
        // The Plover stands where phase 1 set it down (or at the lander game's pad when the
        // campaign starts here)
        let plover = state.places["lander"].map { SIMD2($0.x, $0.z) } ?? SIMD2(game.game.pad.x, game.game.pad.z)
        let at = checkpoint.flatMap(TrailPhase.Checkpoint.init(rawValue:)) ?? .start
        let mode = TrailMode(plover: plover, sampler: game.sampler, autoplay: game.options.autoplay, checkpoint: at, hud: game.trailHUD)
        self.mode = mode
        ended = false
        // The intro was the title card
        mode.phase.dismissClue()
        game.trail = mode
        game.setDriving(true)
        let s = mode.spawn
        let spot = RoverParking.spot(nearX: s.x, z: s.y) { [sampler = game.sampler] in sampler.height($0, $1) }
        game.placeRover(at: spot, yaw: -mode.spawnBearing * .pi / 180)

        // The phase runs its own story clock; the director's rate comes back in `end`
        self.director = director
        savedClockRate = director.clockRate
        director.clockRate = 0
        director.update {
            // Started here without phase 1: the Plover as it landed (CLIMB 78, not yet stripped)
            if $0.tanks > 150 || !$0.completed.contains(.descent) {
                $0.ploverDryKg = PloverSpec.dryKg
                $0.setTanks(Double(TrailProgress().tanks))
            }
            // A checkpoint after stripping the ship: the same propellant lifts less
            if mode.phase.progress.flags.contains("stripped") {
                $0.ploverDryKg = PloverSpec.strippedDryKg
                let tanks = Double(mode.phase.progress.tanks)
                if $0.tanks < tanks { $0.setTanks(tanks + 0.001) }
            }
            $0.places["lander"] = CampaignPlace(x: plover.x, z: plover.y)
        }
        for line in mode.phase.captions { director.say(line.storyLine) }
        sync(director, game: game)
        print("TRAIL-BEGIN \(at.rawValue)")
        fflush(stdout)
    }

    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool {
        guard let mode else { return false }
        if pressed.contains(Key.tab) { mode.phase.skipCaption() }
        mode.handleKeys(pressed)
        // E, B, Z and N are the trail's; C (cab) and R (recover) go on to the rover
        for key in [Key.e, Key.b, Key.z, Key.n] { pressed.remove(key) }
        return false
    }

    func update(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool) {
        guard let mode else { return }
        let time = game.runTime
        if !frozen, !ended {
            for event in mode.update(rover: game.rover, dt: dt, time: time) { handle(event, mode: mode, director: director, game: game) }
        }
        if !ended { sync(director, game: game) }
        game.campaign.prompt = frozen ? nil : mode.phase.prompt
        // The Plover is a prop at the landing site; the lander game's own LM stays hidden
        scene.props += mode.props(rover: game.rover)
        scene.landerPosition = nil
        scene.drawLander = false
        mode.light(&game.renderer.lighting, at: game.rover?.position ?? scene.camera.position, sunOverride: game.options.sunElevationDeg)
        mode.publishHUD(rover: game.rover, dt: frozen ? 0 : dt,
                        visible: game.front.screen == .playing && !game.front.intro && !game.campaign.cardUp)
        if game.options.offscreen, game.options.trailShots { headlessShots(mode, game: game, time: time) }
    }

    func end(game: GameController) {
        game.trail = nil
        game.trailHUD.data.visible = false
        director?.clockRate = savedClockRate
        director = nil
        game.setDriving(false)
        mode = nil
    }

    // MARK: Events

    private func handle(_ event: TrailEvent, mode: TrailMode, director: CampaignDirector, game: GameController) {
        switch event {
        case let .say(line):
            director.say(line.storyLine)
        case let .clue(clue):
            game.campaign.showCard(card(for: clue)) { [weak mode] _ in mode?.phase.dismissClue() }
        case let .checkpoint(id):
            sync(director, game: game)
            director.checkpoint(id)
        case let .tanks(value):
            // Stripping the ship: the same propellant lifts less mass (the book's gauge reads 84)
            director.update {
                $0.ploverDryKg = PloverSpec.strippedDryKg
                // (a hair over, so the gauge's round-down shows the whole number)
                if $0.tanks < Double(value) { $0.setTanks(Double(value) + 0.001) }
            }
        case .completed:
            ended = true
            finish(mode, director: director, game: game)
        case let .failed(reason):
            ended = true
            game.campaign.showCard(CampaignCard(
                style: .warning, kicker: "THE TRAIL", title: reason.uppercased(),
                slug: TrailClock.label(mode.phase.hours),
                paragraphs: ["The trail ends here. Try again from the last place you stopped."],
                button: "RESTART FROM CHECKPOINT")) { _ in game.campaign.restartFromCheckpoint(game: game) }
        case .objectives, .note, .click, .crustBroke:
            break
        }
    }

    private func card(for clue: TrailClue) -> CampaignCard {
        var paragraphs = clue.body
        if let note = clue.note { paragraphs.append("On the fender: \(note)") }
        return CampaignCard(style: .result, kicker: "FOUND", title: clue.title, slug: clue.slug,
                            paragraphs: paragraphs, image: clue.image, quote: clue.found)
    }

    /// The rim: phase 3 starts from here. Hands over the clock, air, battery and the places.
    private func finish(_ mode: TrailMode, director: CampaignDirector, game: GameController) {
        let phase = mode.phase
        sync(director, game: game)
        let base = phase.base
        let route = phase.route
        director.update { state in
            // The rim where the cable goes over, on the Well's east side; the pit lies on along the cable
            state.places["well"] = CampaignPlace(x: base.wellRim.x, z: base.wellRim.y)
            let centre = base.wellRim + base.cableDirection * 50
            state.places["wellCentre"] = CampaignPlace(x: centre.x, z: centre.y)
            for (name, site) in [("petrel", TrailSiteID.petrel), ("shelter", .shelter), ("kettle", .kettle), ("cablePlate", .cablePlate)] {
                let p = route.site(site).position
                state.places[name] = CampaignPlace(x: p.x, z: p.y)
            }
            if let rover = game.rover { state.places["buggy"] = CampaignPlace(x: rover.position.x, z: rover.position.z) }
            for flag in phase.progress.flags { state.flags.insert("trail.\(flag)") }
            state.counts["fenderNotes"] = phase.progress.notes.count
        }
        director.completePhase()
        // --trail-shots: the result card too
        if game.options.offscreen, game.options.trailShots { game.queueSnapshot(at: game.runTime + 0.6) }
        let supplies = phase.progress.supplies
        game.campaign.showCard(CampaignCard(
            style: .result, kicker: "PHASE 2 COMPLETE", title: "THE RIM OF THE WELL",
            slug: "\(TrailClock.label(phase.hours)) · \(supplies.bottlesLabel) air · battery \(Int(supplies.battery)) %",
            paragraphs: ["Eighty kilometres behind me, and a cable going over the edge into the dark.",
                         "The Petrel's tanks were dry. Whatever the crew did with their propellant, they did it down there."],
            figure: "\(Int(director.state.tanks.rounded(.down)))", figureCaption: "CLIMB",
            button: "CONTINUE")) { _ in game.campaign.advanceToNextPhase(game: game) }
    }

    // MARK: HUD

    /// Clock, Sun, objectives and the gauges into the director (the shared campaign HUD).
    private func sync(_ director: CampaignDirector, game: GameController) {
        guard let phase = mode?.phase else { return }
        let supplies = phase.progress.supplies
        director.setClock(hours: phase.hours)
        director.update {
            $0.sunElevationDeg = phase.sunElevationDeg
            $0.oxygenBottles = supplies.spareBottles + (supplies.bottleHoursLeft > 0 ? 1 : 0)
            $0.batteryPercent = supplies.battery
        }
        let objectives = phase.objectives.map { o in
            Objective(id: o.id, title: o.title, state: Self.state(o.state), progress: o.progress)
        }
        if objectives != director.objectives.items { director.objectives.set(objectives) }
        director.showTanks()
        let air = supplies.airHours
        director.setReadout(CampaignReadout(id: "air", label: "OXYGEN", value: supplies.bottlesLabel,
                                            level: air < 8 ? .warning : (air < 16 ? .caution : .normal),
                                            fraction: min(1, air / 80)))
        let battery = supplies.battery
        director.setReadout(CampaignReadout(id: "battery", label: "BATTERY", value: "\(Int(battery.rounded())) %",
                                            level: battery < TrailSupplies.reserve ? .warning : (battery < 30 ? .caution : .normal),
                                            fraction: battery / 100, mark: TrailSupplies.reserve / 100))
    }

    private static func state(_ s: TrailObjectiveState) -> ObjectiveState {
        switch s {
        case .pending: return .pending
        case .active: return .active
        case .done: return .done
        }
    }

    /// --trail-shots: a snapshot a moment after each clue card opens, and one of the scene once it closes.
    private func headlessShots(_ mode: TrailMode, game: GameController, time: Double) {
        guard let last = mode.clueLog.last, last.time > shotLogged else { return }
        shotLogged = last.time
        game.queueSnapshot(at: time + 0.6)
        game.queueSnapshot(at: time + (game.campaign.autoCards ?? mode.cardSeconds) + 1.5)
    }
}
