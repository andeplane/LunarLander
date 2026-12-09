// Fly the Lander behaviour that must match the web game: the mission picker,
// the camera and "Instruments only" rules, the instrument readouts and their
// thresholds, and the screen maths behind the pad designator and impact reticle.

import XCTest
import simd
@testable import QuietMoonCore

/// Best results held in a dictionary (stands in for HighScoreStore).
private struct FakeScores: MissionScoreSource {
    var results: [Int: MissionBest] = [:]
    func best(mission: Int) -> MissionBest? { results[mission] }
    func highestCompletedMission() -> Int { results.keys.max() ?? -1 }
}

final class MissionSelectTests: XCTestCase {
    func testFreshPlayerSeesEightCardsWithOnlyTheFirstOpen() {
        let cards = MissionSelect.cards(scores: FakeScores())
        XCTAssertEqual(cards.count, 8)
        XCTAssertEqual(cards.map(\.index), Array(0..<8))
        XCTAssertFalse(cards[0].locked)
        XCTAssertTrue(cards[1...].allSatisfy(\.locked))
        XCTAssertNil(cards[0].best)
    }

    func testUnlockIsHighestLandedPlusOneWithThreeLockedPreviews() {
        let scores = FakeScores(results: [0: MissionBest(score: 1240, stars: 3), 5: MissionBest(score: 700, stars: 1)])
        let cards = MissionSelect.cards(scores: scores)
        // Missions 1-7 open (index 0...6), then three locked previews
        XCTAssertEqual(MissionSelect.unlockedThrough(scores: scores), 6)
        XCTAssertEqual(cards.count, 10)
        XCTAssertEqual(cards.filter(\.locked).map(\.index), [7, 8, 9])
        XCTAssertEqual(cards[0].best, MissionBest(score: 1240, stars: 3))
        XCTAssertEqual(cards[5].best, MissionBest(score: 700, stars: 1))
        XCTAssertNil(cards[3].best)
    }

    func testLockedCardsNeverShowAScore() {
        // A stored result beyond the unlock line cannot exist, but a locked card must not show one anyway
        struct Odd: MissionScoreSource {
            func best(mission: Int) -> MissionBest? { MissionBest(score: 1, stars: 1) }
            func highestCompletedMission() -> Int { 0 }
        }
        let cards = MissionSelect.cards(scores: Odd())
        XCTAssertTrue(cards.filter(\.locked).allSatisfy { $0.best == nil })
        XCTAssertEqual(cards.filter { !$0.locked }.count, 2)
    }

    func testWithoutAScoreStoreEveryMissionIsOpen() {
        let cards = MissionSelect.cards(scores: nil)
        XCTAssertEqual(MissionSelect.unlockedThrough(scores: nil), 99)
        XCTAssertEqual(cards.filter { !$0.locked }.count, 100)
        XCTAssertEqual(cards.count, 103)
    }

    func testHighScoreStoreFeedsThePickerFromMemoryStorage() {
        let store = HighScoreStore(storage: InMemoryScoreStorage())
        XCTAssertEqual(MissionSelect.cards(scores: store).filter { !$0.locked }.count, 1)
        XCTAssertTrue(store.record(mission: 0, score: 900, stars: 2))
        XCTAssertFalse(store.record(mission: 0, score: 800, stars: 3))
        let cards = MissionSelect.cards(scores: store)
        XCTAssertEqual(cards[0].best, MissionBest(score: 900, stars: 3))
        XCTAssertEqual(cards.filter { !$0.locked }.map(\.index), [0, 1])
    }

    func testInitialHighlight() {
        let scores = FakeScores(results: [2: MissionBest(score: 600, stars: 1)])
        let cards = MissionSelect.cards(scores: scores)
        XCTAssertEqual(MissionSelect.initialHighlight(cards: cards, preferred: nil), 3)
        XCTAssertEqual(MissionSelect.initialHighlight(cards: cards, preferred: 1), 1)
        // A locked or missing preference falls back to the newest open mission
        XCTAssertEqual(MissionSelect.initialHighlight(cards: cards, preferred: 5), 3)
        XCTAssertEqual(MissionSelect.initialHighlight(cards: cards, preferred: 40), 3)
    }

