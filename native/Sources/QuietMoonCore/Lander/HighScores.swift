// Per-mission best score and stars (port of src/lander/highscores.ts), kept
// in UserDefaults under the web game's key and JSON layout.

import Foundation

public struct MissionBest: Codable, Equatable, Sendable {
    public var score: Double
    public var stars: Int
}

public final class HighScoreStore: @unchecked Sendable {
    public static let storageKey = "lander.highscores.v1"
    private struct Data: Codable { var missions: [String: MissionBest] }
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func load() -> Data {
        guard let raw = defaults.string(forKey: Self.storageKey),
              let parsed = try? JSONDecoder().decode(Data.self, from: Foundation.Data(raw.utf8)) else { return Data(missions: [:]) }
        return parsed
    }

    public func best(mission: Int) -> MissionBest? { load().missions[String(mission)] }

    /// Records a result; returns true when it is a new best score.
    @discardableResult
    public func record(mission: Int, score: Double, stars: Int) -> Bool {
        var data = load()
        let key = String(mission)
        let previous = data.missions[key]
        let isNewBest = previous.map { score > $0.score } ?? true
        data.missions[key] = MissionBest(score: isNewBest ? score : previous!.score,
                                         stars: max(previous?.stars ?? 0, stars))
        if let encoded = try? JSONEncoder().encode(data), let text = String(data: encoded, encoding: .utf8) {
            defaults.set(text, forKey: Self.storageKey)
        }
        return isNewBest
    }

    /// Highest mission index with a recorded result, or -1.
    public func highestCompletedMission() -> Int {
        load().missions.keys.compactMap { Int($0) }.max() ?? -1
    }
}
