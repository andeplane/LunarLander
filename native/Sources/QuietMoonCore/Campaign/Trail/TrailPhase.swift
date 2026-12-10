// The Long Quiet, phase 2: the trail by buggy (chapters 4 to 7, L+20 h to the rim of the Well).
//
// Pure game logic, stepped by the host once per frame with the buggy's state and the player's
// presses. It owns the story clock, air, battery, Teo's passes, the pinger hunts, the clues and
// the hollow crust by the Petrel, and reports what changed as events for the campaign layer
// (captions, objectives, checkpoints). The host drives the rover body and draws everything.

import Foundation
import simd

/// The buggy as the phase sees it.
public struct TrailRover: Sendable {
    public var position: SIMD3<Double>
    public var velocity: SIMD3<Double>
    /// Signed forward speed, m/s.
    public var speed: Double
    /// On its side or roof: no wheel on the ground and the chassis touching it.
    public var overturned: Bool
    public init(position: SIMD3<Double>, velocity: SIMD3<Double> = .zero, speed: Double = 0, overturned: Bool = false) {
        self.position = position
        self.velocity = velocity
        self.speed = speed
        self.overturned = overturned
    }

    /// The phase's view of a rover body.
    public init(_ body: RoverBody) {
        self.init(position: body.position, velocity: body.velocity, speed: body.speed,
                  overturned: body.grounded == 0 && body.chassisContact)
    }
    public var ground: SIMD2<Double> { SIMD2(position.x, position.z) }
    public var stopped: Bool { abs(speed) < 0.35 }
}

/// The presses that matter to the phase this frame.
public struct TrailInput: Sendable {
    /// E: strip the ship, dig, look, open.
    public var interact = false
    /// B: take a bearing with the loop.
    public var bearing = false
    /// Z: rest in the bivvy until the next pass.
    public var rest = false
    public init(interact: Bool = false, bearing: Bool = false, rest: Bool = false) {
        self.interact = interact
        self.bearing = bearing
        self.rest = rest
    }
}

public enum TrailObjectiveState: String, Codable, Sendable { case pending, active, done }

public struct TrailObjective: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public var state: TrailObjectiveState
    public var progress: String?
}

/// What happened this frame, for the campaign layer.
public enum TrailEvent: Equatable, Sendable {
    case say(TrailLine)
    case objectives
    case clue(TrailClue)
    case note(String)
    case checkpoint(String)
    case click
    case crustBroke
    case tanks(Int)
    case completed
    case failed(String)
}

/// Everything that has to survive a save.
public struct TrailProgress: Codable, Sendable, Equatable {
    public var hours = TrailClock.start
    public var supplies = TrailSupplies()
    public var tanks = 78
    public var flags: Set<String> = []
    public var bearings: [TrailBearing] = []
    public var fixes: [TrailSiteID: SIMD2<Double>] = [:]
    public var notes: [String] = []
    public var objectives: [TrailObjective] = []
    public var passesHeard: Set<Int> = []
    public var hollowsBroken: Set<Int> = []
    public init() {}
}

public final class TrailPhase {
    public let route: TrailRoute
    public let base: TrailBase
    private let height: (Double, Double) -> Double
    public private(set) var progress: TrailProgress

    /// Caption lines still to show, with the real seconds left on the one showing.
    public private(set) var captions: [TrailLine] = []
    public private(set) var captionTime = 0.0
    /// The clue card open on screen (the host closes it with `dismissClue`).
    public private(set) var openClue: TrailClue?
    /// What E or B would do here, for the HUD's prompt.
    public private(set) var prompt: String?
    /// Resting in the bivvy: the clock runs fast and the buggy must stay put.
    public private(set) var resting = false
    /// Real seconds the buggy stays stuck after the crust broke.
    public private(set) var bogged = 0.0
    /// Whether the depot pinger in hand is heard this frame, and story seconds to its next click.
    public private(set) var hearing: TrailSiteID?
    private var clickClock = 0.0
    public private(set) var completed = false
    public private(set) var failure: String?
    private var lastWarnedHollow = -1
    /// Story hour the current rest ends at.
    private var restUntil = 0.0
    /// Clock reading up to which air and power have been accounted.
    private var accountedHours: Double

    /// How fast the clock runs while resting (story hours per real second).
    public static let restRate = 1.2
    /// Reach of E at a site (metres from the buggy's centre).
    public static let reach: [TrailSiteID: Double] = [
        .plover: 40, .depotTwo: 7, .depotOne: 9, .stakes: 16, .petrel: 16, .shelter: 16, .kettle: 14, .cablePlate: 9, .wellRim: 30,
    ]

