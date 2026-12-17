// Where Explore and the rover start, and the rover's trip counter.

import XCTest
import simd
@testable import QuietMoonCore

/// Terrain stand-in: a plane at `base` with a mesa of `mesa` metres where x > edge.
private struct FakeTerrain {
    var base = 100.0
    var edge = Double.infinity
    var mesa = 0.0
    func height(_ x: Double, _ z: Double) -> Double { x > edge ? base + mesa : base }
}

private final class FlatGround: RoverGround {
    func height(_ x: Double, _ z: Double) -> Double { 0 }
    func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) { (p.y, [0, 1, 0]) }
}

final class PlayerPlaceTests: XCTestCase {
    private let pad = SIMD3<Double>(2500, 100, -1800)

    private func forward(yaw: Double, pitch: Double) -> SIMD3<Double> {
        (simd_quatd(angle: yaw, axis: [0, 1, 0]) * simd_quatd(angle: pitch, axis: [1, 0, 0])).act([0, 0, -1])
    }

    // MARK: Explore

    func testExploreStartsSixMetresUpBesideTheLandingSite() {
        let terrain = FakeTerrain()
        let start = ExploreStart.pose(subject: pad, ground: terrain.height)
        XCTAssertEqual(start.position.y - terrain.height(start.position.x, start.position.z), 6, accuracy: 1e-9)
        let flat = simd_length(SIMD2(start.position.x - pad.x, start.position.z - pad.z))
        XCTAssertEqual(flat, ExploreStart.standOff, accuracy: 1e-9)
        // Nowhere near the 300 to 400 m of a mission spawn
        XCTAssertLessThan(simd_distance(start.position, pad), 40)
    }

    func testExploreStartLooksAtThePadArea() {
        let start = ExploreStart.pose(subject: pad, ground: FakeTerrain().height)
        let target = pad + SIMD3(0, ExploreStart.aimHeight, 0)
        let wanted = simd_normalize(target - start.position)
        XCTAssertEqual(simd_dot(forward(yaw: start.yaw, pitch: start.pitch), wanted), 1, accuracy: 1e-12)
        // Slightly down: the ground fills the lower half, the horizon stays in view
        XCTAssertLessThan(start.pitch, 0)
        XCTAssertGreaterThan(start.pitch, -0.35)
    }

    func testExploreStartStaysAboveASubjectOnHigherGround() {
        // The camera spot is 20 m lower than the pad: 6 m above its own ground would look into a wall
        var terrain = FakeTerrain()
        terrain.base = 80
        let start = ExploreStart.pose(subject: pad, ground: terrain.height)
        XCTAssertGreaterThan(start.position.y, pad.y + ExploreStart.aimHeight)
        let wanted = simd_normalize(pad + SIMD3(0, ExploreStart.aimHeight, 0) - start.position)
        XCTAssertEqual(simd_dot(forward(yaw: start.yaw, pitch: start.pitch), wanted), 1, accuracy: 1e-12)
    }

    func testExploreStartFollowsTheSubject() {
        let lander = SIMD3<Double>(-40, 100, 910)
        let a = ExploreStart.pose(subject: pad, ground: FakeTerrain().height)
        let b = ExploreStart.pose(subject: lander, ground: FakeTerrain().height)
        XCTAssertLessThan(simd_distance(b.position - lander, a.position - pad), 1e-9)
        XCTAssertEqual(a.yaw, b.yaw, accuracy: 1e-12)
    }

    // MARK: Rover

    private let explorer = RoverStart.Explorer(position: [700, 140, -300], yaw: 1.2)
    private let lander = RoverStart.Lander(position: [2490, 103, -1795], heading: 0.4)

    private func trail(_ places: PlayerTrail.Place...) -> PlayerTrail {
        var t = PlayerTrail()
        for p in places { t.entered(p) }
        return t
    }

    func testRoverWithNothingPlayedParksBesideTheLandingSite() {
        let start = RoverStart.choose(trail: PlayerTrail(), explorer: nil, lander: nil, pad: pad)
        XCTAssertEqual(start.origin, pad)
        XCTAssertEqual(simd_length(start.offset), RoverStart.sideDistance, accuracy: 1e-12)
        XCTAssertEqual(start.offset.y, 0)
        XCTAssertEqual(start.anchor, pad + start.offset)
        // Nose towards the pad
        let nose = simd_quatd(angle: start.yaw, axis: [0, 1, 0]).act([0, 0, -1])
        XCTAssertEqual(simd_dot(nose, simd_normalize(-start.offset)), 1, accuracy: 1e-12)
    }

    func testRoverAfterExploreParksUnderTheCamera() {
        // Even with a landed lander elsewhere: Explore is where the player last was
        let start = RoverStart.choose(trail: trail(.lander, .explore), explorer: explorer, lander: lander, pad: pad)
        XCTAssertEqual(start.anchor, explorer.position)
        XCTAssertEqual(start.yaw, explorer.yaw)
    }

