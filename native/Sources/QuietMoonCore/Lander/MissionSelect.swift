// Mission picker logic (port of LanderScreens.showMissionSelect): which cards
// the picker shows, which are locked, and how the keyboard highlight moves.

import Foundation

/// Where the picker reads best results from (HighScoreStore, or a fake in tests).
public protocol MissionScoreSource {
    func best(mission: Int) -> MissionBest?
    /// Highest mission index with a recorded result, or -1.
    func highestCompletedMission() -> Int
}

extension HighScoreStore: MissionScoreSource {}

public struct MissionCard: Equatable, Sendable, Identifiable {
    public var index: Int
    public var locked: Bool
    public var best: MissionBest?
    public var id: Int { index }

    public init(index: Int, locked: Bool, best: MissionBest?) {
        self.index = index
        self.locked = locked
        self.best = best
    }
}

public enum MissionSelect {
    /// Missions shown beyond the first locked one.
    public static let lockedPreview = 3
    /// Minimum number of cards.
    public static let minCards = 8
    /// Cards per row (the web grid fits four 96 px cards in its 560 px panel).
    public static let columns = 4
    /// Without a score store nothing is remembered, so every mission is open
    /// (the same rule the briefing's ←/→ uses).
    public static let openWithoutScores = 98

    /// Highest mission that may be flown: the highest landed mission + 1.
    public static func unlockedThrough(scores: MissionScoreSource?) -> Int {
        (scores?.highestCompletedMission() ?? openWithoutScores) + 1
    }

    public static func cards(scores: MissionScoreSource?) -> [MissionCard] {
        let unlocked = unlockedThrough(scores: scores)
        let count = max(minCards, unlocked + 1 + lockedPreview)
        return (0..<count).map { i in
            let locked = i > unlocked
            return MissionCard(index: i, locked: locked, best: locked ? nil : scores?.best(mission: i))
        }
    }

    /// The card the highlight starts on: `preferred` when it is open, otherwise the newest open mission.
    public static func initialHighlight(cards: [MissionCard], preferred: Int?) -> Int {
        if let p = preferred, cards.indices.contains(p), !cards[p].locked { return p }
        return cards.lastIndex(where: { !$0.locked }) ?? 0
    }

    /// Moves the highlight one card (dx) or one row (dy). It never lands on a locked card
    /// or leaves the grid; a move that would do so keeps the highlight where it is.
    public static func move(from index: Int, dx: Int, dy: Int, cards: [MissionCard], columns: Int = columns) -> Int {
        guard cards.indices.contains(index), columns > 0 else { return index }
        var target = index
        if dx != 0 {
            let column = index % columns + dx
            guard column >= 0, column < columns else { return index }
            target += dx
        }
        target += dy * columns
        guard cards.indices.contains(target), !cards[target].locked else { return index }
        return target
    }
}
