// The Long Quiet, phase 4 (getting home): orbital mechanics of the low road,
// Heron's catch, the story clock and the mirror signal.
//
// The low-road tests print a summary line ("LOWROAD ...") with the simulated
// numbers that the story states by hand (engine stop speed and height, minutes
// to impact, catch Δv, minutes to hard dock).

import XCTest
import simd
import QuietMoonAssets
@testable import QuietMoonCore

final class GettingHomeTests: XCTestCase {
    static let geology: OrbitGeology = {
        let url = QuietMoonAssets.url("geology-atlas.bin")!
        return OrbitGeology(atlas: try! Data(contentsOf: url))!
    }()

    /// Stripped Plover (970 kg with pilot and cores) and propellant for a CLIMB reading.
    static func config(tanks: Double, tune: (inout LowRoadConfig) -> Void = { _ in }) -> LowRoadConfig {
        let dry = 970.0
        let ve = 311 * 9.80665
        let propellant = dry * (exp(tanks / 100 * 1_830 / ve) - 1)
        var config = LowRoadConfig(ploverDryMass: dry, ploverPropellant: propellant)
        tune(&config)
        return config
    }

    struct Flight {
        var road: LowRoad
        var events: [LowRoadEvent]
    }

    /// Fly the whole low road headless. `lag` delays the pilot behind the cue (seconds);
    /// `bias` holds the nose that many degrees off the cue.
    static func fly(tanks: Double, autopilot: Bool = true, lag: Double = 0, bias: Double = 0,
                    igniteAt: Double? = nil, warp: Double = 32,
                    tune: (inout LowRoadConfig) -> Void = { _ in }) -> Flight {
        let road = LowRoad(geology: geology, config: config(tanks: tanks, tune: tune))
        road.autopilot = autopilot && lag == 0 && bias == 0
        var events: [LowRoadEvent] = []
        var cueHistory: [(Double, Double)] = []
        let ignition = igniteAt ?? road.markTime
        var guardSteps = 0
        while ![.home, .impacted, .crashed, .goneRound].contains(road.phase) && guardSteps < 400_000 {
            guardSteps += 1
            if road.phase == .countdown && road.time >= ignition { road.ignite() }
            if road.phase == .burning && !road.autopilot, let cue = road.cuePitch {
                cueHistory.append((road.time, cue))
                let wanted = road.time - lag
                let delayed = cueHistory.last { $0.0 <= wanted }?.1 ?? 0
                // A hand on the stick slews at most 8°/s.
                let target = delayed + (road.time - (road.ignitionTime ?? 0) > road.config.target.rise ? bias : 0)
                let step = max(-8 * 0.05, min(8 * 0.05, target - road.pitchCommand))
                road.pitchCommand += step
            }
            events += road.step(seconds: 0.05, warp: warp)
        }
        return Flight(road: road, events: events)
    }

    static func summary(_ label: String, _ f: Flight) -> String {
        var stop = "", arc = "none", plan = "none", dock = "none"
        for e in f.events {
            switch e {
            case .engineStop(let v, let h): stop = String(format: "%.1f m/s at %.2f km", v, h / 1000)
            case .arc(let m): arc = m.map { String(format: "%.1f min", $0) } ?? "no impact"
            case .catchPlanned(let dv, let behind, let m):
                plan = String(format: "dv %.1f m/s, %.1f km behind, dock in %.1f min", dv, behind / 1000, m)
            case .cannotCatch: plan = "cannot catch"
            case .hardDock(let m): dock = String(format: "%.1f min", m)
            default: break
            }
        }
        let low = f.road.lowestClearance.isFinite ? String(format: "%.0f m", f.road.lowestClearance) : "-"
        return "LOWROAD \(label): stop \(stop); arc \(arc); plan \(plan); hard dock \(dock); lowest \(low); end \(f.road.phase)"
    }

    // MARK: Two-body