    func testArrowKeysMoveTheHighlightOverOpenCardsOnly() {
        // Missions 1-6 open, 7-9 locked; four columns: rows [0 1 2 3] [4 5 | 6 7] [8]
        let scores = FakeScores(results: [4: MissionBest(score: 600, stars: 1)])
        let cards = MissionSelect.cards(scores: scores)
        XCTAssertEqual(cards.count, 9)
        func move(_ from: Int, _ dx: Int, _ dy: Int) -> Int { MissionSelect.move(from: from, dx: dx, dy: dy, cards: cards) }
        XCTAssertEqual(move(0, 1, 0), 1)
        XCTAssertEqual(move(1, -1, 0), 0)
        XCTAssertEqual(move(0, 0, 1), 4)
        XCTAssertEqual(move(4, 0, -1), 0)
        // Edges of the grid
        XCTAssertEqual(move(0, -1, 0), 0)
        XCTAssertEqual(move(3, 1, 0), 3, "right edge does not wrap to the next row")
        XCTAssertEqual(move(4, -1, 0), 4, "left edge does not wrap to the previous row")
        XCTAssertEqual(move(0, 0, -1), 0)
        // Locked cards stop the highlight
        XCTAssertEqual(move(5, 1, 0), 5)
        XCTAssertEqual(move(2, 0, 1), 2)
        XCTAssertEqual(move(4, 0, 1), 4)
        // Out-of-range start is left alone
        XCTAssertEqual(move(99, 1, 0), 99)
    }
}

/// A game on the real terrain whose pad is simply the middle of the landing area: the camera and
/// readout rules do not depend on where the pad is, and the real pad search is slow in debug builds.
private func makeGame() -> LanderGame {
    let sampler = TerrainHeightSampler()
    return LanderGame(sampler: sampler) { _, cx, cz in
        PadSite(x: cx, z: cz, y: sampler.height(cx, cz), maxSlopeDeg: 0, heightSpread: 0, quality: 1)
    }
}

final class LanderCameraRuleTests: XCTestCase {
    private func frame(_ game: LanderGame, _ edit: (inout LanderInput) -> Void = { _ in }) {
        var input = LanderInput()
        edit(&input)
        game.update(frameDt: 1.0 / 60, input: input)
    }

    func testCameraChangesOnlyInFlightAndResetsEachMission() {
        let game = makeGame()
        XCTAssertEqual(game.phase, .briefing)
        XCTAssertEqual(game.cameraMode, .cockpit)

        // C on the briefing does nothing and is not held against the bonus
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .cockpit)
        XCTAssertFalse(game.usedExternalCamera)

        frame(game) { $0.confirm = true }
        XCTAssertEqual(game.phase, .flying)
        XCTAssertFalse(game.usedExternalCamera)

