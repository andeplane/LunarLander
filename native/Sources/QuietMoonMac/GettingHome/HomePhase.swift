// Phase 4 of The Long Quiet, "Getting home" (chapters 13 to 16), on the Mac:
//
//   1. The drive west: 80 km along the lit ridges ahead of the dark, told as a
//      chase-camera montage of the buggy with Heron's passes on the radio, the
//      choice at kilometre 30 (keep six packs, or drop three) and the rollover
//      that takes the transmitter.
//   2. The Porch, on foot: pump the packs into the Plover (E), signal Heron on
//      the window pass with three mirror flashes (look at the moving star),
//      and, with time to spare, follow the prints west.
//   3. The low road: the launch on Teo's mark, flown by hand on the flight
//      director (LowRoadMode), the coast and Heron's catch.
//   4. First light: the ending captions and the last card.
//
// Story numbers come from QuietMoonCore/GettingHome (HomeClock, DriveWest,
// LowRoad); the Plover's propellant is the campaign's, so whatever phases 1-3
// left in the tanks is what this phase flies with.
//
// Checkpoints: nil (leaving the Well), "porch" (arrived), "launch" (aboard).

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

final class HomePhase: CampaignPhaseHost {
    let id = CampaignPhaseID.home

    private enum Stage: Equatable { case drive, porch, launch, ending, finished }
    private var stage = Stage.drive
    private var game: GameController?
    private var director: CampaignDirector?
    private var autoplay = false
    /// Seconds in the current stage.
    private var stageTime = 0.0

    // The world
    private var porch = SIMD3<Double>(0, 0, 0)
    private var porchYaw = 0.6
    private var heading = SIMD3<Double>(-1, 0, 0)

    // The drive
    private var drive = DriveWest()
    /// Game seconds per story kilometre of the montage.
    static let secondsPerKm = 1.6
    private var montageCamera = SIMD3<Double>(0, 0, 0)
    private var montageSnap = true

    // The Porch
    private var packsKept = HomeClock.packsLoaded
    private var packsPumped = 0
    private var pumping = false
    /// Story hours since the current pack started.
    private var packProgress = 0.0
    private var signalled = false
    private var signalling = false
    private var passTime = 0.0
    private var mirror = MirrorSignal(normal: [0, 1, 0])
    private let pass = HeronPass()
    private var walkedWest = false
    private var boarded = false
    /// Autoplay's walk: out to the mother and back.
    private var autoWalkBack = false
    private var lookAway = false

    // The low road
    private var lowRoad: LowRoadMode?
    private var flightEndedAt: Double?
    private var catchMinutes: Double?
    private var savedEarth: SIMD3<Double>?
    private var readoutIn = 0.0

    /// Story hours per game second at the Porch: one minute a second, four while pumping.
    static let porchClockRate = 1.0 / 60
    static let pumpClockRate = 1.0 / 15
    /// Heron's pass runs this many times faster than life (about two and a half minutes overhead).
    static let passSpeed = 2.0
    /// The pass starts this many story seconds before Heron is overhead (it is just rising in the east).
    static let passStart = -300.0
    /// The mother: down the slope west of the Porch (900 m in the book).
    static let motherOffset = SIMD2<Double>(-85, 22)

    // MARK: CampaignPhaseHost

    func titleCard(state: CampaignState) -> CampaignCard {
        let tanks = Self.startingTanks(state)
        switch state.checkpoint {
        case "launch":
            return CampaignCard(style: .title, kicker: id.kicker, title: "THE LOW ROAD",
                                slug: HomeClock.statusLine(hours: HomeClock.lowRoad - 0.01, tanks: state.tanks, lowRoad: true),
                                paragraphs: ["Strapped in, in the dark. Teo comes over the hill at L+110 and the engine lights on his mark.",
                                             "W / S (or ↑ / ↓) pitch the nose over and back. Fly the green cue: flat, ugly, and on time. 1–6 warp the coast, C the map."],
                                button: "STRAP IN")
        case "porch":
            return CampaignCard(style: .title, kicker: id.kicker, title: "THE PORCH",
                                slug: HomeClock.statusLine(hours: state.clockHours, tanks: tanks, lowRoad: true),
                                paragraphs: ["The Sun is resting on the horizon. The Plover stands where you left her, and the packs are on the trailer.",
                                             "E pumps the packs. The transmitter is gone: when Heron comes over, signal it with the mirror."],
                                button: "CONTINUE")
        default:
            return CampaignCard(style: .title, kicker: id.kicker, title: "GETTING HOME",
                                slug: HomeClock.statusLine(hours: HomeClock.leaveWell, tanks: tanks),
                                paragraphs: ["The Sun is a degree off the ground and the dark is coming west faster than a person can walk.",
                                             "Eighty kilometres to the Porch. \(GettingHomeScript.spoken(Self.packsFromTheWell(state)).sentenceCased) transfer packs on the trailer, forty kilograms each, four points of CLIMB in every one. Heron's window is at L+108."],
                                button: "DRIVE")
        }
    }

