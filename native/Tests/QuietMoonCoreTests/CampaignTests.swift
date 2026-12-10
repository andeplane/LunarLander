import XCTest
import simd
@testable import QuietMoonCore

final class CampaignTests: XCTestCase {
    // MARK: CLIMB gauge

    func testGaugeMatchesTheStoryLedger() {
        // Chapter 2: lands with 78; chapter 4: stripping the lander takes the same propellant to 84
        let p78 = ClimbGauge.propellantKg(forTanks: 78, dryKg: PloverSpec.dryKg)
        XCTAssertEqual(ClimbGauge.tanks(propellantKg: p78, dryKg: PloverSpec.dryKg), 78, accuracy: 1e-9)
        let stripped = ClimbGauge.tanks(propellantKg: p78, dryKg: PloverSpec.strippedDryKg)
        XCTAssertEqual(stripped, 84, accuracy: 0.6)
        // One 40 kg transfer pack is worth about four points
        let pack = ClimbGauge.tanks(propellantKg: p78 + PloverSpec.packKg, dryKg: PloverSpec.strippedDryKg) - stripped
        XCTAssertEqual(pack, 4, accuracy: 0.6)
        // 100 is exactly the climb
        let p100 = ClimbGauge.propellantKg(forTanks: 100, dryKg: PloverSpec.dryKg)
        XCTAssertEqual(ClimbGauge.deltaV(propellantKg: p100, dryKg: PloverSpec.dryKg), PloverSpec.climbDeltaV, accuracy: 1e-6)
        XCTAssertEqual(ClimbGauge.text(77.9), "77")
        XCTAssertEqual(ClimbGauge.text(-3), "0")
    }

    func testTanksPerKgIsTheDerivative() {
        let p = 700.0, dry = PloverSpec.dryKg
        let numeric = ClimbGauge.tanks(propellantKg: p + 0.5, dryKg: dry) - ClimbGauge.tanks(propellantKg: p - 0.5, dryKg: dry)
        XCTAssertEqual(ClimbGauge.tanksPerKg(propellantKg: p, dryKg: dry), numeric, accuracy: 1e-6)
    }

    func testFreshStateIsFullTanksBeforeLanding() {
        let state = CampaignState()
        XCTAssertEqual(state.tanks, PloverSpec.fullTanks, accuracy: 1e-6)
        XCTAssertEqual(state.phase, .descent)
        XCTAssertEqual(CampaignState.clockText(state.clockHours), "L−3:00")
        XCTAssertEqual(CampaignState.clockText(9.5), "L+9:30")
        var s = state
        s.setTanks(78)
        XCTAssertEqual(s.tanks, 78, accuracy: 1e-9)
    }

    // MARK: Objectives

    func testObjectivesAdvanceInOrder() {
        var list = ObjectiveList([Objective(id: "a", title: "A", state: .active), Objective(id: "b", title: "B"),
                                  Objective(id: "c", title: "C")])
        XCTAssertEqual(list.current?.id, "a")
        list.setProgress("a", "12 m")
        XCTAssertEqual(list["a"]?.progress, "12 m")
        list.complete("a")
        XCTAssertEqual(list["a"]?.state, .done)
        XCTAssertNil(list["a"]?.progress)
        XCTAssertEqual(list.current?.id, "b")
        list.complete("b")
        list.complete("c")
        XCTAssertTrue(list.allDone)
        XCTAssertNil(list.current)
        list.resume(at: "b")
        XCTAssertEqual(list.items.map(\.state), [.done, .active, .pending])
    }

    // MARK: Captions

    func testCaptionsShowOneAtATimeWithAGap() {
        var queue = CaptionQueue()
        queue.enqueue(StoryLine(.teo, "Hooks.", duration: 1))
        queue.enqueue(StoryLine(.kaia, "Go.", duration: 1))
        XCTAssertEqual(queue.advance(0.1)?.text, "Hooks.")
        XCTAssertNil(queue.advance(0.5))
        XCTAssertNil(queue.advance(0.6))        // over: now the gap
        XCTAssertNil(queue.showing)
        XCTAssertEqual(queue.advance(0.4)?.text, "Go.")
        queue.skip()
        XCTAssertNil(queue.advance(0.01))
        _ = queue.advance(1)
        XCTAssertTrue(queue.isIdle)
    }

    func testLongerLinesStayLonger() {
        XCTAssertEqual(StoryLine(.teo, "Go.").displaySeconds, 3)
        let long = StoryLine(.teo, String(repeating: "word ", count: 30))
        XCTAssertGreaterThan(long.displaySeconds, 10)
    }

    // MARK: Director and saving

