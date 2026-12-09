// Dust and tyre tracks: the platform-free logic behind SurfaceEffects.

import XCTest
import simd
@testable import QuietMoonCore

final class DustTests: XCTestCase {
    private let level: (Double, Double) -> Double = { _, _ in 0 }

    func testGrainLayoutMatchesTheShader() {
        XCTAssertEqual(MemoryLayout<DustGrain>.stride, 48)
        XCTAssertEqual(MemoryLayout<DustGrain>.alignment, 4)
    }

    func testGrainsFlyParabolasAndLand() {
        // Thrown up at 1.62 m/s from the ground: back down after 2 s, 0.405 m high at the top
        XCTAssertEqual(DustField.flightTime(above: 0, vy: 1.62), 2, accuracy: 1e-9)
        var g = DustGrain()
        g.velocityX = 3; g.velocityY = 1.62
        XCTAssertEqual(g.position(age: 1).y, 0.81, accuracy: 1e-5)
        XCTAssertEqual(g.position(age: 2).y, 0, accuracy: 1e-5)
        XCTAssertEqual(g.position(age: 2).x, 6, accuracy: 1e-5)
        // A wall 3 m out stops it early
        let wall: (Double, Double) -> Double = { x, _ in x > 3 ? 5 : 0 }
        let t = DustField.flightTime(from: [0, 0.01, 0], velocity: [3, 1.62, 0], limit: 10, ground: wall)
        XCTAssertLessThan(t, 1.5)
    }

    func testRingReusesTheOldestSlotsAndReportsWhatChanged() {
        let field = DustField(capacity: 8)
        for i in 0..<6 { field.emit(position: [Double(i), 0, 0], velocity: [0, 1, 0], life: 1, size: 0.02, stretch: 0, opacity: 0.5) }
        XCTAssertEqual(field.drainDirty(), [0..<6])
        XCTAssertTrue(field.drainDirty().isEmpty)
        for i in 0..<5 { field.emit(position: [Double(i), 1, 0], velocity: [0, 1, 0], life: 1, size: 0.02, stretch: 0, opacity: 0.5) }
        XCTAssertEqual(field.drainDirty(), [6..<8, 0..<3])
        XCTAssertEqual(field.grains[0].originY, 1)
        XCTAssertTrue(field.hasLiveGrains)
        field.advance(dt: 1.5)
        XCTAssertFalse(field.hasLiveGrains)
    }

    func testOriginsStayNearTheAnchor() {
        let field = DustField(capacity: 16)
        field.emit(position: [123_456.25, 80, -98_765.5], velocity: [1, 0, 0], life: 1, size: 0.02, stretch: 0, opacity: 0.5)
        let g = field.grains[0]
        XCTAssertLessThan(simd_length(g.origin), 2)
        XCTAssertEqual(field.anchor.x + Double(g.originX), 123_456.25, accuracy: 1e-4)
        XCTAssertEqual(field.anchor.z + Double(g.originZ), -98_765.5, accuracy: 1e-4)
    }

    func testMovingFarKeepsTheGrainsInFlight() {
        let field = DustField(capacity: 16)
        field.emit(position: [10, 2, 10], velocity: [3, 1, 0], life: 2, size: 0.02, stretch: 0, opacity: 0.5)
        _ = field.drainDirty()
        let before = field.anchor + SIMD3<Double>(field.grains[0].origin)
        // The rover has driven 5 km while the first grain is still flying
        field.emit(position: [5010, 2, 10], velocity: [3, 1, 0], life: 2, size: 0.02, stretch: 0, opacity: 0.5)
        let after = field.anchor + SIMD3<Double>(field.grains[0].origin)
        XCTAssertEqual(simd_length(after - before), 0, accuracy: 1e-3)
        XCTAssertEqual(field.grains[0].life, 2)
        XCTAssertLessThan(simd_length(field.grains[1].origin), 2)
        XCTAssertEqual(field.drainDirty(), [0..<16])
        // With nothing in the air a far jump simply starts again
        field.advance(dt: 3)
        field.emit(position: [-9000, 0, 0], velocity: [0, 1, 0], life: 1, size: 0.02, stretch: 0, opacity: 0.5)
        XCTAssertEqual(field.grains[0].life, 1)
        XCTAssertEqual(field.grains[1].life, 0)
    }