    func begin(game: GameController, director: CampaignDirector, checkpoint: String?) {
        self.game = game
        self.director = director
        autoplay = game.options.autoplay
        game.exploring = false
        game.driving = false
        game.orbiting = false
        normalise(director: director, checkpoint: checkpoint)

        let pad = game.game.pad
        let place = director.state.places["lander"] ?? CampaignPlace(x: pad.x, z: pad.z)
        porch = SIMD3(place.x, game.sampler.height(place.x, place.z), place.z)
        director.update { $0.places["porch"] = place }

        director.objectives.set(GettingHomeScript.objectives())
        packsKept = director.state.counts["homePacks"] ?? HomeClock.packsLoaded
        packsPumped = director.state.counts["homePacksPumped"] ?? 0
        signalled = director.state.has("homeSignalled")
        walkedWest = director.state.has("homeWalkedWest")
        // Only once the choice at kilometre 30 was made: before it the packs count defaults to six.
        if director.state.counts["homePacks"] != nil && ordinaryRoad {
            director.objectives.setTitle(GettingHomeScript.Step.launch.rawValue, "Light on Teo's mark and climb to Heron's orbit")
        }

        switch checkpoint {
        case "launch":
            director.objectives.resume(at: GettingHomeScript.Step.launch.rawValue)
            if !walkedWest { director.objectives.fail(GettingHomeScript.Step.walk.rawValue) }
            startOnFoot(game: game)
            startLaunch(game: game, director: director)
        case "porch":
            director.objectives.resume(at: GettingHomeScript.Step.pump.rawValue)
            startOnFoot(game: game)
            enterPorch(director: director, announce: false)
        default:
            drive = DriveWest(tanksAtPorch: director.state.tanks, loaded: Self.packsFromTheWell(director.state))
            if drive.choiceMade {
                // Three packs or fewer came out of the Well: nothing to drop at kilometre 30
                director.objectives.setTitle(GettingHomeScript.Step.choose.rawValue, "Kilometre 30: nothing to drop")
                director.objectives.complete(GettingHomeScript.Step.choose.rawValue, activateNext: false)
            }
            director.setClock(hours: HomeClock.leaveWell)
            stage = .drive
            stageTime = 0
            montageSnap = true
            // On foot at the Porch underneath (keeps the lander game asleep); the montage camera replaces the walker's
            startOnFoot(game: game)
            setSky(game: game, sun: drive.sunHere)
        }
        showReadouts(director: director)
    }

    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool {
        switch stage {
        case .launch, .ending:
            lowRoad?.handleKeys(pressed: pressed, keys: game.keys)
        case .porch:
            if pressed.contains(Key.e) { pressE() }
            if pressed.contains(Key.returnKey) { tryBoard() }
        default:
            break
        }
        // Everything stays with the phase: the lander game underneath must not see Return or R
        return true
    }

    func update(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool) {
        scene.landerPosition = nil
        scene.drawLander = false
        scene.drawCockpit = false
        scene.padCenter = nil
        scene.engineThrottle = 0
        if !frozen { stageTime += dt }
        switch stage {
        case .drive:
            updateDrive(game: game, director: director, scene: &scene, dt: frozen ? 0 : dt)
        case .porch:
            updatePorch(game: game, director: director, scene: &scene, dt: frozen ? 0 : dt)
        case .launch, .ending, .finished:
            updateLaunch(game: game, director: director, scene: &scene, dt: dt, frozen: frozen)
        }
    }

    func end(game: GameController) {
        if let savedEarth { game.renderer.orbitRenderer?.earthDirection = savedEarth }
        savedEarth = nil
        lowRoad = nil
        game.lowRoad = nil
        game.lowRoadHUD.data = LowRoadHUDData()
        game.stopOnFoot()
        self.game = nil
        self.director = nil
    }

    // MARK: Setup

    /// Intact packs phase 3 put on the trailer (counts["fuelPacks"]; six in the story).
    static func packsFromTheWell(_ state: CampaignState) -> Int {
        max(0, min(HomeClock.packsLoaded, state.counts["fuelPacks"] ?? HomeClock.packsLoaded))
    }

    /// Kept more than three: a real climb on the pass after the window, and no time for the walk.
    /// Decided by the gauge, not the count: the tanks once every kept pack is in read 100 or more.
    private var ordinaryRoad: Bool { tanksWithAllPacks(packsKept) >= 100 }

    /// CLIMB once `packs` packs are pumped in (on top of what is already in the Plover).
    private func tanksWithAllPacks(_ packs: Int) -> Double {
        guard let state = director?.state else { return 84 + Double(packs) * HomeClock.tanksPerPack }
        let full = state.ploverPropellantKg + Double(max(0, packs - packsPumped)) * PloverSpec.packKg
        return ClimbGauge.tanks(propellantKg: full, dryKg: state.ploverDryKg)
    }

    /// The tanks the drive starts from: the campaign's, if they make sense for the story here.
    static func startingTanks(_ state: CampaignState) -> Double {
        let t = ClimbGauge.tanks(propellantKg: state.ploverPropellantKg, dryKg: PloverSpec.strippedDryKg)
        return state.ploverDryKg == PloverSpec.strippedDryKg && (60...92).contains(t) ? t : 84
    }

    /// Phase 4 needs the stripped Plover with no more than a few points short of a climb (84 in the
    /// story). A campaign that arrives otherwise (a jump straight to phase 4, a phase that has not
    /// set the tanks yet) gets the story's numbers. Checkpoints jumped to without a save get the
    /// story's choices.
    private func normalise(director: CampaignDirector, checkpoint: String?) {
        let state = director.state
        if checkpoint == nil {
            let tanks = Self.startingTanks(state)
            director.update {
                $0.ploverDryKg = PloverSpec.strippedDryKg
                $0.setTanks(tanks)
                $0.counts["homePacks"] = nil
                $0.counts["homePacksPumped"] = nil
                for flag in ["homeSignalled", "homeWalkedWest", "homeTransmitterLost"] { $0.flags.remove(flag) }
            }
            return
        }
        guard state.counts["homePacks"] == nil else { return }
        // Jumped to a checkpoint (--campaign-at): the story's road, three packs kept
        director.update {
            $0.ploverDryKg = PloverSpec.strippedDryKg
            $0.setTanks(84)
            $0.counts["homePacks"] = 3
            $0.set("homeTransmitterLost")
            if checkpoint == "launch" {
                $0.ploverPropellantKg += 3 * PloverSpec.packKg
                $0.counts["homePacksPumped"] = 3
                $0.set("homeSignalled")
                $0.clockHours = HomeClock.lowRoad - 0.05
            } else {
                $0.clockHours = DriveWest.hours(atKm: HomeClock.driveKm, packsAfterChoice: 3)
            }
        }
    }

    private func startOnFoot(game: GameController) {
        // Beside the buggy, east of the Plover, looking at her
        let start = porch + SIMD3(9, 0, 4)
        game.startOnFoot(at: SIMD3(start.x, game.sampler.height(start.x, start.z), start.z),
                         yaw: atan2(start.x - porch.x, start.z - porch.z))
    }

