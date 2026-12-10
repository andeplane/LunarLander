// First-run tips: seen when shown, and a clock that stops with the game.

import XCTest
@testable import QuietMoonCore

final class TipsTests: XCTestCase {
    private let three = ["one", "two", "three"]
    private let frame = 1.0 / 60

    /// Runs `seconds` of frames and returns every seen count the sequence reported.
    @discardableResult
    private func run(_ tips: inout TipSequence, seconds: Double, running: Bool = true) -> [Int] {
        var reported: [Int] = []
        for _ in 0..<Int((seconds / frame).rounded()) {
            if let seen = tips.advance(dt: frame, running: running) { reported.append(seen) }
        }
        return reported
    }

    func testShowsEachTipForSixSecondsThenNothing() {
        var tips = TipSequence()
        tips.queue(three, seen: 0)
        XCTAssertNil(tips.current)
        XCTAssertEqual(tips.advance(dt: frame, running: true), 1)
        XCTAssertEqual(tips.current, "one")
        run(&tips, seconds: 5.5)
        XCTAssertEqual(tips.current, "one")
        run(&tips, seconds: 1)
        XCTAssertEqual(tips.current, "two")
        run(&tips, seconds: 6)
        XCTAssertEqual(tips.current, "three")
        run(&tips, seconds: 6.1)
        XCTAssertNil(tips.current)
        XCTAssertEqual(tips.seen, 3)
        XCTAssertEqual(run(&tips, seconds: 20), [])
    }

    func testATipIsSeenWhenItIsPutUpNotWhenQueued() {
        var tips = TipSequence()
        tips.queue(three, seen: 0)
        XCTAssertEqual(tips.seen, 0)
        XCTAssertEqual(run(&tips, seconds: 1), [1])
        XCTAssertEqual(run(&tips, seconds: 6), [2])
        // Leaving now: the third was never shown
        tips.clear()
        XCTAssertNil(tips.current)
        XCTAssertEqual(tips.seen, 2)
        XCTAssertEqual(tips.pending, [])
        // Next time only the rest is queued
        tips.queue(three, seen: tips.seen)
        XCTAssertEqual(tips.pending, ["three"])
        XCTAssertEqual(run(&tips, seconds: 1), [3])
        XCTAssertEqual(tips.current, "three")
    }

    func testTheClockStopsWhileTheGameIsStopped() {
        var tips = TipSequence()
        tips.queue(three, seen: 0)
        // Behind an intro panel nothing is shown yet
        XCTAssertEqual(run(&tips, seconds: 30, running: false), [])
        XCTAssertNil(tips.current)
        run(&tips, seconds: 3)
        XCTAssertEqual(tips.current, "one")
        // A minute on the pause screen or in photo mode uses none of its time
        XCTAssertEqual(run(&tips, seconds: 60, running: false), [])
        XCTAssertEqual(tips.current, "one")
        run(&tips, seconds: 2.5)
        XCTAssertEqual(tips.current, "one")
        run(&tips, seconds: 1)
        XCTAssertEqual(tips.current, "two")
    }

    func testQueueSkipsWhatWasSeenAndClampsBadCounts() {
        var tips = TipSequence()
        tips.queue(three, seen: 3)
        XCTAssertEqual(tips.pending, [])
        XCTAssertEqual(run(&tips, seconds: 1), [])
        XCTAssertNil(tips.current)
        tips.queue(three, seen: 99)
        XCTAssertEqual(tips.pending, [])
        XCTAssertEqual(tips.seen, 3)
        tips.queue(three, seen: -4)
        XCTAssertEqual(tips.pending, three)
        XCTAssertEqual(tips.seen, 0)
    }

    func testALongFrameShowsOneTipNotTwo() {
        var tips = TipSequence()
        tips.queue(three, seen: 0)
        XCTAssertEqual(tips.advance(dt: 30, running: true), 1)
        XCTAssertEqual(tips.current, "one")
        XCTAssertEqual(tips.advance(dt: 0.1, running: true), nil)
        XCTAssertEqual(tips.current, "one")
    }

    // MARK: Stored progress

    func testProgressCountsPerMode() {
        let progress = TipProgress(store: InMemoryPreferenceStore())
        XCTAssertEqual(progress.seen(mode: "explore", total: 3), 0)
        progress.markSeen(2, mode: "explore", total: 3)
        XCTAssertEqual(progress.seen(mode: "explore", total: 3), 2)
        XCTAssertEqual(progress.seen(mode: "rover", total: 3), 0)
        progress.markSeen(7, mode: "rover", total: 3)
        XCTAssertEqual(progress.seen(mode: "rover", total: 3), 3)
    }

    func testProgressHonoursTheOldSeenFlag() {
        // Builds before this one stored a flag as soon as the tips were queued
        let store = InMemoryPreferenceStore()
        store.setFlag(true, TipProgress.legacyKey("lander"))
        let progress = TipProgress(store: store)
        XCTAssertEqual(progress.seen(mode: "lander", total: 3), 3)
        XCTAssertEqual(progress.seen(mode: "explore", total: 3), 0)
    }

    func testFinishingSetsTheOldFlagAndResetClearsBoth() {
        let store = InMemoryPreferenceStore()
        let progress = TipProgress(store: store)
        progress.markSeen(1, mode: "rover", total: 3)
        XCTAssertFalse(store.flag(TipProgress.legacyKey("rover")))
        progress.markSeen(3, mode: "rover", total: 3)
        XCTAssertTrue(store.flag(TipProgress.legacyKey("rover")))
        progress.reset(modes: ["rover", "lander"])
        XCTAssertEqual(progress.seen(mode: "rover", total: 3), 0)
        XCTAssertFalse(store.flag(TipProgress.legacyKey("rover")))
    }

    func testShowTipsAgainRestartsARunningSequence() {
        var tips = TipSequence()
        tips.queue(three, seen: 0)
        XCTAssertEqual(run(&tips, seconds: 7), [1, 2])
        // The player resets the tips with the second one on screen: the count starts over
        tips.rewind(three)
        XCTAssertNil(tips.current)
        XCTAssertEqual(tips.seen, 0)
        XCTAssertEqual(tips.advance(dt: frame, running: true), 1)
        XCTAssertEqual(tips.current, "one")
        // A finished sequence is left alone
        var done = TipSequence()
        done.queue(three, seen: 3)
        run(&done, seconds: 1)
        done.rewind(three)
        XCTAssertNil(done.current)
        XCTAssertEqual(done.seen, 3)
        XCTAssertEqual(run(&done, seconds: 10), [])
    }
}
