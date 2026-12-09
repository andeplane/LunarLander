// Photo mode: free camera movement, ground clamp, seat test, the headless
// --photo script, file names and the saved session.

import XCTest
import simd
@testable import QuietMoonCore

/// Terrain stand-in: flat at `base`, with an optional plateau of `plateau` metres where x > edge.
private struct FakeGround {
    var base = 0.0
    var edge = Double.infinity
    var plateau = 0.0
    func height(_ x: Double, _ z: Double) -> Double { x > edge ? plateau : base }
}

/// Folder stand-in for the file-name collision check.
private final class FakeFolder {
    private(set) var asked: [String] = []
    var files: Set<String>
    init(_ files: Set<String> = []) { self.files = files }
    func contains(_ name: String) -> Bool {
        asked.append(name)
        return files.contains(name)
    }
}

final class PhotoModeTests: XCTestCase {
    private let flat = FakeGround()
    private let level = simd_quatd(angle: 0, axis: [0, 1, 0])

    private func camera(at position: SIMD3<Double> = [0, 10, 0], yaw: Double = 0, pitch: Double = 0, roll: Double = 0) -> PhotoCamera {
        let q = simd_quatd(angle: yaw, axis: [0, 1, 0]) * simd_quatd(angle: pitch, axis: [1, 0, 0]) * simd_quatd(angle: roll, axis: [0, 0, 1])
        return PhotoCamera(position: position, orientation: q, fovDeg: 60)
    }

    private func run(_ cam: inout PhotoCamera, seconds: Double, hz: Double = 120, move: PhotoMove, ground: FakeGround) {
        for _ in 0..<Int((seconds * hz).rounded()) { cam.step(dt: 1 / hz, move: move, ground: ground.height) }
    }

    private func assertEqual(_ a: SIMD3<Double>, _ b: SIMD3<Double>, accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(simd_distance(a, b), accuracy, "\(a) vs \(b)", file: file, line: line)
    }

    private func angle(_ a: simd_quatd, _ b: simd_quatd) -> Double {
        2 * acos(min(abs(simd_dot(a.vector, b.vector)), 1))
    }

    // MARK: Starting view

    func testStartsAtTheGivenViewExactly() {
        // A tilted lander cockpit, a level rover seat, the belly camera (straight down), upside down
        let views: [simd_quatd] = [
            simd_quatd(angle: 0.7, axis: [0, 1, 0]) * simd_quatd(angle: -0.35, axis: [1, 0, 0]) * simd_quatd(angle: 0.12, axis: [0, 0, 1]),
            simd_quatd(angle: -2.4, axis: [0, 1, 0]) * simd_quatd(angle: -0.17, axis: [1, 0, 0]),
            simd_quatd(angle: 1.1, axis: [0, 1, 0]) * simd_quatd(angle: -.pi / 2, axis: [1, 0, 0]),
            simd_quatd(angle: 0.3, axis: [0, 1, 0]) * simd_quatd(angle: 0.2, axis: [1, 0, 0]) * simd_quatd(angle: 2.9, axis: [0, 0, 1]),
        ]
        for q in views {
            let cam = PhotoCamera(position: [12, 34, -56], orientation: q, fovDeg: 75)
            XCTAssertEqual(cam.position, SIMD3(12, 34, -56))
            XCTAssertEqual(cam.fovDeg, 75)
            XCTAssertLessThan(angle(cam.orientation, q), 1e-7)
            XCTAssertEqual(cam.velocity, .zero)
            XCTAssertEqual(cam.speed, PhotoConfig.defaultSpeed)
        }
    }

    func testForwardMatchesTheOrientation() {
        let cam = camera(yaw: 0.9, pitch: -0.4, roll: 0.3)
        assertEqual(cam.forward, cam.orientation.act([0, 0, -1]), accuracy: 1e-12)
        // Level right is the orientation's right without the pitch and roll
        assertEqual(cam.levelRight, simd_quatd(angle: 0.9, axis: [0, 1, 0]).act([1, 0, 0]), accuracy: 1e-12)
        assertEqual(cam.levelForward, simd_quatd(angle: 0.9, axis: [0, 1, 0]).act([0, 0, -1]), accuracy: 1e-12)
    }

