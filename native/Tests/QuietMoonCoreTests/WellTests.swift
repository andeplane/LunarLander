// The Well (The Long Quiet, phase 3): pit geometry, where the light stops, the hoist's swing
// risk, and the whole phase played by its autopilot.

import XCTest
import simd
@testable import QuietMoonCore

final class WellSiteTests: XCTestCase {
    private let flat: (Double, Double) -> Double = { _, _ in 0 }
    private var site: WellSite { WellSite.beside(cablePoint: [0, 0], ground: flat) }

    func testDimensionsMatchTheBible() {
        // 100 m across at the mouth (within the outline's wobble), 105 m deep
        let across = WellSite.mouthRadius * (WellSite.outlineScale(0) + WellSite.outlineScale(.pi))
        XCTAssertEqual(across, 100, accuracy: 6)
        XCTAssertEqual(WellSite.profileScale(depth: 10), 1, accuracy: 1e-12)
        XCTAssertEqual(WellSite.profileScale(depth: 100), WellSite.bellScale, accuracy: 1e-12)
        // The cable point sits on the west lip
        XCTAssertEqual(site.distanceFromLip(0, 0), 0, accuracy: 1e-9)
        for a in stride(from: 0.0, to: 2 * .pi, by: 0.1) {
            XCTAssertGreaterThan(WellSite.outlineScale(a), 0.9)
            XCTAssertLessThan(WellSite.outlineScale(a), 1.1)
        }
    }

    func testTheLineLandsOnTheRubbleAboutNinetyMetresDown() {
        let s = site
        let depth = s.rimY - s.lineFoot.y
        XCTAssertGreaterThan(depth, 86)
        XCTAssertLessThan(depth, 98)
        // The floor away from the cone is the full depth, give or take its undulation
        let far = s.floorPoint(bearing: -2.4, radius: 55)
        XCTAssertEqual(s.rimY - far.y, WellSite.depth, accuracy: 1.5)
    }

    func testTheCrewsThingsAreOnTheFloorAndWithinReach() {
        let s = site
        for p in [s.camp, s.listeningPost, s.cache, s.graves, s.tallyWall, s.sparePeg, s.alcove, s.cableFoot] {
            let a = s.bearing(p.x, p.z)
            XCTAssertLessThan(s.radius(p.x, p.z), s.floorReach(bearing: a, clearance: 0), "\(p)")
            XCTAssertEqual(p.y, s.floorY(p.x, p.z), accuracy: 1e-9)
        }
        // Five packs carried one at a time: the cache is a short walk from the hoist
        XCTAssertLessThan(simd_distance(s.cache, s.hoistFoot), 30)
        // The slots are distinct and in a row
        XCTAssertGreaterThan(simd_distance(s.cacheSlot(0), s.cacheSlot(1)), 0.5)
    }

    func testTheLightBandOnTheEastWallFollowsTheBook() {
        let s = site
        // The wall that faces the Sun, across the pit from it (east-south-east)
        let wall = 0.3
        // Ch8, Sun 14°: "lit for its top twenty-five metres"
        let d14 = s.lightLineDepth(bearing: wall, sun: WellPhase.sunDirection(clock: 66))!
        XCTAssertEqual(d14, 25, accuracy: 3)
        // Ch10, Sun 8°: "fourteen metres deep"; ch12, Sun 2°: "three metres deep"
        XCTAssertEqual(s.lightLineDepth(bearing: wall, sun: WellPhase.sunDirection(clock: 82))!, 14, accuracy: 2.5)
        XCTAssertEqual(s.lightLineDepth(bearing: wall, sun: WellPhase.sunDirection(clock: 96))!, 3, accuracy: 1.5)
        // The west wall is black from the brim, the north wall never sees the Sun, nor does the floor
        XCTAssertNil(s.lightLineDepth(bearing: .pi, sun: WellPhase.sunDirection(clock: 66)))
        XCTAssertFalse(s.sunlit(s.point(bearing: -.pi / 2, radius: 49, y: s.rimY - 5), sun: WellPhase.sunDirection(clock: 66)))
        XCTAssertFalse(s.sunlit(s.lineFoot + SIMD3(0, 0.5, 0), sun: WellPhase.sunDirection(clock: 66)))
        // Above the rim everything is lit
        XCTAssertTrue(s.sunlit(s.lipPoint + SIMD3(3, 1, 0), sun: WellPhase.sunDirection(clock: 66)))
    }

    func testTheColdWallIsColdest() {
        let s = site
        XCTAssertEqual(s.floorTemperature(s.lineFoot.x, s.lineFoot.z), 17, accuracy: 0.5)
        XCTAssertEqual(s.floorTemperature(s.alcove.x, s.alcove.z), 9, accuracy: 0.5)
        let between = s.alcove + (s.lineFoot - s.alcove) * 0.15
        let t = s.floorTemperature(between.x, between.z)
        XCTAssertTrue(t > 9.5 && t < 16, "\(t)")
    }