    func testKeplerRoundTripAndPeriod() {
        let r = OrbitConstants.moonRadius + 100_000
        let v = (TwoBody.mu / r).squareRoot()
        let s = TwoBody.State(position: SIMD3(r, 0, 0), velocity: SIMD3(0, 0, v))
        let period = TwoBody.period(s)!
        XCTAssertEqual(period / 60, 117.8, accuracy: 0.1, "Heron's 118-minute orbit at 100 km")
        let back = TwoBody.propagate(s, by: period)
        XCTAssertLessThan(simd_distance(back.position, s.position), 0.5)
        let e = TwoBody.State(position: SIMD3(r, 0, 0), velocity: SIMD3(0, 3, v * 0.97))
        let there = TwoBody.propagate(e, by: 2_345)
        let again = TwoBody.propagate(there, by: -2_345)
        XCTAssertLessThan(simd_distance(again.position, e.position), 0.01)
        XCTAssertLessThan(simd_distance(again.velocity, e.velocity), 1e-5)
    }

    func testLambertRecoversKnownCoast() {
        let r = OrbitConstants.moonRadius + 17_000
        let s = TwoBody.State(position: SIMD3(r, 0, 0), velocity: SIMD3(0, 12, 1_690))
        for dt in [600.0, 1_800, 2_600] {
            let end = TwoBody.propagate(s, by: dt)
            let normal = simd_normalize(simd_cross(s.position, s.velocity))
            let arc = TwoBody.lambert(from: s.position, to: end.position, time: dt, normal: normal)!
            XCTAssertLessThan(simd_distance(arc.departure, s.velocity), 1e-3, "dt \(dt)")
            XCTAssertLessThan(simd_distance(arc.arrival, end.velocity), 1e-3, "dt \(dt)")
        }
    }

    // MARK: Site and guidance

    func testPorchSite() {
        let site = LowRoadSite.porch(geology: Self.geology)
        XCTAssertGreaterThan(site.elevation, 1_400)
        XCTAssertLessThan(site.elevation, 2_100)
        XCTAssertEqual(simd_length(site.north), 1, accuracy: 1e-12)
        // "Nothing in front of you higher than three."
        var highest = -1e9
        for km in stride(from: 20.0, through: 180, by: 1) {
            highest = max(highest, Self.geology.height(site.direction(downrange: km * 1000)))
        }
        XCTAssertLessThan(highest, 3_000)
    }

    func testNominalBurnoutMatchesJonahsSheet() {
        let config = Self.config(tanks: 96)
        let site = LowRoadSite.porch(geology: Self.geology)
        let nominal = LowRoad.nominalBurnout(site: site, config: config,
                                             guidance: AscentGuidance(engine: config.engine, target: config.target))
        let height = nominal.burnout.radius - OrbitConstants.moonRadius
        print(String(format: "LOWROAD nominal 96: %.1f m/s at %.2f km after %.0f s, %.0f km downrange",
                     nominal.burnout.horizontalSpeed, height / 1000, nominal.duration,
                     nominal.angle * OrbitConstants.moonRadius / 1000))
        XCTAssertEqual(height, 16_100, accuracy: 100)
        XCTAssertEqual(nominal.burnout.radialSpeed, 0, accuracy: 1)
        // "Sixteen sixty-eight": a few m/s short of a circular orbit at that height.
        XCTAssertEqual(nominal.burnout.horizontalSpeed, 1_668, accuracy: 6)
    }

    // MARK: The low road

    func testAutopilotLowRoadOn96IsCaught() {
        let f = Self.fly(tanks: 96)
        print(Self.summary("auto 96", f))
        XCTAssertEqual(f.road.phase, .home)
        guard let stop = f.road.cutoffTime, let impact = f.road.impactTime, let plan = f.road.plan else {
            return XCTFail("no engine stop / impact / plan")
        }
        XCTAssertGreaterThan((impact - stop) / 60, 32, "the arc should leave Heron time")
        XCTAssertLessThan((impact - stop) / 60, 50)
        XCTAssertGreaterThan(f.road.lowestClearance, 300, "the climb-out clears the ground")
        XCTAssertLessThan(plan.deltaV, f.road.config.catchBudget)
        XCTAssertGreaterThan(f.road.lowestClearance, 0)
        XCTAssertTrue(f.events.contains(.safe))
    }