    public init(route: TrailRoute, progress: TrailProgress = TrailProgress(), height: @escaping (Double, Double) -> Double) {
        self.route = route
        self.base = TrailBase(gnomon: route.site(.gnomon).position)
        self.height = height
        self.progress = progress
        accountedHours = progress.hours
        if self.progress.objectives.isEmpty {
            self.progress.objectives = Self.initialObjectives
            captions = TrailStory.opening
            openClue = TrailStory.intro
        }
    }

    static let initialObjectives: [TrailObjective] = [
        .init(id: "strip", title: "Strip the Plover to save mass", state: .active),
        .init(id: "depotTwo", title: "Find Depot Two by its pinger", state: .pending),
        .init(id: "rest", title: "Rest in the bivvy until Teo's last pass", state: .pending),
        .init(id: "depotOne", title: "Find Depot One", state: .pending),
        .init(id: "stakes", title: "Count the stakes south of the tall spire", state: .pending),
        .init(id: "petrel", title: "Search the Petrel", state: .pending),
        .init(id: "shelter", title: "Open the shelter", state: .pending),
        .init(id: "kettle", title: "Look at the kettle in the notch", state: .pending),
        .init(id: "cable", title: "Follow the straight line in the dust", state: .pending),
        .init(id: "well", title: "Follow the cable to where it goes", state: .pending),
    ]

    // MARK: Checkpoints

    /// Places the phase can be restarted from (and headless runs can jump to).
    public enum Checkpoint: String, CaseIterable, Sendable {
        case start, stripped, depotTwo, depotOne, base, shelter
    }

    /// Progress as it stands on reaching `checkpoint` by the book, and where the buggy waits.
    public static func progress(at checkpoint: Checkpoint, route: TrailRoute) -> (progress: TrailProgress, spawn: SIMD2<Double>, bearing: Double) {
        var p = TrailProgress()
        p.objectives = initialObjectives
        func done(_ ids: [String]) { for id in ids { if let i = p.objectives.firstIndex(where: { $0.id == id }) { p.objectives[i].state = .done } } }
        func active(_ ids: [String]) { for id in ids { if let i = p.objectives.firstIndex(where: { $0.id == id }) { p.objectives[i].state = .active } } }
        let base = TrailBase(gnomon: route.site(.gnomon).position)
        var spawn = route.points[0]
        var bearing = 90.0
        let order = Checkpoint.allCases
        let reached = order.firstIndex(of: checkpoint)!
        func passed(_ c: Checkpoint) -> Bool { reached >= order.firstIndex(of: c)! }
        if passed(.stripped) {
            p.tanks = 84
            p.flags.formUnion(["stripped", "earthSet"])
            p.hours = 20.75
            done(["strip"])
            active(["depotTwo"])
            p.passesHeard = [22]
            spawn = route.point(at: 120)
        }
        if passed(.depotTwo) {
            p.flags.formUnion(["depotTwo", "heard.depotTwo", "bivvy"])
            done(["depotTwo"])
            active(["rest", "depotOne"])
            p.hours = 23.2
            p.passesHeard.formUnion([23])   // orbit 24 rises at L+23.8, after this
            p.supplies = TrailSupplies(spareBottles: 9, bottleHoursLeft: 4.8, battery: 72)
            spawn = route.site(.depotTwo).position + SIMD2(0, 6)
        }
        if passed(.depotOne) {
            p.flags.formUnion(["depotOne", "heard.depotOne", "silence"])
            done(["rest", "depotOne"])
            active(["stakes", "petrel"])
            p.hours = 37.2
            p.passesHeard.formUnion(Set(22...29))
            p.notes = [TrailStory.depotOne.note!]
            p.supplies = TrailSupplies(spareBottles: 8, bottleHoursLeft: 4.2, battery: 68)
            spawn = route.site(.depotOne).position + SIMD2(0, -8)
        }
        if passed(.base) {
            p.flags.formUnion(["spires", "arrived"])
            p.hours = 39.8
            p.supplies = TrailSupplies(spareBottles: 8, bottleHoursLeft: 1.6, battery: 41)
            spawn = route.points.last ?? spawn
        }
        if passed(.shelter) {
            done(["stakes", "petrel"])
            active(["shelter"])
            p.hours = 50
            p.notes += [TrailStory.stakes.note!, TrailStory.petrel.note!]
            p.supplies = TrailSupplies(spareBottles: 7, bottleHoursLeft: 5, battery: 47)
            spawn = base.shelter + SIMD2(-30, 25)
            bearing = 45
        }
        return (p, spawn, bearing)
    }