        // In flight C cycles cockpit → belly → chase → cockpit, and an outside view costs the bonus
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .belly)
        XCTAssertTrue(game.usedExternalCamera)
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .orbit)
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .cockpit)
        XCTAssertTrue(game.usedExternalCamera, "going back inside does not restore the bonus")

        // A restart from the chase view is back in the cockpit with a clean record
        frame(game) { $0.cameraCycle = true }
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .orbit)
        frame(game) { $0.restart = true }
        XCTAssertEqual(game.phase, .briefing)
        XCTAssertEqual(game.cameraMode, .cockpit)
        XCTAssertFalse(game.usedExternalCamera)

        // Picking another mission starts in the cockpit too
        game.startMission(1)
        XCTAssertEqual(game.cameraMode, .cockpit)
        XCTAssertFalse(game.usedExternalCamera)
    }

    func testCrashShowsTheWreckThenTheNextMissionStartsInTheCockpit() {
        let game = makeGame()
        frame(game) { $0.confirm = true }
        // No thrust: the lander falls from its spawn height and hits the ground
        var steps = 0
        while game.phase == .flying && steps < 60 * 90 {
            frame(game)
            steps += 1
        }
        XCTAssertEqual(game.phase, .crashed)
        XCTAssertEqual(game.cameraMode, .orbit, "the aftermath is the chase view of the wreck")
        XCTAssertFalse(game.usedExternalCamera, "the automatic aftermath view is not the player's doing")

        // C still works around the wreck
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .cockpit)
        frame(game) { $0.cameraCycle = true }
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .orbit)

        steps = 0
        while game.phase == .crashed && steps < 60 * 10 {
            frame(game)
            steps += 1
        }
        XCTAssertEqual(game.phase, .debrief)
        XCTAssertEqual(game.score?.grade, .crash)
        XCTAssertFalse(game.canAdvance, "a crash does not offer the next mission")

        // C does nothing on the debrief
        frame(game) { $0.cameraCycle = true }
        XCTAssertEqual(game.cameraMode, .orbit)

        // Retry: back in the cockpit (it used to stay in the chase view)
        frame(game) { $0.restart = true }
        XCTAssertEqual(game.phase, .briefing)
        XCTAssertEqual(game.cameraMode, .cockpit)
        XCTAssertFalse(game.usedExternalCamera)
        XCTAssertFalse(game.canAdvance)
    }

    func testInjectedPadFinderPlacesThePad() {
        let game = makeGame()
        let (cx, cz, _) = LanderGame.landingArea(for: game.mission)
        XCTAssertEqual(game.pad.x, cx)
        XCTAssertEqual(game.pad.z, cz)
        // The spawn is still the mission's distance and height from that pad
        let p = game.body.position
        XCTAssertEqual(((p.x - cx) * (p.x - cx) + (p.z - cz) * (p.z - cz)).squareRoot(), game.mission.spawnDistance, accuracy: 1e-6)
        XCTAssertEqual(p.y - game.pad.y, game.mission.spawnAltitudeAGL, accuracy: 1e-9)
    }

    func testInstrumentsBonusFollowsTheOutsideViewFlag() {
        var stats = TouchdownStats()
        stats.maxVerticalSpeed = 1.5
        stats.maxDriftSpeed = 0.4
        stats.maxTiltDeg = 3
        stats.distanceToPadCenter = 2
        stats.onPad = true
        stats.fuelFraction = 0.5
        let mission = missionParams(index: 0)
        stats.usedBellyCam = false
        XCTAssertEqual(scoreLanding(stats, mission: mission).instrumentsBonus, LanderConfig.Scoring.instrumentsBonus)
        stats.usedBellyCam = true
        XCTAssertEqual(scoreLanding(stats, mission: mission).instrumentsBonus, 0)
    }
}

