// Phase 1 of The Long Quiet (chapters 1-3): undock from Heron, ride the
// braking burn down in the Orbital descent, take the stick when the lidar
// fails at 300 m and land by hand near the mirror (the lander game), then
// walk to the mirror, read the crew's note under the cairn and find the trail.
//
// Stages and checkpoints: undock (orbit) → handLanding (lander game) → porch (on foot).

import AppKit
import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

final class DescentPhase: CampaignPhaseHost {
    let id = CampaignPhaseID.descent

    private enum Stage { case orbit, landing, porch, done }
    private var stage = Stage.orbit
    private weak var game: GameController?
    private weak var director: CampaignDirector?
    private var site: PorchSite?
    private var mirror: MirrorRig?

    // Orbit stage
    private var hooksReleased = false
    private var undockClock = 0.0
    private var brakingStarted = false
    private var calledGo = false
    private var pitchedOver = false
    private var sawMirror = false
    private var lidarFailed = false
    /// Sim time of the hook release: the mission clock runs from it.
    private var releaseElapsed: Double?
    /// Orbit-mode settings the campaign overrides, restored when it ends.
    private var savedOrbitSkip: (skipTo: Double, timeScale: Double)?

    // Hand landing
    private var handoffPropellant = 0.0
    private var hoverSeconds = 0.0
    private var calledAnywhere = false
    private var calledDust = false
    private var warnedClimb = false
    private var touchdownHandled = false
    private var landedSafely = false

    // On the Porch: where the Plover stands (drawn and walked around)
    private var parkedAt: SIMD2<Double>?

    // On foot
    private var walkLines = 0
    private var cairnOpened = false
    private var onTrail = false
    private var limitCalled = false
    private var limitTimer = 0.0
    private var autoWalk: AutoWalk?

    private var unattended: Bool { game?.options.autoplay ?? false }

    // MARK: CampaignPhaseHost

    func titleCard(state: CampaignState) -> CampaignCard {
        let resume = state.checkpoint.flatMap { DescentPlan.Checkpoint(rawValue: $0) }
        var card = CampaignCard(style: .title, kicker: id.kicker, title: "THE LONG QUIET")
        switch resume {
        case nil, .undock?:
            card.slug = "L−0:12 · Sun 40° · Tanks full · Window in 108 h"
            card.paragraphs = [
                "Nine years ago four scientists on the far side of the Moon went quiet during a planned fourteen-day radio blackout, the Long Quiet, and were declared dead. Five months later somebody aimed a mirror at the Earth.",
                "You are Kaia Voss. One of the four was your mother. You proved the flash was a mirror; now you take the one-seat Plover down to it alone, while Teo Marek, the pilot who flew them here and came home without them, keeps Heron in orbit.",
            ]
            card.button = "BEGIN THE DESCENT"
        case .handLanding?:
            // A retry flies with what the descent left (see beginHandLanding)
            let tanks = state.tanks < 120 ? state.tanks : DescentPlan.tanksAtHandoff
            card.slug = "L−0:03 · 300 m · Tanks \(ClimbGauge.text(tanks))"
            card.paragraphs = ["The landing lidar has failed over the mirror. Take the stick and land by hand."]
            card.button = "TAKE THE STICK"
        case .porch?:
            card.slug = "L+9:00 · Sun 37° · Tanks \(ClimbGauge.text(state.tanks)) · Window in 99 h"
            card.paragraphs = ["The Plover is down on the Porch. The mirror stands up the rise to the west."]
            card.button = "GO DOWN THE LADDER"
        }
        return card
    }

