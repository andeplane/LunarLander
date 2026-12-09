// Shared front-end core: mode metadata, saved settings, free flight and rover parking.

import Foundation
import XCTest
import simd
@testable import QuietMoonCore

final class GameModeTests: XCTestCase {
    func testEveryModeIsDescribed() {
        XCTAssertEqual(GameMode.allCases, [.lander, .explore, .rover])
        for mode in GameMode.allCases {
            XCTAssertFalse(mode.title.isEmpty)
            XCTAssertFalse(mode.subtitle.isEmpty)
            XCTAssertFalse(mode.kicker.isEmpty)
            XCTAssertFalse(mode.pitch.isEmpty)
            XCTAssertEqual(mode.controllerTips.count, 3)
            XCTAssertEqual(mode.id, mode.rawValue)
        }
        XCTAssertEqual(GameMode.lander.title, "Fly the Lander")
        XCTAssertEqual(GameMode.rover.subtitle, "Cross the lunar surface in the Apollo LRV")
    }

    func testControllerMappingsArePausableAndUnambiguous() {
        for mode in GameMode.allCases {
            let inputs = mode.controllerBindings.map(\.input)
            XCTAssertTrue(inputs.contains(.menu), "\(mode) needs a pause button")
            XCTAssertEqual(Set(inputs).count, inputs.count, "\(mode) binds a control twice")
            XCTAssertTrue(mode.controllerBindings.allSatisfy { !$0.action.isEmpty })
        }
        XCTAssertEqual(GameMode.rover.controllerBindings.first, ControllerBinding(.rightTrigger, "Drive"))
    }

    func testControllerInputLabels() {
        XCTAssertEqual(Set(ControllerInput.allCases.map(\.label)).count, ControllerInput.allCases.count)
        XCTAssertEqual(ControllerInput.buttonA.label, "A")
        XCTAssertEqual(ControllerInput.dpadUpDown.label, "D-pad up / down")
    }

    func testModesRoundTripAsJSON() throws {
        let data = try JSONEncoder().encode([GameMode.rover])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"rover\"]")
        XCTAssertEqual(try JSONDecoder().decode([GameMode].self, from: data), [.rover])
    }
}

final class GameSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "quietmoon.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaults() {
        let s = GameSettings()
        XCTAssertTrue(s.drawRocks)
        XCTAssertTrue(s.drawPebbles)
        XCTAssertEqual(s.sunElevationDeg, 25)
        XCTAssertTrue(s.showTips)
        XCTAssertFalse(s.invertY)
        XCTAssertFalse(s.snapTurn)
        XCTAssertEqual(s.flightSpeed, 20)
        XCTAssertFalse(s.roverChaseView)
    }

    func testRoundTrip() throws {
        var s = GameSettings()
        s.drawPebbles = false
        s.sunElevationDeg = 12
        s.snapTurn = true
        s.flightSpeed = 80
        s.roverChaseView = true
        s.mouseSensitivity = 2
        let decoded = try JSONDecoder().decode(GameSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
    }

    func testDecodesMacPlayerSettingsJSON() throws {
        // What the Mac's PlayerSettings writes: no Vision Pro keys
        let mac = """
        {"drawRocks":false,"drawPebbles":true,"renderScale":0.75,"sunElevationDeg":40,"showFPS":true,
         "mouseSensitivity":1.5,"invertY":true,"cockpitLook":false,"showTips":false}
        """
        let s = try JSONDecoder().decode(GameSettings.self, from: Data(mac.utf8))
        XCTAssertFalse(s.drawRocks)
        XCTAssertEqual(s.renderScale, 0.75)
        XCTAssertEqual(s.sunElevationDeg, 40)
        XCTAssertTrue(s.showFPS)
        XCTAssertEqual(s.mouseSensitivity, 1.5)
        XCTAssertTrue(s.invertY)
        XCTAssertFalse(s.cockpitLook)
        XCTAssertFalse(s.showTips)
        XCTAssertFalse(s.snapTurn)
        XCTAssertEqual(s.flightSpeed, 20)
    }

    func testDecodingClampsAndFillsGaps() throws {
        let s = try JSONDecoder().decode(GameSettings.self, from: Data(#"{"sunElevationDeg":120,"flightSpeed":0}"#.utf8))
        XCTAssertEqual(s.sunElevationDeg, 75)
        XCTAssertEqual(s.flightSpeed, 2)
        XCTAssertTrue(s.drawRocks)
        XCTAssertEqual(try JSONDecoder().decode(GameSettings.self, from: Data("{}".utf8)), GameSettings())
    }

    func testStoreLoadsSavesAndTracksTips() {
        let store = GameSettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), GameSettings())
        var s = GameSettings()
        s.drawRocks = false
        s.flightSpeed = 33
        store.save(s)
        XCTAssertEqual(GameSettingsStore(defaults: defaults).load(), s)
        XCTAssertNotNil(defaults.data(forKey: "quietmoon.settings"))

        XCTAssertFalse(store.tipsSeen(.rover))
        store.markTipsSeen(.rover)
        XCTAssertTrue(store.tipsSeen(.rover))
        XCTAssertFalse(store.tipsSeen(.lander))
        XCTAssertTrue(defaults.bool(forKey: "quietmoon.tipsSeen.rover"))
        store.resetTips()
        XCTAssertFalse(store.tipsSeen(.rover))
    }

    func testStoreFallsBackOnCorruptData() {
        defaults.set(Data("not json".utf8), forKey: GameSettingsStore.settingsKey)
        XCTAssertEqual(GameSettingsStore(defaults: defaults).load(), GameSettings())
    }
}