    private func setSky(game: GameController, sun: Double) {
        // West is −x: the Sun sets ahead of the buggy and over the Porch's lip. Earth sits low in
        // the west too (the mirror was aimed at it), far enough round from the Sun to show a crescent
        // rather than a dark new-Earth disc beside it.
        game.campaign.setSky(game: game, sunElevationDeg: sun, sunAzimuth: -.pi / 2,
                             earthAzimuth: -.pi / 2 + 0.45, earthElevationDeg: 6)
        director?.update { $0.sunElevationDeg = sun }
    }

    private func showReadouts(director: CampaignDirector) {
        director.showTanks()
        let onTrailer = packsKept - packsPumped
        director.setReadout(CampaignReadout(id: "packs", label: "PACKS",
                                            value: onTrailer > 0 ? "\(onTrailer) to pump" : "pumped",
                                            fraction: Double(onTrailer) / Double(HomeClock.packsLoaded)))
        let h = director.state.clockHours
        let target = signalled || stage == .launch ? HomeClock.lowRoad : HomeClock.window
        let left = target - h
        let text = left > 0 ? String(format: "%d:%02d", Int(left), Int((left * 60).truncatingRemainder(dividingBy: 60))) : "now"
        director.setReadout(CampaignReadout(id: "window", label: target == HomeClock.window ? "WINDOW IN" : "LOW ROAD IN",
                                            value: text, level: left < 0.5 ? .caution : .normal))
    }

    // MARK: 1. The drive west

    private func updateDrive(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double) {
        if dt > 0, !drive.awaitingChoice {
            let km = min(HomeClock.driveKm, drive.km + dt / Self.secondsPerKm)
            for event in drive.update(storyKm: km) { handle(event, game: game, director: director) }
        }
        director.setClock(hours: drive.hours)
        setSky(game: game, sun: drive.sunHere)
        if !drive.awaitingChoice {
            director.objectives.setProgress(GettingHomeScript.Step.drive.rawValue,
                                            String(format: "km %.0f", drive.km))
        }
        readoutIn -= dt
        if readoutIn <= 0 {
            readoutIn = 0.25
            showReadouts(director: director)
            director.setReadout(CampaignReadout(id: "sun", label: "SUN", value: String(format: "%.1f°", drive.sunHere),
                                                level: drive.sunHere < 0.6 ? .caution : .normal))
        }

        // The buggy on its way west: story km 0 is 80 × 50 m east of the Porch, km 80 just short of it
        let x = porch.x + (HomeClock.driveKm - drive.km) * 50 + 14
        let z = porch.z + 4 + 6 * sin(drive.km * 0.37)
        let ground = game.sampler.height(x, z)
        let ahead = game.sampler.height(x - 2, z) - ground
        let pitch = atan2(ahead, 2)
        let buggyPos = SIMD3(x, ground, z)
        scene.props = Self.buggy(at: buggyPos, heading: .pi / 2, pitch: pitch, packs: drive.packs, rolled: drive.transmitterLost)
            + porchProps(game: game, near: buggyPos)
        // Chase camera: behind (east), a little up, looking west into the low Sun
        let want = buggyPos + SIMD3(11, 3.4, 2.5)
        let wantY = max(want.y, game.sampler.height(want.x, want.z) + 1.8)
        let target = SIMD3(want.x, wantY, want.z)
        if montageSnap {
            montageCamera = target
            montageSnap = false
        } else if dt > 0 {
            montageCamera += (target - montageCamera) * min(1, dt * 3)
        }
        scene.camera = Self.lookAt(from: montageCamera, to: buggyPos + SIMD3(-6, 1.2, 0), fovDeg: 60)
    }

    private func handle(_ event: DriveEvent, game: GameController, director: CampaignDirector) {
        let plan = drive.choiceMade ? drive.plan(keeping: drive.packs) : nil
        for line in GettingHomeScript.drive(event, plan: plan, loaded: drive.loaded, km: drive.km) { director.say(line) }
        switch event {
        case .choice:
            director.objectives.activate(GettingHomeScript.Step.choose.rawValue)
            showChoice(game: game, director: director)
        case .rollover:
            director.update { $0.set("homeTransmitterLost") }
            director.say(StoryLine(.plover, "LONG RANGE: NO CARRIER", duration: 3))
        case .arrived:
            director.objectives.complete(GettingHomeScript.Step.choose.rawValue, activateNext: false)
            director.objectives.complete(GettingHomeScript.Step.drive.rawValue, activateNext: false)
            director.objectives.complete(GettingHomeScript.Step.porch.rawValue, activateNext: false)
            director.objectives.activate(GettingHomeScript.Step.pump.rawValue)
            director.update {
                $0.counts["homePacks"] = drive.packs
                $0.counts["homePacksPumped"] = 0
                $0.counts["fuelPacks"] = drive.packs
            }
            packsKept = drive.packs
            packsPumped = 0
            enterPorch(director: director, announce: true)
            director.checkpoint("porch")
        default:
            break
        }
    }