    func begin(game: GameController, director: CampaignDirector, checkpoint: String?) {
        self.game = game
        self.director = director
        let site = PorchSite.find(sampler: game.sampler)
        self.site = site
        director.update { s in
            s.places["mirror"] = CampaignPlace(x: site.mirror.x, z: site.mirror.z)
            s.places["cairn"] = CampaignPlace(x: site.cairn.x, z: site.cairn.z)
            s.places["trail"] = CampaignPlace(x: site.trailStart.x, z: site.trailStart.z)
        }
        // Afternoon on the Porch: the Sun and the Earth both low in the west, behind the mirror
        // as you come in from the east (sky directions: x = sin(azimuth), z = cos(azimuth))
        game.campaign.setSky(game: game, sunElevationDeg: director.state.sunElevationDeg, sunAzimuth: -.pi / 2 + 0.55,
                             earthAzimuth: -.pi / 2 + 0.08, earthElevationDeg: 4.5)
        mirror = MirrorRig(site: site, sun: game.renderer.lighting.sunDirection, earth: game.renderer.lighting.earthDirection,
                           sampler: game.sampler)
        director.objectives.set([
            Objective(id: "undock", title: "Undock from Heron"),
            Objective(id: "braking", title: "Ride the braking burn", detail: "The flight computer flies it. Keys 1 to 9 warp time."),
            Objective(id: "pitch", title: "Pitch over and find the mirror"),
            Objective(id: "land", title: "Land by hand near the mirror",
                      detail: "W A S D lean the ship, ↑ ↓ set the fall. Hovering burns your way home."),
            Objective(id: "walk", title: "Walk to the mirror", detail: "W A S D walk, Shift lopes, click and move the mouse to look."),
            Objective(id: "front", title: "Go round to its face"),
            Objective(id: "cairn", title: "Search the cairn"),
            Objective(id: "trail", title: "Find the trail"),
        ])
        switch checkpoint.flatMap({ DescentPlan.Checkpoint(rawValue: $0) }) {
        case nil, .undock?: beginOrbit(game: game, director: director)
        case .handLanding?: beginHandLanding(game: game, director: director, propellant: nil)
        case .porch?: beginPorch(game: game, director: director, fresh: false)
        }
    }

    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool {
        switch stage {
        case .orbit:
            if !hooksReleased, pressed.contains(Key.returnKey) || pressed.contains(Key.space) {
                releaseHooks()
            }
            // R would restart the orbit mode outside the story: restart from the checkpoint instead
            if pressed.contains(Key.r) { game.campaign.restartFromCheckpoint(game: game); return true }
            pressed.subtract([Key.returnKey, Key.f, Key.x, Key.up, Key.down])
            return false
        case .landing:
            // After a good touchdown R must not throw the landing away (the Porch checkpoint is already saved)
            if pressed.contains(Key.r), !landedSafely { game.campaign.restartFromCheckpoint(game: game); return true }
            // The lander game's Return and R would start a mission
            pressed.subtract([Key.returnKey, Key.r])
            if game.game.phase != .flying { pressed.remove(Key.space) }
            return false
        case .porch, .done:
            if pressed.contains(Key.e) { interact() }
            if pressed.contains(Key.c) || pressed.contains(Key.v) { return true }
            if pressed.contains(Key.slash) { game.front.showControls.toggle() }
            return true
        }
    }

    func update(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool) {
        if let card = pendingResult, !director.speaking, !frozen {
            // The touchdown result, after the radio exchange: then nine hours pass
            pendingResult = nil
            game.campaign.showCard(card) { [weak self] _ in
                guard let self, let game = self.game, let director = self.director else { return }
                game.campaign.showCard(CampaignCard(
                    style: .title, kicker: "L+9:00 · SUN 37°", title: "THE PORCH",
                    paragraphs: ["Flight spent nine hours establishing that the number was the number. They had me read every gauge twice. At nine hours nobody could find another reason to keep me inside, and I went down the ladder."],
                    button: "GO DOWN THE LADDER")) { _ in
                    self.beginPorch(game: game, director: director, fresh: true)
                }
            }
        }
        switch stage {
        case .orbit: updateOrbit(game: game, director: director, dt: dt)
        case .landing: updateLanding(game: game, director: director, scene: &scene, dt: dt)
        case .porch, .done: updatePorch(game: game, director: director, scene: &scene, dt: dt, frozen: frozen)
        }
        if stage != .orbit, let mirror {
            let camera = scene.camera
            mirror.draw(into: &scene, camera: camera)
        }
    }

    func end(game: GameController) {
        if stage == .orbit { game.orbiting = false }
        game.stopOnFoot()
        game.orbit?.autoplay = game.options.autoplay && game.options.orbit
        game.orbit?.setWarp(1)
        if let saved = savedOrbitSkip {
            game.orbit?.skipTo = saved.skipTo
            game.orbit?.timeScale = saved.timeScale
            savedOrbitSkip = nil
        }
        stage = .done
    }

