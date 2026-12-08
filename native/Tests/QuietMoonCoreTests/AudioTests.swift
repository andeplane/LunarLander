import XCTest
@testable import QuietMoonCore

final class AudioTests: XCTestCase {
    private func render(_ synth: LanderSynth, seconds: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * synth.sampleRate))
        out.withUnsafeMutableBufferPointer { p in
            var at = 0
            while at < p.count {
                let n = min(512, p.count - at)
                synth.render(into: p.baseAddress! + at, frames: n)
                at += n
            }
        }
        return out
    }

    private func rms(_ s: ArraySlice<Float>) -> Double {
        (s.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(s.count, 1))).squareRoot()
    }

    func testEngineFollowsThrottle() {
        let synth = LanderSynth(sampleRate: 48_000)
        XCTAssertLessThan(rms(render(synth, seconds: 0.2)[...]), 1e-4, "idle synth is silent")
        synth.update(throttle: 0.2, rcs: 0)
        let low = rms(render(synth, seconds: 0.6).suffix(9600))
        synth.update(throttle: 1, rcs: 0)
        let high = rms(render(synth, seconds: 0.6).suffix(9600))
        XCTAssertGreaterThan(low, 0.005)
        XCTAssertGreaterThan(high, low * 1.3, "more throttle is louder")
        synth.silence()
        XCTAssertLessThan(rms(render(synth, seconds: 0.3).suffix(4800)), 0.01, "silence cuts the engine")
    }

    func testCrashIsLoudBoundedAndDecays() {
        let synth = LanderSynth(sampleRate: 48_000)
        synth.crash()
        let out = render(synth, seconds: 3.5)
        XCTAssertFalse(out.contains { !$0.isFinite })
        XCTAssertLessThan(out.map { abs($0) }.max() ?? 0, 1, "soft-limited, never clipped")
        XCTAssertGreaterThan(rms(out.prefix(9600)), 0.1, "the bang is loud")
        XCTAssertLessThan(rms(out.suffix(4800)), 0.01, "and gone after the tail")
    }

    func testMuteSilencesTouchdown() {
        let synth = LanderSynth(sampleRate: 48_000, muted: true)
        synth.touchdown(impactSpeed: 2)
        XCTAssertLessThan(rms(render(synth, seconds: 0.5)[...]), 1e-4)
    }
}

final class HighScoreTests: XCTestCase {
    func testRecordsBestScoreAndStars() {
        let suite = "quietmoon.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HighScoreStore(defaults: defaults)
        XCTAssertNil(store.best(mission: 2))
        XCTAssertEqual(store.highestCompletedMission(), -1)
        XCTAssertTrue(store.record(mission: 2, score: 800, stars: 3))
        XCTAssertFalse(store.record(mission: 2, score: 700, stars: 1))
        XCTAssertEqual(store.best(mission: 2), MissionBest(score: 800, stars: 3))
        XCTAssertTrue(store.record(mission: 2, score: 900, stars: 2))
        XCTAssertEqual(store.best(mission: 2), MissionBest(score: 900, stars: 3))
        XCTAssertEqual(store.highestCompletedMission(), 2)
        // Same JSON layout as the web game's localStorage entry
        XCTAssertEqual(defaults.string(forKey: HighScoreStore.storageKey)?.contains("\"missions\""), true)
    }
}