    private func showChoice(game: GameController, director: CampaignDirector) {
        let all = drive.loaded
        let six = drive.plan(keeping: all), three = drive.plan(keeping: 3)
        let clock = CampaignState.clockText
        let card = CampaignCard(
            style: .warning, kicker: "KILOMETRE 30 · " + clock(drive.hours), title: "\(GettingHomeScript.spoken(all).uppercased()) PACKS OR THREE",
            slug: HomeClock.statusLine(hours: drive.hours, tanks: drive.tanksAtPorch),
            paragraphs: [
                String(format: "Keep all %d: %.1f km/h. The Porch at %@, the last pack in at %@. CLIMB %.0f, a real climb, but not on the window. Heron's next pass is at L+110, and no time for anything but the pump.",
                       all, HomeClock.buggySpeed(packs: all), clock(six.arrival), clock(six.fuelled), Double(ClimbGauge.reading(tanksWithAllPacks(all)))),
                String(format: "Drop to three: 12.5 km/h. The Porch at %@, pumped by %@ for the window pass. CLIMB %.0f, and Jonah's pencil says ninety-five: the low road. And an hour at the Porch.",
                       clock(three.arrival), clock(three.fuelled), Double(ClimbGauge.reading(tanksWithAllPacks(3)))),
            ],
            figure: String(format: "%.0f", drive.tanksAtPorch), figureCaption: "CLIMB IN THE PLOVER NOW",
            button: "DROP TO THREE", secondaryButton: "KEEP ALL \(all)", lockSeconds: 1.2)
        game.campaign.showCard(card) { [weak self, weak director] primary in
            guard let self, let director else { return }
            let keep = primary ? 3 : all
            for event in self.drive.choose(keeping: keep) { self.handle(event, game: game, director: director) }
            director.objectives.complete(GettingHomeScript.Step.choose.rawValue, activateNext: false)
            director.objectives.setTitle(GettingHomeScript.Step.choose.rawValue,
                                         keep > 3 ? "Kilometre 30: kept all \(keep) packs" : "Kilometre 30: dropped to three packs")
            director.update { $0.counts["homePacks"] = keep }
            self.packsKept = keep
            if self.ordinaryRoad {
                director.objectives.setTitle(GettingHomeScript.Step.launch.rawValue, "Light on Teo's mark and climb to Heron's orbit")
            }
        }
    }

    // MARK: 2. The Porch

    private func enterPorch(director: CampaignDirector, announce: Bool) {
        stage = .porch
        stageTime = 0
        pumping = false
        packProgress = 0
        signalling = false
        if announce, ordinaryRoad {
            director.objectives.setDetail(GettingHomeScript.Step.walk.rawValue, "No time")
        }
        if ordinaryRoad { director.objectives.fail(GettingHomeScript.Step.walk.rawValue) }
    }

    private var walker: OnFootWalker? { game?.onFoot }
    private var nearPlover: Bool {
        guard let w = walker else { return false }
        return simd_length(SIMD2(w.position.x - porch.x, w.position.z - porch.z)) < 9
    }
    private var mother: SIMD3<Double> {
        let x = porch.x + Self.motherOffset.x, z = porch.z + Self.motherOffset.y
        return SIMD3(x, game?.sampler.height(x, z) ?? porch.y, z)
    }
    private var allPumped: Bool { packsPumped >= packsKept }

    private func pressE() {
        guard stage == .porch, !signalling, nearPlover, !allPumped, !pumping else { return }
        pumping = true
        director?.say(GettingHomeScript.pumpStart)
    }

    private func tryBoard() {
        guard stage == .porch, !signalling, nearPlover, signalled, allPumped, let game, let director else { return }
        board(game: game, director: director)
    }

    private func board(game: GameController, director: CampaignDirector) {
        boarded = true
        director.update {
            $0.counts["homePacksPumped"] = packsPumped
            if walkedWest { $0.set("homeWalkedWest") }
        }
        if !walkedWest { director.objectives.fail(GettingHomeScript.Step.walk.rawValue) }
        director.objectives.activate(GettingHomeScript.Step.launch.rawValue)
        director.setClock(hours: HomeClock.lowRoad - 30.0 / 3600)
        director.checkpoint("launch")
        startLaunch(game: game, director: director)
    }

    private func updatePorch(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double) {
        lastDt = dt
        let hours = director.state.clockHours
        // The clock: Heron's pass is played at its own speed; otherwise a minute a second, four while pumping
        if signalling {
            passTime += dt * Self.passSpeed
            director.setClock(hours: HomeClock.window + passTime / 3600)
        } else if dt > 0 {
            let rate = pumping ? Self.pumpClockRate : Self.porchClockRate
            director.setClock(hours: hours + dt * rate)
            if pumping {
                packProgress += dt * rate
                if packProgress >= HomeClock.packMinutes / 60 {
                    packProgress = 0
                    packsPumped += 1
                    director.update {
                        $0.ploverPropellantKg += PloverSpec.packKg
                        $0.counts["homePacksPumped"] = packsPumped
                        $0.counts["fuelPacks"] = max(0, packsKept - packsPumped)
                    }
                    director.say(GettingHomeScript.pumped(climb: director.state.tanks))
                    if allPumped {
                        pumping = false
                        director.objectives.complete(GettingHomeScript.Step.pump.rawValue, activateNext: false)
                        if signalled { afterSignal(director: director) }
                    }
                }
            }
        }
        let now = director.state.clockHours
        setSky(game: game, sun: HomeClock.porchSun(hours: now))

        // The window pass
        if !signalled, !signalling, !awaitingRetry, dt > 0, now >= HomeClock.window - 0.5 / 60 {
            beginSignal(director: director)
        }
        if signalling { updateSignal(game: game, director: director) }

        // Past the last moment: she is aboard whether the player walked back or not
        if !signalling, signalled, now >= HomeClock.lowRoad - 1.5 / 60, !boarded {
            if !allPumped { director.say(StoryLine(.narration, "No more time to pump. She climbs in with what she has.", duration: 5)) }
            board(game: game, director: director)
            return
        }

        // Kaia on foot
        var script: OnFootInput?
        if autoplay { script = autoWalk(director: director) }
        let ploverCentre = porch
        scene.camera = game.stepOnFoot(dt: dt, script: script) { x, z in
            simd_length(SIMD2(x - ploverCentre.x, z - ploverCentre.z)) < 2.6
        }
        if signalling { publishSignal(camera: scene.camera, game: game) }
        scene.props = porchProps(game: game, near: walker?.position ?? porch)

        // The walk west
        if signalled, !walkedWest, !ordinaryRoad, let w = walker {
            let d = simd_length(SIMD2(w.position.x - mother.x, w.position.z - mother.z))
            director.objectives.setProgress(GettingHomeScript.Step.walk.rawValue, "\(Int(d.rounded())) m")
            if d < 4 {
                walkedWest = true
                for line in GettingHomeScript.mother { director.say(line) }
                director.objectives.complete(GettingHomeScript.Step.walk.rawValue, activateNext: false)
                director.objectives.activate(GettingHomeScript.Step.launch.rawValue)
                director.update { $0.set("homeWalkedWest") }
            }
        }

        // Prompts
        if !signalling {
            if nearPlover && !allPumped && !pumping {
                game.campaign.prompt = "E  pump a pack into the Plover (\(packsKept - packsPumped) left)"
            } else if pumping {
                let pct = Int(packProgress / (HomeClock.packMinutes / 60) * 100)
                game.campaign.prompt = "Pumping pack \(packsPumped + 1) of \(packsKept) · \(pct)%"
            } else if !nearPlover && !allPumped && !signalled {
                game.campaign.prompt = "Walk to the Plover to pump the packs"
            } else if signalled && allPumped && nearPlover {
                game.campaign.prompt = "Return  climb aboard for the low road"
            }
        }
        if dt > 0 {
            readoutIn -= dt
            if readoutIn <= 0 {
                readoutIn = 0.25
                showReadouts(director: director)
                director.removeReadout("sun")
            }
        }
    }