    func testBlastStartsBelowThirtyMetresAndGrowsTowardsTheGround() {
        XCTAssertEqual(EngineBlast.strength(throttle: 1, height: 40), 0)
        XCTAssertEqual(EngineBlast.strength(throttle: 0, height: 5), 0)
        XCTAssertGreaterThan(EngineBlast.strength(throttle: 0.5, height: 29), 0)
        var last = 0.0
        for h in stride(from: 31.0, through: 2, by: -1) {
            let s = EngineBlast.strength(throttle: 0.6, height: h)
            XCTAssertGreaterThanOrEqual(s, last)
            last = s
        }
        XCTAssertGreaterThan(EngineBlast.strength(throttle: 1, height: 5), EngineBlast.strength(throttle: 0.3, height: 5))
        XCTAssertLessThanOrEqual(EngineBlast.strength(throttle: 1, height: 0), 1)
    }

    func testThrustAxisMeetsSlopingGround() {
        // Ground rising 1 in 10 along x; a lander tilted 20° towards +x
        let slope: (Double, Double) -> Double = { x, _ in 0.1 * x }
        let tilt = simd_quatd(angle: -20 * .pi / 180, axis: [0, 0, 1])
        let state = EngineBlast.state(landerPosition: [0, 12, 0], orientation: tilt, throttle: 0.8, ground: slope)
        let b = try! XCTUnwrap(state)
        XCTAssertEqual(b.center.y, 0.1 * b.center.x, accuracy: 0.02)
        XCTAssertLessThan(b.center.x, -1)       // the exhaust points away from the lean
        XCTAssertGreaterThan(b.height, 9)
        XCTAssertLessThan(b.height, 12)
        XCTAssertNil(EngineBlast.state(landerPosition: [0, 60, 0], orientation: tilt, throttle: 0.8, ground: slope))
    }

    func testBlastGrainsLeaveLowFastAndOutward() {
        let field = DustField(capacity: 4096)
        let blast = BlastState(center: [10, 0, -5], height: 4, strength: 1)
        var carry = 0.0
        EngineBlast.emit(into: field, blast: blast, dt: 0.1, carry: &carry, ground: level)
        XCTAssertEqual(Double(field.emitted), EngineBlast.grainRate * 0.1, accuracy: 1)
        for g in field.grains.prefix(field.emitted) {
            let p = field.anchor + SIMD3<Double>(Double(g.originX), Double(g.originY), Double(g.originZ))
            let out = SIMD2(p.x - 10, p.z + 5)
            let v = SIMD2(Double(g.velocityX), Double(g.velocityZ))
            XCTAssertGreaterThan(simd_dot(simd_normalize(out), simd_normalize(v)), 0.99)
            XCTAssertGreaterThan(simd_length(v), 5)
            XCTAssertLessThan(Double(g.velocityY) / simd_length(v), 0.14)   // under 8° above the ground
            XCTAssertGreaterThan(g.life, 0)
            XCTAssertLessThanOrEqual(g.life, 3.5)
        }
    }

    func testWheelSprayTrailsARollingWheelOnly() {
        let field = DustField(capacity: 4096)
        var carry = 0.0
        WheelSpray.emit(into: field, contact: [0, 0, 0], forward: [0, 0, -1], axle: [1, 0, 0], normal: [0, 1, 0],
                        speed: 0.2, wheelRadius: 0.4, dt: 1, carry: &carry, ground: level)
        XCTAssertEqual(field.emitted, 0)
        WheelSpray.emit(into: field, contact: [0, 0, 0], forward: [0, 0, -1], axle: [1, 0, 0], normal: [0, 1, 0],
                        speed: 3.6, wheelRadius: 0.4, dt: 1, carry: &carry, ground: level)
        XCTAssertGreaterThan(field.emitted, 300)
        for g in field.grains.prefix(field.emitted) {
            // let go behind the contact patch (grain origins are stored relative to the field's anchor)
            XCTAssertGreaterThanOrEqual(Double(g.originZ) + field.anchor.z, 0)
            XCTAssertGreaterThan(g.velocityY, 0)             // thrown upward
            XCTAssertLessThan(-g.velocityZ, 3.6)             // slower than the rover: it falls behind
            XCTAssertLessThan(g.velocityY, 3.6)
        }
    }