    // MARK: Orbit: undock, braking burn, pitch-over, lidar failure

    private func beginOrbit(game: GameController, director: CampaignDirector) {
        // Without the orbital data (no geology atlas) the story starts at the hand landing
        guard let orbit = game.orbit else {
            beginHandLanding(game: game, director: director, propellant: nil)
            return
        }
        stage = .orbit
        orbit.autoplay = false
        if savedOrbitSkip == nil { savedOrbitSkip = (orbit.skipTo, orbit.timeScale) }
        orbit.skipTo = 0
        orbit.timeScale = 1
        game.exploring = false
        game.driving = false
        guard game.startOrbit() else {
            beginHandLanding(game: game, director: director, propellant: nil)
            return
        }
        game.syncMode()
        releaseElapsed = nil
        director.clockRate = 0
        director.setClock(hours: -0.2)
        director.update { $0.ploverPropellantKg = PloverSpec.fullPropellantKg; $0.ploverDryKg = PloverSpec.dryKg }
        director.objectives.activate("undock")
        director.showTanks()
        director.say(.teo, "Eleven.")
        director.say(.narration, "Below us the far side went by in full afternoon sun. On the ridge coming up over the curve, too small to see from here, was the mirror.")
        director.say(.teo, "Hooks.")
        if unattended { autoWalk = nil }
    }

    private func releaseHooks() {
        guard let director, !hooksReleased else { return }
        hooksReleased = true
        releaseElapsed = game?.orbit?.state.elapsed
        director.clearCaptions()
        director.say(.kaia, "Go.")
        director.say(.narration, "A knock came through the frame. Heron backed away at a few centimetres a second.")
        director.say(.kaia, "Teo.")
        director.say(.teo, "Voss.")
        director.say(.kaia, "Don't leave without me.")
        director.say(.teo, "I've only ever done that the once.")
        director.say(.teo, "Braking in sixty seconds. Let her fly it.")
        director.objectives.complete("undock")
        undockClock = 0
    }

    private func updateOrbit(game: GameController, director: CampaignDirector, dt: Double) {
        guard let orbit = game.orbit else { return }
        let s = orbit.state
        // Mission clock, from the hook release (touchdown, L+0:00, is stamped when she lands)
        if let start = releaseElapsed { director.setClock(hours: -0.2 + (s.elapsed - start) / 3600) }
        director.update { $0.ploverPropellantKg = DescentPlan.ploverPropellant(orbitFuelKg: s.fuel) }
        director.showTanks()
        let clearance = orbit.flight.groundClearance(s.position)
        if !hooksReleased {
            game.campaign.prompt = "Return  release the hooks"
            // Unattended: release once Teo's opening lines have been shown
            if unattended, !director.speaking { releaseHooks() }
            return
        }
        undockClock += dt
        // A backlog of story lines holds time warp at 4x so they are read before the ground comes up
        if orbit.autoplay, director.captionsQueued > 1, orbit.warp > 4 { orbit.setWarp(4) }
        // The flight computer takes over once the call-outs are done (warp can hurry it)
        if !orbit.autoplay, undockClock > 12 || orbit.warp > 1 || !director.speaking {
            orbit.autoplay = true
            if unattended { orbit.setWarp(8) }
        }
        if !brakingStarted, s.throttle > 0.05 {
            brakingStarted = true
            director.objectives.activate("braking")
            director.say(.narration, "The engine lit with no sound, only a push in my back, the first weight I had felt in four days.")
            director.say(.narration, "Two numbers mattered. Height, and CLIMB: what is in the tanks as a share of a climb back up to Heron. A hundred is a climb with nothing spare.")
            director.say(.teo, "Twelve. I have you, Voss. You look small.")
            director.say(.kaia, "I feel small.")
        }
        if brakingStarted, !calledGo, clearance < 6000 {
            calledGo = true
            director.say(.flight, "Plover, Flight. You are go for landing.")
        }
        if !pitchedOver, clearance < 2000 {
            pitchedOver = true
            director.objectives.complete("braking")
            director.objectives.activate("pitch")
            director.say(.narration, "At two thousand metres the ship pitched upright and the Moon swung up into the window. Past the crest, two of its own widths clear of the edge, hung the Earth.")
        }
        if pitchedOver, !sawMirror, clearance < 1400 {
            sawMirror = true
            director.say(.narration, "On the crest stood a dark upright rectangle with a short shadow. The only straight edge in sight.")
            director.say(.kaia, "There you are.")
            director.say(.teo, "Say again?")
            director.say(.kaia, "Nothing. I can see it.")
        }
        if !lidarFailed, clearance < DescentPlan.lidarFailureAltitude || s.status != .flying {
            lidarFailed = true
            orbit.setWarp(1)
            let propellant = director.state.ploverPropellantKg
            director.clearCaptions()
            director.objectives.complete("pitch")
            let tanks = ClimbGauge.text(director.state.tanks)
            game.campaign.showCard(CampaignCard(
                style: .warning, kicker: "300 M · LIDAR", title: "NO VALID SITE",
                paragraphs: [
                    "The height reads 300, then 1,150, then 40, then four dashes. The landing display breaks up into spikes and holes, a field of towers that are not there.",
                    "Nobody modelled the back of the mirror. It is foil, creased by the hands that carried it, and every crease sends the laser home from a direction of its own.",
                    "Abort is a clean climb back to Teo with \(tanks) in the tanks, and nothing else. No mirror. No second hopper.",
                ],
                button: "TAKE THE STICK", secondaryButton: "ABORT")) { [weak self, weak game, weak director] primary in
                guard let self, let game, let director else { return }
                if primary {
                    self.beginHandLanding(game: game, director: director, propellant: propellant)
                } else {
                    self.abort(game: game, director: director)
                }
            }
        }
    }

