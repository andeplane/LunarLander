// Per-mission best score and stars (port of src/lander/highscores.ts), kept
// in UserDefaults under the web game's key and JSON layout.

import Foundation

public struct MissionBest: Codable, Equatable, Sendable {
    public var score: Double
    public var stars: Int
}

/// Where the score text is kept: UserDefaults for players, memory for tests and headless runs.
public protocol ScoreStorage: AnyObject {
    func scoreText(forKey key: String) -> String?
    func setScoreText(_ text: String, forKey key: String)
}

extension UserDefaults: ScoreStorage {
    public func scoreText(forKey key: String) -> String? { string(forKey: key) }
    public func setScoreText(_ text: String, forKey key: String) { set(text, forKey: key) }
}

/// Scores that live only as long as the process (never written to disk).
public final class InMemoryScoreStorage: ScoreStorage {
    private var values: [String: String] = [:]
    public init() {}
    public func scoreText(forKey key: String) -> String? { values[key] }
    public func setScoreText(_ text: String, forKey key: String) { values[key] = text }
}

public final class HighScoreStore: @unchecked Sendable {
    public static let storageKey = "lander.highscores.v1"
    private struct Data: Codable { var missions: [String: MissionBest] }
    private let defaults: ScoreStorage

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public init(storage: ScoreStorage) { defaults = storage }

    private func load() -> Data {
        guard let raw = defaults.scoreText(forKey: Self.storageKey),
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
            defaults.setScoreText(text, forKey: Self.storageKey)
        }
        return isNewBest
    }

    /// Highest mission index with a recorded result, or -1.
    public func highestCompletedMission() -> Int {
        load().missions.keys.compactMap { Int($0) }.max() ?? -1
    }
}