    func testRoosterTailFlingsArcsOnlyAtSpeed() {
        func highest(speed: Double) -> (apex: Double, share: Double) {
            let field = DustField(capacity: 16384)
            var carry = 0.0
            WheelSpray.emit(into: field, contact: [0, 0, 0], forward: [0, 0, -1], axle: [1, 0, 0], normal: [0, 1, 0],
                            speed: speed, wheelRadius: 0.4, dt: 1, carry: &carry, ground: level)
            let grains = field.grains.prefix(field.emitted)
            let apexes = grains.map { Double($0.velocityY * $0.velocityY) / (2 * DustField.gravity) }
            let tall = apexes.filter { $0 > 0.8 }.count
            return (apexes.max() ?? 0, Double(tall) / Double(max(grains.count, 1)))
        }
        let full = highest(speed: 3.6)
        XCTAssertGreaterThan(full.apex, 1.2)          // clumps arc well above the wheels
        XCTAssertLessThan(full.apex, 2.6)
        XCTAssertGreaterThan(full.share, 0.005)
        XCTAssertLessThan(full.share, 0.08)            // most of it stays a low spray
        XCTAssertLessThan(highest(speed: 1.0).apex, 0.5)   // a crawl only dusts the wheels
    }
}

final class WheelTracksTests: XCTestCase {
    private func roll(_ tracks: WheelTracks, wheel: Int, from: SIMD3<Double>, to: SIMD3<Double>, step: Double = 0.03) {
        let distance = simd_length(to - from)
        let n = max(1, Int((distance / step).rounded()))
        for i in 0...n { tracks.record(wheel: wheel, contact: from + (to - from) * (Double(i) / Double(n))) }
    }

    private func live(_ tracks: WheelTracks) -> [TrackSegment] { tracks.segments.compactMap { $0 } }

    func testAStraightRunLaysAnUnbrokenRibbon() {
        let tracks = WheelTracks(capacity: 256)
        roll(tracks, wheel: 0, from: [0, 0, 0], to: [0, 0, -3])
        let laid = live(tracks)
        XCTAssertGreaterThan(laid.count, 15)
        XCTAssertLessThan(laid.count, 26)
        for (a, b) in zip(laid, laid.dropFirst()) {
            XCTAssertEqual(a.end, b.start)
            XCTAssertEqual(a.endAlong, b.startAlong, accuracy: 1e-12)
            XCTAssertEqual(a.endRight, b.startRight)
        }
        for s in laid {
            XCTAssertGreaterThanOrEqual(simd_length(s.end - s.start), WheelTracks.jointSpacing - 1e-9)
            // Rolling towards -Z, the wheel's right is +X
            XCTAssertEqual(s.startRight.x, 1, accuracy: 1e-9)
            XCTAssertEqual(s.endRight.x, 1, accuracy: 1e-9)
        }
        // The ribbon trails the wheel by no more than two joints
        XCTAssertGreaterThan(laid.last!.endAlong, 3 - 3 * WheelTracks.jointSpacing)
    }

    func testJointsTurnWithTheWheel() {
        let tracks = WheelTracks(capacity: 1024)
        // A quarter circle of radius 3 m, from heading -Z round to heading +X
        for i in 0...400 {
            let a = Double(i) / 400 * .pi / 2
            tracks.record(wheel: 0, contact: SIMD3<Double>(3 - 3 * cos(a), 0, -3 * sin(a)))
        }
        let laid = live(tracks)
        XCTAssertGreaterThan(laid.count, 30)
        for s in laid {
            // Across-track lies along the line to the turn centre at (3, 0, 0)
            let radial = simd_normalize(SIMD2(s.end.x - 3, s.end.z))
            XCTAssertEqual(abs(simd_dot(radial, s.endRight)), 1, accuracy: 0.01)
            XCTAssertEqual(simd_length(s.endRight), 1, accuracy: 1e-9)
        }
        XCTAssertEqual(laid.last!.endRight.y, 1, accuracy: 0.1)   // heading +X: right is +Z
    }

    func testLeavingTheGroundOrJumpingBreaksTheRibbon() {
        let tracks = WheelTracks(capacity: 256)
        roll(tracks, wheel: 1, from: [0, 0, 0], to: [0, 0, -1])
        tracks.record(wheel: 1, contact: nil)
        let afterHop = live(tracks).count
        roll(tracks, wheel: 1, from: [0, 0, -2], to: [0, 0, -3])
        tracks.record(wheel: 1, contact: [40, 0, 40])     // recovered somewhere else
        roll(tracks, wheel: 1, from: [40, 0, 40], to: [41, 0, 40])
        let laid = live(tracks)
        XCTAssertGreaterThan(laid.count, afterHop)
        XCTAssertFalse(laid.contains { simd_length($0.end - $0.start) > WheelTracks.maxStep })
        XCTAssertFalse(laid.contains { $0.start.z < -1.01 && $0.start.z > -1.99 })   // nothing across the hop
    }