    /// Not a check: prints how the arc responds to the ascent tuning and to hand flying.
    func testTuningSweep() {
        for thrust in [9_500.0, 11_000] {
            for (rise, ramp) in [(6.0, 5.0), (6.0, 0.01), (4.0, 0.01), (4.0, 2.0)] {
                let f = Self.fly(tanks: 96) { c in
                    c.ploverThrust = thrust
                    c.target.rise = rise
                    c.target.pitchOverRamp = ramp
                }
                print(Self.summary(String(format: "sweep thrust %.0f rise %.0f ramp %.0f", thrust, rise, ramp), f))
            }
        }
        for (lag, bias) in [(1.0, 0.0), (2.0, 0.0), (0.0, 1.0), (0.0, -1.0), (2.0, 2.0), (2.0, -2.0)] {
            let f = Self.fly(tanks: 96, lag: lag, bias: bias)
            print(Self.summary(String(format: "hand lag %.0f bias %+.0f", lag, bias), f))
        }
    }

    func testLateHandFlyingShortensTheArc() {
        let good = Self.fly(tanks: 96)
        let late = Self.fly(tanks: 96, lag: 4, bias: -3)
        print(Self.summary("hand 96 lag 4 s, 3° high", late))
        guard let g = good.road.impactTime.map({ $0 - good.road.cutoffTime! }),
              let l = late.road.impactTime.map({ $0 - late.road.cutoffTime! }) else {
            return XCTFail("both flights should come down")
        }
        XCTAssertLessThan(l, g, "flying late over the top costs arc")
    }

    func testNinetyFiveGivesAShortArc() {
        let f = Self.fly(tanks: 95)
        print(Self.summary("auto 95", f))
        // Jonah's pencil says 95 is enough. By the simulation a perfect climb on 95 comes
        // down in well under twenty minutes; whether Heron gets there is down to its budget.
        guard let stop = f.road.cutoffTime, let impact = f.road.impactTime else { return XCTFail("no impact on 95") }
        XCTAssertLessThan((impact - stop) / 60, 20)
    }

    func testDecentHandFlyingIsCaught() {
        let f = Self.fly(tanks: 96, lag: 1.5, bias: 1)
        print(Self.summary("hand 96 lag 1.5 s, 1° flat", f))
        XCTAssertEqual(f.road.phase, .home)
    }

    func testFullLoadMakesOrbit() {
        let f = Self.fly(tanks: 108)
        print(Self.summary("auto 108", f))
        XCTAssertTrue(f.events.contains(.madeOrbit))
        XCTAssertNil(f.road.impactTime)
        XCTAssertEqual(f.road.phase, .home)
    }

    func testNoFlameMeansGoRound() {
        let f = Self.fly(tanks: 96, igniteAt: 1_000)
        XCTAssertEqual(f.road.phase, .goneRound)
        XCTAssertTrue(f.events.contains(.mark))
    }

    func testPitchingIntoTheGroundCrashes() {
        let f = Self.fly(tanks: 96, lag: 0, bias: 40)
        XCTAssertTrue(f.road.phase == .crashed || f.road.phase == .impacted, "\(f.road.phase)")
    }

    // MARK: Clock and drive

