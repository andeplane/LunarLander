import XCTest
import simd
@testable import QuietMoonCore

/// Mirrors src/rendering/viewAdaptation.spec.ts.
final class ViewAdaptationTests: XCTestCase {
    private let sun = simd_normalize(SIMD3<Double>(1, 0.45, 0))
    private let earth = simd_normalize(SIMD3<Double>(-1, 0.7, 0.3))
    private let away = simd_normalize(SIMD3<Double>(-1, 0.1, 0))

    private func view(_ forward: SIMD3<Double>, sunFade: Double = 1, earth: SIMD3<Double>? = nil) -> ViewAdaptation.View {
        ViewAdaptation.View(forward: simd_normalize(forward), fovY: 70 * .pi / 180, aspect: 16.0 / 9.0,
                            sunDirection: sun, sunHorizonFade: sunFade, earthDirection: earth ?? self.earth)
    }

    func testSunCentredIsBrightAndFadesPastTheFrame() {
        XCTAssertEqual(ViewAdaptation.targetLevels(view(sun)).sun, 1, accuracy: 0.01)
        XCTAssertEqual(ViewAdaptation.targetLevels(view(away)).sun, 0)
        XCTAssertEqual(ViewAdaptation.targetLevels(view(sun, sunFade: 0)).sun, 0)
        XCTAssertEqual(ViewAdaptation.targetLevels(view(sun, sunFade: 0)).ground, 0)
    }

    func testSweepAcrossTheSunHasNoSteps() {
        var previous = ViewAdaptation.targetLevels(view([cos(-1.5), 0.45, sin(-1.5)])).sun
        for a in stride(from: -1.5, through: 1.5, by: 0.01) {
            let current = ViewAdaptation.targetLevels(view([cos(a), 0.45, sin(a)])).sun
            XCTAssertLessThan(abs(current - previous), 0.05)
            previous = current
        }
    }

    func testEarthFollowsItsPhase() {
        let full = ViewAdaptation.targetLevels(view(earth)).earth
        let newEarth = simd_normalize(SIMD3<Double>(1, 0.5, 0.1))
        XCTAssertGreaterThan(full, 0.7)
        XCTAssertLessThan(ViewAdaptation.targetLevels(view(newEarth, earth: newEarth)).earth, 0.3)
    }

    func testMoreGroundLookingDown() {
        let down = ViewAdaptation.targetLevels(view([0, -1, -0.2])).ground
        let up = ViewAdaptation.targetLevels(view([0, 1, -0.2])).ground
        XCTAssertGreaterThan(down, up)
        XCTAssertGreaterThan(up, 0)
    }

    func testOutputs() {
        XCTAssertEqual(ViewAdaptation.output(.init(sun: 0, earth: 0, ground: 0)), .neutral)
        XCTAssertEqual(ViewAdaptation.output(.init(sun: 1, earth: 0, ground: 0)).exposureScale,
                       pow(2, -ViewAdaptation.sunStops), accuracy: 1e-9)
        XCTAssertEqual(ViewAdaptation.output(.init(sun: 0, earth: 1, ground: 0)).exposureScale,
                       pow(2, -ViewAdaptation.earthStops), accuracy: 1e-9)
        let day = ViewAdaptation.output(.init(sun: 0, earth: 0, ground: 0.9)).starVisibility
        let glare = ViewAdaptation.output(.init(sun: 1, earth: 0, ground: 0.9)).starVisibility
        XCTAssertLessThan(day, 0.4)
        XCTAssertLessThan(glare, day)
        XCTAssertGreaterThanOrEqual(glare, ViewAdaptation.starFloor)
    }

    func testSmoothDampNeverOvershoots() {
        for dt in [1.0 / 120, 1.0 / 30, 0.25] {
            var x = 0.0, v = 0.0
            for _ in 0..<Int(5 / dt) {
                (x, v) = ViewAdaptation.smoothDamp(x, 1, velocity: v, smoothTime: 0.3, dt: dt)
                XCTAssertLessThanOrEqual(x, 1)
            }
            XCTAssertEqual(x, 1, accuracy: 1e-3)
        }
    }

    func testEasesAndStopsDownFasterThanItOpensUp() {
        var a = ViewAdaptation()
        let first = a.update(view(away), dt: 1.0 / 60).exposureScale
        XCTAssertEqual(first, ViewAdaptation.output(ViewAdaptation.targetLevels(view(away))).exposureScale, accuracy: 1e-12)
        let step = a.update(view(sun), dt: 1.0 / 60).exposureScale
        XCTAssertLessThan(step, first)
        XCTAssertGreaterThan(step, 0.9 * first)
        for _ in 0..<120 { a.update(view(sun), dt: 1.0 / 60) }
        XCTAssertEqual(a.output.exposureScale, pow(2, -ViewAdaptation.sunStops), accuracy: 0.05)

        var toSun = ViewAdaptation(), fromSun = ViewAdaptation()
        toSun.update(view(away), dt: 0)
        fromSun.update(view(sun), dt: 0)
        for _ in 0..<18 {
            toSun.update(view(sun), dt: 1.0 / 60)
            fromSun.update(view(away), dt: 1.0 / 60)
        }
        XCTAssertGreaterThan(toSun.levels!.sun, 1 - fromSun.levels!.sun)
    }

    func testOffIsNeutral() {
        var a = ViewAdaptation()
        a.enabled = false
        XCTAssertEqual(a.update(view(sun), dt: 1.0 / 60), .neutral)
    }
}
