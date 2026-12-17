// Keyboard highlight on the menus.

import XCTest
@testable import QuietMoonCore

private enum Entry: Equatable {
    case play, settings, quit
    case resume, mainMenu
}

final class MenuNavigatorTests: XCTestCase {
    private typealias Nav = MenuNavigator<Entry>
    private let main: [Entry] = [.play, .settings, .quit]

    private func navigator(_ items: [Entry]) -> Nav {
        var nav = Nav()
        nav.show(items)
        return nav
    }

    func testOpensWithoutAHighlight() {
        let nav = navigator(main)
        XCTAssertNil(nav.highlighted)
        XCTAssertEqual(nav.items, main)
    }

    func testDownPicksTheFirstEntryAndUpTheLast() {
        var nav = navigator(main)
        nav.move(by: 1)
        XCTAssertEqual(nav.highlighted, .play)
        nav = navigator(main)
        nav.move(by: -1)
        XCTAssertEqual(nav.highlighted, .quit)
    }

    func testMovesAndWrapsBothWays() {
        var nav = navigator(main)
        var seen: [Entry?] = []
        for _ in 0..<4 { nav.move(by: 1); seen.append(nav.highlighted) }
        XCTAssertEqual(seen, [.play, .settings, .quit, .play])
        nav.move(by: -1)
        XCTAssertEqual(nav.highlighted, .quit)
        nav.move(by: -1)
        XCTAssertEqual(nav.highlighted, .settings)
    }

    func testReturnActivatesTheHighlightedEntryOnly() {
        var nav = navigator(main)
        // No highlight: Return is left to the screen's own shortcut (Play on the main menu)
        XCTAssertNil(nav.press(Nav.Keys(activate: true)))
        XCTAssertNil(nav.press(Nav.Keys(down: true)))
        XCTAssertNil(nav.press(Nav.Keys(down: true)))
        XCTAssertEqual(nav.press(Nav.Keys(activate: true)), .settings)
        // Activating does not move it
        XCTAssertEqual(nav.highlighted, .settings)
    }

    func testAMoveAndReturnInOneFrameActInThatOrder() {
        var nav = navigator(main)
        XCTAssertEqual(nav.press(Nav.Keys(up: true, activate: true)), .quit)
    }

    func testTabStepsDownAndShiftTabUp() {
        XCTAssertEqual(Nav.Keys(tab: true).step, 1)
        XCTAssertEqual(Nav.Keys(tab: true, shift: true).step, -1)
        XCTAssertEqual(Nav.Keys(down: true).step, 1)
        XCTAssertEqual(Nav.Keys(up: true).step, -1)
        // Shift alone, or with an arrow, changes nothing
        XCTAssertEqual(Nav.Keys(shift: true).step, 0)
        XCTAssertEqual(Nav.Keys(down: true, shift: true).step, 1)
        XCTAssertEqual(Nav.Keys(up: true, down: true).step, 0)
        var nav = navigator(main)
        XCTAssertNil(nav.press(Nav.Keys(tab: true)))
        XCTAssertEqual(nav.highlighted, .play)
        XCTAssertNil(nav.press(Nav.Keys(tab: true, shift: true)))
        XCTAssertEqual(nav.highlighted, .quit)
    }

    func testAnotherScreenDropsTheHighlight() {
        var nav = navigator(main)
        nav.move(by: 1)
        nav.show([.resume, .settings, .mainMenu])
        XCTAssertNil(nav.highlighted)
        XCTAssertNil(nav.press(Nav.Keys(activate: true)))
        nav.move(by: 1)
        XCTAssertEqual(nav.highlighted, .resume)
    }

    func testShowingTheSameScreenAgainKeepsTheHighlight() {
        var nav = navigator(main)
        nav.move(by: 1)
        nav.move(by: 1)
        nav.show(main)
        XCTAssertEqual(nav.highlighted, .settings)
    }

    func testAScreenWithoutEntriesIgnoresTheKeys() {
        var nav = navigator([])
        XCTAssertNil(nav.press(Nav.Keys(down: true, activate: true)))
        XCTAssertNil(nav.highlighted)
    }

    func testClearHandsTheMenuBackToTheMouse() {
        var nav = navigator(main)
        nav.move(by: 1)
        nav.clear()
        XCTAssertNil(nav.highlighted)
        XCTAssertEqual(nav.items, main)
        // The keyboard starts again from the top
        nav.move(by: 1)
        XCTAssertEqual(nav.highlighted, .play)
    }

    func testOnlyARealMouseMovementTakesOver() {
        XCTAssertFalse(MenuPointer.takesOver(fromX: 100, fromY: 100, toX: 100, toY: 100))
        XCTAssertFalse(MenuPointer.takesOver(fromX: 100, fromY: 100, toX: 101, toY: 101))
        XCTAssertTrue(MenuPointer.takesOver(fromX: 100, fromY: 100, toX: 103, toY: 100))
        XCTAssertTrue(MenuPointer.takesOver(fromX: 100, fromY: 100, toX: 98, toY: 97))
    }
}