    func testTheRearWheelReplacesTheFrontWheelsPrint() {
        let tracks = WheelTracks(capacity: 1024)
        roll(tracks, wheel: 0, from: [0, 0, 0], to: [0, 0, -4])
        let front = live(tracks).count
        // The rear wheel follows 2.3 m behind on the same line
        roll(tracks, wheel: 2, from: [0.01, 0, 2.3], to: [0.01, 0, -1.7])
        let laid = live(tracks)
        let rear = laid.filter { $0.wheel == 2 }
        XCTAssertGreaterThan(rear.count, 20)
        // No front print survives under the rear wheel's run (z from 2.3 to about -1.5)
        XCTAssertFalse(laid.contains { $0.wheel == 0 && $0.middle.z > -1.3 })
        // Beyond it the front print is still there
        XCTAssertTrue(laid.contains { $0.wheel == 0 && $0.middle.z < -2 })
        XCTAssertLessThan(laid.count, front + rear.count)
        XCTAssertEqual(tracks.liveCount, laid.count)
    }

    func testARearWheelRunningInsideTheFrontOneLeavesOnePrint() {
        let tracks = WheelTracks(capacity: 1024)
        roll(tracks, wheel: 0, from: [0, 0, 0], to: [0, 0, -4])
        // In a turn the rear wheel runs 15 cm inside the front one: the prints would half overlap
        roll(tracks, wheel: 2, from: [0.15, 0, 2.3], to: [0.15, 0, -1.7])
        XCTAssertFalse(live(tracks).contains { $0.wheel == 0 && $0.middle.z > -1.3 })
    }

    func testACrossingPrintCutsOnlyItsOwnWidthFromAnOlderOne() {
        let tracks = WheelTracks(capacity: 1024)
        roll(tracks, wheel: 0, from: [0, 0, 0], to: [0, 0, -4])
        roll(tracks, wheel: 1, from: [-2, 0, -2], to: [2, 0, -2])
        let cut = live(tracks).filter { $0.wheel == 0 && abs($0.middle.z + 2) < 0.4 }
        // The crossing track is 25 cm wide: the older one keeps its prints from 15 cm either side
        XCTAssertTrue(cut.contains { abs($0.middle.z + 2) < 0.25 && abs($0.middle.z + 2) > 0.12 })
    }

    func testALongSegmentReplacesOlderPrintsAlongItsWholeLength() {
        let tracks = WheelTracks(capacity: 256)
        roll(tracks, wheel: 0, from: [0, 0, 0], to: [0, 0, -2])
        let first = live(tracks).count
        // A fast pass back over the same line in steps of 1 m (a slow frame)
        tracks.record(wheel: 1, contact: [0.02, 0, 0.5])
        for z in stride(from: -0.5, through: -2.5, by: -1.0) { tracks.record(wheel: 1, contact: [0.02, 0, z]) }
        tracks.record(wheel: 1, contact: nil)
        let laid = live(tracks)
        XCTAssertTrue(laid.contains { $0.wheel == 1 })
        // Old prints under the long new pieces are gone, not only those near their middles
        XCTAssertFalse(laid.contains { $0.wheel == 0 && $0.middle.z < -0.1 && $0.middle.z > -1.9 })
        XCTAssertLessThan(laid.count, first)
    }

    func testTheRingForgetsTheOldestTracksAndReportsChanges() {
        let tracks = WheelTracks(capacity: 16)
        roll(tracks, wheel: 0, from: [0, 0, 0], to: [0, 0, -1])
        let first = Set(tracks.drainChanged())
        XCTAssertEqual(first.count, live(tracks).count)
        XCTAssertTrue(tracks.drainChanged().isEmpty)
        roll(tracks, wheel: 0, from: [0, 0, -1], to: [0, 0, -9])
        XCTAssertEqual(live(tracks).count, 16)
        XCTAssertEqual(tracks.liveCount, 16)
        XCTAssertFalse(live(tracks).contains { $0.start.z > -5 })
        tracks.clear()
        XCTAssertEqual(tracks.liveCount, 0)
        XCTAssertEqual(tracks.drainChanged().count, 16)
    }
}