    func testClockMatchesTheBible() {
        XCTAssertEqual(HomeClock.porchSun(hours: 107), 0.5, accuracy: 1e-9)
        XCTAssertEqual(HomeClock.porchSun(hours: 108.8), 0, accuracy: 1e-9)
        XCTAssertLessThan(HomeClock.porchSun(hours: 110), 0)
        XCTAssertEqual(HomeClock.baseSun(hours: 102.2), 0, accuracy: 1e-9)
        let three = HomeClock.plan(keeping: 3, tanksNow: 84)
        XCTAssertEqual(three.arrival, 106.93, accuracy: 0.02)
        XCTAssertEqual(three.tanks, 96)
        XCTAssertTrue(three.makesWindow)
        XCTAssertFalse(three.normalClimb)
        let six = HomeClock.plan(keeping: 6, tanksNow: 84)
        XCTAssertEqual(six.arrival, 107.47, accuracy: 0.02)
        XCTAssertEqual(six.tanks, 108)
        XCTAssertFalse(six.makesWindow, "ready a hundred minutes after the window")
        XCTAssertEqual(six.fuelled, 109.67, accuracy: 0.02)
        let four = HomeClock.plan(keeping: 4, tanksNow: 84)
        XCTAssertEqual(four.tanks, 100)
        XCTAssertFalse(four.makesWindow, "ready half an hour after it")
        XCTAssertEqual(HomeClock.statusLine(hours: 107, tanks: 96, lowRoad: true), "L+107 h · Sun 0.5° · Tanks 96 · Low road at L+110 h")
        XCTAssertEqual(HomeClock.statusLine(hours: 101, tanks: 84), "L+101 h · Sun 1.0° · Tanks 84 · Window in 7 h")
    }

    func testDriveWestEvents() {
        var drive = DriveWest()
        var events: [DriveEvent] = []
        var km = 0.0
        while km < 80 {
            km += 0.25
            events += drive.update(storyKm: km)
            if drive.awaitingChoice { events += drive.choose(keeping: 3) }
        }
        XCTAssertTrue(events.contains(.heronPass(orbit: 64)))
        XCTAssertTrue(events.contains(.heronPass(orbit: 65)))
        XCTAssertTrue(events.contains(.heronPass(orbit: 66)))
        XCTAssertEqual(events.filter { $0 == .choice }.count, 1)
        XCTAssertTrue(events.contains(.dropped(packs: 3)))
        XCTAssertTrue(events.contains(.recording))
        XCTAssertTrue(events.contains(.rollover))
        XCTAssertTrue(events.contains(.arrived))
        XCTAssertTrue(drive.transmitterLost)
        XCTAssertEqual(drive.hours, 106.93, accuracy: 0.02)
        XCTAssertEqual(drive.climb, 96)
        // Teo's 64 comes about kilometre 21.
        XCTAssertEqual(DriveWest.hours(atKm: 21, packsAfterChoice: 6), 102.1, accuracy: 0.1)
    }

    func testDriveStopsAtTheChoice() {
        var drive = DriveWest()
        _ = drive.update(storyKm: 50)
        XCTAssertEqual(drive.km, HomeClock.choiceKm)
        XCTAssertTrue(drive.awaitingChoice)
    }

    // MARK: Mirror

    func testMirrorThreeFlashes() {
        let sun = simd_normalize(SIMD3<Double>(-1, 0, 0.009))     // level in the west
        let heron = simd_normalize(SIMD3<Double>(-1, 0.05, 0.12)) // a hand above it
        var mirror = MirrorSignal(normal: SIMD3(0, 0, 1))
        XCTAssertEqual(MirrorSignal(normal: MirrorSignal.aim(sun: sun, target: heron)).miss(sun: sun, target: heron), 0, accuracy: 1e-6)
        let aim = MirrorSignal.aim(sun: sun, target: heron)
        let away = simd_normalize(aim + SIMD3(0, 0, 0.3))
        var count = 0
        for _ in 0..<3 {
            mirror.normal = aim
            for _ in 0..<10 { if mirror.update(sun: sun, target: heron, dt: 0.05) { count += 1 } }
            mirror.normal = away
            for _ in 0..<10 { _ = mirror.update(sun: sun, target: heron, dt: 0.05) }
        }
        XCTAssertEqual(count, 3)
        XCTAssertTrue(mirror.done)
        // Holding it on target does not count twice.
        var held = MirrorSignal(normal: aim)
        for _ in 0..<100 { _ = held.update(sun: sun, target: heron, dt: 0.05) }
        XCTAssertEqual(held.flashes, 1)
    }