final class LanderReadoutTests: XCTestCase {
    private func state(phase: LanderPhase = .flying, velocity: SIMD3<Double> = .zero,
                       orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]), altitudeAGL: Double = 100,
                       tiltDeg: Double = 0, throttle: Double = 0, fuelKg: Double = 500,
                       hoverHoldUsed: Bool = false) -> LanderFlightState {
        LanderFlightState(phase: phase, velocity: velocity, orientation: orientation, altitudeAGL: altitudeAGL,
                          tiltDeg: tiltDeg, throttle: throttle, fuelKg: fuelKg, hoverHoldUsed: hoverHoldUsed)
    }

    private func readouts(_ s: LanderFlightState, slope: Double = 0) -> LanderReadouts {
        LanderReadouts.make(s) { slope }
    }

    func testBearingHelpersMatchTheWeb() {
        // bearing.spec.ts: heading 0 looks along -Z
        XCTAssertEqual(bearingRelativeToHeading(x: 0, z: -1, heading: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(bearingRelativeToHeading(x: 1, z: 0, heading: 0), .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(bearingRelativeToHeading(x: -1, z: 0, heading: 0), -.pi / 2, accuracy: 1e-12)
        XCTAssertEqual(abs(bearingRelativeToHeading(x: 0, z: 1, heading: 0)), .pi, accuracy: 1e-12)
        // Yawed 90° left (heading +π/2) the nose points along -X: something along -X is dead ahead
        XCTAssertEqual(bearingRelativeToHeading(x: -1, z: 0, heading: .pi / 2), 0, accuracy: 1e-12)
        XCTAssertEqual(bearingRelativeToHeading(x: 0, z: -1, heading: .pi / 2), .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(normalizeAngle(3 * .pi), .pi, accuracy: 1e-12)
        XCTAssertEqual(normalizeAngle(-.pi), .pi, accuracy: 1e-12)
        XCTAssertEqual(normalizeAngle(-3 * .pi / 2), .pi / 2, accuracy: 1e-12)
    }

    func testDriftIsRelativeToTheNose() {
        // Heading 0: drifting along +X is drifting right
        var r = readouts(state(velocity: [2, -1, 0]))
        XCTAssertEqual(r.driftSpeed, 2, accuracy: 1e-12)
        XCTAssertEqual(r.driftDirection, .pi / 2, accuracy: 1e-9)
        // Yawed 90° left the nose points along -X, so the same world drift is straight back
        r = readouts(state(velocity: [2, 0, 0], orientation: simd_quatd(angle: .pi / 2, axis: [0, 1, 0])))
        XCTAssertEqual(abs(r.driftDirection), .pi, accuracy: 1e-9)
        // 3-4-5 triangle
        XCTAssertEqual(readouts(state(velocity: [3, -9, -4])).driftSpeed, 5, accuracy: 1e-12)
    }

    func testPitchAndRollSigns() {
        // The attitude controller commands quaternionYXZ(x: -pitch, y: heading, z: -roll)
        let q = quaternionYXZ(x: -10 * .pi / 180, y: 0.7, z: -4 * .pi / 180)
        let r = readouts(state(orientation: q))
        XCTAssertEqual(r.pitchDeg, 10, accuracy: 1e-9)
        XCTAssertEqual(r.rollDeg, 4, accuracy: 1e-9)
        let level = readouts(state(orientation: simd_quatd(angle: 1.1, axis: [0, 1, 0])))
        XCTAssertEqual(level.pitchDeg, 0, accuracy: 1e-9)
        XCTAssertEqual(level.rollDeg, 0, accuracy: 1e-9)
    }

    func testBurnTimeUsesTheThrottleThatIsBurningFuel() {
        XCTAssertNil(readouts(state(throttle: 0)).fuelBurnTimeS)
        XCTAssertNil(readouts(state(throttle: 0.01)).fuelBurnTimeS)
        let full = readouts(state(throttle: 1, fuelKg: LanderConfig.maxBurnRate * 30))
        XCTAssertEqual(full.fuelBurnTimeS ?? -1, 30, accuracy: 1e-9)
        let half = readouts(state(throttle: 0.5, fuelKg: LanderConfig.maxBurnRate * 30))
        XCTAssertEqual(half.fuelBurnTimeS ?? -1, 60, accuracy: 1e-9)
    }

    func testReadinessAppearsBelowFifteenMetresInFlightOnly() {
        XCTAssertNil(readouts(state(altitudeAGL: 15)).readiness)
        XCTAssertNil(readouts(state(altitudeAGL: 40)).readiness)
        XCTAssertNotNil(readouts(state(altitudeAGL: 14.9)).readiness)
        for phase in [LanderPhase.briefing, .landed, .crashed, .debrief] {
            XCTAssertNil(readouts(state(phase: phase, altitudeAGL: 3)).readiness, "\(phase)")
            XCTAssertFalse(readouts(state(phase: phase, altitudeAGL: 3), slope: 30).slopeWarning, "\(phase)")
        }
    }

    func testReadinessPipsLightInsideTheGoodLimits() {
        typealias T = LanderConfig.Touchdown
        // Exactly on each limit counts as inside
        let onLimits = readouts(state(velocity: [T.goodDrift, -T.goodVSpeed, 0], altitudeAGL: 5, tiltDeg: T.goodTiltDeg))
        XCTAssertEqual(onLimits.readiness, TouchdownReadiness(vspeed: true, drift: true, tilt: true))
        let fast = readouts(state(velocity: [0, -3.01, 0], altitudeAGL: 5))
        XCTAssertEqual(fast.readiness, TouchdownReadiness(vspeed: false, drift: true, tilt: true))
        let sliding = readouts(state(velocity: [1.2, -1, 1.2], altitudeAGL: 5))
        XCTAssertEqual(sliding.readiness, TouchdownReadiness(vspeed: true, drift: false, tilt: true))
        let leaning = readouts(state(velocity: [0, -1, 0], altitudeAGL: 5, tiltDeg: 12.1))
        XCTAssertEqual(leaning.readiness, TouchdownReadiness(vspeed: true, drift: true, tilt: false))
        // Climbing is never "too fast down"
        XCTAssertEqual(readouts(state(velocity: [0, 6, 0], altitudeAGL: 5)).readiness?.vspeed, true)
    }

    func testSlopeWarningOverGroundSteeperThanTwelveDegrees() {
        XCTAssertFalse(readouts(state(altitudeAGL: 10), slope: 12).slopeWarning)
        XCTAssertTrue(readouts(state(altitudeAGL: 10), slope: 12.1).slopeWarning)
        // Not above the reveal height, and the terrain is not even sampled there
        var asked = false
        let high = LanderReadouts.make(state(altitudeAGL: 15)) { asked = true; return 40 }
        XCTAssertFalse(high.slopeWarning)
        XCTAssertFalse(asked)
    }

    func testHoverHoldUsedIsCarriedThrough() {
        XCTAssertFalse(readouts(state()).hoverHoldUsed)
        XCTAssertTrue(readouts(state(hoverHoldUsed: true)).hoverHoldUsed)
    }

    func testFuelBands() {
        XCTAssertEqual(FuelBand.band(fuelFraction: 1), .normal)
        XCTAssertEqual(FuelBand.band(fuelFraction: 0.26), .normal)
        XCTAssertEqual(FuelBand.band(fuelFraction: 0.25), .amber)
        XCTAssertEqual(FuelBand.band(fuelFraction: 0.11), .amber)
        XCTAssertEqual(FuelBand.band(fuelFraction: 0.10), .red)
        XCTAssertEqual(FuelBand.band(fuelFraction: 0), .red)
        // The band follows the rounded percentage the gauge shows
        XCTAssertEqual(FuelBand.band(fuelFraction: 0.254), .amber)
        XCTAssertEqual(FuelBand.band(fuelFraction: 0.256), .normal)
        XCTAssertEqual(FuelBand.band(fuelFraction: -0.2), .red)
    }

    func testGameReadoutsFollowTheFlight() {
        let game = makeGame()
        // Frozen on the briefing: lever at zero, so no burn time; far above the reveal height
        var r = game.readouts
        XCTAssertNil(r.fuelBurnTimeS)
        XCTAssertNil(r.readiness)
        XCTAssertFalse(r.hoverHoldUsed)
        XCTAssertNil(game.impactPoint)

        var input = LanderInput()
        input.confirm = true
        game.update(frameDt: 1.0 / 60, input: input)
        input = LanderInput()
        input.hoverToggle = true
        game.update(frameDt: 1.0 / 60, input: input)
        for _ in 0..<30 { game.update(frameDt: 1.0 / 60, input: LanderInput()) }
        r = game.readouts
        XCTAssertTrue(r.hoverHoldUsed)
        XCTAssertGreaterThan(r.fuelBurnTimeS ?? 0, 1)
        XCTAssertEqual(r.driftSpeed, game.mission.spawnHorizontalSpeed, accuracy: 0.5)
        // The lander faces its direction of travel, so the drift is dead ahead
        XCTAssertEqual(r.driftDirection, 0, accuracy: 0.05)
        // Still sinking fast right after launch: the impact point is ahead on the ground
        let impact = game.impactPoint
        XCTAssertNotNil(impact)
        if let impact {
            XCTAssertEqual(impact.y, game.sampler.height(impact.x, impact.z), accuracy: 1e-9)
        }
    }
}

final class InstrumentGeometryTests: XCTestCase {
    typealias M = LanderInstrumentMath

    func testDriftDotScalesToThreeMetresPerSecondAndSaturates() {
        let travel = 36.0
        XCTAssertEqual(M.driftDotOffset(speed: 0, direction: 1, travel: travel), SIMD2(0, 0))
        // Forward drift moves the dot up, right drift moves it right
        var p = M.driftDotOffset(speed: 3, direction: 0, travel: travel)
        XCTAssertEqual(p.x, 0, accuracy: 1e-9)
        XCTAssertEqual(p.y, -36, accuracy: 1e-9)
        p = M.driftDotOffset(speed: 1.5, direction: .pi / 2, travel: travel)
        XCTAssertEqual(p.x, 18, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0, accuracy: 1e-9)
        // Beyond full scale the dot stays on the rim
        p = M.driftDotOffset(speed: 12, direction: .pi, travel: travel)
        XCTAssertEqual(p.y, 36, accuracy: 1e-9)
        // The safe ring is the Good drift limit: half way out
        XCTAssertEqual(M.driftRingRadius(travel: travel), 18, accuracy: 1e-12)
    }

    func testHorizonClampsAtThirtyDegrees() {
        // Nose down 15° (P +): the horizon rises (negative shift), as it does in the window
        var h = M.horizon(pitchDeg: 15, rollDeg: -10, maxShift: 30)
        XCTAssertEqual(h.shift, -15, accuracy: 1e-12)
        XCTAssertEqual(h.rotationDeg, 10, accuracy: 1e-12)
        // Nose up past the clamp: the horizon sits at the bottom stop
        h = M.horizon(pitchDeg: -80, rollDeg: 55, maxShift: 30)
        XCTAssertEqual(h.shift, 30, accuracy: 1e-12)
        XCTAssertEqual(h.rotationDeg, -30, accuracy: 1e-12)
    }

    func testLabels() {
        XCTAssertEqual(M.signedDegrees(3.4), "+3°")
        XCTAssertEqual(M.signedDegrees(-11.6), "-12°")
        XCTAssertEqual(M.signedDegrees(0), "+0°")
        XCTAssertEqual(M.signedDegrees(-0.2), "+0°")
        XCTAssertEqual(M.burnTimeLabel(nil), "--")
        XCTAssertEqual(M.burnTimeLabel(47.6), "48s")
        XCTAssertEqual(M.burnTimeLabel(5000), "999s")
        XCTAssertEqual(M.distanceLabel(639.6), "640 m")
        XCTAssertEqual(M.distanceLabel(1234), "1.2 km")
    }
}

final class ScreenProjectionTests: XCTestCase {
    private let fov = 60.0 * Double.pi / 180
    private let flat = 0.0   // no curvature

    private func camera(yaw: Double = 0, pitch: Double = 0, at p: SIMD3<Double> = [0, 100, 0], aspect: Double = 1.6) -> ProjectionCamera {
        ProjectionCamera(position: p, orientation: simd_quatd(angle: yaw, axis: [0, 1, 0]) * simd_quatd(angle: pitch, axis: [1, 0, 0]),
                         fovYRadians: fov, aspect: aspect)
    }

    func testPointStraightAheadIsAtTheCentre() throws {
        let p = try XCTUnwrap(camera().project([0, 100, -50], planetRadius: flat))
        XCTAssertEqual(p.x, 0, accuracy: 1e-12)
        XCTAssertEqual(p.y, 0, accuracy: 1e-12)
        XCTAssertTrue(p.onScreen)
    }

    func testEdgesOfTheFieldOfView() throws {
        let tanY = tan(fov / 2)
        // Top edge: fovY / 2 above the axis
        var p = try XCTUnwrap(camera().project([0, 100 + 50 * tanY, -50], planetRadius: flat))
        XCTAssertEqual(p.y, 1, accuracy: 1e-9)
        // Right edge is wider by the aspect ratio
        p = try XCTUnwrap(camera().project([50 * tanY * 1.6, 100, -50], planetRadius: flat))
        XCTAssertEqual(p.x, 1, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0, accuracy: 1e-9)
        // Just outside
        p = try XCTUnwrap(camera().project([50 * tanY * 1.6 * 1.05, 100, -50], planetRadius: flat))
        XCTAssertFalse(p.onScreen)
        // Left and below: negative x, negative y
        p = try XCTUnwrap(camera().project([-5, 90, -50], planetRadius: flat))
        XCTAssertLessThan(p.x, 0)
        XCTAssertLessThan(p.y, 0)
        XCTAssertTrue(p.onScreen)
    }

    func testBehindTheCameraIsNotProjected() {
        XCTAssertNil(camera().project([0, 100, 50], planetRadius: flat))
        XCTAssertNil(camera().project([0, 100, 0], planetRadius: flat))
        // Turn round and it is ahead again
        XCTAssertNotNil(camera(yaw: .pi).project([0, 100, 50], planetRadius: flat))
    }

    func testYawAndPitchMoveThePoint() throws {
        // Yawing left (positive) slides a fixed point to the right of the view
        var p = try XCTUnwrap(camera(yaw: 0.2).project([0, 100, -50], planetRadius: flat))
        XCTAssertGreaterThan(p.x, 0)
        XCTAssertEqual(p.y, 0, accuracy: 1e-9)
        // Pitching down lifts it
        p = try XCTUnwrap(camera(pitch: -0.2).project([0, 100, -50], planetRadius: flat))
        XCTAssertGreaterThan(p.y, 0)
        XCTAssertEqual(p.x, 0, accuracy: 1e-9)
    }

    func testCurvatureDropsDistantPointsLikeTheTerrainShader() throws {
        let radius = 30_000.0
        let level = try XCTUnwrap(camera().project([0, 100, -3000], planetRadius: flat))
        let curved = try XCTUnwrap(camera().project([0, 100, -3000], planetRadius: radius))
        XCTAssertEqual(level.y, 0, accuracy: 1e-12)
        // 3000² / (2 · 30000) = 150 m lower at 3 km
        XCTAssertEqual(curved.y, -150.0 / 3000 / tan(fov / 2), accuracy: 1e-9)
    }

    func testCameraHeadingSurvivesLookingStraightDown() {
        XCTAssertEqual(camera(yaw: 0.8, pitch: -0.35).heading, 0.8, accuracy: 1e-9)
        XCTAssertEqual(camera(yaw: -2.1, pitch: -.pi / 2).heading, -2.1, accuracy: 1e-9)
        XCTAssertEqual(camera(yaw: 0, pitch: 0).heading, 0, accuracy: 1e-12)
    }

    func testPadDesignatorIsAMarkerOnScreen() {
        XCTAssertEqual(PadDesignator.make(screen: ScreenPoint(x: 0, y: 0, onScreen: true), bearing: 1), .marker(x: 0.5, y: 0.5))
        // Screen y is up, the marker's y fraction runs down from the top
        XCTAssertEqual(PadDesignator.make(screen: ScreenPoint(x: -0.5, y: 0.5, onScreen: true), bearing: 0), .marker(x: 0.25, y: 0.25))
        XCTAssertEqual(PadDesignator.make(screen: ScreenPoint(x: 1, y: -1, onScreen: true), bearing: 0), .marker(x: 1, y: 1))
        // Quantised to 0.1% of the view
        XCTAssertEqual(PadDesignator.make(screen: ScreenPoint(x: 0.00049, y: 0, onScreen: true), bearing: 0), .marker(x: 0.5, y: 0.5))
    }

    func testPadDesignatorIsAnEdgeArrowOffScreenOrBehind() {
        func arrow(_ screen: ScreenPoint?, _ bearingDeg: Double) -> (x: Double, y: Double, angle: Double)? {
            if case let .arrow(x, y, angle) = PadDesignator.make(screen: screen, bearing: bearingDeg * .pi / 180) { return (x, y, angle) }
            return nil
        }
        let off = ScreenPoint(x: 0.2, y: -1.4, onScreen: false)
        let reach = PadDesignator.arrowReach
        // Ahead: top edge, pointing up
        var a = arrow(off, 0)
        XCTAssertEqual(a?.x ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(a?.y ?? -1, 0.5 - reach.y, accuracy: 1e-9)
        XCTAssertEqual(a?.angle, 0)
        // To the right: right edge, pointing right
        a = arrow(nil, 90)
        XCTAssertEqual(a?.x ?? -1, 0.5 + reach.x, accuracy: 1e-9)
        XCTAssertEqual(a?.y ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(a?.angle, 90)
        // Behind: bottom edge
        a = arrow(nil, 180)
        XCTAssertEqual(a?.x ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(a?.y ?? -1, 0.5 + reach.y, accuracy: 1e-9)
        // Left: left edge
        a = arrow(nil, -90)
        XCTAssertEqual(a?.x ?? -1, 0.5 - reach.x, accuracy: 1e-9)
        XCTAssertEqual(a?.angle, -90)
        // Diagonal: on the ellipse, well inside the corner where the readouts are
        a = arrow(nil, 45)
        XCTAssertEqual(a?.x ?? -1, 0.5 + reach.x * 0.5.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(a?.y ?? -1, 0.5 - reach.y * 0.5.squareRoot(), accuracy: 1e-9)
        XCTAssertLessThan(a?.x ?? 1, 0.8)
        XCTAssertGreaterThan(a?.y ?? 0, 0.2)
        // The arrow never leaves the view
        for deg in stride(from: -180.0, through: 180, by: 15) {
            let p = arrow(nil, deg)
            XCTAssertTrue((0.05...0.95).contains(p?.x ?? -1) && (0.05...0.95).contains(p?.y ?? -1), "\(deg)")
        }
        // The arrow turns in whole degrees
        XCTAssertEqual(arrow(nil, 12.4)?.angle, 12)
    }
}

final class ImpactPredictionTests: XCTestCase {
    private let level: (Double, Double) -> Double = { _, _ in 10 }

    func testHiddenUnlessFlyingAndSinking() {
        let p: SIMD3<Double> = [0, 110, 0]
        XCTAssertNil(ImpactPrediction.point(phase: .flying, position: p, velocity: [0, -0.5, 0], ground: level))
        XCTAssertNil(ImpactPrediction.point(phase: .flying, position: p, velocity: [0, 2, 0], ground: level))
        XCTAssertNotNil(ImpactPrediction.point(phase: .flying, position: p, velocity: [0, -0.51, 0], ground: level))
        for phase in [LanderPhase.briefing, .landed, .crashed, .debrief] {
            XCTAssertNil(ImpactPrediction.point(phase: phase, position: p, velocity: [0, -5, 0], ground: level), "\(phase)")
        }
    }

    func testFreeFallOverLevelGround() throws {
        // Feet 80 m above the ground (gear height 2.6), sinking 4 m/s, moving 3 m/s along +X
        let start: SIMD3<Double> = [5, 10 + LanderConfig.gearHeight + 80, -7]
        let g = LanderConfig.gravity
        let t = (-4 + (16 + 2 * g * 80).squareRoot()) / g
        let hit = try XCTUnwrap(ImpactPrediction.point(phase: .flying, position: start, velocity: [3, -4, 0], ground: level))
        XCTAssertEqual(hit.x, 5 + 3 * t, accuracy: 1e-9)
        XCTAssertEqual(hit.y, 10, accuracy: 1e-12)
        XCTAssertEqual(hit.z, -7, accuracy: 1e-12)
    }

    func testFeetAlreadyOnTheGround() throws {
        let hit = try XCTUnwrap(ImpactPrediction.point(phase: .flying, position: [1, 10 + LanderConfig.gearHeight, 2],
                                                       velocity: [4, -1, 0], ground: level))
        XCTAssertEqual(hit, SIMD3(1, 10, 2))
    }

    func testRisingGroundAheadShortensTheFall() throws {
        // A step up of 30 m beyond x = 20
        let step: (Double, Double) -> Double = { x, _ in x > 20 ? 40 : 10 }
        let start: SIMD3<Double> = [0, 10 + LanderConfig.gearHeight + 80, 0]
        let overFlat = try XCTUnwrap(ImpactPrediction.point(phase: .flying, position: start, velocity: [6, -4, 0], ground: level))
        let overStep = try XCTUnwrap(ImpactPrediction.point(phase: .flying, position: start, velocity: [6, -4, 0], ground: step))
        XCTAssertEqual(overStep.y, 40, accuracy: 1e-12)
        XCTAssertLessThan(overStep.x, overFlat.x)
        XCTAssertGreaterThan(overStep.x, 20)
    }
}
