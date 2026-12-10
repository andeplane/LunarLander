// Runs the campaign around whichever phase is playing: owns the saved state,
// the objectives, the caption queue and the HUD readouts. A phase talks to the
// player only through the director (say, objectives, readouts, checkpoint), so
// every host draws the same HUD.

import Foundation

public final class CampaignDirector {
    public private(set) var state: CampaignState
    public var objectives = ObjectiveList()
    public private(set) var captions = CaptionQueue()
    /// Gauges in the HUD, in display order.
    public private(set) var readouts: [CampaignReadout] = []
    /// A phase sets this when it has finished; the host then shows the end card.
    public private(set) var phaseComplete = false
    /// Mission clock runs at this many game hours per real second (story time is compressed
    /// between beats; phases jump the clock with `setClock`).
    public var clockRate = 1.0 / 3600
    private let store: CampaignStore

    /// The state as it was at the last checkpoint (what a restart goes back to, saved or not).
    public private(set) var checkpointState: CampaignState

    public init(state: CampaignState = CampaignState(), store: CampaignStore = CampaignStore(defaults: nil)) {
        self.state = state
        self.store = store
        checkpointState = state
    }

    /// A saved campaign to continue, if any.
    public static func saved(in store: CampaignStore) -> CampaignState? { store.load() }

    // MARK: State

    /// Changes the state (fuel, flags, places). Not saved until the next checkpoint.
    public func update(_ change: (inout CampaignState) -> Void) { change(&state) }

    public func setClock(hours: Double) { state.clockHours = hours }

    /// Advances the mission clock with game time (call every playing frame).
    public func tick(dt: Double) -> StoryLine? {
        state.clockHours += dt * clockRate
        guard let line = captions.advance(dt) else { return nil }
        var shown = line
        shown.clock = state.clockHours
        state.log.append(shown)
        if state.log.count > CampaignState.logLimit { state.log.removeFirst(state.log.count - CampaignState.logLimit) }
        return shown
    }

    /// Saves where the player is. Resuming begins the phase with this checkpoint id.
    public func checkpoint(_ id: String?) {
        state.checkpoint = id
        checkpointState = state
        store.save(state)
    }

    /// Starts (or restarts) a phase: clears the objectives, captions and readouts.
    public func begin(_ phase: CampaignPhaseID) {
        if state.phase != phase { state.checkpoint = nil }
        state.phase = phase
        objectives = ObjectiveList()
        captions.clear()
        readouts = []
        phaseComplete = false
    }

    /// The phase is over: records it, moves the saved campaign on to the next phase.
    public func completePhase() {
        guard !phaseComplete else { return }
        phaseComplete = true
        if !state.completed.contains(state.phase) { state.completed.append(state.phase) }
        // After the last phase the state stays on it, finished (CampaignState.finished)
        if let next = state.phase.next { state.phase = next }
        state.checkpoint = nil
        checkpointState = state
        store.save(state)
    }

    /// Forgets the saved campaign.
    public func reset(to fresh: CampaignState = CampaignState()) {
        state = fresh
        checkpointState = fresh
        store.clear()
        begin(fresh.phase)
    }

    // MARK: Story

    public func say(_ line: StoryLine) { captions.enqueue(line) }
    public func say(_ speaker: Speaker, _ text: String, duration: Double? = nil) {
        captions.enqueue(StoryLine(speaker, text, duration: duration))
    }
    /// Lines still to come plus the one on screen.
    public var speaking: Bool { !captions.isIdle }
    public var caption: StoryLine? { captions.showing }
    /// Lines waiting behind the one on screen.
    public var captionsQueued: Int { captions.queuedCount }
    public func skipCaption() { captions.skip() }
    public func clearCaptions() { captions.clear() }

    // MARK: Readouts

    public func setReadout(_ readout: CampaignReadout) {
        if let i = readouts.firstIndex(where: { $0.id == readout.id }) { readouts[i] = readout } else { readouts.append(readout) }
    }

    public func removeReadout(_ id: String) { readouts.removeAll { $0.id == id } }

    /// The standard CLIMB gauge readout from the state's propellant (caution under 100, warning under 80).
    public func showTanks(label: String = "CLIMB") {
        let tanks = state.tanks
        let level: CampaignReadout.Level = tanks < 80 ? .warning : (tanks < 100 ? .caution : .normal)
        setReadout(CampaignReadout(id: "tanks", label: label, value: ClimbGauge.text(tanks), level: level,
                                   fraction: min(1, tanks / 120), mark: 100.0 / 120))
    }
}
