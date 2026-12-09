// The story campaign "The Long Quiet": what carries from one phase to the next
// and is saved between launches. See native/docs/campaign.md for how a phase
// plugs in.

import Foundation

/// The four phases of the campaign, in story order (chapters 1-3, 4-7, 8-12, 13-16).
public enum CampaignPhaseID: Int, Codable, CaseIterable, Sendable, Comparable {
    case descent = 1, trail, well, home

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .descent: return "Descent"
        case .trail: return "The Trail"
        case .well: return "The Well"
        case .home: return "Getting Home"
        }
    }

    /// "PHASE 1 · CHAPTERS 1-3", for title cards.
    public var kicker: String {
        let chapters: String
        switch self {
        case .descent: chapters = "1–3"
        case .trail: chapters = "4–7"
        case .well: chapters = "8–12"
        case .home: chapters = "13–16"
        }
        return "PHASE \(rawValue) · CHAPTERS \(chapters)"
    }

    public var next: CampaignPhaseID? { CampaignPhaseID(rawValue: rawValue + 1) }
}

/// A named spot in the surface world (the procedural terrain's x/z, metres).
public struct CampaignPlace: Codable, Equatable, Sendable {
    public var x: Double
    public var z: Double
    public init(x: Double, z: Double) { self.x = x; self.z = z }
}

/// Everything the campaign remembers. Phases read it when they begin and write
/// into it as they go; the director saves it at every checkpoint.
public struct CampaignState: Codable, Equatable, Sendable {
    public static let version = 1
    public var version = CampaignState.version

    /// The phase being played (or to resume).
    public var phase: CampaignPhaseID = .descent
    /// Where in the phase to resume. Each phase defines its own ids; nil = the start of the phase.
    public var checkpoint: String?
    /// Phases finished, in order.
    public var completed: [CampaignPhaseID] = []

    /// Mission clock in hours after landing (L+); negative before touchdown (L−3 h at undocking).
    public var clockHours = -3.0
    /// The Sun's height above the horizon at the landing site, degrees (41° at landing, 0 at sunset).
    public var sunElevationDeg = 41.0

    /// The Plover's propellant and dry mass; the CLIMB gauge (`tanks`) is derived from them.
    public var ploverPropellantKg = PloverSpec.fullPropellantKg
    public var ploverDryKg = PloverSpec.dryKg
    /// Suit oxygen bottles carried (phase 2 on).
    public var oxygenBottles = 0
    /// Buggy battery, 0...100.
    public var batteryPercent = 100.0

    /// Story facts: "readCairnNote", "foundTrail", ...
    public var flags: Set<String> = []
    /// Things counted: "fuelPacks", ...
    public var counts: [String: Int] = [:]
    /// Named spots in the world: "lander", "mirror", ...
    public var places: [String: CampaignPlace] = [:]
    /// Story lines already shown, oldest first (capped at `logLimit`).
    public var log: [StoryLine] = []
    public static let logLimit = 400

    public init() {}

    /// The CLIMB gauge: propellant as a percentage of a climb back to Heron (100 = just enough).
    public var tanks: Double { ClimbGauge.tanks(propellantKg: ploverPropellantKg, dryKg: ploverDryKg) }

    public mutating func setTanks(_ value: Double) {
        ploverPropellantKg = ClimbGauge.propellantKg(forTanks: value, dryKg: ploverDryKg)
    }

    /// The whole story has been played (the menu offers only a new game).
    public var finished: Bool { completed.contains(.home) }

    public func has(_ flag: String) -> Bool { flags.contains(flag) }
    public mutating func set(_ flag: String) { flags.insert(flag) }

    /// "L−3:00", "L+9:30": the mission clock for captions and title cards.
    public static func clockText(_ hours: Double) -> String {
        let sign = hours < 0 ? "−" : "+"
        let minutes = Int((abs(hours) * 60).rounded())
        return String(format: "L%@%d:%02d", sign, minutes / 60, minutes % 60)
    }
}

/// Saves the campaign between launches. UserDefaults for players; tests and
/// headless runs pass their own defaults (or none, and nothing is written).
public final class CampaignStore {
    public static let key = "quietmoon.campaign.v1"
    private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = .standard) { self.defaults = defaults }

    public func load() -> CampaignState? {
        guard let data = defaults?.data(forKey: Self.key),
              let state = try? JSONDecoder().decode(CampaignState.self, from: data),
              state.version == CampaignState.version else { return nil }
        return state
    }

    public func save(_ state: CampaignState) {
        guard let defaults, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
    }

    public func clear() { defaults?.removeObject(forKey: Self.key) }
}
