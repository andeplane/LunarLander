// Focus-loss pause, scroll routing, Explore speed and the --keys script.

import XCTest
@testable import QuietMoonCore

final class PlayInputTests: XCTestCase {
    // MARK: Pause when the window loses focus

    func testLosingFocusPausesWhatIsRunning() {
        // Flying the lander, flying in Explore, driving: all are `.playing` with nothing in front
        XCTAssertTrue(FocusLoss.pauses(FocusLoss.State(screen: .playing)))
    }

    func testMenusAndFrozenScreensStayAsTheyAre() {
        for screen in [PlayScreen.menu, .paused, .settings] {
            XCTAssertFalse(FocusLoss.pauses(FocusLoss.State(screen: screen)), "\(screen)")
        }
        // Photo mode is already frozen and stays photo mode
        XCTAssertFalse(FocusLoss.pauses(FocusLoss.State(screen: .photo)))
        // A mode's start panel, and the lander's briefing and debrief
        XCTAssertFalse(FocusLoss.pauses(FocusLoss.State(screen: .playing, intro: true)))
        XCTAssertFalse(FocusLoss.pauses(FocusLoss.State(screen: .playing, landerIdle: true)))
    }

    func testUnattendedRunsNeverPause() {
        // Autoplay, benchmark and headless runs
        XCTAssertFalse(FocusLoss.pauses(FocusLoss.State(screen: .playing, unattended: true)))
    }

    // MARK: Scroll wheel

    func testScrollDoesNothingInTheRover() {
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: false, exploring: false, driving: true), .nothing)
    }

    func testScrollRoutes() {
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: false, exploring: true, driving: false), .exploreSpeed)
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: false, exploring: false, driving: false), .chaseZoom)
        // Menus, pause and intro panels swallow it
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: true, exploring: true, driving: false), .nothing)
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: true, exploring: false, driving: false), .nothing)
        // Orbital descent, the low road and the walk on foot have their own cameras
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: false, exploring: false, driving: false, ownView: true), .nothing)
        XCTAssertEqual(ScrollTarget.route(photo: false, blocked: false, exploring: true, driving: false, ownView: true), .nothing)
        // Photo mode blocks the game but keeps its own speed control, in every mode
        XCTAssertEqual(ScrollTarget.route(photo: true, blocked: true, exploring: false, driving: true), .photoSpeed)
        XCTAssertEqual(ScrollTarget.route(photo: true, blocked: true, exploring: true, driving: false), .photoSpeed)
    }

    func testExploreSpeedIsClampedToTheWebRange() {
        XCTAssertEqual(ExploreSpeed.range, 1...1000)
        XCTAssertEqual(ExploreSpeed.scrolled(50, by: 10), 60, accuracy: 1e-12)
        XCTAssertEqual(ExploreSpeed.scrolled(50, by: -10), 40, accuracy: 1e-12)
        XCTAssertEqual(ExploreSpeed.scrolled(50, by: 0), 50)
        var speed = 50.0
        for _ in 0..<200 { speed = ExploreSpeed.scrolled(speed, by: 30) }
        XCTAssertEqual(speed, 1000)
        for _ in 0..<200 { speed = ExploreSpeed.scrolled(speed, by: -30) }
        XCTAssertEqual(speed, 1)
        // A huge flick the wrong way cannot go negative or stick at zero
        XCTAssertEqual(ExploreSpeed.scrolled(500, by: -1000), 1)
        XCTAssertEqual(ExploreSpeed.scrolled(1, by: 10), 1.2, accuracy: 1e-12)
    }

    // MARK: --keys script

    private typealias Event = InputScript.Event

    func testParsesPressesHoldsFocusLossAndScroll() throws {
        let script = try XCTUnwrap(InputScript("1:Return, 2.5:w~3,4:blur,6:scroll=-40"))
        XCTAssertEqual(script.events, [
            Event(time: 1, action: .press("return")),
            Event(time: 1 + InputScript.tapSeconds, action: .release("return")),
            Event(time: 2.5, action: .press("w")),
            Event(time: 4, action: .focusLoss),
            Event(time: 5.5, action: .release("w")),
            Event(time: 6, action: .scroll(-40)),
        ])
    }

    func testRejectsBadScripts() {
        for text in ["", "return", "x:return", "1:", "-1:return", "1:w~0", "1:w~x", "1:w~1~2", "1:scroll=abc", "1:return,,2:esc", "nan:esc"] {
            XCTAssertNil(InputScript(text), "\"\(text)\"")
        }
    }

    func testHandsOutEventsWhenTheirTimeComes() throws {
        var script = try XCTUnwrap(InputScript("1:down,2:return"))
        XCTAssertEqual(script.due(at: 0.5), [])
        XCTAssertEqual(script.due(at: 1.0), [Event(time: 1, action: .press("down"))])
        XCTAssertEqual(script.due(at: 1.01), [])
        XCTAssertEqual(script.due(at: 1.06), [Event(time: 1.05, action: .release("down"))])
        XCTAssertFalse(script.isFinished)
        XCTAssertEqual(script.due(at: 2.0).map(\.action), [.press("return")])
        XCTAssertEqual(script.due(at: 2.1).map(\.action), [.release("return")])
        XCTAssertTrue(script.isFinished)
        XCTAssertEqual(script.due(at: 99), [])
    }

    func testAStalledFrameStillGivesEveryPressItsOwnFrameInOrder() throws {
        // A loaded machine can jump seconds between frames: no press may be lost or reordered
        var script = try XCTUnwrap(InputScript("1:down,2:down,3:return"))
        XCTAssertEqual(script.due(at: 10).map(\.action), [.press("down")])
        XCTAssertEqual(script.due(at: 10).map(\.action), [.release("down"), .press("down")])
        XCTAssertEqual(script.due(at: 10).map(\.action), [.release("down"), .press("return")])
        XCTAssertEqual(script.due(at: 10).map(\.action), [.release("return")])
        XCTAssertTrue(script.isFinished)
    }

    func testEventsAtTheSameTimeKeepTheirWrittenOrder() throws {
        var script = try XCTUnwrap(InputScript("2:blur,1:scroll=5,1:up,1:scroll=-5"))
        XCTAssertEqual(script.due(at: 1).map(\.action), [.scroll(5), .press("up"), .scroll(-5)])
        XCTAssertEqual(script.due(at: 3).map(\.action), [.release("up"), .focusLoss])
    }

    func testShotNamesAreDistinctAndKeepTheOldShortForm() {
        XCTAssertEqual(ShotNames.names(times: [6, 9.5, 12.25, 120]),
                       ["ui_006.png", "ui_009.5.png", "ui_012.25.png", "ui_120.png"])
        // Times that used to round to the same tenth, and an exact repeat
        let names = ShotNames.names(times: [5.04, 5.06, 5.06])
        XCTAssertEqual(names, ["ui_005.04.png", "ui_005.06.png", "ui_005.06_2.png"])
        XCTAssertEqual(Set(names).count, names.count)
    }
}