    // MARK: Reading the state

    public var hours: Double { progress.hours }
    public var sunElevationDeg: Double { TrailClock.sunElevation(hours: progress.hours) }
    public var sunAzimuth: Double { TrailClock.sunAzimuth(hours: progress.hours) }
    public var objectives: [TrailObjective] { progress.objectives }
    public func objective(_ id: String) -> TrailObjective? { progress.objectives.first { $0.id == id } }
    public func isDone(_ id: String) -> Bool { objective(id)?.state == .done }
    public func isActive(_ id: String) -> Bool { objective(id)?.state == .active }
    public var currentCaption: TrailLine? { captions.first }
    public var radioStatus: String { HeronPasses.status(at: progress.hours) }

    /// Earth's height over the western skyline as the buggy leaves the Porch: it sits on the
    /// crest at the ship and is gone for good a hundred and fifty metres east.
    public func earthElevationDeg(at p: SIMD2<Double>) -> Double {
        let east = simd_distance(p, route.site(.plover).position)
        return 5 - east / 150 * 8
    }

    /// The depot whose pinger the player is hunting, if any.
    public var huntedDepot: TrailSiteID? {
        if isActive("depotTwo") { return .depotTwo }
        if isActive("depotOne") { return .depotOne }
        return nil
    }

    /// Where the next objective is, as far as Kaia knows it: a fix, a base site, or the line.
    public func waypoint(from p: SIMD2<Double>) -> (target: SIMD2<Double>, label: String)? {
        if isActive("strip") { return (route.site(.plover).position, "Plover") }
        if let depot = huntedDepot {
            if let fix = progress.fixes[depot] { return (fix, depot == .depotTwo ? "Depot Two (fix)" : "Depot One (fix)") }
            // Along the ruts to where the plan draws the depot
            let km = depot == .depotTwo ? TrailRoute.depotTwoKm : TrailRoute.depotOneKm
            let d = km / TrailRoute.storyLength * route.worldLength
            return (route.point(at: d), depot == .depotTwo ? "Depot Two (plan)" : "Depot One (plan)")
        }
        let order: [(String, TrailSiteID, String)] = [
            ("stakes", .stakes, "Stakes"), ("petrel", .petrel, "Petrel"), ("shelter", .shelter, "Shelter"),
            ("kettle", .kettle, "Kettle"), ("cable", .cablePlate, "Cable plate"), ("well", .wellRim, "Cable line"),
        ]
        // Before the base, follow the line to its end
        if (isActive("stakes") || isActive("petrel")) && route.storyKm(at: p) < 76 { return (route.points.last ?? p, "Base") }
        for (id, site, label) in order where isActive(id) {
            return (route.site(site).position, label)
        }
        return nil
    }

    // MARK: Stepping

