// Objectives shown in the campaign HUD: an ordered list, one active at a time
// (usually), each pending, active, done or failed, with an optional progress
// line ("412 m", "Depot Two 4.2 km").

import Foundation

public enum ObjectiveState: String, Codable, Sendable {
    case pending, active, done, failed
}

public struct Objective: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// One short line under the title while the objective is active.
    public var detail: String?
    public var state: ObjectiveState
    /// Live progress text beside the title ("412 m", "3 of 6").
    public var progress: String?

    public init(id: String, title: String, detail: String? = nil, state: ObjectiveState = .pending, progress: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.state = state
        self.progress = progress
    }
}

public struct ObjectiveList: Codable, Equatable, Sendable {
    public private(set) var items: [Objective] = []

    public init(_ items: [Objective] = []) { self.items = items }

    /// The first active objective (what the HUD highlights).
    public var current: Objective? { items.first { $0.state == .active } }
    public var allDone: Bool { !items.isEmpty && items.allSatisfy { $0.state == .done } }

    public subscript(id: String) -> Objective? { items.first { $0.id == id } }

    /// Replaces the list (a phase sets its objectives when it begins).
    public mutating func set(_ list: [Objective]) { items = list }

    public mutating func add(_ objective: Objective) {
        if let i = items.firstIndex(where: { $0.id == objective.id }) { items[i] = objective } else { items.append(objective) }
    }

    private mutating func update(_ id: String, _ change: (inout Objective) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    public mutating func activate(_ id: String) { update(id) { if $0.state != .done { $0.state = .active } } }

    /// Marks an objective done and activates the next pending one (in list order) when none is active.
    public mutating func complete(_ id: String, activateNext: Bool = true) {
        update(id) {
            $0.state = .done
            $0.progress = nil
        }
        if activateNext, current == nil, let next = items.first(where: { $0.state == .pending }) { activate(next.id) }
    }

    public mutating func fail(_ id: String) { update(id) { $0.state = .failed } }
    public mutating func setProgress(_ id: String, _ text: String?) { update(id) { $0.progress = text } }
    public mutating func setDetail(_ id: String, _ text: String?) { update(id) { $0.detail = text } }
    public mutating func setTitle(_ id: String, _ text: String) { update(id) { $0.title = text } }

    /// Puts every objective before `id` to done, `id` to active and the rest to pending (resuming at a checkpoint).
    public mutating func resume(at id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        for i in items.indices {
            items[i].state = i < index ? .done : (i == index ? .active : .pending)
            items[i].progress = nil
        }
    }
}

/// A gauge or count in the campaign HUD (tanks, oxygen, battery).
public struct CampaignReadout: Codable, Equatable, Identifiable, Sendable {
    public enum Level: String, Codable, Sendable { case normal, caution, warning }
    public var id: String
    public var label: String
    public var value: String
    public var level: Level
    /// Optional 0...1 bar under the value.
    public var fraction: Double?
    /// Optional marker on the bar (the CLIMB 100 line).
    public var mark: Double?

    public init(id: String, label: String, value: String, level: Level = .normal, fraction: Double? = nil, mark: Double? = nil) {
        self.id = id
        self.label = label
        self.value = value
        self.level = level
        self.fraction = fraction
        self.mark = mark
    }
}
