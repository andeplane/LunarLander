import XCTest
@testable import QuietMoonCore

final class ToneCurveTests: XCTestCase {
    private let inputs = stride(from: 0.0, through: 200.0, by: 0.01).map { $0 }

    func testSDRPeakIsPlainACES() {
        for v in inputs where v < 20 {
            XCTAssertEqual(ToneCurve.extended(v, peak: 1), ToneCurve.aces(v), accuracy: 0)
        }
        XCTAssertEqual(ToneCurve.aces(0.18), 0.1056, accuracy: 0.001, "mid grey stays where the web game puts it")
    }

    func testShadowsAndMidTonesMatchSDR() {
        for peak in [1.2, 2.0, 4.0, 16.0] {
            for v in inputs where v <= ToneCurve.knee {
                XCTAssertEqual(ToneCurve.extended(v, peak: peak), ToneCurve.aces(v), accuracy: 0)
            }
        }
    }

    func testMonotonicAndBoundedByPeak() {
        for peak in [1.0, 1.1, 1.5, 2.0, 4.0, 8.0, 16.0] {
            var last = -1.0
            for v in inputs {
                let y = ToneCurve.extended(v, peak: peak)
                // Once the shoulder has saturated, the blend's last bit wobbles by an ulp or two
                XCTAssertGreaterThanOrEqual(y, last - 1e-12 * peak, "peak \(peak) at \(v)")
                // Hill's fit itself overshoots white by 1.6 % far up the curve; the shader clamps
                XCTAssertLessThanOrEqual(y, peak * 1.017)
                last = y
            }
            if peak >= ToneCurve.fullHDRHeadroom {
                XCTAssertGreaterThan(last, peak * 0.97, "the brightest inputs reach the display peak")
            }
        }
    }

    func testSmoothAtTheKnee() {
        let e = 1e-6
        for peak in [1.5, 4.0, 16.0] {
            let below = (ToneCurve.extended(ToneCurve.knee, peak: peak) - ToneCurve.extended(ToneCurve.knee - e, peak: peak)) / e
            let above = (ToneCurve.extended(ToneCurve.knee + e, peak: peak) - ToneCurve.extended(ToneCurve.knee, peak: peak)) / e
            XCTAssertEqual(below, above, accuracy: 1e-3)
            XCTAssertEqual(below, ToneCurve.acesSlope(ToneCurve.knee), accuracy: 1e-3)
        }
    }

    func testHighlightsGainRangeWithHeadroom() {
        // An input the SDR curve squeezes under white keeps climbing on an HDR display
        XCTAssertLessThan(ToneCurve.extended(4, peak: 1), 1)
        XCTAssertGreaterThan(ToneCurve.extended(4, peak: 4), 2)
        XCTAssertGreaterThan(ToneCurve.extended(4, peak: 8), ToneCurve.extended(4, peak: 4))
        // The blend is continuous as the system ramps the headroom up from 1
        XCTAssertEqual(ToneCurve.extended(4, peak: 1.0001), ToneCurve.extended(4, peak: 1), accuracy: 1e-3)
    }

    func testExposureBoostFadesInWithHeadroom() {
        XCTAssertEqual(ToneCurve.hdrExposureBoost(brightness: 1.4, peak: 1), 1)
        XCTAssertEqual(ToneCurve.hdrExposureBoost(brightness: 1.4, peak: 1.5), 1.2, accuracy: 1e-9)
        XCTAssertEqual(ToneCurve.hdrExposureBoost(brightness: 1.4, peak: 6), 1.4, accuracy: 1e-9)
    }

    func testRenderSize() {
        XCTAssertTrue(ToneCurve.renderSize(output: (3456, 2234), scale: 1) == (3456, 2234))
        XCTAssertTrue(ToneCurve.renderSize(output: (3456, 2234), scale: 0.75) == (2592, 1676))
        XCTAssertTrue(ToneCurve.renderSize(output: (3456, 2234), scale: 0.5) == (1728, 1117))
        XCTAssertTrue(ToneCurve.renderSize(output: (100, 40), scale: 0.01) == (25, 16), "scale and size are clamped")
    }
}