    /// Advances the phase by `dt` real seconds.
    public func step(dt: Double, rover: TrailRover, input: TrailInput) -> [TrailEvent] {
        var events: [TrailEvent] = []
        guard !completed, failure == nil else { return events }
        let p = rover.ground

        // Captions run in real time
        if !captions.isEmpty && openClue == nil {
            captionTime += dt
            if captionTime >= captions[0].readingSeconds {
                captions.removeFirst()
                captionTime = 0
            }
        }
        bogged = max(0, bogged - dt)

        // The story clock: fast while resting, held at the end of a pass until Teo has finished
        // Time spent on tasks last frame is breathed now, with the clock's own advance
        let before = accountedHours
        let wasResting = resting
        if openClue == nil {
            var advance = resting ? Self.restRate * dt : dt * TrailClock.timeScale / 3600
            if let pass = HeronPasses.current(at: progress.hours), progress.passesHeard.contains(pass.orbit),
               captions.contains(where: { $0.speaker == .teo }) {
                // Loss of signal waits for the conversation (in the bivvy too)
                advance = min(advance, max(0, pass.set - 1e-4 - progress.hours))
            }
            if resting {
                progress.hours = min(restUntil, progress.hours + advance)
                if progress.hours >= restUntil { resting = false }
            } else {
                progress.hours += advance
            }
        } else {
            resting = false
        }
        let elapsed = progress.hours - before
        accountedHours = progress.hours

        // Air (not while resting: helmet off in the bivvy) and power
        if elapsed > 0 {
            if !wasResting && !progress.supplies.breathe(hours: elapsed) {
                fail(TrailStory.outOfAir, "Out of air", &events)
                return events
            }
            let speedShare = min(1, abs(rover.speed) / 3.9)
            let horizontal = max(0.3, simd_length(SIMD2(rover.velocity.x, rover.velocity.z)))
            let climb = min(1, max(0, rover.velocity.y / horizontal) * 3)
            progress.supplies.run(hours: elapsed, speedShare: wasResting ? 0 : speedShare, climb: climb, sunElevationDeg: sunElevationDeg)
        }

        // Teo's passes
        if let pass = HeronPasses.current(at: progress.hours), !progress.passesHeard.contains(pass.orbit) {
            progress.passesHeard.insert(pass.orbit)
            resting = false
            let lines = TrailStory.pass(pass.orbit, foundDepotTwo: progress.flags.contains("depotTwo"))
            say(lines, &events)
        }
        if progress.passesHeard.contains(HeronPasses.lastOrbit), !progress.flags.contains("silence"),
           let last = HeronPasses.passes.last, progress.hours >= last.set {
            progress.flags.insert("silence")
            say(TrailStory.silence, &events)
            if isActive("rest") { complete("rest", &events) }
        }
        // Driving on through the night does the rest objective's job too
        if isActive("rest"), let last = HeronPasses.passes.last, progress.hours >= last.set { complete("rest", &events) }

        // Earth sets behind the Porch
        if !progress.flags.contains("earthSet"), progress.flags.contains("stripped"), earthElevationDeg(at: p) < 0 {
            progress.flags.insert("earthSet")
            say(TrailStory.earthSets, &events)
        }

        // Pingers
        hearing = nil
        if let depot = huntedDepot {
            let stake = route.site(depot).position
            if TrailPinger.audible(receiver: p, stake: stake, height: height) {
                hearing = depot
                clickClock += dt * TrailClock.timeScale
                if clickClock >= TrailPinger.clickInterval {
                    clickClock -= TrailPinger.clickInterval
                    events.append(.click)
                }
                let flag = "heard.\(depot.rawValue)"
                if !progress.flags.contains(flag) {
                    progress.flags.insert(flag)
                    clickClock = 0
                    events.append(.click)
                    say(TrailStory.pingerHeard(depot == .depotTwo ? "Depot Two" : "Depot One"), &events)
                    setProgress(depot.rawValue, "Pinger heard: stop and take a bearing", &events)
                }
            } else {
                clickClock = 0
            }
        }

        // The spires come over the horizon at story km 63
        if !progress.flags.contains("spires"), isDone("depotOne"), route.storyKm(at: p) >= 63 {
            progress.flags.insert("spires")
            say(TrailStory.spires, &events)
        }
        // Arrival at the base
        if !progress.flags.contains("arrived"), isDone("depotOne"),
           simd_distance(p, base.gnomon) < 200 || route.storyKm(at: p) >= 78 {
            progress.flags.insert("arrived")
            say(TrailStory.arrival, &events)
            events.append(.checkpoint("base"))
        }

        hollows(rover, &events)

        // Presses
        prompt = promptText(rover)
        if input.bearing { takeBearing(rover, &events) }
        if input.interact { interact(rover, &events) }
        if input.rest { startRest(rover, &events) }

        // The rim of the Well ends the phase
        if isActive("well"), simd_distance(p, base.wellRim) < Self.reach[.wellRim]! {
            complete("well", &events)
            say(TrailStory.rim, &events)
            completed = true
            events.append(.completed)
        }
        return events
    }

    /// Time spent on a task. It never jumps over one of Teo's passes: the work stops when he calls.
    private func spend(hours: Double) {
        let target = progress.hours + hours
        if let pass = HeronPasses.passes.first(where: { !progress.passesHeard.contains($0.orbit) && $0.rise > progress.hours }),
           pass.rise < target {
            progress.hours = pass.rise
        } else {
            progress.hours = target
        }
    }

    /// Closes the clue card on screen.
    public func dismissClue() { openClue = nil }

    /// The player skipped the caption on screen (Tab): keep the phase's copy of the queue in step.
    public func skipCaption() {
        guard !captions.isEmpty else { return }
        captions.removeFirst()
        captionTime = 0
    }

    /// Terrain height at world (x, z).
    public func groundHeight(_ x: Double, _ z: Double) -> Double { height(x, z) }