    func testSunGoesDownOverThePhase() {
        XCTAssertEqual(WellPhase.sunElevationDeg(clock: 66), 14, accuracy: 1e-9)
        XCTAssertEqual(WellPhase.sunElevationDeg(clock: 90), 5, accuracy: 1e-9)
        XCTAssertEqual(WellPhase.sunElevationDeg(clock: 68), 13, accuracy: 1e-9)
        let sun = WellPhase.sunDirection(clock: 66)
        XCTAssertEqual(simd_length(sun), 1, accuracy: 1e-12)
        XCTAssertLessThan(sun.x, 0)   // west
        XCTAssertLessThan(sun.z, 0)   // a little north
    }
}

final class WellRimTests: XCTestCase {
    func testRimGroundBelowTheMeanHeightIsStillRim() {
        let site = WellSite(center: [0, 0], rimY: 0)
        let sun = WellPhase.sunDirection(clock: 66)
        // East of the mouth, a metre under the mean rim height: open ground in the Sun
        let p = SIMD3<Double>(WellSite.mouthRadius * WellSite.outlineScale(0) + 12, -1, 0)
        XCTAssertTrue(site.sunlit(p, sun: sun))
        XCTAssertFalse(site.isFloor(y: -3.5))
        XCTAssertTrue(site.isFloor(y: -100))
    }
}

final class WellHoistTests: XCTestCase {
    /// Hauls five packs at one setting without stopping; returns (strikes, battery used, seconds).
    private func haul(setting: Int, stutter: Bool = false) -> (strikes: Int, battery: Double, seconds: Double) {
        var hoist = WellHoist(lift: 96)
        hoist.rigged = true
        hoist.speedSetting = setting
        for p in 0..<5 { XCTAssertTrue(hoist.clip(pack: p)) }
        XCTAssertFalse(hoist.clip(pack: 5), "five clips")
        var battery = 1.0, strikes = 0, t = 0.0
        let dt = 1.0 / 60
        while !hoist.arrived && t < 600 {
            // Stuttering: stop for a second every eight
            let run = !stutter || t.truncatingRemainder(dividingBy: 8) < 7
            _ = hoist.step(dt: dt, run: run, battery: &battery, pulleyAboveRim: WellSite.armHeight) { _ in
                strikes += 1
                return false
            }
            t += dt
        }
        XCTAssertTrue(hoist.arrived)
        return (strikes, 1 - battery, t)
    }

    func testSlowIsSafeAndFastIsNot() {
        let slow = haul(setting: 0), medium = haul(setting: 1), fast = haul(setting: 2)
        XCTAssertEqual(slow.strikes, 0)
        XCTAssertEqual(medium.strikes, 0)
        XCTAssertGreaterThan(fast.strikes, 0)
        XCTAssertLessThan(fast.seconds, medium.seconds)
        XCTAssertLessThan(medium.seconds, slow.seconds)
        // Starting and stopping the wheel jerks the packs: a stuttering medium haul is worse than a steady one
        XCTAssertGreaterThanOrEqual(haul(setting: 1, stutter: true).strikes, medium.strikes)
    }

    func testAFivePackHaulTakesMostOfThePhasesBattery() {
        let used = haul(setting: 1).battery
        XCTAssertGreaterThan(used, 0.2)
        XCTAssertLessThan(used, 0.3)
    }

    func testPacksHangInARowUnderTheArmAndUnclipFromTheTop() {
        var hoist = WellHoist(lift: 96)
        hoist.rigged = true
        for p in [7, 3, 9] { _ = hoist.clip(pack: p) }
        var battery = 1.0
        for _ in 0..<20000 where !hoist.arrived {
            _ = hoist.step(dt: 0.02, run: true, battery: &battery, pulleyAboveRim: 2.3) { _ in false }
        }
        XCTAssertEqual(hoist.height(ofClip: 0), 95.2, accuracy: 1e-9)
        XCTAssertEqual(hoist.height(ofClip: 2), 91.2, accuracy: 1e-9)
        XCTAssertEqual(hoist.unclipTop(), 7)
        XCTAssertEqual(hoist.unclipTop(), 3)
        XCTAssertEqual(hoist.unclipTop(), 9)
        XCTAssertNil(hoist.unclipTop())
        XCTAssertFalse(hoist.arrived)
        XCTAssertEqual(hoist.reeled, 0)
    }

    func testAFlatBatteryStopsTheWheel() {
        var hoist = WellHoist(lift: 96)
        hoist.rigged = true
        _ = hoist.clip(pack: 0)
        var battery = 0.01, flat = 0
        for _ in 0..<6000 {
            let events = hoist.step(dt: 0.02, run: true, battery: &battery, pulleyAboveRim: 2.3) { _ in false }
            flat += events.filter { $0 == .batteryFlat }.count
        }
        // Said once, not every frame while the wheel runs down
        XCTAssertEqual(flat, 1)
        XCTAssertFalse(hoist.arrived)
        XCTAssertEqual(hoist.speed, 0, accuracy: 1e-9)
    }
}