    func testRoverAfterALandingParksBesideTheLander() {
        // Explored earlier, landed since
        let start = RoverStart.choose(trail: trail(.explore, .lander), explorer: explorer, lander: lander, pad: pad)
        XCTAssertEqual(start.origin, lander.position)
        XCTAssertEqual(simd_length(start.offset), RoverStart.sideDistance, accuracy: 1e-12)
        XCTAssertEqual(start.yaw, lander.heading)
        // To the lander's right, clear of the legs: at right angles to its heading
        let nose = simd_quatd(angle: lander.heading, axis: [0, 1, 0]).act([0, 0, -1])
        XCTAssertEqual(simd_dot(nose, start.offset), 0, accuracy: 1e-12)
        XCTAssertEqual(start.offset.x, cos(lander.heading) * RoverStart.sideDistance, accuracy: 1e-12)
    }

    func testRoverWithTheLanderStillInTheAir() {
        // Never explored: the landing site, not the ground 500 m away under the mission spawn
        XCTAssertEqual(RoverStart.choose(trail: trail(.lander), explorer: nil, lander: nil, pad: pad).origin, pad)
        // Explored earlier: back to that spot
        XCTAssertEqual(RoverStart.choose(trail: trail(.explore, .lander), explorer: explorer, lander: nil, pad: pad).anchor, explorer.position)
    }

    func testAnExistingRoverStaysUntilThePlayerHasBeenSomewhereElse() {
        var t = PlayerTrail()
        for landed in [false, true] {
            // Straight back into the rover: it is where it was left
            XCTAssertTrue(t.keepsRover(landerOnGround: landed))
        }
        // Opened Fly the Lander but left the lander in the air: nowhere new to park
        t.entered(.lander)
        XCTAssertTrue(t.keepsRover(landerOnGround: false))
        // Landed since: it moves beside the lander
        XCTAssertFalse(t.keepsRover(landerOnGround: true))
        // Explored since: it moves under the camera, even if Fly the Lander was opened after
        t.parked()
        t.entered(.explore)
        t.entered(.lander)
        XCTAssertFalse(t.keepsRover(landerOnGround: false))
        XCTAssertEqual(RoverStart.choose(trail: t, explorer: explorer, lander: nil, pad: pad).anchor, explorer.position)
        // Parked again: everything before it no longer counts
        t.parked()
        XCTAssertTrue(t.keepsRover(landerOnGround: false))
        XCTAssertEqual(t.sinceParking, [])
    }

    func testTheCampaignsBuggyAndLanderAreNotThePlayers() {
        // The Long Quiet, then Main menu, then Fly the Lander opened and left, then Drive the Rover
        var t = trail(.campaign, .lander)
        XCTAssertFalse(t.keepsRover(landerOnGround: false))
        XCTAssertEqual(RoverStart.choose(trail: t, explorer: explorer, lander: nil, pad: pad).origin, pad)
        // Straight from the campaign, with its lander on the ground somewhere far off
        t = trail(.explore, .campaign)
        XCTAssertFalse(t.playersLander(onGround: true))
        XCTAssertFalse(t.keepsRover(landerOnGround: true))
        let start = RoverStart.choose(trail: t, explorer: explorer,
                                      lander: t.playersLander(onGround: true) ? lander : nil, pad: pad)
        XCTAssertEqual(start.origin, pad)
        // A mission flown since puts the lander back in the player's hands
        t.entered(.lander)
        XCTAssertTrue(t.playersLander(onGround: true))
        XCTAssertEqual(RoverStart.choose(trail: t, explorer: explorer, lander: lander, pad: pad).origin, lander.position)
        // Explore after the campaign: under the camera
        t = trail(.campaign, .explore)
        XCTAssertEqual(RoverStart.choose(trail: t, explorer: explorer, lander: nil, pad: pad).anchor, explorer.position)
    }

    func testEachPlaceIsRememberedOnceMostRecentLast() {
        let t = trail(.explore, .lander, .explore)
        XCTAssertEqual(t.sinceParking, [.lander, .explore])
    }

    func testANewTripStartsAtRestWithZeroDistanceWhereTheRoverStands() {
        let rover = RoverBody(ground: FlatGround(), spawn: [0, 0.71, 0])
        rover.throttle = 1
        for _ in 0..<(8 * 60) { rover.step(dt: 1.0 / 60) }
        XCTAssertGreaterThan(rover.distance, 10)
        XCTAssertGreaterThan(rover.speed, 2)
        let (position, orientation) = (rover.position, rover.orientation)
        rover.throttle = 0
        rover.beginTrip()
        XCTAssertEqual(rover.distance, 0)
        XCTAssertEqual(rover.speed, 0)
        XCTAssertEqual(rover.velocity, .zero)
        XCTAssertEqual(rover.angularVelocity, .zero)
        XCTAssertEqual(rover.position, position)
        XCTAssertEqual(rover.orientation, orientation)
        // It stays put instead of coasting on with the speed it was left at
        for _ in 0..<60 { rover.step(dt: 1.0 / 60) }
        XCTAssertLessThan(rover.distance, 0.05)
        XCTAssertLessThan(simd_distance(rover.position, position), 0.05)
        // And the next drive counts from zero
        rover.throttle = 1
        for _ in 0..<(3 * 60) { rover.step(dt: 1.0 / 60) }
        XCTAssertGreaterThan(rover.distance, 1)
        XCTAssertLessThan(rover.distance, 12)
    }
}