    private func abort(game: GameController, director: CampaignDirector) {
        game.campaign.showCard(CampaignCard(
            style: .result, kicker: "ABORT", title: "BACK TO HERON",
            paragraphs: ["The Plover climbs back to Teo with a clean tank. The mirror keeps its appointments for another season, and nobody reads what is under the cairn.",
                         "This is not how the story goes."],
            button: "TRY AGAIN")) { _ in
            game.campaign.restartFromCheckpoint(game: game)
        }
        director.checkpoint(DescentPlan.Checkpoint.handLanding.rawValue)
    }

    // MARK: Hand landing (the lander game)

    private func beginHandLanding(game: GameController, director: CampaignDirector, propellant: Double?) {
        guard let site else { return }
        stage = .landing
        landedSafely = false
        game.orbiting = false
        game.orbit?.autoplay = false
        game.exploring = false
        game.driving = false
        director.clockRate = 1.0 / 3600
        // Coming down from orbit the clock runs on; a retry or a jump starts three minutes out
        if propellant == nil { director.setClock(hours: -0.05) }
        // A retry starts with what the descent left at 300 m (saved at the checkpoint); a jump straight
        // to this checkpoint, with tanks still full from orbit, starts with the planned amount
        let saved = director.state.ploverPropellantKg
        let atHandoff = propellant ?? (director.state.tanks < 120 ? saved : DescentPlan.plannedHandoffKg)
        handoffPropellant = atHandoff
        director.update { $0.ploverPropellantKg = atHandoff }
        let fuel = DescentPlan.landerFuel(ploverPropellantKg: atHandoff, atHandoffKg: atHandoff)
        let v = site.spawnVelocity
        game.game.startFlight(pad: site.landing, padRadius: 10, position: site.spawn, velocity: v,
                              yaw: atan2(-v.x, -v.z), fuelKg: fuel, capacityKg: DescentPlan.landingTankKg)
        game.renderer.effects.reset()
        game.syncMode()
        director.checkpoint(DescentPlan.Checkpoint.handLanding.rawValue)
        director.objectives.resume(at: "land")
        director.say(.plover, "NO VALID SITE. ABORT?")
        director.say(.kaia, "Plover has it by hand.")
        director.say(.teo, "Copy by hand.")
        director.say(.narration, "The right hand tilts the ship and it slides the way it leans. The left sets how fast you fall.")
        hoverSeconds = 0
        calledAnywhere = false
        calledDust = false
        warnedClimb = false
        touchdownHandled = false
    }