    func testARestingCameraDoesNotMoveEvenBelowTheClearance() {
        // The view the game handed over is kept as it is until the photographer moves
        var cam = camera(at: [0, 0.05, 0])
        let before = cam
        run(&cam, seconds: 1, move: PhotoMove(), ground: flat)
        XCTAssertEqual(cam, before)
    }

    // MARK: Movement

    func testKeysMapToAxes() {
        let move = PhotoMove(forward: true, back: false, left: true, right: false, up: false, down: true, fast: true, slow: false)
        XCTAssertEqual(move.forward, 1)
        XCTAssertEqual(move.right, -1)
        XCTAssertEqual(move.up, -1)
        XCTAssertTrue(move.fast)
        XCTAssertFalse(move.slow)
        // Opposite keys cancel
        XCTAssertEqual(PhotoMove(forward: true, back: true, left: true, right: true, up: true, down: true), PhotoMove())
    }

    func testForwardFollowsTheLensIncludingPitch() {
        var cam = camera(at: [0, 100, 0], yaw: 0.5, pitch: -0.6)
        let start = cam.position, direction = cam.forward
        var move = PhotoMove()
        move.forward = 1
        run(&cam, seconds: 2, move: move, ground: flat)
        let travelled = cam.position - start
        assertEqual(simd_normalize(travelled), direction, accuracy: 1e-9)
        XCTAssertLessThan(travelled.y, -1)
        // Eases in, then holds the base speed
        XCTAssertEqual(simd_length(cam.velocity), PhotoConfig.defaultSpeed, accuracy: 1e-6)
        XCTAssertEqual(simd_length(travelled), PhotoConfig.defaultSpeed * (2 - 1 / PhotoConfig.responsiveness), accuracy: 0.2)
    }

    func testStrafeStaysLevelAndIgnoresRoll() {
        var cam = camera(at: [0, 50, 0], yaw: 0, pitch: -0.8, roll: 0.6)
        var move = PhotoMove()
        move.right = 1
        run(&cam, seconds: 1, move: move, ground: flat)
        XCTAssertEqual(cam.position.y, 50)
        XCTAssertGreaterThan(cam.position.x, 3)
        XCTAssertEqual(cam.position.z, 0, accuracy: 1e-9)
    }

    func testUpAndDownAreVerticalWhateverTheView() {
        var cam = camera(at: [5, 50, 5], yaw: 1.2, pitch: 0.9, roll: -0.4)
        var move = PhotoMove()
        move.up = 1
        run(&cam, seconds: 1, move: move, ground: flat)
        XCTAssertEqual(cam.position.x, 5)
        XCTAssertEqual(cam.position.z, 5)
        XCTAssertGreaterThan(cam.position.y, 53)
        move.up = -1
        run(&cam, seconds: 2, move: move, ground: flat)
        XCTAssertEqual(cam.position.x, 5)
        XCTAssertLessThan(cam.position.y, 50)
    }

    func testDiagonalMovementIsNotFaster() {
        var cam = camera(at: [0, 50, 0])
        var move = PhotoMove()
        move.forward = 1
        move.right = 1
        move.up = 1
        run(&cam, seconds: 2, move: move, ground: flat)
        XCTAssertEqual(simd_length(cam.velocity), PhotoConfig.defaultSpeed, accuracy: 1e-6)
    }

    func testFastAndSlowModifiers() {
        var fast = camera(at: [0, 50, 0]), slow = fast
        var move = PhotoMove()
        move.forward = 1
        move.fast = true
        run(&fast, seconds: 2, move: move, ground: flat)
        XCTAssertEqual(simd_length(fast.velocity), PhotoConfig.defaultSpeed * PhotoConfig.fastFactor, accuracy: 1e-5)
        move.fast = false
        move.slow = true
        run(&slow, seconds: 2, move: move, ground: flat)
        XCTAssertEqual(simd_length(slow.velocity), PhotoConfig.defaultSpeed * PhotoConfig.slowFactor, accuracy: 1e-6)
    }