    func testDirectorLogsLinesAndSavesAtCheckpoints() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "campaign-tests-\(UUID().uuidString)"))
        let store = CampaignStore(defaults: defaults)
        XCTAssertNil(store.load())
        let director = CampaignDirector(state: CampaignState(), store: store)
        director.begin(.descent)
        director.say(.teo, "Eleven.", duration: 1)
        director.setClock(hours: -2)
        let shown = director.tick(dt: 0.1)
        XCTAssertEqual(shown?.text, "Eleven.")
        XCTAssertEqual(director.state.log.last?.clock ?? 0, -2, accuracy: 0.01)
        director.update { $0.set("readCairnNote"); $0.places["mirror"] = CampaignPlace(x: 1, z: 2) }
        director.checkpoint("porch")
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.checkpoint, "porch")
        director.update { $0.setTanks(50) }
        XCTAssertEqual(director.checkpointState, loaded)
        XCTAssertTrue(loaded.has("readCairnNote"))
        XCTAssertEqual(loaded.places["mirror"], CampaignPlace(x: 1, z: 2))
        XCTAssertEqual(loaded.log.first?.speaker, .teo)

        director.completePhase()
        XCTAssertTrue(director.phaseComplete)
        let next = try XCTUnwrap(store.load())
        XCTAssertEqual(next.phase, .trail)
        XCTAssertNil(next.checkpoint)
        XCTAssertEqual(next.completed, [.descent])
        // The last phase leaves the state on it, finished and without a checkpoint
        director.update { $0.phase = .home; $0.checkpoint = "launch" }
        director.begin(.home)
        director.completePhase()
        let end = try XCTUnwrap(store.load())
        XCTAssertEqual(end.phase, .home)
        XCTAssertNil(end.checkpoint)
        XCTAssertTrue(end.finished)
        director.reset()
        XCTAssertNil(store.load())
    }

    func testTanksReadoutLevels() {
        let director = CampaignDirector()
        director.update { $0.setTanks(104) }
        director.showTanks()
        XCTAssertEqual(director.readouts.first?.level, .normal)
        director.update { $0.setTanks(92) }
        director.showTanks()
        XCTAssertEqual(director.readouts.count, 1)
        XCTAssertEqual(director.readouts.first?.level, .caution)
        director.update { $0.setTanks(78) }
        director.showTanks()
        XCTAssertEqual(director.readouts.first?.value, "78")
        XCTAssertEqual(director.readouts.first?.level, .warning)
    }

    // MARK: On foot

    func testWalkerWalksAtWalkingSpeedOnFlatGround() {
        var walker = OnFootWalker(position: [0, 0, 0], yaw: 0)
        for _ in 0..<600 { walker.step(input: OnFootInput(forward: 1), dt: 1.0 / 120, groundHeight: { _, _ in 0 }) }
        XCTAssertEqual(walker.horizontalSpeed, OnFootWalker.walkSpeed, accuracy: 0.05)
        XCTAssertLessThan(walker.position.z, -5)         // forward is -Z at yaw 0
        XCTAssertEqual(walker.position.x, 0, accuracy: 1e-9)
        XCTAssertTrue(walker.grounded)
        XCTAssertEqual(walker.eye.y, OnFootWalker.eyeHeight, accuracy: 0.05)
    }

    func testWalkerFollowsSlopesAndStopsAtWalls() {
        var walker = OnFootWalker(position: [0, 0, 0], yaw: 0)
        let ramp: (Double, Double) -> Double = { _, z in max(0, -z) * 0.2 }
        for _ in 0..<1200 { walker.step(input: OnFootInput(forward: 1), dt: 1.0 / 120, groundHeight: ramp) }
        XCTAssertEqual(walker.position.y, ramp(walker.position.x, walker.position.z), accuracy: 0.05)
        var blockedWalker = OnFootWalker(position: [0, 0, 0], yaw: 0)
        for _ in 0..<600 {
            blockedWalker.step(input: OnFootInput(forward: 1), dt: 1.0 / 120, groundHeight: { _, _ in 0 }, blocked: { _, z in z < -2 })
        }
        XCTAssertGreaterThan(blockedWalker.position.z, -2.01)
    }

    func testWalkerHopsAndLandsInLunarGravity() {
        var walker = OnFootWalker(position: [0, 0, 0], yaw: 0)
        walker.step(input: OnFootInput(jump: true), dt: 1.0 / 120, groundHeight: { _, _ in 0 })
        XCTAssertFalse(walker.grounded)
        var air = 0.0
        while !walker.grounded && air < 5 {
            walker.step(input: OnFootInput(), dt: 1.0 / 120, groundHeight: { _, _ in 0 })
            air += 1.0 / 120
        }
        // v = 1.6 m/s up at 1.62 m/s²: about two seconds in the air
        XCTAssertEqual(air, 2 * OnFootWalker.jumpSpeed / OnFootWalker.gravity, accuracy: 0.05)
    }
}

