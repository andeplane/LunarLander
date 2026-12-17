// The rover's panel and HUD readings (RoverPanel.ts update(), RoverHUD.ts update()).

import XCTest
import simd
@testable import QuietMoonCore

final class RoverInstrumentsTests: XCTestCase {
    func testPanelReadingRoundsLikeTheWeb() {
        // kmh = round(|speed| * 36) / 10, heading = (round(bearing) + 360) % 360, meters = round(trip)
        let r = RoverPanelReading(speed: -2.5, bearingDegrees: -90.4, trip: 123.5)
        XCTAssertEqual(r.speedTenths, 90)
        XCTAssertEqual(r.kmh, 9, accuracy: 1e-12)
        XCTAssertEqual(r.heading, 270)
        XCTAssertEqual(r.meters, 124)
        XCTAssertEqual(r.headingText, "270")
        XCTAssertEqual(r.distanceText, "0124")

        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: 359.6, trip: 0).headingText, "000")
        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: -0.4, trip: 0).headingText, "000")
        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: 180, trip: 0).headingText, "180")
        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: -180, trip: 0).headingText, "180")
        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: 7.5, trip: 9.4).headingText, "008")
        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: 0, trip: 9.4).distanceText, "0009")
        XCTAssertEqual(RoverPanelReading(speed: 0, bearingDegrees: 0, trip: 12345.2).distanceText, "12345")
        XCTAssertEqual(RoverPanelReading.zero, RoverPanelReading(speed: 0.001, bearingDegrees: 0.3, trip: 0.2))
    }

    func testPanelChangesOnlyWhenAReadingChanges() {
        // Same tenth of a km/h, same degree, same metre: nothing to redraw
        let a = RoverPanelReading(speed: 1.000, bearingDegrees: 45.2, trip: 10.2)
        XCTAssertEqual(a, RoverPanelReading(speed: 1.001, bearingDegrees: 44.6, trip: 9.6))
        XCTAssertEqual(a, RoverPanelReading(speed: -1.000, bearingDegrees: 45.2, trip: 10.2))
        // 0.1 km/h is 1/36 m/s
        XCTAssertNotEqual(a, RoverPanelReading(speed: 1.0 + 1.0 / 36, bearingDegrees: 45.2, trip: 10.2))
        XCTAssertNotEqual(a, RoverPanelReading(speed: 1.000, bearingDegrees: 45.6, trip: 10.2))
        XCTAssertNotEqual(a, RoverPanelReading(speed: 1.000, bearingDegrees: 45.2, trip: 10.6))

        // A steady drive repaints far less often than it is sampled
        var last: RoverPanelReading?, changes = 0
        for step in 0..<600 {
            let t = Double(step) / 60
            let reading = RoverPanelReading(speed: 3.9, bearingDegrees: 30, trip: 3.9 * t)
            if reading != last { changes += 1; last = reading }
        }
        XCTAssertEqual(changes, 40)   // once at the start, then once per metre of 39 m
    }

    func testNeedleSweepsTheDial() {
        // 145° at rest, 12.5° per km/h, pegged at 20 km/h (canvas angles: clockwise, y down)
        let rest = RoverPanelReading.zero
        XCTAssertEqual(rest.needleAngle, 145 * .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(rest.needleTip.x, 156 + 54 * cos(145 * .pi / 180), accuracy: 1e-9)
        XCTAssertEqual(rest.needleTip.y, 174 + 54 * sin(145 * .pi / 180), accuracy: 1e-9)
        XCTAssertLessThan(rest.needleTip.x, RoverPanelLayout.dialCenter.x)   // lower left
        XCTAssertGreaterThan(rest.needleTip.y, RoverPanelLayout.dialCenter.y)

        let ten = RoverPanelReading(speed: 10 / 3.6, bearingDegrees: 0, trip: 0)
        XCTAssertEqual(ten.needleAngle, 270 * .pi / 180, accuracy: 1e-12)   // straight up
        XCTAssertEqual(ten.needleTip.x, 156, accuracy: 1e-9)
        XCTAssertEqual(ten.needleTip.y, 174 - 54, accuracy: 1e-9)
        // The needle lies along the tick of its speed
        let tick = RoverPanelLayout.tickDirection(10)
        XCTAssertEqual(simd_dot(tick, simd_normalize(ten.needleTip - RoverPanelLayout.dialCenter)), 1, accuracy: 1e-12)

        let top = RoverPanelReading(speed: 3.9, bearingDegrees: 0, trip: 0)   // the governed 14 km/h
        XCTAssertEqual(top.kmh, 14, accuracy: 1e-12)
        XCTAssertEqual(top.needleAngle, (145 + 12.5 * 14) * .pi / 180, accuracy: 1e-12)

        let pegged = RoverPanelReading(speed: 30 / 3.6, bearingDegrees: 0, trip: 0)
        XCTAssertEqual(pegged.needleAngle, RoverPanelReading(speed: 20 / 3.6, bearingDegrees: 0, trip: 0).needleAngle, accuracy: 1e-12)
        XCTAssertEqual(pegged.needleAngle, 395 * .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(simd_distance(pegged.needleTip, RoverPanelLayout.dialCenter), RoverPanelLayout.needleLength, accuracy: 1e-9)
        XCTAssertLessThan(RoverPanelLayout.needleLength, RoverPanelLayout.dialRadius)
    }

    func testPanelFollowsTheSimulatedRover() {
        final class Flat: RoverGround {
            func height(_ x: Double, _ z: Double) -> Double { 0 }
            func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) { (p.y, [0, 1, 0]) }
        }
        // Facing east (+X): bearing 90°
        let rover = RoverBody(ground: Flat(), spawn: [0, 0.71, 0], yaw: -.pi / 2)
        func reading() -> RoverPanelReading {
            RoverPanelReading(speed: rover.speed, bearingDegrees: rover.bearing * 180 / .pi, trip: rover.distance)
        }
        for _ in 0..<120 { rover.step(dt: 1.0 / 60) }
        XCTAssertEqual(reading(), RoverPanelReading(speed: 0, bearingDegrees: 90, trip: 0))
        rover.throttle = 1
        for _ in 0..<600 { rover.step(dt: 1.0 / 60) }
        let moving = reading()
        XCTAssertEqual(moving.heading, 90)
        XCTAssertGreaterThan(moving.kmh, 11)
        XCTAssertLessThan(moving.kmh, 14.5)
        XCTAssertEqual(Double(moving.meters), rover.position.x, accuracy: 1.5)
        XCTAssertGreaterThan(moving.needleAngle, RoverPanelReading.zero.needleAngle + 2)
        // Reversing reads as speed too
        rover.throttle = -1
        for _ in 0..<600 { rover.step(dt: 1.0 / 60) }
        XCTAssertLessThan(rover.speed, -1)
        XCTAssertGreaterThan(reading().kmh, 3.6)
    }

    func testHUDText() {
        XCTAssertEqual(RoverHUDText.speed(0), "0.0")
        XCTAssertEqual(RoverHUDText.speed(3.9), "14.0")
        XCTAssertEqual(RoverHUDText.speed(-1.65), "5.9")
        XCTAssertEqual(RoverHUDText.trip(0), "0 m")
        XCTAssertEqual(RoverHUDText.trip(999.4), "999 m")
        XCTAssertEqual(RoverHUDText.trip(999.6), "1000 m")
        XCTAssertEqual(RoverHUDText.trip(1000), "1.00 km")
        XCTAssertEqual(RoverHUDText.trip(12345), "12.35 km")
        XCTAssertEqual(RoverHUDText.heading(0), "000°")
        XCTAssertEqual(RoverHUDText.heading(45.4), "045°")
        XCTAssertEqual(RoverHUDText.heading(359.7), "000°")
        XCTAssertEqual(RoverHUDText.heading(-90), "270°")
    }

    func testBacklightMaskGoesIntoAlphaInverted() throws {
        // Two BGRX pixels: one unlit, one fully backlit, one half
        let pixels: [UInt8] = [10, 20, 30, 99, 40, 50, 60, 99, 70, 80, 90, 99]
        let out = try XCTUnwrap(RoverPanelBacklight.encode(pixels: pixels, mask: [0, 255, 128]))
        XCTAssertEqual(out, [10, 20, 30, 255, 40, 50, 60, 0, 70, 80, 90, 127])
        // An ordinary opaque map has no backlight; the mask comes back out of the alpha
        XCTAssertEqual(RoverPanelBacklight.backlit(alpha: 255), 0)
        XCTAssertEqual(RoverPanelBacklight.backlit(alpha: 0), 1)
        XCTAssertEqual(RoverPanelBacklight.backlit(alpha: RoverPanelBacklight.alpha(mask: 128)), 128.0 / 255, accuracy: 1e-12)
        // Sizes that do not match are refused
        XCTAssertNil(RoverPanelBacklight.encode(pixels: pixels, mask: [0, 255]))
        XCTAssertEqual(RoverPanelBacklight.encode(pixels: [], mask: []), [])
    }

    func testBacklightIsFaintBesideSunlight() {
        // A backlit white mark adds a small fraction of what the same mark reflects facing the sun
        let sun = 3.0
        let sunlitWhite = sun / Double.pi
        XCTAssertEqual(Double(RoverPanelBacklight.radiance(sunIntensity: sun)), RoverPanelBacklight.level * sunlitWhite, accuracy: 1e-6)
        XCTAssertEqual(RoverPanelBacklight.level, 0.08, accuracy: 1e-12)
        XCTAssertLessThanOrEqual(RoverPanelBacklight.level, 0.1)
        XCTAssertGreaterThan(RoverPanelBacklight.level, 0)
        XCTAssertEqual(RoverPanelBacklight.radiance(sunIntensity: 0), 0)
    }
}