    // MARK: Three flashes

    private func beginSignal(director: CampaignDirector) {
        signalling = true
        pumping = false
        passTime = Self.passStart
        mirror = MirrorSignal(normal: [0, 1, 0])
        director.setClock(hours: HomeClock.window + passTime / 3600)
        for line in GettingHomeScript.windowPass { director.say(line) }
        director.objectives.activate(GettingHomeScript.Step.signal.rawValue)
        director.objectives.setProgress(GettingHomeScript.Step.signal.rawValue, "0 of 3")
        game?.campaign.prompt = nil
        game?.lowRoadHUD.data.signal = SignalHUDData()
    }

    /// Heron in the surface world's axes (x east, y up, −z north).
    private func heronDirection() -> SIMD3<Double> {
        let l = pass.direction(at: passTime)
        return simd_normalize(SIMD3(l.x, l.z, -l.y))
    }

    private func sunDirection(_ game: GameController) -> SIMD3<Double> {
        let e = HomeClock.porchSun(hours: director?.state.clockHours ?? HomeClock.window) * .pi / 180
        return SIMD3(-cos(e), sin(e), 0)
    }

    /// Where the mirror sends the Sun: the middle of the view, with a hand's tremor.
    private func beam(camera: Camera) -> SIMD3<Double> {
        let right = camera.orientation.act(SIMD3(1, 0, 0)), up = camera.orientation.act(SIMD3(0, 1, 0))
        let t = stageTime
        return simd_normalize(camera.forward + right * 0.012 * sin(1.3 * t) + up * 0.009 * sin(1.9 * t + 1))
    }

    private func updateSignal(game: GameController, director: CampaignDirector) {
        let heron = heronDirection()
        let camera = Self.walkerCamera(game.onFoot)
        let beamDir = beam(camera: camera)
        let sun = sunDirection(game)
        mirror.normal = MirrorSignal.aim(sun: sun, target: beamDir)
        let elevation = pass.elevation(at: passTime)
        let counted = elevation > 2 && mirror.update(sun: sun, target: heron, dt: lastDt)
        if counted {
            director.say(GettingHomeScript.flash(mirror.flashes))
            director.objectives.setProgress(GettingHomeScript.Step.signal.rawValue, "\(mirror.flashes) of 3")
            lookAway = true
        }
        if mirror.done {
            signalling = false
            signalled = true
            game.lowRoadHUD.data.signal = nil
            director.update { $0.set("homeSignalled") }
            let lines = ordinaryRoad ? GettingHomeScript.signalledOrdinary : GettingHomeScript.signalled
            for line in lines { director.say(line) }
            director.objectives.complete(GettingHomeScript.Step.signal.rawValue, activateNext: false)
            // After the pass the clock picks up a minute a second from where Heron set
            director.setClock(hours: HomeClock.window + max(passTime, 0) / 3600 + 2.0 / 60)
            afterSignal(director: director)
            return
        }
        // Heron has set: nothing heard
        if passTime > 0 && elevation < 0 {
            signalling = false
            awaitingRetry = true
            game.lowRoadHUD.data.signal = nil
            game.campaign.showCard(CampaignCard(
                style: .warning, kicker: "ORBIT SIXTY-SEVEN", title: "NOTHING HEARD",
                slug: HomeClock.statusLine(hours: director.state.clockHours, tanks: director.state.tanks),
                paragraphs: ["Heron went down into the west with nothing from the ground. Teo will hold at altitude.",
                             "Look at the moving star and the mirror puts the Sun on it. Hold it there a moment, then look away, three times."],
                button: "TRY THE PASS AGAIN")) { [weak self, weak director] _ in
                guard let self, let director else { return }
                self.awaitingRetry = false
                self.beginSignal(director: director)
            }
        }
    }

    private var lastDt = 1.0 / 60
    /// The "nothing heard" card is up: the pass restarts only from its button.
    private var awaitingRetry = false

    private func afterSignal(director: CampaignDirector) {
        if !allPumped {
            director.objectives.activate(GettingHomeScript.Step.pump.rawValue)
        } else if !ordinaryRoad && !walkedWest {
            director.objectives.activate(GettingHomeScript.Step.walk.rawValue)
            director.objectives.setDetail(GettingHomeScript.Step.walk.rawValue, "Optional · be back aboard by L+110")
        } else {
            if ordinaryRoad { director.say(GettingHomeScript.noTimeForTheSlope) }
            director.objectives.activate(GettingHomeScript.Step.launch.rawValue)
        }
    }