    func testReleasingTheKeysStopsTheCamera() {
        var cam = camera(at: [0, 50, 0])
        var move = PhotoMove()
        move.forward = 1
        run(&cam, seconds: 1, move: move, ground: flat)
        run(&cam, seconds: 2, move: PhotoMove(), ground: flat)
        XCTAssertEqual(cam.velocity, .zero)
        let rest = cam.position
        run(&cam, seconds: 1, move: PhotoMove(), ground: flat)
        XCTAssertEqual(cam.position, rest)
    }

    func testMovementDoesNotDependOnTheFrameRate() {
        var smooth = camera(at: [0, 50, 0]), choppy = smooth
        var move = PhotoMove()
        move.forward = 1
        run(&smooth, seconds: 2, hz: 120, move: move, ground: flat)
        run(&choppy, seconds: 2, hz: 20, move: move, ground: flat)
        XCTAssertEqual(smooth.position.z, choppy.position.z, accuracy: 0.15)
    }

    func testAZeroLengthFrameChangesNothing() {
        var cam = camera(at: [0, 50, 0])
        var move = PhotoMove()
        move.forward = 1
        run(&cam, seconds: 0.5, move: move, ground: flat)
        let before = cam
        cam.step(dt: 0, move: move, ground: flat.height)
        XCTAssertEqual(cam, before)
    }

    // MARK: Ground

    func testDescendingStopsAboveTheGround() {
        var cam = camera(at: [0, 3, 0])
        var move = PhotoMove()
        move.up = -1
        run(&cam, seconds: 3, move: move, ground: flat)
        XCTAssertEqual(cam.position.y, PhotoConfig.groundClearance, accuracy: 1e-12)
        XCTAssertEqual(cam.velocity.y, 0)
    }

    func testFlyingIntoAHillClimbsIt() {
        // Looking down the +X axis (yaw -90°), level, 1 m up; a 6 m plateau starts at x = 5
        let hill = FakeGround(base: 0, edge: 5, plateau: 6)
        var cam = camera(at: [0, 1, 0], yaw: -.pi / 2)
        var move = PhotoMove()
        move.forward = 1
        run(&cam, seconds: 3, move: move, ground: hill)
        XCTAssertGreaterThan(cam.position.x, 5)
        XCTAssertEqual(cam.position.y, 6 + PhotoConfig.groundClearance, accuracy: 1e-12)
    }

    func testPitchedDownForwardSlidesAlongTheGround() {
        var cam = camera(at: [0, 1, 0], pitch: -0.7)
        var move = PhotoMove()
        move.forward = 1
        run(&cam, seconds: 3, move: move, ground: flat)
        XCTAssertEqual(cam.position.y, PhotoConfig.groundClearance, accuracy: 1e-12)
        XCTAssertLessThan(cam.position.z, -5)
    }

    func testDisplaceMovesAlongTheLevelHeadingAndRespectsTheGround() {
        var cam = camera(at: [0, 2, 0], yaw: .pi / 2, pitch: -0.5)   // facing -X
        cam.displace(right: 1, up: 3, forward: 10, ground: flat.height)
        assertEqual(cam.position, [-10, 5, -1], accuracy: 1e-9)
        cam.displace(right: 0, up: -50, forward: 0, ground: flat.height)
        XCTAssertEqual(cam.position.y, PhotoConfig.groundClearance, accuracy: 1e-12)
        // No offsets: the view stays put even when it started below the clearance
        var low = camera(at: [0, 0.01, 0])
        low.displace(right: 0, up: 0, forward: 0, ground: flat.height)
        XCTAssertEqual(low.position.y, 0.01)
    }

    // MARK: Look, speed, seat

