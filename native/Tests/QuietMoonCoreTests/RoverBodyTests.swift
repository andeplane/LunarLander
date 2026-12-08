// Behaviour checks ported from src/rover/RoverBody.spec.ts.

import XCTest
import simd
@testable import QuietMoonCore

private final class TestGround: RoverGround {
    /// Optional raised block: (minX, maxX, minZ, maxZ, height)
    var block: (Double, Double, Double, Double, Double)?
    func height(_ x: Double, _ z: Double) -> Double {
        if let b = block, x >= b.0, x <= b.1, z >= b.2, z <= b.3 { return b.4 }
        return 0
    }
    func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) {
        (p.y - height(p.x, p.z), [0, 1, 0])
    }
}

final class RoverBodyTests: XCTestCase {
    private func advance(_ rover: RoverBody, _ seconds: Double) {
        for _ in 0..<Int((seconds * 60).rounded()) { rover.step(dt: 1.0 / 60) }
    }

    func testRestsAcceleratesBrakesAndReverses() {
        let rover = RoverBody(ground: TestGround(), spawn: [0, 0.71, 0])
        advance(rover, 3)
        XCTAssertEqual(rover.grounded, 4)
        XCTAssertLessThan(rover.lengths[0], RoverConfig.restLength)
        XCTAssertFalse(rover.chassisContact)
        rover.throttle = 1
        advance(rover, 12)
        XCTAssertLessThan(rover.position.z, -14)
        XCTAssertGreaterThan(rover.speed, 3)
        XCTAssertLessThan(rover.speed, 4.1)
        XCTAssertLessThan(rover.spins[0], 0)
        XCTAssertLessThan(abs(rover.position.x), 0.05)
        rover.throttle = 0
        rover.brake = true
        advance(rover, 5)
        XCTAssertLessThan(abs(rover.speed), 0.08)
        rover.brake = false
        rover.throttle = -1
        advance(rover, 5)
        XCTAssertLessThan(rover.speed, -1)
    }

    func testTurnsLeftWithCounterSteerAndArticulatesOverAStep() {
        let ground = TestGround()
        ground.block = (-0.915 - 0.23, -0.915 + 0.23, -1.15 - 0.55, -1.15 + 0.55, 0.13)
        let rover = RoverBody(ground: ground, spawn: [0, 0.71, 0])
        advance(rover, 3)
        XCTAssertGreaterThan(abs(rover.lengths[0] - rover.lengths[1]), 0.025)
        rover.throttle = 1
        rover.steer = 1
        advance(rover, 4)
        XCTAssertLessThan(rover.angles[0] * rover.angles[2], 0)
        XCTAssertLessThan(rover.position.x, -0.2)
        // Still upright
        XCTAssertGreaterThan(rover.orientation.act([0, 1, 0]).y, 0.9)
    }

    func testFallsAtLunarGravityWithoutTraction() {
        let rover = RoverBody(ground: TestGround(), spawn: [0, 10, 0])
        rover.throttle = 1
        rover.steer = 1
        advance(rover, 1)
        XCTAssertEqual(rover.grounded, 0)
        XCTAssertEqual(rover.velocity.y, -1.62, accuracy: 0.01)
        XCTAssertEqual(rover.position.z, 0, accuracy: 1e-4)
        XCTAssertEqual(rover.orientation.real, 1, accuracy: 1e-4)
    }

    func testComesToRestUpsideDownOnTheChassis() {
        // Flip it over and drop it
        let flipped = RoverBody(ground: TestGround(), spawn: [0, 2, 0])
        flipped.setOrientationForTesting(simd_quatd(angle: .pi, axis: [0, 0, 1]))
        advance(flipped, 8)
        XCTAssertTrue(flipped.chassisContact)
        XCTAssertLessThan(simd_length(flipped.velocity), 0.05)
        XCTAssertGreaterThan(flipped.position.y, 0.1)
        XCTAssertEqual(flipped.grounded, 0)
    }

    func testDrivesAcrossRealTerrain() {
        let sampler = TerrainHeightSampler()
        let ground = TerrainRoverGround(sampler: sampler)
        let x = 640.0, z = -2700.0
        let rover = RoverBody(ground: ground, spawn: [x, sampler.height(x, z) + 0.9, z])
        advance(rover, 3)
        XCTAssertGreaterThanOrEqual(rover.grounded, 3)
        rover.throttle = 1
        advance(rover, 10)
        let travelled = simd_length(SIMD2(rover.position.x - x, rover.position.z - z))
        XCTAssertGreaterThan(travelled, 10)
        XCTAssertGreaterThan(rover.position.y, sampler.height(rover.position.x, rover.position.z))
    }
}