    private func updateLanding(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double) {
        guard let site else { return }
        let lander = game.game
        let body = lander.body
        // No pad ring: the lidar is blind. The designator still points at the ground picked from orbit.
        scene.padCenter = nil
        if touchdownHandled { return }
        director.update { $0.ploverPropellantKg = DescentPlan.ploverPropellant(landerFuelKg: body.engine.fuelKg, atHandoffKg: handoffPropellant) }
        director.showTanks()
        let toMirror = simd_length(SIMD2(site.mirror.x - body.position.x, site.mirror.z - body.position.z))
        director.objectives.setProgress("land", "\(Int(toMirror.rounded())) m")
        if lander.phase == .flying, dt > 0 {
            if body.lastEffectiveThrottle > 0.05 && abs(body.velocity.y) < 1.2 { hoverSeconds += dt }
            if !warnedClimb, director.state.tanks < 100 {
                warnedClimb = true
                director.say(.plover, "CLIMB BELOW 100")
            }
            if !calledAnywhere, hoverSeconds > 25 {
                calledAnywhere = true
                director.say(.teo, "Anywhere's good, Voss.")
            }
            if !calledDust, body.altitudeAGL < 20 {
                calledDust = true
                director.say(.narration, "At twenty metres the engine found the dust. It went out from under me in flat rays.")
            }
        }
        guard lander.phase == .debrief, let score = lander.score else { return }
        touchdownHandled = true
        if score.grade == .crash {
            director.clearCaptions()
            game.campaign.showCard(CampaignCard(
                style: .warning, kicker: "PLOVER", title: "LOST",
                paragraphs: [lander.crashReason ?? "The Plover hit the ground too hard.",
                             "Touch down below 3 m/s, level, and not drifting."],
                button: "TRY AGAIN")) { _ in
                game.campaign.restartFromCheckpoint(game: game)
            }
            return
        }
        landed(game: game, director: director, score: score)
    }

    private func landed(game: GameController, director: CampaignDirector, score: ScoreBreakdown) {
        guard let site else { return }
        let body = game.game.body
        // The ledger never reaches 100: a hand landing over the Porch always strands her
        var tanks = director.state.tanks
        if tanks >= 100 {
            tanks = 99.4
            director.update { $0.setTanks(tanks) }
        }
        let reading = Int(tanks.rounded(.down))
        let distance = simd_length(SIMD2(site.mirror.x - body.position.x, site.mirror.z - body.position.z))
        landedSafely = true
        // L is the landing: the mission clock reads L+0:00 at touchdown
        director.setClock(hours: 0)
        director.update { s in
            s.places["lander"] = CampaignPlace(x: body.position.x, z: body.position.z)
            s.set("landed")
        }
        // Save the landing at once, so quitting during the radio exchange or the cards keeps it
        director.checkpoint(DescentPlan.Checkpoint.porch.rawValue)
        director.objectives.complete("land", activateNext: false)
        director.showTanks()
        director.clearCaptions()
        director.say(.kaia, "Plover is down.")
        director.say(.flight, "Copy down, Plover.")
        director.say(.teo, "Voss. Read me your climb number.")
        director.say(.kaia, DescentPlan.words(reading).capitalizedFirst + ".")
        director.say(.flight, "Say again, Plover.")
        director.say(.kaia, DescentPlan.digits(reading).capitalizedFirst + ".")
        let stats = game.game.stats
        let quality = String(format: "Touchdown %.1f m/s, %.0f° tilt, %d m from the mirror.", stats.maxVerticalSpeed,
                             stats.maxTiltDeg, Int(distance.rounded()))
        pendingResult = CampaignCard(
            style: .warning, kicker: "TOUCHDOWN · \(CampaignState.clockText(director.state.clockHours))", title: "STRANDED",
            paragraphs: [
                quality,
                "A ship that hovers is burning its ride home to stand still. Orbit is a speed: you reach it or you don't. On \(reading) the Plover would lift, lean over, and run dry well short of it.",
                "You can walk to the mirror. You cannot get back to Teo.",
            ],
            figure: "\(reading)", figureCaption: "CLIMB · 100 GETS YOU BACK TO HERON",
            button: "CONTINUE")
        _ = score
    }