    func testDragLooksWhereTheMouseGoes() {
        var cam = camera()
        cam.look(dx: 100, dy: 0)
        XCTAssertEqual(cam.yaw, -100 * PhotoConfig.lookRadiansPerPoint, accuracy: 1e-12)
        XCTAssertGreaterThan(cam.forward.x, 0, "dragging right turns right")
        cam.look(dx: 0, dy: -50)
        XCTAssertEqual(cam.pitch, 50 * PhotoConfig.lookRadiansPerPoint, accuracy: 1e-12)
        var inverted = camera()
        inverted.look(dx: 0, dy: -50, invertY: true)
        XCTAssertEqual(inverted.pitch, -cam.pitch, accuracy: 1e-12)
        var quick = camera()
        quick.look(dx: 10, dy: 0, sensitivity: 2)
        XCTAssertEqual(quick.yaw, -20 * PhotoConfig.lookRadiansPerPoint, accuracy: 1e-12)
    }

    func testPitchStopsShortOfStraightUpAndDown() {
        var cam = camera()
        cam.look(dx: 0, dy: -100_000)
        XCTAssertEqual(cam.pitch, PhotoConfig.pitchLimit)
        cam.look(dx: 0, dy: 100_000)
        XCTAssertEqual(cam.pitch, -PhotoConfig.pitchLimit)
    }

    func testANarrowLensTurnsSlower() {
        var wide = camera(), tele = camera()
        tele.fovDeg = 15
        wide.look(dx: 10, dy: 0)
        tele.look(dx: 10, dy: 0)
        XCTAssertEqual(tele.yaw, wide.yaw * 0.25, accuracy: 1e-12)
    }

    func testScrollScalesTheSpeedWithinLimits() {
        var cam = camera()
        cam.scroll(10)
        XCTAssertGreaterThan(cam.speed, PhotoConfig.defaultSpeed)
        cam.scroll(-10)
        XCTAssertEqual(cam.speed, PhotoConfig.defaultSpeed, accuracy: 1e-9)
        cam.scroll(1e6)
        XCTAssertEqual(cam.speed, PhotoConfig.maxSpeed)
        cam.scroll(-1e6)
        XCTAssertEqual(cam.speed, PhotoConfig.minSpeed)
    }

    func testTurnAndAim() {
        var cam = camera(at: [0, 2, 10])
        cam.roll = 0.2
        cam.aim(at: [0, 2, 0])
        assertEqual(cam.forward, [0, 0, -1], accuracy: 1e-12)
        XCTAssertEqual(cam.roll, 0.2)
        cam.aim(at: [10, 12, 10])
        assertEqual(cam.forward, simd_normalize(SIMD3(10, 10, 0)), accuracy: 1e-12)
        cam.aim(at: cam.position)   // nothing to aim at: unchanged
        assertEqual(cam.forward, simd_normalize(SIMD3(10, 10, 0)), accuracy: 1e-12)
        cam.aim(at: [0, 2, 0])
        cam.turn(yawDeg: 90, pitchDeg: 30)
        assertEqual(cam.forward, [-cos(.pi / 6), 0.5, 0], accuracy: 1e-9)
        cam.turn(yawDeg: 0, pitchDeg: 500)
        XCTAssertEqual(cam.pitch, PhotoConfig.pitchLimit)
    }

    func testSeatThreshold() {
        let seat = SIMD3<Double>(100, 20, -40)
        var cam = camera(at: seat)
        XCTAssertFalse(cam.hasLeft(seat: seat, radius: PhotoConfig.landerSeatRadius))
        cam.position = seat + SIMD3(0.59, 0, 0)
        XCTAssertFalse(cam.hasLeft(seat: seat, radius: PhotoConfig.landerSeatRadius))
        cam.position = seat + SIMD3(0, 0, -0.61)
        XCTAssertTrue(cam.hasLeft(seat: seat, radius: PhotoConfig.landerSeatRadius))
        // The cockpit shell's nearest wall is 0.65 m from the eye: the swap happens inside it
        XCTAssertLessThan(PhotoConfig.landerSeatRadius, 0.65)
        cam.position = seat + SIMD3(0.3, 0.3, 0)
        XCTAssertTrue(cam.hasLeft(seat: seat, radius: PhotoConfig.roverSeatRadius))
    }

    // MARK: Panel values