final class FreeFlightTests: XCTestCase {
    private let flat: (Double, Double) -> Double = { _, _ in 0 }
    /// High enough that the ground does not slow horizontal flight.
    private let high = 10_000.0

    private func fly(_ f: FreeFlight, seconds: Double, move: SIMD3<Double>, boost: Bool = false,
                     ground: (Double, Double) -> Double) {
        for _ in 0..<Int(seconds * 60) { f.step(dt: 1.0 / 60, move: move, boost: boost, ground: ground) }
    }

    func testEasesToTheBaseSpeedAndBoosts() {
        let f = FreeFlight(position: [0, high, 0], baseSpeed: 20)
        f.step(dt: 1.0 / 60, move: f.forward, ground: flat)
        XCTAssertLessThan(f.speed, 5)
        fly(f, seconds: 3, move: f.forward, ground: flat)
        XCTAssertEqual(f.speed, 20, accuracy: 0.1)
        XCTAssertLessThan(f.position.z, -30)
        XCTAssertEqual(f.position.x, 0, accuracy: 1e-9)
        fly(f, seconds: 3, move: f.forward, boost: true, ground: flat)
        XCTAssertEqual(f.speed, 60, accuracy: 0.5)
        fly(f, seconds: 3, move: .zero, ground: flat)
        XCTAssertLessThan(f.speed, 0.1)
    }

    func testAnalogInputIsClampedToFullSpeed() {
        let f = FreeFlight(position: [0, high, 0], baseSpeed: 10)
        fly(f, seconds: 3, move: [0, 0, -5], ground: flat)
        XCTAssertEqual(f.speed, 10, accuracy: 0.05)
        let half = FreeFlight(position: [0, high, 0], baseSpeed: 10)
        fly(half, seconds: 3, move: [0.5, 0, 0], ground: flat)
        XCTAssertEqual(half.speed, 5, accuracy: 0.05)
    }

    func testNeverGoesBelowTheClearanceAndSlowsNearTheGround() {
        let hill: (Double, Double) -> Double = { x, _ in x * 0.5 }
        let f = FreeFlight(position: [0, 30, 0], baseSpeed: 30)
        fly(f, seconds: 4, move: [1, -1, 0], ground: hill)
        XCTAssertGreaterThanOrEqual(f.position.y, hill(f.position.x, 0) + FreeFlight.groundClearance - 1e-9)
        XCTAssertGreaterThanOrEqual(f.altitude, FreeFlight.groundClearance - 1e-9)
        XCTAssertEqual(FreeFlight.descentFactor(altitude: 100), 1)
        XCTAssertEqual(FreeFlight.descentFactor(altitude: 5), 0.5, accuracy: 1e-12)
        XCTAssertEqual(FreeFlight.descentFactor(altitude: 1), 0.25, accuracy: 1e-12)
        XCTAssertEqual(FreeFlight.descentFactor(altitude: 0.5), 0)
        XCTAssertEqual(FreeFlight.descentFactor(altitude: 27.5), 0.75, accuracy: 1e-12)
        // Climbing gets only the altitude factor every direction shares, no descent slowdown
        let up = FreeFlight(position: [0, 0.6, 0], baseSpeed: 10)
        fly(up, seconds: 3, move: [0, 1, 0], ground: flat)
        XCTAssertEqual(up.velocity.y, 10 * FreeFlight.groundSpeedFactor(altitude: up.altitude), accuracy: 0.1)
    }