final class WellPhaseTests: XCTestCase {
    private let ground: (Double, Double) -> Double = { x, z in 0.6 * sin(x * 0.05) + 0.4 * cos(z * 0.07) }

    private func newPhase() -> WellPhase {
        WellPhase(site: WellSite.beside(cablePoint: [300, -200], ground: ground), terrain: ground)
    }

    func testTheAutopilotFinishesThePhase() {
        var phase = newPhase()
        var pilot = WellAutopilot()
        let dt = 1.0 / 30
        var t = 0.0
        var done: Set<WellObjectiveID> = []
        while t < 3600 {
            let input = pilot.input(for: phase, dt: dt, terrain: ground)
            for e in phase.step(dt: dt, input: input, terrain: ground) {
                if case .objective(let id) = e { done.insert(id) }
            }
            if case .finished = phase.mode { break }
            if case .failed(let why) = phase.mode { XCTFail("failed: \(why) at \(pilot.intent)"); return }
            t += dt
        }
        XCTAssertEqual(phase.mode, .finished, "stuck at \(pilot.intent), t=\(t)")
        let r = phase.result
        XCTAssertEqual(r.packs, 6)
        XCTAssertEqual(r.crackedPacks, 0)
        XCTAssertTrue(r.recordingPlayed)
        XCTAssertTrue(r.coresRecovered)
        XCTAssertLessThan(r.clock, WellPhase.deadline)
        XCTAssertEqual(phase.tanks, 108)
        XCTAssertTrue(done.isSuperset(of: [.wakeRover, .rigLine, .descend, .findPacks, .rigHoist, .haul, .listen, .coldWall, .roll]))
        // Four packs stay where Jonah put them, for whoever is short next
        XCTAssertEqual(phase.packs.filter { if case .cache = $0.place { return true }; return false }.count, 4)
    }

    func testTheKnotStopsTheDescentUntilItIsPassed() {
        var phase = newPhase()
        var pilot = WellAutopilot()
        let dt = 1.0 / 30
        var sawKnot = false
        for _ in 0..<(30 * 400) {
            let input = pilot.input(for: phase, dt: dt, terrain: ground)
            _ = phase.step(dt: dt, input: input, terrain: ground)
            if case .knot = phase.mode {
                sawKnot = true
                XCTAssertEqual(phase.ropeDepth, WellPhase.knotDepth, accuracy: 0.05)
            }
            if phase.reachedFloor { break }
        }
        XCTAssertTrue(sawKnot)
        XCTAssertTrue(phase.reachedFloor)
        XCTAssertEqual(phase.level, .floor)
    }

    func testABottleRunsDryUnlessChanged() {
        var phase = newPhase()
        let dt = 0.5
        var t = 0.0
        while t < 2000, phase.mode == .walk(.rim) {
            _ = phase.step(dt: dt, input: WellInput(), terrain: ground)
            t += dt
        }
        // An 8 h bottle at 30x is 16 minutes of standing about
        XCTAssertEqual(t, 960, accuracy: 30)
        XCTAssertEqual(phase.mode, .failed("The bottle ran dry."))
    }

    func testSleepingChargesTheBatteryAndCostsHours() {
        var phase = newPhase()
        // Walk to the buggy
        var input = WellInput()
        input.rest = true
        let start = phase.clock, battery = phase.battery
        // Stand next to the buggy first
        var pilot = WellAutopilot()
        for _ in 0..<600 where !phase.canRest {
            var i = pilot.input(for: phase, dt: 1.0 / 30, terrain: ground)
            let d = phase.buggyPosition - SIMD2(phase.position.x, phase.position.z)
            i.look.x = 0
            phase.yaw = atan2(-d.x, -d.y)
            i.move = [0, 1]
            i.interact = false
            _ = phase.step(dt: 1.0 / 30, input: i, terrain: ground)
        }
        XCTAssertTrue(phase.canRest)
        let before = phase.clock
        for _ in 0..<200 { _ = phase.step(dt: 1.0 / 30, input: input, terrain: ground); input.rest = false }
        XCTAssertEqual(phase.clock - before, 3, accuracy: 0.1)
        XCTAssertGreaterThan(phase.battery, battery + 0.08)
        XCTAssertGreaterThan(phase.clock, start)
    }
}

final class WellStageTests: XCTestCase {
    private let ground: (Double, Double) -> Double = { x, z in 0.6 * sin(x * 0.05) + 0.4 * cos(z * 0.07) }

    func testEveryCheckpointCanBeReachedAgain() {
        let start = WellPhase(site: WellSite.beside(cablePoint: [300, -200], ground: ground), terrain: ground)
        XCTAssertNil(WellStage.reached(by: start))
        var clock = start.clock
        for stage in WellStage.allCases {
            guard let p = stage.fastForward(start, terrain: ground) else { return XCTFail("never reached \(stage)") }
            XCTAssertEqual(WellStage.reached(by: p), stage)
            XCTAssertNil(p.caption)
            XCTAssertGreaterThan(p.clock, clock)
            clock = p.clock
        }
    }
}