    func testPanelValueHelpers() {
        XCTAssertEqual(PhotoConfig.wrapDegrees(370), 10, accuracy: 1e-12)
        XCTAssertEqual(PhotoConfig.wrapDegrees(-90), 270, accuracy: 1e-12)
        XCTAssertEqual(PhotoConfig.wrapDegrees(54), 54)
        XCTAssertEqual(PhotoConfig.wrapDegrees(360), 0)
        XCTAssertEqual(PhotoConfig.snappedRoll(1.5), 0)
        XCTAssertEqual(PhotoConfig.snappedRoll(-1.9), 0)
        XCTAssertEqual(PhotoConfig.snappedRoll(12), 12)
        XCTAssertEqual(PhotoConfig.snappedRoll(-45), -45)
        // 12 mm above and below the axis on a 24 mm tall frame: 90° is a 12 mm lens
        XCTAssertEqual(PhotoConfig.focalLengthMM(fovDeg: 90), 12, accuracy: 1e-9)
        XCTAssertEqual(PhotoConfig.focalLengthMM(fovDeg: 60), 20.78, accuracy: 0.01)
        XCTAssertGreaterThan(PhotoConfig.focalLengthMM(fovDeg: 10), 130)
        XCTAssertTrue(PhotoConfig.sunElevationRange.contains(-5), "the sun can go below the horizon")
        XCTAssertEqual(PhotoConfig.sunElevationRange.upperBound, 90)
    }

    // MARK: --photo script

    func testScriptWithEveryNumber() throws {
        let s = try XCTUnwrap(PhotoScript("6,3,1.5,12,20,-8,7"))
        XCTAssertEqual(s.enterAt, 6)
        XCTAssertEqual(s.dx, 3)
        XCTAssertEqual(s.dy, 1.5)
        XCTAssertEqual(s.dz, 12)
        XCTAssertEqual(s.yawDeg, 20)
        XCTAssertEqual(s.pitchDeg, -8)
        XCTAssertEqual(s.sunElevationDeg, 7)
        XCTAssertNil(s.sunAzimuthDeg)
        XCTAssertNil(s.fovDeg)
        XCTAssertNil(s.rollDeg)
        XCTAssertFalse(s.aim)
        XCTAssertNil(s.saveAt)
        XCTAssertNil(s.panelShotAt)
        XCTAssertNil(s.exitAt)
    }

    func testScriptKeysAndShortForms() throws {
        let s = try XCTUnwrap(PhotoScript(" 5, 0, 2, 9, 0, 0, -4, fov=35, roll=-12, az=210, aim=1, save=8, ui=8.5, exit=10 "))
        XCTAssertEqual(s.sunElevationDeg, -4)
        XCTAssertEqual(s.fovDeg, 35)
        XCTAssertEqual(s.rollDeg, -12)
        XCTAssertEqual(s.sunAzimuthDeg, 210)
        XCTAssertTrue(s.aim)
        XCTAssertEqual(s.saveAt, 8)
        XCTAssertEqual(s.panelShotAt, 8.5)
        XCTAssertEqual(s.exitAt, 10)

        // Only the time: enter and change nothing
        let bare = try XCTUnwrap(PhotoScript("4"))
        XCTAssertEqual(bare.enterAt, 4)
        XCTAssertEqual(bare.dx, 0)
        XCTAssertEqual(bare.pitchDeg, 0)
        XCTAssertNil(bare.sunElevationDeg)

        // Trailing numbers left out, keys straight after
        let short = try XCTUnwrap(PhotoScript("4,1,2,exit=9,aim=0"))
        XCTAssertEqual(short.dx, 1)
        XCTAssertEqual(short.dy, 2)
        XCTAssertEqual(short.dz, 0)
        XCTAssertNil(short.sunElevationDeg)
        XCTAssertEqual(short.exitAt, 9)
        XCTAssertFalse(short.aim)
    }