    /// The touchdown card waits until the radio exchange is over.
    private var pendingResult: CampaignCard?

    // MARK: The Porch (on foot)

    private func beginPorch(game: GameController, director: CampaignDirector, fresh: Bool) {
        guard let site else { return }
        stage = .porch
        game.orbiting = false
        director.clockRate = 1.0 / 3600
        director.setClock(hours: 9)
        director.update { $0.sunElevationDeg = 37 }
        game.campaign.setSky(game: game, sunElevationDeg: 37)
        // The mirror's lean and glint follow the Sun it is lit by now
        mirror = MirrorRig(site: site, sun: game.renderer.lighting.sunDirection, earth: game.renderer.lighting.earthDirection,
                           sampler: game.sampler)
        // The Plover parked where it came down (or on the landing ground when resuming without a place)
        let place = director.state.places["lander"] ?? CampaignPlace(x: site.landing.x, z: site.landing.z)
        parkedAt = SIMD2(place.x, place.z)
        let ground = game.sampler.height(place.x, place.z)
        let landerPosition = SIMD3(place.x, ground + LanderConfig.gearHeight + 0.15, place.z)
        // Same mapping as the flight that landed it (planned handoff when resuming a save)
        let fuel = DescentPlan.landerFuel(ploverPropellantKg: director.state.ploverPropellantKg,
                                          atHandoffKg: handoffPropellant > 0 ? handoffPropellant : DescentPlan.plannedHandoffKg)
        game.game.startFlight(pad: site.landing, padRadius: 10, position: landerPosition, velocity: .zero,
                              yaw: atan2(site.mirror.x - place.x, site.mirror.z - place.z) + .pi,
                              fuelKg: fuel, capacityKg: DescentPlan.landingTankKg, landed: true)
        // Foot of the ladder: beside the front leg, facing the mirror
        let toMirror = simd_normalize(SIMD2(site.mirror.x - place.x, site.mirror.z - place.z))
        let foot = SIMD2(place.x, place.z) + toMirror * 3.6 + SIMD2(-toMirror.y, toMirror.x) * 1.2
        game.startOnFoot(at: SIMD3(foot.x, game.sampler.height(foot.x, foot.y), foot.y),
                         yaw: atan2(-toMirror.x, -toMirror.y))
        game.front.mode = .explore
        director.checkpoint(DescentPlan.Checkpoint.porch.rawValue)
        // Resuming after the note was read goes straight to the trail
        cairnOpened = director.state.has("readCairnNote")
        onTrail = false
        limitCalled = false
        limitTimer = 0
        director.objectives.resume(at: cairnOpened ? "trail" : "walk")
        director.showTanks()
        director.say(.narration, "The dust took my boot the way damp sand does and kept the print, every tread bar of it.")
        director.say(.narration, "West, the Earth, low, two widths above the edge of things. Up the rise, the mirror with its back to me.")
        if unattended { autoWalk = AutoWalk(site: site) }
        walkLines = 0
        _ = fresh
    }

    private func interact() {
        guard let game, let director, let site, let walker = game.onFoot, stage == .porch else { return }
        if !cairnOpened, director.objectives.current?.id == "cairn",
           simd_length(SIMD2(walker.position.x - site.cairn.x, walker.position.z - site.cairn.z)) < 2.6 {
            openCairn(game: game, director: director)
        }
    }

    private func openCairn(game: GameController, director: CampaignDirector) {
        cairnOpened = true
        director.update { $0.set("readCairnNote") }
        game.campaign.showCard(CampaignCard(
            style: .note, kicker: "UNDER THE CAIRN", title: "",
            paragraphs: ["SURVEY 4. ALL FOUR ALIVE. SUN 2. PETREL DOWN. NO RELAY. LIVING AT THE WELL. CALLED 31 H. COME."],
            button: "READ THE CARD")) { [weak self] _ in
            guard let self, let game = self.game, let director = self.director else { return }
            game.campaign.showCard(CampaignCard(
                style: .note, kicker: "IN A SAMPLE BAG", title: "",
                paragraphs: ["CALLED 31 H ON GUARD. NOTHING. GOING HOME.", "— J.R., S.O."],
                button: "PUT THEM BACK")) { _ in
                director.objectives.complete("cairn")
                director.say(.narration, "Jonah Reyes. Sami Oksanen. A month after the quake my mother was breathing, eighty kilometres east of this stone.")
                director.say(.narration, "Teo had called them for six hours. They had called us for thirty-one.")
                director.checkpoint(DescentPlan.Checkpoint.porch.rawValue)
            }
        }
    }