    private func publishSignal(camera: Camera, game: GameController) {
        let aspect = game.viewAspect
        var s = SignalHUDData()
        s.flashes = mirror.flashes
        s.onTarget = mirror.onTarget
        s.heron = Self.project(heronDirection(), camera: camera, aspect: aspect)
        s.beam = Self.project(beam(camera: camera), camera: camera, aspect: aspect)
        let elevation = pass.elevation(at: passTime)
        s.hint = elevation < 2
            ? "Heron rises in the east. Watch for the moving star."
            : (lookAway ? "Down. Look away from it, then back." : "Put the sunlight on the moving star")
        if mirror.heldFor == 0 && !mirror.onTarget && lookAway {
            // The beam is off Heron again: the next flash can count once it is 8° away
            if mirror.miss(sun: sunDirection(game), target: heronDirection()) >= mirror.offToReset { lookAway = false }
        }
        if game.lowRoadHUD.data.signal != s { game.lowRoadHUD.data.signal = s }
    }

    /// A direction from the camera to the screen, 0...1 from the top-left; nil behind the camera.
    static func project(_ direction: SIMD3<Double>, camera: Camera, aspect: Double) -> SIMD2<Double>? {
        let v = camera.orientation.inverse.act(direction)
        guard v.z < -1e-3 else { return nil }
        let t = tan(camera.fovYRadians / 2)
        let x = v.x / -v.z / (t * aspect), y = v.y / -v.z / t
        guard abs(x) <= 1.1, abs(y) <= 1.1 else { return nil }
        return SIMD2((x + 1) / 2, (1 - y) / 2)
    }

    static func walkerCamera(_ walker: OnFootWalker?) -> Camera {
        var cam = Camera()
        cam.fovYRadians = 70 * .pi / 180
        guard let walker else { return cam }
        cam.position = walker.eye
        cam.orientation = simd_quatd(angle: walker.yaw, axis: [0, 1, 0]) * simd_quatd(angle: walker.pitch, axis: [1, 0, 0])
        return cam
    }

    // MARK: Autoplay on foot

    /// Walks to the Plover, pumps, looks for Heron, walks to the mother and back, boards.
    private func autoWalk(director: CampaignDirector) -> OnFootInput {
        guard var w = game?.onFoot else { return OnFootInput() }
        var input = OnFootInput()
        func walk(to p: SIMD3<Double>, within r: Double, lope: Bool) -> Bool {
            let dx = p.x - w.position.x, dz = p.z - w.position.z
            if simd_length(SIMD2(dx, dz)) < r { return true }
            w.yaw = atan2(-dx, -dz)
            input.forward = 1
            input.lope = lope
            return false
        }
        if signalling {
            // Look at Heron, hold, look away, back
            let h = heronDirection()
            var aimDir = h
            if lookAway { aimDir = simd_normalize(h + SIMD3(0, -0.35, 0)) }
            w.yaw = atan2(-aimDir.x, -aimDir.z)
            w.pitch = asin(max(-1, min(1, aimDir.y)))
        } else if !allPumped {
            if walk(to: porch + SIMD3(4.5, 0, 2), within: 1.2, lope: false) { pressE() }
            w.pitch = -0.1
        } else if signalled && !ordinaryRoad && !walkedWest && !autoWalkBack {
            _ = walk(to: mother + SIMD3(2.5, 0, 0), within: 1.0, lope: true)
            w.pitch = -0.12
        } else if signalled {
            autoWalkBack = true
            if walk(to: porch + SIMD3(4.5, 0, 2), within: 1.5, lope: true), !director.speaking || stageTime > 600 { tryBoard() }
            w.pitch = -0.05
        }
        game?.onFoot = w
        return input
    }

    // MARK: 3. The low road

    private func startLaunch(game: GameController, director: CampaignDirector) {
        stage = .launch
        stageTime = 0
        flightEndedAt = nil
        game.setMouseCapture(false)
        guard let orbit = game.orbit else {
            director.say(StoryLine(.plover, "ORBIT DATA MISSING", duration: 3))
            finish(game: game, director: director, caught: nil)
            return
        }
        if savedEarth == nil { savedEarth = game.renderer.orbitRenderer?.earthDirection }
        let config = LowRoadConfig(ploverDryMass: director.state.ploverDryKg, ploverPropellant: director.state.ploverPropellantKg)
        let mode = LowRoadMode(geology: orbit.geology, config: config, hud: game.lowRoadHUD)
        mode.standalone = false
        mode.autopilot = autoplay
        mode.onLine = { [weak director] line in director?.say(line) }
        mode.onEnd = { [weak self] phase in self?.flightEnded(phase) }
        lowRoad = mode
        game.lowRoad = mode
        game.renderer.orbitRenderer?.earthDirection = mode.earthDirection
        director.objectives.activate(GettingHomeScript.Step.launch.rawValue)
    }

    private func flightEnded(_ phase: LowRoad.Phase) {
        guard let lowRoad else { return }
        flightEndedAt = stageTime
        if phase == .home {
            let road = lowRoad.road
            catchMinutes = road.dockedAt.flatMap { dock in road.cutoffTime.map { (dock - $0) / 60 } }
        }
    }