    func testScriptRejectsBadText() {
        XCTAssertNil(PhotoScript(""))
        XCTAssertNil(PhotoScript("soon"))
        XCTAssertNil(PhotoScript("5,1,x,3"))
        XCTAssertNil(PhotoScript("5,1,2,3,4,5,6,7"), "an eighth number has no meaning")
        XCTAssertNil(PhotoScript("5,zoom=2"), "unknown key")
        XCTAssertNil(PhotoScript("5,fov="))
        XCTAssertNil(PhotoScript("5,fov=wide"))
        XCTAssertNil(PhotoScript("5,fov=40,3"), "numbers come before keys")
        XCTAssertNil(PhotoScript("-1"))
        XCTAssertNil(PhotoScript("5,exit=5"), "the exit has to come after the entry")
        XCTAssertNil(PhotoScript("5,exit=2"))
        XCTAssertNil(PhotoScript("nan"))
        XCTAssertNil(PhotoScript("5,,2"))
    }

    // MARK: File names

    func testFileNameUsesLocalTimeOfTheGivenZone() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let oslo = try XCTUnwrap(TimeZone(identifier: "Europe/Oslo"))
        // 2026-12-09 13:03:07 UTC
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) = (2026, 12, 9, 13, 3, 7)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let date = try XCTUnwrap(calendar.date(from: parts))
        XCTAssertEqual(PhotoFileName.make(date: date, timeZone: utc), "Quiet Moon 2026-12-09 at 13.03.07.png")
        XCTAssertEqual(PhotoFileName.make(date: date, timeZone: oslo), "Quiet Moon 2026-12-09 at 14.03.07.png")
    }

    func testFileNameAvoidsExistingFiles() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00:00 UTC
        let first = PhotoFileName.make(date: date, timeZone: utc)
        XCTAssertEqual(first, "Quiet Moon 2027-01-15 at 08.00.00.png")

        let empty = FakeFolder()
        XCTAssertEqual(PhotoFileName.make(date: date, timeZone: utc, isTaken: empty.contains), first)
        XCTAssertEqual(empty.asked, [first])

        let busy = FakeFolder([first, "Quiet Moon 2027-01-15 at 08.00.00 (2).png"])
        let third = PhotoFileName.make(date: date, timeZone: utc, isTaken: busy.contains)
        XCTAssertEqual(third, "Quiet Moon 2027-01-15 at 08.00.00 (3).png")
        XCTAssertEqual(busy.asked.count, 3)
        XCTAssertFalse(third.contains("/"))
        XCTAssertFalse(third.contains(":"))
    }

    // MARK: Session (what is saved and restored)

    private struct SavedSun: Equatable {
        var elevation: Double
        var azimuth: Double
    }

    func testSessionHandsBackExactlyWhatWasSaved() throws {
        var session = PhotoSession<SavedSun>()
        XCTAssertFalse(session.isActive)
        XCTAssertNil(session.end())

        let original = SavedSun(elevation: 0.4363323129985824, azimuth: 0.9424777960769379)
        XCTAssertTrue(session.begin(from: .paused) { original })
        XCTAssertTrue(session.isActive)

        let ended = try XCTUnwrap(session.end())
        XCTAssertEqual(ended.saved, original)
        XCTAssertEqual(ended.origin, .paused)
        XCTAssertFalse(session.isActive)
        XCTAssertNil(session.end(), "leaving twice restores once")
    }

    func testEnteringTwiceKeepsTheFirstSavedState() throws {
        var session = PhotoSession<SavedSun>()
        let original = SavedSun(elevation: 0.44, azimuth: 0.94)
        XCTAssertTrue(session.begin(from: .playing) { original })
        // A second entry would otherwise save the photo-mode sun as if it were the game's
        var asked = false
        XCTAssertFalse(session.begin(from: .paused) {
            asked = true
            return SavedSun(elevation: -0.1, azimuth: 3)
        })
        XCTAssertFalse(asked)
        let ended = try XCTUnwrap(session.end())
        XCTAssertEqual(ended.saved, original)
        XCTAssertEqual(ended.origin, .playing)

        // A fresh session after that saves again
        XCTAssertTrue(session.begin(from: .paused) { SavedSun(elevation: 1, azimuth: 2) })
        XCTAssertEqual(try XCTUnwrap(session.end()).saved, SavedSun(elevation: 1, azimuth: 2))
    }
}
