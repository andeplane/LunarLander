// Keyboard highlight for a list of menu buttons: ↑/↓ or Tab move it, Return
// activates the highlighted entry. The host supplies the entries of the screen
// that is up; nothing is highlighted until a key moves it, so the mouse keeps
// working exactly as before.

import Foundation

public struct MenuNavigator<Item: Equatable>: Equatable {
    /// The entries of the screen that is up, top to bottom (disabled ones left out).
    public private(set) var items: [Item] = []
    public private(set) var highlighted: Item?

    public init() {}

    /// The keys that drive a menu in one frame.
    public struct Keys: Equatable, Sendable {
        public var up = false, down = false, tab = false, shift = false, activate = false
        public init(up: Bool = false, down: Bool = false, tab: Bool = false, shift: Bool = false, activate: Bool = false) {
            self.up = up
            self.down = down
            self.tab = tab
            self.shift = shift
            self.activate = activate
        }
        /// Tab is ↓ and Shift-Tab is ↑, like keyboard focus in a browser.
        public var step: Int { (down || (tab && !shift) ? 1 : 0) - (up || (tab && shift) ? 1 : 0) }
    }

    /// Shows another screen's entries. The highlight is dropped whenever the list changes,
    /// so every screen opens without one.
    public mutating func show(_ items: [Item]) {
        guard items != self.items else { return }
        self.items = items
        highlighted = nil
    }

    /// Moves the highlight, wrapping at the ends. From no highlight, down picks the first
    /// entry and up the last.
    public mutating func move(by step: Int) {
        guard !items.isEmpty, step != 0 else { return }
        guard let current = highlighted, let index = items.firstIndex(of: current) else {
            highlighted = step > 0 ? items.first : items.last
            return
        }
        let count = items.count
        highlighted = items[((index + step) % count + count) % count]
    }

    /// The mouse takes over: no entry is highlighted.
    public mutating func clear() { highlighted = nil }

    /// Applies one frame of keys and returns the entry to activate, if any. A move and an
    /// activation in the same frame act in that order.
    public mutating func press(_ keys: Keys) -> Item? {
        move(by: keys.step)
        return keys.activate ? highlighted : nil
    }
}

/// When the mouse takes a menu back from the keyboard: only on a real movement, not on the
/// hover events a view sends when it appears or resizes under a resting pointer.
public enum MenuPointer {
    /// Movement in points that counts as the player using the mouse.
    public static let threshold = 3.0

    public static func takesOver(fromX: Double, fromY: Double, toX: Double, toY: Double) -> Bool {
        let dx = toX - fromX, dy = toY - fromY
        return (dx * dx + dy * dy).squareRoot() >= threshold
    }
}