    private func updateLaunch(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool) {
        guard let lowRoad else { return }
        lowRoad.update(dt: dt, keys: game.keys, frozen: frozen)
        scene.orbit = lowRoad.scene(aspect: game.viewAspect)
        let road = lowRoad.road
        if stage == .launch {
            director.setClock(hours: lowRoad.storyHours)
            readoutIn -= dt
            if readoutIn <= 0 {
                readoutIn = 0.2
                director.update { $0.ploverPropellantKg = max(0, road.plover.fuel) }
                director.showTanks()
                director.removeReadout("packs")
                director.removeReadout("window")
                director.removeReadout("sun")
            }
            switch road.phase {
            case .burning:
                if road.ignitionTime != nil { director.objectives.setProgress(GettingHomeScript.Step.launch.rawValue, String(format: "%.0f m/s", road.speed)) }
            case .coasting, .transfer, .approach:
                if director.objectives.current?.id == GettingHomeScript.Step.launch.rawValue {
                    director.objectives.complete(GettingHomeScript.Step.launch.rawValue, activateNext: false)
                    director.objectives.activate(GettingHomeScript.Step.hold.rawValue)
                }
                if let left = road.timeToImpact {
                    director.objectives.setProgress(GettingHomeScript.Step.hold.rawValue, "ground in " + LowRoadMode.clock(left))
                }
            case .docked, .climbing:
                director.objectives.setProgress(GettingHomeScript.Step.hold.rawValue, "hard dock")
            default:
                break
            }
        }
        guard let ended = flightEndedAt, !frozen else { return }
        switch road.phase {
        case .home:
            // Let the climb-out lines play, then the ending
            if stage == .launch, stageTime - ended > 4, !director.speaking {
                stage = .ending
                stageTime = 0
                director.objectives.complete(GettingHomeScript.Step.hold.rawValue, activateNext: false)
                for line in GettingHomeScript.ending(catchMinutes: catchMinutes, walkedWest: walkedWest) { director.say(line) }
            } else if stage == .ending, stageTime > 3, !director.speaking {
                finish(game: game, director: director, caught: catchMinutes)
            }
        default:
            if stage == .launch, stageTime - ended > 3, !director.speaking {
                stage = .finished
                let title = game.lowRoadHUD.data.overlayTitle.isEmpty ? "LOST" : game.lowRoadHUD.data.overlayTitle
                let body = game.lowRoadHUD.data.overlayBody
                lowRoad.hideOverlay = true
                game.campaign.showCard(CampaignCard(
                    style: .warning, kicker: "THE LOW ROAD", title: title,
                    slug: HomeClock.statusLine(hours: HomeClock.lowRoad, tanks: director.checkpointState.tanks, lowRoad: true),
                    paragraphs: [body,
                                 "Keep the nose on the green cue. Light on Teo's mark."],
                    button: "FLY IT AGAIN")) { [weak self, weak director] _ in
                    guard let self, let director else { return }
                    director.update { $0 = director.checkpointState }
                    director.clearCaptions()
                    self.startLaunch(game: game, director: director)
                }
            }
        }
    }

    // MARK: 4. First light

    private func finish(game: GameController, director: CampaignDirector, caught: Double?) {
        stage = .finished
        director.completePhase()
        lowRoad?.hideOverlay = true
        var paragraphs = ["Three days out, Earth ahead. Twenty-six days later, on the very rim of the Moon, a point of light where no star is."]
        if let caught { paragraphs.insert(String(format: "Heron caught the Plover %.0f minutes after engine stop.", caught), at: 0) }
        if walkedWest { paragraphs.append("You told Teo where she was sitting, and which way she faced.") }
        game.campaign.showCard(CampaignCard(
            style: .result, kicker: "THE LONG QUIET · CHAPTER 16", title: "FIRST LIGHT",
            slug: CampaignState.clockText(director.state.clockHours),
            paragraphs: paragraphs,
            figure: caught.map { String(format: "%.0f", $0) }, figureCaption: caught == nil ? nil : "MINUTES TO THE CATCH",
            button: "MAIN MENU", lockSeconds: 2)) { _ in
            game.campaign.advanceToNextPhase(game: game)
        }
    }

    // MARK: Props

    /// The Plover, the mirror, the packs, the buggy at the Porch, the prints west and her mother.
    private func porchProps(game: GameController, near: SIMD3<Double>) -> [PropInstance] {
        var out: [PropInstance] = []
        let s = game.sampler
        func ground(_ dx: Double, _ dz: Double) -> SIMD3<Double> {
            let x = porch.x + dx, z = porch.z + dz
            return SIMD3(x, s.height(x, z), z)
        }
        let yaw = { (a: Double) in simd_quatd(angle: a, axis: [0, 1, 0]) }
        // The Plover
        out.append(PropInstance(.lander, at: porch - SIMD3(0, 0.05, 0), orientation: yaw(porchYaw)))
        // The mirror: four foil panels on a frame, tipped up toward the west
        // Where phase 1 put the mirror, if it did
        var mirrorBase = ground(-14, -10)
        if let m = director?.state.places["mirror"] { mirrorBase = SIMD3(m.x, s.height(m.x, m.z), m.z) }
        for i in 0..<4 {
            let dx = (Double(i) - 1.5) * 1.25
            out.append(PropInstance(.box, at: mirrorBase + SIMD3(0, 1.3, dx), orientation: yaw(.pi / 2) * simd_quatd(angle: -0.45, axis: [1, 0, 0]),
                                    scale: [1.15, 1.6, 0.012], color: [0.82, 0.8, 0.72], emissive: [0.02, 0.02, 0.015]))
        }
        for dz in [-2.6, 2.6] {
            out.append(PropInstance(.cylinder, at: mirrorBase + SIMD3(0.2, 0, dz), scale: [0.03, 2.1, 0.03], color: [0.38, 0.38, 0.4]))
        }
        // The buggy and its packs, parked east of the Plover
        if stage != .drive {
            let buggyAt = ground(11, 7)
            out += Self.buggy(at: buggyAt, heading: .pi / 2 + 0.3, pitch: 0, packs: max(0, packsKept - packsPumped - (pumping ? 1 : 0)),
                              rolled: true)
            if pumping {
                // The pack on the ground by the Plover's leg, hose to the port
                let p = ground(3.4, 1.6)
                out.append(PropInstance(.cylinder, at: p, orientation: simd_quatd(angle: .pi / 2, axis: [0, 0, 1]),
                                        scale: [0.22, 0.75, 0.22], color: [0.75, 0.72, 0.64]))
                out.append(PropInstance(.box, at: (p + porch) / 2 + SIMD3(0, 0.7, 0), orientation: yaw(atan2(p.x - porch.x, p.z - porch.z)),
                                        scale: [0.03, 0.03, 3.4], color: [0.15, 0.15, 0.16]))
            }
        }
        // Her prints, and her (only worth drawing near the Porch)
        if stage == .porch, simd_length(SIMD2(near.x - porch.x, near.z - porch.z)) < 200 {
            let m = mother
            let start = ground(-4, 1.5)
            let d = SIMD2(m.x - start.x, m.z - start.z)
            let length = simd_length(d)
            let dir = d / max(1, length)
            let side = SIMD2(-dir.y, dir.x)
            let printYaw = atan2(-dir.x, -dir.y)
            var walked = 0.0
            var left = true
            while walked < length - 2.5 {
                let p2 = SIMD2(start.x, start.z) + dir * walked + side * (left ? 0.13 : -0.13)
                out.append(PropInstance(.box, at: SIMD3(p2.x, s.height(p2.x, p2.y) + 0.004, p2.y), orientation: yaw(printYaw),
                                        scale: [0.13, 0.012, 0.3], color: [0.16, 0.155, 0.15], castsShadow: false))
                walked += 0.8
                left.toggle()
            }
            out += Self.seatedSuit(at: m, facing: -.pi / 2 - 0.3 + .pi)
        }
        return out
    }