    private func updatePorch(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool) {
        guard let site, let mirror, stage == .porch || stage == .done, game.onFoot != nil else { return }
        // On foot: the walker's camera, the parked Plover in view, no lander markers
        var script: OnFootInput?
        if let auto = autoWalk, let walker = game.onFoot, !frozen {
            let step = auto.input(walker: walker, objective: director.objectives.current?.id)
            script = step.input
            // Take the cairn down once the lines about the mirror's face have been read
            if step.interact, !director.speaking { interact() }
            if let yaw = step.yaw {
                game.onFoot?.yaw = yaw
            } else if let look = auto.lookTarget(objective: director.objectives.current?.id) {
                // Standing still: look at what the story is about
                let d = look - walker.eye
                game.onFoot?.yaw = atan2(-d.x, -d.z)
                game.onFoot?.pitch = atan2(d.y, simd_length(SIMD2(d.x, d.z)))
            }
        }
        let parked = parkedAt
        let blocked: (Double, Double) -> Bool = { [mirror] x, z in
            // The frame, the cairn, and the Plover's legs and hull
            if let parked, simd_length(SIMD2(x, z) - parked) < 3.0 { return true }
            return mirror.blocks(x: x, z: z)
        }
        scene.camera = game.stepOnFoot(dt: frozen ? 0 : dt, script: script, blocked: blocked)
        scene.drawLander = true
        scene.drawCockpit = false
        scene.engineThrottle = 0
        scene.padCenter = nil
        guard let walker = game.onFoot, dt > 0, stage == .porch else { return }
        let p = walker.position
        let toMirror = SIMD2(site.mirror.x - p.x, site.mirror.z - p.z)
        let distance = simd_length(toMirror)
        switch director.objectives.current?.id {
        case "walk"?:
            director.objectives.setProgress("walk", "\(Int(distance.rounded())) m")
            if distance < 7 {
                director.objectives.complete("walk")
                director.say(.narration, "From behind it was a builder's job. Antenna masts for a frame, guyed with cable, and on it twelve panels of ground-screen foil, creased all over like paper that has been in a pocket.")
                director.say(.narration, "So that was my lidar.")
            }
        case "front"?:
            let front = mirror.facing(from: p)
            director.objectives.setProgress("front", "\(Int(distance.rounded())) m")
            if front > 0.4 && distance < 14 {
                director.objectives.complete("front")
                director.say(.narration, "A blurred figure in a white suit came to meet me, with the Earth at its shoulder.")
                director.say(.narration, "In the dust on the foil there were marks: long curved strokes, each the reach of an arm. Somebody had wiped it. More than once.")
                director.say(.flight, "Plover, Flight. We see it. Keep the camera there.")
                director.say(.narration, "Three metres north of the frame stood a cairn, waist high, built by someone who knew how.")
            }
        case "cairn"?:
            let d = simd_length(SIMD2(site.cairn.x - p.x, site.cairn.z - p.z))
            director.objectives.setProgress("cairn", "\(Int(d.rounded())) m")
            if d < 2.6 { game.campaign.prompt = "E  take down the cairn" }
        case "trail"?:
            if !onTrail, site.isOnTrail(p) {
                onTrail = true
                director.update { $0.set("foundTrail") }
                director.say(.narration, "One line of prints. They began at the front of the mirror and went west, over the lip and down the slope that faces the Earth. One pair of boots, an even, unhurried stride.")
                director.say(.narration, "I looked for the line coming back. There wasn't one.")
                director.objectives.setTitle("trail", "Follow the prints")
            }
            if onTrail {
                let along = site.distanceAlongTrail(p)
                director.objectives.setProgress("trail", "\(Int(max(0, along).rounded())) m")
                if !limitCalled, along > 40 {
                    limitCalled = true
                    director.say(.flight, "Plover, that's your limit. Come back up.")
                    director.say(.narration, "The prints went on down as far as I could see.")
                }
            }
            if limitCalled {
                limitTimer += dt
                if limitTimer > 4 && !director.speaking { finish(game: game, director: director) }
            }
        default:
            break
        }
    }

