// Where saved settings, the mute flag and the tips-seen counts live. The
// windowed app uses UserDefaults; headless runs and tests use a store that is
// only memory, so they can neither read nor write the player's preferences.

import Foundation

public protocol PreferenceStore: AnyObject {
    func data(_ key: String) -> Data?
    func setData(_ value: Data, _ key: String)
    /// Nil when nothing was ever stored under the key.
    func integer(_ key: String) -> Int?
    func setInteger(_ value: Int, _ key: String)
    /// False when nothing was ever stored under the key.
    func flag(_ key: String) -> Bool
    func setFlag(_ value: Bool, _ key: String)
    func remove(_ key: String)
}

/// The player's real preferences.
public final class DefaultsStore: PreferenceStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func data(_ key: String) -> Data? { defaults.data(forKey: key) }
    public func setData(_ value: Data, _ key: String) { defaults.set(value, forKey: key) }
    public func integer(_ key: String) -> Int? { defaults.object(forKey: key) == nil ? nil : defaults.integer(forKey: key) }
    public func setInteger(_ value: Int, _ key: String) { defaults.set(value, forKey: key) }
    public func flag(_ key: String) -> Bool { defaults.bool(forKey: key) }
    public func setFlag(_ value: Bool, _ key: String) { defaults.set(value, forKey: key) }
    public func remove(_ key: String) { defaults.removeObject(forKey: key) }
}

/// Nothing but memory: it starts empty, so a run that uses it begins from the default
/// settings, unseen tips and sound on, and whatever it stores is gone when the run ends.
/// Headless runs and tests use it; it has no way to reach the player's preferences.
public final class InMemoryPreferenceStore: PreferenceStore {
    private enum Entry: Equatable {
        case data(Data), integer(Int), flag(Bool)
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// How many keys hold a value.
    public var count: Int { entries.count }

    public func data(_ key: String) -> Data? {
        if case let .data(value)? = entries[key] { return value }
        return nil
    }

    public func setData(_ value: Data, _ key: String) { entries[key] = .data(value) }

    public func integer(_ key: String) -> Int? {
        if case let .integer(value)? = entries[key] { return value }
        return nil
    }

    public func setInteger(_ value: Int, _ key: String) { entries[key] = .integer(value) }

    public func flag(_ key: String) -> Bool {
        if case let .flag(value)? = entries[key] { return value }
        return false
    }

    public func setFlag(_ value: Bool, _ key: String) { entries[key] = .flag(value) }

    public func remove(_ key: String) { entries[key] = nil }
}