final class DescentPlanTests: XCTestCase {
    func testOrbitPropellantRunsFromFullToTheHandoff() {
        let full = DescentPlan.ploverPropellant(orbitFuelKg: OrbitConstants.fuelCapacity)
        XCTAssertEqual(ClimbGauge.tanks(propellantKg: full, dryKg: PloverSpec.dryKg), PloverSpec.fullTanks, accuracy: 1e-6)
        let handoff = DescentPlan.ploverPropellant(orbitFuelKg: DescentPlan.orbitFuelAtHandoff)
        XCTAssertEqual(ClimbGauge.tanks(propellantKg: handoff, dryKg: PloverSpec.dryKg), DescentPlan.tanksAtHandoff, accuracy: 1e-6)
    }

    func testHandLandingTankSpansTheHandoffToTheDryReading() {
        let handoff = ClimbGauge.propellantKg(forTanks: DescentPlan.tanksAtHandoff, dryKg: PloverSpec.dryKg)
        let fuel = DescentPlan.landerFuel(ploverPropellantKg: handoff, atHandoffKg: handoff)
        XCTAssertEqual(fuel, DescentPlan.landingTankKg, accuracy: 1e-6)
        let back = DescentPlan.ploverPropellant(landerFuelKg: fuel, atHandoffKg: handoff)
        XCTAssertEqual(back, handoff, accuracy: 1e-6)
        let dry = DescentPlan.ploverPropellant(landerFuelKg: 0, atHandoffKg: handoff)
        XCTAssertEqual(ClimbGauge.tanks(propellantKg: dry, dryKg: PloverSpec.dryKg), DescentPlan.tanksWhenDry, accuracy: 1e-6)
        // The story's 78 sits inside the hand landing's range
        let p78 = ClimbGauge.propellantKg(forTanks: 78, dryKg: PloverSpec.dryKg)
        XCTAssertGreaterThan(DescentPlan.landerFuel(ploverPropellantKg: p78, atHandoffKg: handoff), 0)
        // A handoff below plan still starts with a full tank and no jump in the reading
        let low = ClimbGauge.propellantKg(forTanks: 100, dryKg: PloverSpec.dryKg)
        let lowFuel = DescentPlan.landerFuel(ploverPropellantKg: low, atHandoffKg: low)
        XCTAssertEqual(lowFuel, DescentPlan.landingTankKg, accuracy: 1e-6)
        XCTAssertEqual(DescentPlan.ploverPropellant(landerFuelKg: lowFuel, atHandoffKg: low), low, accuracy: 1e-6)
    }

    func testHoverCostsAQuarterPointASecond() {
        let handoff = ClimbGauge.propellantKg(forTanks: DescentPlan.tanksAtHandoff, dryKg: PloverSpec.dryKg)
        let cost = DescentPlan.hoverCostPerSecond(landerMassKg: LanderConfig.dryMass + LanderConfig.fuelMass * 0.6,
                                                  atHandoffKg: handoff, ploverPropellantKg: handoff * 0.9)
        XCTAssertGreaterThan(cost, 0.15)
        XCTAssertLessThan(cost, 0.4)
    }

    func testNumbersReadAloud() {
        XCTAssertEqual(DescentPlan.words(78), "seventy-eight")
        XCTAssertEqual(DescentPlan.words(90), "ninety")
        XCTAssertEqual(DescentPlan.words(13), "thirteen")
        XCTAssertEqual(DescentPlan.words(104), "one hundred and four")
        XCTAssertEqual(DescentPlan.digits(78), "seven eight")
    }

    func testPorchIsDeterministicAndLaidOutWestOfTheLanding() {
        let sampler = TerrainHeightSampler()
        let a = PorchSite.find(sampler: sampler)
        let b = PorchSite.find(sampler: sampler)
        XCTAssertEqual(a.mirror, b.mirror)
        XCTAssertLessThan(a.mirror.x, a.landing.x)
        let gap = simd_length(SIMD2(a.mirror.x - a.landing.x, a.mirror.z - a.landing.z))
        XCTAssertEqual(gap, PorchSite.mirrorDistance, accuracy: 1)
        XCTAssertEqual(a.mirror.y, sampler.height(a.mirror.x, a.mirror.z), accuracy: 1e-9)
        XCTAssertEqual(a.spawn.y - sampler.height(a.spawn.x, a.spawn.z), DescentPlan.lidarFailureAltitude, accuracy: 1e-6)
        let prints = a.bootprints(count: 50, sampler: sampler)
        XCTAssertEqual(prints.count, 50)
        XCTAssertLessThan(prints.last!.position.x, prints.first!.position.x - 30)   // walking west
        XCTAssertEqual(a.distanceAlongTrail(prints[25].position), 20, accuracy: 1)
        // The trail is found anywhere beside the prints, not only at their first one
        for print in prints { XCTAssertTrue(a.isOnTrail(print.position)) }
        let dir = a.trailDirection, side = SIMD3(-dir.z, 0, dir.x)
        XCTAssertTrue(a.isOnTrail(a.trailStart + dir * 2 + side * 2.5))
        XCTAssertFalse(a.isOnTrail(a.trailStart + dir * 2 + side * 4))
        XCTAssertFalse(a.isOnTrail(a.trailStart - dir * 3))
    }
}