    func testHorizontalSpeedShrinksNearTheGround() {
        // Same curve as groundSpeedFactor in src/camera/FlightController.ts
        XCTAssertEqual(FreeFlight.groundSpeedFactor(altitude: 0.5), 1 - exp(-3.5 / 60), accuracy: 1e-12)
        XCTAssertEqual(FreeFlight.groundSpeedFactor(altitude: 57), 1 - exp(-1), accuracy: 1e-12)
        XCTAssertEqual(FreeFlight.groundSpeedFactor(altitude: -5), FreeFlight.groundSpeedFactor(altitude: 0))
        XCTAssertGreaterThan(FreeFlight.groundSpeedFactor(altitude: 1000), 0.9999)
        var previous = 0.0
        for h in [0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500] {
            let k = FreeFlight.groundSpeedFactor(altitude: h)
            XCTAssertGreaterThan(k, previous)
            previous = k
        }
        // 50 m/s base: about 4 m/s skimming at 2 m, 41 m/s at 100 m
        let low = FreeFlight(position: [0, 2, 0], baseSpeed: 50)
        fly(low, seconds: 3, move: low.forward, ground: flat)
        XCTAssertEqual(low.speed, 50 * FreeFlight.groundSpeedFactor(altitude: 2), accuracy: 0.05)
        XCTAssertLessThan(low.speed, 4.5)
        let mid = FreeFlight(position: [0, 100, 0], baseSpeed: 50)
        fly(mid, seconds: 3, move: mid.forward, ground: flat)
        XCTAssertEqual(mid.speed, 41, accuracy: 0.5)
        // The whole wish is scaled, so a 10° look-up climb stays 10° near the ground
        let climb = FreeFlight(position: [0, 2, 0], baseSpeed: 20)
        let pitch = 10 * Double.pi / 180
        climb.step(dt: 1.0 / 60, move: [0, sin(pitch), -cos(pitch)], ground: flat)
        XCTAssertEqual(atan2(climb.velocity.y, -climb.velocity.z), pitch, accuracy: 1e-9)
    }

    func testPlacementHeadingAndSpeedScaling() {
        let f = FreeFlight(position: .zero)
        f.place(behind: [100, 10, 50], heading: .pi / 2, distance: 12, height: 6)
        XCTAssertEqual(f.position.x, 112, accuracy: 1e-9)
        XCTAssertEqual(f.position.y, 16, accuracy: 1e-9)
        XCTAssertEqual(f.position.z, 50, accuracy: 1e-9)
        // Heading +90° looks down -X, toward the target
        XCTAssertEqual(f.forward.x, -1, accuracy: 1e-9)
        XCTAssertEqual(f.right.z, -1, accuracy: 1e-9)
        XCTAssertEqual(f.orientation.act(SIMD3<Double>(0, 0, -1)).x, -1, accuracy: 1e-9)
        f.baseSpeed = 50
        f.scaleSpeed(by: 100)
        XCTAssertEqual(f.baseSpeed, 1000)
        f.scaleSpeed(by: 1e-6)
        XCTAssertEqual(f.baseSpeed, 1)
    }
}

final class RoverParkingTests: XCTestCase {
    func testFlatGroundParksRightThere() {
        let spot = RoverParking.spot(nearX: 10, z: -4) { _, _ in 2 }
        XCTAssertEqual(spot.x, 10)
        XCTAssertEqual(spot.z, -4)
        XCTAssertEqual(spot.y, 2 + RoverParking.spawnClearance, accuracy: 1e-12)
    }

    func testMovesOffABumpToFlatterGround() {
        // A 1 m step at x > 2: the asked-for spot straddles it; three metres to either side is
        // flat, and the first candidate (+3 m, on top of the step) wins the tie
        let step: (Double, Double) -> Double = { x, _ in x > 2 ? 1 : 0 }
        let spot = RoverParking.spot(nearX: 2.5, z: 0, height: step)
        XCTAssertEqual(spot.x, 5.5)
        XCTAssertEqual(spot.z, 0)
        XCTAssertEqual(spot.y, 1 + RoverParking.spawnClearance, accuracy: 1e-12)
        let wheels = RoverConfig.wheels.map { step(spot.x + $0.x, spot.z + $0.z) }
        XCTAssertEqual(Set(wheels).count, 1)
    }

    func testParkedRoverSettlesOnItsWheels() {
        final class Flat: RoverGround {
            func height(_ x: Double, _ z: Double) -> Double { 1 }
            func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) { (p.y - 1, [0, 1, 0]) }
        }
        let ground = Flat()
        let rover = RoverBody(ground: ground, spawn: RoverParking.spot(nearX: 0, z: 0, height: ground.height), yaw: 0.3)
        for _ in 0..<180 { rover.step(dt: 1.0 / 60) }
        XCTAssertEqual(rover.grounded, 4)
        XCTAssertFalse(rover.chassisContact)
    }
}