    func testHeronPassCrossesTheSky() {
        let pass = HeronPass()
        XCTAssertGreaterThan(pass.elevation(at: 0), 80)
        let set = pass.setTime
        XCTAssertGreaterThan(set / 60, 4)
        XCTAssertLessThan(set / 60, 8)
        XCTAssertLessThan(pass.direction(at: set * 0.9).x, 0, "sets in the west")
    }

    func testDefaultVehicleIsTheLunarModule() {
        let flight = OrbitFlight(geology: Self.geology)
        XCTAssertEqual(flight.vehicle, .lunarModule)
        XCTAssertEqual(OrbitVehicle.lunarModule.deltaV(fuel: 8_300, rcsFuel: 287),
                       OrbitFlight.deltaV(fuel: 8_300, rcsFuel: 287), accuracy: 1e-9)
    }

    func testFewerPacksFromTheWell() {
        // Four packs: the choice is keep four (CLIMB 100, after the window) or drop to three
        var drive = DriveWest(tanksAtPorch: 84, loaded: 4)
        XCTAssertFalse(drive.choiceMade)
        _ = drive.update(storyKm: 40)
        XCTAssertTrue(drive.awaitingChoice)
        XCTAssertEqual(drive.plan(keeping: 4).tanks, 100)
        XCTAssertTrue(drive.plan(keeping: 3).makesWindow)
        XCTAssertEqual(drive.choose(keeping: 3), [.dropped(packs: 1)])
        // Three or fewer: nothing to choose
        var three = DriveWest(tanksAtPorch: 84, loaded: 3)
        XCTAssertTrue(three.choiceMade)
        XCTAssertFalse(three.update(storyKm: 80).contains(.choice))
    }

    func testSpokenNumbers() {
        XCTAssertEqual(GettingHomeScript.spoken(6), "six")
        XCTAssertEqual(GettingHomeScript.spoken(96), "ninety-six")
        XCTAssertEqual(GettingHomeScript.spoken(108), "a hundred and eight")
        XCTAssertEqual(GettingHomeScript.spokenSpeed(11.5), "eleven and a half")
        XCTAssertEqual("six packs".sentenceCased, "Six packs")
    }

    func testNoIgnitionBeforeTheMark() {
        let road = LowRoad(geology: Self.geology, config: Self.config(tanks: 96))
        road.ignite()
        XCTAssertEqual(road.phase, .countdown, "Space at T-30 is ignored")
        _ = road.step(seconds: road.markTime - 0.5)
        road.ignite()
        XCTAssertEqual(road.phase, .burning)
    }

    func testDriveLinesFollowTheLoad() {
        let three = GettingHomeScript.drive(.heronPass(orbit: 66), plan: HomeClock.plan(keeping: 3, tanksNow: 84), loaded: 3, km: 70)
        XCTAssertTrue(three.contains { $0.text.contains("Three packs came out of the Well") })
        let one = GettingHomeScript.drive(.dropped(packs: 1), plan: nil)
        XCTAssertEqual(one.first?.text.hasPrefix("One pack stands"), true)
    }

    func testGaugeReadsWholePointsAfterTheRocketEquation() {
        var state = CampaignState()
        state.ploverDryKg = PloverSpec.strippedDryKg
        state.setTanks(84)
        XCTAssertEqual(ClimbGauge.reading(state.tanks), 84)
        XCTAssertEqual(ClimbGauge.text(state.tanks), "84")
        state.ploverPropellantKg += 3 * PloverSpec.packKg
        XCTAssertEqual(ClimbGauge.reading(state.tanks), 96)
    }
}