    /// The buggy was put back on its wheels: it costs time and power.
    public func recovered() -> [TrailEvent] {
        spend(hours: 0.25)
        progress.supplies.battery = max(0, progress.supplies.battery - 2)
        return []
    }

    // MARK: Actions

    private func promptText(_ rover: TrailRover) -> String? {
        let p = rover.ground
        if openClue != nil { return nil }
        if resting { return "Resting in the bivvy…" }
        if isActive("strip"), near(.plover, p) { return "E  Strip the Plover" }
        if let depot = huntedDepot {
            if near(depot, p) { return depot == .depotTwo ? "E  Dig at the stake" : "E  Look at the stones" }
            if hearing == depot { return progress.fixes[depot] == nil ? "B  Take a bearing with the loop" : nil }
        }
        let sites: [(String, TrailSiteID, String)] = [
            ("stakes", .stakes, "E  Count the stakes"), ("petrel", .petrel, "E  Look at the drain valves"),
            ("shelter", .shelter, "E  Open the hatch"), ("kettle", .kettle, "E  Look at the kettle"),
            ("cable", .cablePlate, "E  Lift the plate and listen"),
        ]
        for (id, site, text) in sites where isActive(id) && near(site, p) { return text }
        if isActive("rest") { return "Z  Rest in the bivvy" }
        return nil
    }

    private func near(_ site: TrailSiteID, _ p: SIMD2<Double>) -> Bool {
        simd_distance(p, route.site(site).position) <= Self.reach[site] ?? 10
    }

    private func takeBearing(_ rover: TrailRover, _ events: inout [TrailEvent]) {
        guard let depot = huntedDepot, progress.fixes[depot] == nil else { return }
        guard rover.stopped else { say(TrailStory.bearingMoving, &events); return }
        guard hearing == depot else { say(TrailStory.bearingNoSignal, &events); return }
        let p = rover.ground
        let reading = TrailPinger.loopReading(from: p, to: route.site(depot).position)
        let mine = progress.bearings.filter { $0.target == depot }
        let bearing = TrailBearing(station: p, degrees: reading, target: depot)
        if let first = mine.first {
            guard let fix = TrailPinger.cross(first, bearing) else {
                // The lines cross too shallowly: keep the first bearing and say to drive further
                say(TrailStory.bearingTooClose, &events)
                return
            }
            progress.bearings.append(bearing)
            progress.fixes[depot] = fix
            say(TrailStory.fix(Int(reading)), &events)
            setProgress(depot.rawValue, "Fix plotted: drive to the cross", &events)
        } else {
            progress.bearings.append(bearing)
            say(TrailStory.firstBearing(Int(reading)), &events)
            setProgress(depot.rawValue, "One bearing: drive across the line, take another", &events)
        }
    }

    private func interact(_ rover: TrailRover, _ events: inout [TrailEvent]) {
        let p = rover.ground
        guard openClue == nil, !resting else { return }
        guard rover.stopped else { return }
        if isActive("strip"), near(.plover, p) {
            progress.flags.insert("stripped")
            progress.tanks = 84
            spend(hours: 0.75)
            events.append(.tanks(84))
            complete("strip", &events)
            activate("depotTwo", &events)
            say(TrailStory.stripped, &events)
            events.append(.checkpoint("stripped"))
            return
        }
        if isActive("depotTwo"), near(.depotTwo, p) {
            progress.flags.insert("depotTwo")
            spend(hours: 0.75)
            show(TrailStory.depotTwo, &events)
            complete("depotTwo", &events)
            activate("rest", &events)
            activate("depotOne", &events)
            say(TrailStory.restPrompt, &events)
            events.append(.checkpoint("depotTwo"))
            return
        }
        if isActive("depotOne"), near(.depotOne, p) {
            progress.flags.insert("depotOne")
            spend(hours: 50.0 / 60)
            show(TrailStory.depotOne, &events)
            complete("depotOne", &events)
            activate("stakes", &events)
            activate("petrel", &events)
            events.append(.checkpoint("depotOne"))
            return
        }
        if isActive("stakes"), near(.stakes, p) {
            spend(hours: 0.6)
            show(TrailStory.stakes, &events)
            complete("stakes", &events)
            afterBaseSearch(&events)
            return
        }
        if isActive("petrel"), near(.petrel, p) {
            spend(hours: 0.8)
            show(TrailStory.petrel, &events)
            complete("petrel", &events)
            afterBaseSearch(&events)
            return
        }
        if isActive("shelter"), near(.shelter, p) {
            spend(hours: 1.2)
            show(TrailStory.shelter, &events)
            complete("shelter", &events)
            activate("kettle", &events)
            activate("cable", &events)
            events.append(.checkpoint("shelter"))
            return
        }
        if isActive("kettle"), near(.kettle, p) {
            spend(hours: 0.4)
            show(TrailStory.kettle, &events)
            complete("kettle", &events)
            afterCableAndKettle(&events)
            return
        }
        if isActive("cable"), near(.cablePlate, p) {
            spend(hours: 0.4)
            show(TrailStory.cablePlate, &events)
            complete("cable", &events)
            afterCableAndKettle(&events)
            return
        }
    }