    private func finish(game: GameController, director: CampaignDirector) {
        guard stage == .porch else { return }
        stage = .done
        director.objectives.complete("trail")
        let tanks = ClimbGauge.text(director.state.tanks)
        director.update { $0.clockHours = 13.75 }
        director.completePhase()
        game.campaign.showCard(CampaignCard(
            style: .result, kicker: "PHASE 1 COMPLETE · L+13:45", title: "I'LL GO",
            paragraphs: [
                "Teo, on the next pass: \u{201C}The Petrel. Jonah put her down with propellant to spare in the descent tanks. Same two liquids you burn. She had a rack of transfer packs, forty kilos full. Flight makes it four points a pack.\u{201D}",
                "The Petrel is eighty kilometres east, under the ridge where nobody can hear you. The window does not move: a hundred and eight hours after touchdown.",
            ],
            figure: tanks, figureCaption: "CLIMB CARRIED INTO THE TRAIL",
            button: "CONTINUE")) { _ in
            game.campaign.advanceToNextPhase(game: game)
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Unattended runs: walks the Porch objectives by itself (behind the mirror, round to its
/// face, to the cairn, then down the trail).
private struct AutoWalk {
    let site: PorchSite

    func input(walker: OnFootWalker, objective: String?) -> (input: OnFootInput, yaw: Double?, interact: Bool) {
        let p = SIMD2(walker.position.x, walker.position.z)
        let mirror = SIMD2(site.mirror.x, site.mirror.z)
        let target: SIMD2<Double>
        var interact = false
        switch objective {
        case "walk"?: target = mirror + SIMD2(5, 0)
        case "front"?:
            // Round the north end, clear of the cairn and the guy lines
            target = p.x > mirror.x - 1 ? mirror + SIMD2(2, -6.5) : mirror + SIMD2(-8, 0)
            if p.y < mirror.y - 5.5, p.x > mirror.x - 1 { return go(to: mirror + SIMD2(-8, -6.5), from: p, lope: false) }
        case "cairn"?:
            // In front of the cairn, with the foil face at an angle beyond it
            // A little back, so the cairn and the foil face are both in view
            target = SIMD2(site.cairn.x, site.cairn.z) + SIMD2(-2.0, 0.6)
            interact = simd_length(SIMD2(site.cairn.x, site.cairn.z) - p) < 2.4
        case "trail"?:
            // Step onto the prints first, then follow them down
            let start = SIMD2(site.trailStart.x, site.trailStart.z)
            let dir = SIMD2(site.trailDirection.x, site.trailDirection.z)
            let rel = p - start
            let along = simd_dot(rel, dir), across = abs(rel.x * dir.y - rel.y * dir.x)
            target = along < 1 || across > 1.2 ? start + dir * 2 : start + dir * 44
        default: return (OnFootInput(), nil, false)
        }
        var step = go(to: target, from: p, lope: objective == "walk" || objective == "trail")
        step.interact = interact
        return step
    }

    /// Where to look while standing (nil = keep the heading).
    func lookTarget(objective: String?) -> SIMD3<Double>? {
        switch objective {
        case "front"?: return site.mirror + SIMD3(0, 1.8, 0)
        // Between the top of the cairn and the middle of the foil
        case "cairn"?: return (site.cairn + SIMD3(0, 0.5, 0)) * 0.5 + (site.mirror + SIMD3(0, 1.6, 0)) * 0.5
        case "trail"?: return site.trailStart + site.trailDirection * 30
        default: return nil
        }
    }

    private func go(to target: SIMD2<Double>, from p: SIMD2<Double>, lope: Bool) -> (input: OnFootInput, yaw: Double?, interact: Bool) {
        let d = target - p
        let distance = simd_length(d)
        guard distance > 0.6 else { return (OnFootInput(), nil, false) }
        let yaw = atan2(-d.x, -d.y)
        return (OnFootInput(forward: min(1, distance / 2), lope: lope && distance > 4), yaw, false)
    }
}
