// Keyboard navigation of the main menu, the mode page and the pause screen:
// ↑/↓ or Tab move a highlight, Return activates the highlighted button. The
// highlight itself is MenuNavigator (QuietMoonCore); this file names the
// buttons and says what each one does, for the keyboard and the mouse alike.

import CoreGraphics
import QuietMoonCore

enum MenuItem: Equatable {
    // Main menu
    case play, settings, quit
    // Mode page: the story card, the modes, Back
    case campaign, mode(PlayMode), back
    // Pause screen
    case resume, restartCheckpoint, controls, photo, pauseSettings, mainMenu
}

extension FrontEndModel {
    /// The buttons of the screen that is up, top to bottom. Screens without an entry here
    /// (settings, a mode's start panel) keep their own keys.
    var menuItems: [MenuItem] {
        switch screen {
        case .menu:
            switch menuPage {
            case .main: return [.play, .settings, .quit]
            case .modes: return [.campaign, .mode(.explore), .mode(.lander), .mode(.orbit), .mode(.rover), .back]
            }
        case .paused:
            // The same buttons the pause screen shows, top to bottom
            return [.resume] + (campaignActive ? [.restartCheckpoint] : []) + [.controls]
                + (mode != .orbit ? [.photo] : []) + [.pauseSettings, .mainMenu]
        case .playing, .settings, .photo: return []
        }
    }

    /// Whether `item` is the highlighted button; nil while the mouse is in charge.
    func lit(_ item: MenuItem) -> Bool? { menu.highlighted.map { $0 == item } }

    /// What a button does, clicked or chosen with Return.
    func activate(_ item: MenuItem) {
        switch item {
        case .play: menuPage = .modes
        case .settings: settingsReturn = .menu; screen = .settings
        case .quit: quit()
        case .campaign: startCampaign(!hasSavedCampaign)
        case let .mode(mode): start(mode)
        case .back: hoverMode = nil; menuPage = .main
        case .resume: resume()
        case .restartCheckpoint: restartCheckpoint()
        case .controls: showControls = true; resume()
        case .photo: enterPhoto()
        case .pauseSettings: settingsReturn = .paused; screen = .settings
        case .mainMenu: mainMenu()
        }
    }

    /// One frame of menu keys. Returns true when the activate key was used up by the
    /// highlighted button (so it must not also act as a shortcut).
    func menuKeys(_ keys: MenuNavigator<MenuItem>.Keys) -> Bool {
        let items = menuItems
        if menu.items != items { menu.show(items) }
        guard !items.isEmpty, keys.step != 0 || keys.activate else { return false }
        var next = menu
        let chosen = next.press(keys)
        if next != menu { menu = next }
        // On the mode page the backdrop shows the highlighted mode, as hovering a card does
        if keys.step != 0, screen == .menu, menuPage == .modes {
            if case let .mode(mode)? = menu.highlighted { hoverMode = mode } else { hoverMode = nil }
        }
        guard let chosen else { return false }
        activate(chosen)
        return true
    }

    /// The mouse over a menu. A real movement takes the menu back from the keyboard.
    func mouseMoved(to point: CGPoint) {
        guard menu.highlighted != nil, let rest = menuMouse else {
            menuMouse = point
            return
        }
        if MenuPointer.takesOver(fromX: rest.x, fromY: rest.y, toX: point.x, toY: point.y) {
            menuMouse = point
            menu.clear()
            // The backdrop follows the pointer again: the card under it (if any) claims it back
            // when its keyboard highlight goes (ModeButton)
            if screen == .menu, menuPage == .modes { hoverMode = nil }
        }
    }
}

extension GameController {
    /// Called by `gatherInput` with the keys pressed this frame; hands back the ones still
    /// to be acted on. Return and Space are taken out when they activated a highlighted button.
    func menuKeys(_ pressed: Set<UInt16>) -> Set<UInt16> {
        let now = MenuNavigator<MenuItem>.Keys(
            up: pressed.contains(Key.up), down: pressed.contains(Key.down), tab: pressed.contains(Key.tab),
            shift: keys.isDown(Key.shift) || keys.isDown(Key.rightShift),
            activate: pressed.contains(Key.returnKey) || pressed.contains(Key.space))
        guard front.menuKeys(now) else { return pressed }
        // Return or Space chose a button: the game must not see them as held (Space is full
        // thrust after Continue) until they are let go
        keys.blockHeld()
        return pressed.subtracting([Key.returnKey, Key.space])
    }
}