    private func afterBaseSearch(_ events: inout [TrailEvent]) {
        guard isDone("stakes"), isDone("petrel"), objective("shelter")?.state == .pending else { return }
        activate("shelter", &events)
        say(TrailStory.toShelter, &events)
    }

    private func afterCableAndKettle(_ events: inout [TrailEvent]) {
        guard isDone("kettle"), isDone("cable"), objective("well")?.state == .pending else { return }
        activate("well", &events)
        say(TrailStory.followCable, &events)
    }

    private func startRest(_ rover: TrailRover, _ events: inout [TrailEvent]) {
        // The bivvy is for the night at Depot Two (resting breathes no bottle air)
        guard !resting, openClue == nil, rover.stopped, isActive("rest") else { return }
        resting = true
        // Until the next pass, or the end of the last one (the objective is then done)
        restUntil = HeronPasses.next(after: progress.hours)?.rise ?? max(progress.hours, HeronPasses.passes.last?.set ?? 0)
        if !progress.flags.contains("bivvy") {
            progress.flags.insert("bivvy")
            say(TrailStory.bivvy, &events)
        }
    }

    // MARK: The hollow crust by the Petrel

    private func hollows(_ rover: TrailRover, _ events: inout [TrailEvent]) {
        let p = rover.ground
        for (i, h) in base.hollows.enumerated() {
            let d = simd_distance(p, h.center)
            if d < h.radius + 6, lastWarnedHollow < 0 {
                lastWarnedHollow = i
                say(TrailStory.crustWarning, &events)
            }
            guard d < h.radius, !progress.hollowsBroken.contains(i) else { continue }
            if abs(rover.speed) > Self.crustSpeed {
                progress.hollowsBroken.insert(i)
                bogged = 4
                spend(hours: 0.5)
                progress.supplies.battery = max(0, progress.supplies.battery - 4)
                events.append(.crustBroke)
                say(TrailStory.crustBroke, &events)
            }
        }
    }

    /// Faster than this (m/s, about 4 km/h) the crust over a hollow breaks.
    public static let crustSpeed = 1.15

    /// Top speed the phase allows, as a share of the buggy's own: stuck, limping on the reserve, or free.
    public var speedLimit: Double {
        if bogged > 0 || resting || openClue != nil { return 0 }
        return progress.supplies.speedLimit
    }

    // MARK: Bookkeeping

    private func say(_ lines: [TrailLine], _ events: inout [TrailEvent]) {
        if captions.isEmpty { captionTime = 0 }
        captions += lines
        events += lines.map { .say($0) }
    }

    private func show(_ clue: TrailClue, _ events: inout [TrailEvent]) {
        openClue = clue
        events.append(.clue(clue))
        if let note = clue.note {
            progress.notes.append(note)
            events.append(.note(note))
        }
    }

    private func activate(_ id: String, _ events: inout [TrailEvent]) {
        guard let i = progress.objectives.firstIndex(where: { $0.id == id }), progress.objectives[i].state == .pending else { return }
        progress.objectives[i].state = .active
        events.append(.objectives)
    }

    private func complete(_ id: String, _ events: inout [TrailEvent]) {
        guard let i = progress.objectives.firstIndex(where: { $0.id == id }) else { return }
        progress.objectives[i].state = .done
        progress.objectives[i].progress = nil
        events.append(.objectives)
    }

    private func setProgress(_ id: String, _ text: String, _ events: inout [TrailEvent]) {
        guard let i = progress.objectives.firstIndex(where: { $0.id == id }) else { return }
        progress.objectives[i].progress = text
        events.append(.objectives)
    }

    private func fail(_ lines: [TrailLine], _ reason: String, _ events: inout [TrailEvent]) {
        failure = reason
        say(lines, &events)
        events.append(.failed(reason))
    }
}