    /// The buggy: a low chassis, four wire wheels, a mast (gone after the rollover) and the pack trailer.
    static func buggy(at p: SIMD3<Double>, heading: Double, pitch: Double, packs: Int, rolled: Bool) -> [PropInstance] {
        let q = simd_quatd(angle: heading, axis: [0, 1, 0]) * simd_quatd(angle: pitch, axis: [1, 0, 0])
        func at(_ local: SIMD3<Double>) -> SIMD3<Double> { p + q.act(local) }
        var out: [PropInstance] = []
        let wheel = q * simd_quatd(angle: .pi / 2, axis: [0, 0, 1])
        out.append(PropInstance(.box, at: at([0, 0.62, 0]), orientation: q, scale: [1.6, 0.16, 2.6], color: [0.55, 0.53, 0.5]))
        out.append(PropInstance(.box, at: at([0, 0.95, 0.45]), orientation: q, scale: [1.3, 0.5, 0.6], color: [0.62, 0.6, 0.56]))
        for (x, z) in [(-0.85, -1.0), (0.85, -1.0), (-0.85, 1.0), (0.85, 1.0)] {
            out.append(PropInstance(.cylinder, at: at([x + 0.12, 0.4, z]), orientation: wheel, scale: [0.4, 0.24, 0.4], color: [0.3, 0.29, 0.27]))
        }
        if !rolled {
            out.append(PropInstance(.cylinder, at: at([0.55, 0.7, -0.9]), orientation: q, scale: [0.02, 1.5, 0.02], color: [0.4, 0.4, 0.42]))
            out.append(PropInstance(.cone, at: at([0.55, 2.2, -0.9]), orientation: q * simd_quatd(angle: .pi, axis: [1, 0, 0]),
                                    scale: [0.35, 0.2, 0.35], color: [0.85, 0.85, 0.82]))
        }
        // The trailer behind, with its packs standing in two rows
        out.append(PropInstance(.box, at: at([0, 0.45, 2.6]), orientation: q, scale: [1.2, 0.1, 1.5], color: [0.5, 0.48, 0.45]))
        for i in 0..<min(6, packs) {
            let x = (Double(i % 3) - 1) * 0.38, z = 2.3 + Double(i / 3) * 0.6
            out.append(PropInstance(.cylinder, at: at([x, 0.5, z]), orientation: q, scale: [0.17, 0.72, 0.17], color: [0.78, 0.75, 0.66]))
        }
        return out
    }

    /// A suit sitting with its back against a boulder, legs out, looking west at Earth.
    static func seatedSuit(at p: SIMD3<Double>, facing: Double) -> [PropInstance] {
        let q = simd_quatd(angle: facing, axis: [0, 1, 0])
        func at(_ local: SIMD3<Double>) -> SIMD3<Double> { p + q.act(local) }
        let white: SIMD3<Float> = [0.78, 0.77, 0.74]
        return [
            PropInstance(.rock(11), at: at([0, -0.1, 0.75]), orientation: q, scale: [1.5, 1.4, 1.3]),
            PropInstance(.box, at: at([0, 0.62, 0.15]), orientation: q * simd_quatd(angle: 0.18, axis: [1, 0, 0]), scale: [0.5, 0.62, 0.34], color: white),
            PropInstance(.box, at: at([0, 0.72, 0.42]), orientation: q, scale: [0.42, 0.55, 0.2], color: [0.6, 0.6, 0.6]),
            PropInstance(.sphere, at: at([0, 1.1, 0.12]), orientation: q, scale: [0.17, 0.18, 0.17], color: white),
            PropInstance(.box, at: at([0, 1.1, -0.04]), orientation: q, scale: [0.2, 0.12, 0.02], color: [0.55, 0.42, 0.15],
                         emissive: [0.03, 0.025, 0.01]),
            PropInstance(.box, at: at([-0.13, 0.17, -0.35]), orientation: q, scale: [0.16, 0.16, 0.8], color: white),
            PropInstance(.box, at: at([0.13, 0.17, -0.35]), orientation: q, scale: [0.16, 0.16, 0.8], color: white),
            PropInstance(.box, at: at([-0.33, 0.5, 0.0]), orientation: q * simd_quatd(angle: -0.6, axis: [1, 0, 0]), scale: [0.13, 0.13, 0.5], color: white),
            PropInstance(.box, at: at([0.33, 0.5, 0.0]), orientation: q * simd_quatd(angle: -0.6, axis: [1, 0, 0]), scale: [0.13, 0.13, 0.5], color: white),
        ]
    }

    static func lookAt(from eye: SIMD3<Double>, to target: SIMD3<Double>, fovDeg: Double) -> Camera {
        var cam = Camera()
        cam.position = eye
        cam.fovYRadians = fovDeg * .pi / 180
        let f = simd_normalize(target - eye)
        let yaw = atan2(-f.x, -f.z)
        let pitch = asin(max(-1, min(1, f.y)))
        cam.orientation = simd_quatd(angle: yaw, axis: [0, 1, 0]) * simd_quatd(angle: pitch, axis: [1, 0, 0])
        return cam
    }
}
