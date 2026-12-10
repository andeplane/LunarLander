// The story campaign on the Mac: runs the phase being played on top of the
// existing modes (orbit, lander, rover, on foot), feeds the shared campaign
// HUD (CampaignHUD.swift) and shows the title, note and result cards.
//
// A phase plugs in by implementing CampaignPhaseHost and adding one line to
// CampaignPhases.make. See native/docs/campaign.md.

import AppKit
import Combine
import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

/// One phase of the campaign, as the Mac host runs it.
protocol CampaignPhaseHost: AnyObject {
    var id: CampaignPhaseID { get }
    /// The card shown before the phase starts (from the beginning or a checkpoint).
    func titleCard(state: CampaignState) -> CampaignCard
    /// Sets up the world, the mode and the objectives. `checkpoint` is nil at the start of the phase.
    func begin(game: GameController, director: CampaignDirector, checkpoint: String?)
    /// Keys pressed this frame while the phase is playing (no card up). Remove the keys you use
    /// from `pressed` to keep them from the mode underneath, or return true to keep all of them.
    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool
    /// Every frame after the mode has advanced; may change the scene (camera, props, markers).
    /// `frozen`: a menu, the pause screen or a card is up (nothing should move).
    func update(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool)
    /// The phase stops (main menu, next phase, restart). Put the modes back as they were.
    func end(game: GameController)
}

/// The phases that exist. Phases 2-4 add their case here.
enum CampaignPhases {
    static func make(_ id: CampaignPhaseID) -> CampaignPhaseHost? {
        switch id {
        case .descent: return DescentPhase()
        case .trail: return TrailPhaseHost()
        case .well: return WellPhaseHost()
        case .home: return HomePhase()
        }
    }

    static func available(_ id: CampaignPhaseID) -> Bool { make(id) != nil }
}

/// A full-screen story card: title cards, notes found in the world, results.
struct CampaignCard: Equatable {
    enum Style: Equatable { case title, note, result, warning }
    var style: Style = .title
    var kicker = ""
    var title = ""
    /// Mission clock, Sun and tanks: "L−3:00 · Sun 41° · Tanks full · Window in 111 h".
    var slug = ""
    var paragraphs: [String] = []
    /// A big number on result cards (the CLIMB reading).
    var figure: String?
    var figureCaption: String?
    /// A picture beside the text (a QuietMoonAssets resource path, "LongQuiet/ch04_b.jpg").
    var image: String?
    /// Words found written on something (a tag, a card), set apart under the paragraphs.
    var quote: String?
    var button = "CONTINUE"
    var secondaryButton: String?
    /// Return also presses the button; this many seconds pass before it can (so a held key can't skip it).
    var lockSeconds = 0.6
}

/// What the SwiftUI campaign HUD shows.
struct CampaignHUDData: Equatable {
    var visible = false
    var phaseTitle = ""
    var clock = ""
    var objectives: [Objective] = []
    var readouts: [CampaignReadout] = []
    var caption: StoryLine?
    /// A short prompt near the centre ("E  take down the cairn").
    var prompt: String?
    var card: CampaignCard?
    /// Push the captions up while the orbit navball sits at the bottom centre.
    var captionLift = 0.0
}

final class CampaignHUDModel: ObservableObject {
    @Published var data = CampaignHUDData()
    var press: (Bool) -> Void = { _ in }
}

final class CampaignController {
    let hud = CampaignHUDModel()
    private(set) var director: CampaignDirector
    private(set) var phase: CampaignPhaseHost?
    let store: CampaignStore
    /// The campaign is being played (a phase is running or its card is up).
    private(set) var active = false
    private var cardAction: ((Bool) -> Void)?
    private var cardShownAt = 0.0
    private var time = 0.0
    /// Phase-set prompt, cleared every frame unless set again.
    var prompt: String?
    /// Lighting the campaign overrides, restored when it stops.
    private var savedLighting: Lighting?

    init(store: CampaignStore) {
        self.store = store
        director = CampaignDirector(state: store.load() ?? CampaignState(), store: store)
        hud.press = { [weak self] primary in self?.pressCard(primary: primary) }
    }

    var saved: CampaignState? { store.load() }
    var cardUp: Bool { hud.data.card != nil }

    // MARK: Start and stop

    /// Unattended runs (--campaign with --autoplay): cards press themselves after this many seconds.
    var autoCards: Double?
    /// Print story lines and cards (headless and autoplay runs).
    var logStory = false

    /// Starts the campaign: a new game from phase 1, or the saved one where it was left.
    /// `phase` and `checkpoint` jump there instead (headless checks).
    func start(game: GameController, newGame: Bool, phase jump: Int? = nil, checkpoint jumpTo: String? = nil) {
        stop(game: game)
        var state = newGame ? CampaignState() : (store.load() ?? CampaignState())
        if let jump, let id = CampaignPhaseID(rawValue: jump) {
            state.phase = id
            state.checkpoint = nil
        }
        if let jumpTo { state.checkpoint = jumpTo }
        director = CampaignDirector(state: state, store: store)
        if newGame { store.save(state) }
        active = true
        game.front.campaignActive = true
        savedLighting = game.renderer.lighting
        beginPhase(state.phase, checkpoint: state.checkpoint, game: game)
    }

    private func beginPhase(_ id: CampaignPhaseID, checkpoint: String?, game: GameController) {
        phase?.end(game: game)
        guard let host = CampaignPhases.make(id) else {
            phase = nil
            showCard(CampaignCard(style: .title, kicker: id.kicker, title: id.title.uppercased(),
                                  paragraphs: ["This part of the story is still being built."], button: "MAIN MENU")) { _ in
                game.front.mainMenu()
            }
            return
        }
        phase = host
        director.begin(id)
        let card = host.titleCard(state: director.state)
        showCard(card) { [weak self] _ in
            guard let self else { return }
            host.begin(game: game, director: director, checkpoint: checkpoint)
            if checkpoint == nil { director.checkpoint(nil) }
        }
    }

    /// Leaves the campaign (main menu, another mode). The saved state stays at its last checkpoint.
    func stop(game: GameController) {
        phase?.end(game: game)
        phase = nil
        if active, let savedLighting { game.renderer.lighting = savedLighting }
        savedLighting = nil
        active = false
        cardAction = nil
        hud.data = CampaignHUDData()
        game.front.storyCard = false
        game.front.campaignActive = false
        game.stopOnFoot()
    }

    /// Restarts the current phase from its last checkpoint (pause menu).
    func restartFromCheckpoint(game: GameController) {
        guard active else { return }
        let state = director.checkpointState
        director = CampaignDirector(state: state, store: store)
        phase?.end(game: game)
        phase = nil
        beginPhase(state.phase, checkpoint: state.checkpoint, game: game)
    }

    /// The phase has finished: the next one starts after its card.
    func advanceToNextPhase(game: GameController) {
        let ended = phase?.id ?? director.state.phase
        phase?.end(game: game)
        phase = nil
        // After the last phase the story is over
        guard ended.next != nil else {
            game.front.mainMenu()
            return
        }
        beginPhase(director.state.phase, checkpoint: nil, game: game)
    }

    /// A saved campaign the menu can continue (not one already finished).
    var resumable: Bool { saved.map { !$0.finished } ?? false }

    // MARK: Cards

    /// Shows a card; `action(primary)` runs when the player presses its button.
    func showCard(_ card: CampaignCard, action: @escaping (Bool) -> Void) {
        if logStory { print("CAMPAIGN card \(card.kicker) / \(card.title)\(card.figure.map { " figure=\($0)" } ?? "") tanks=\(String(format: "%.1f", director.state.tanks)) objective=\(director.objectives.current?.id ?? "-")"); fflush(stdout) }
        hud.data.card = card
        cardAction = action
        cardShownAt = time
    }

    func pressCard(primary: Bool) {
        guard let card = hud.data.card, time - cardShownAt >= card.lockSeconds else { return }
        let action = cardAction
        hud.data.card = nil
        cardAction = nil
        action?(primary)
    }

    // MARK: Frame

    /// Keys while playing. True when the campaign used them (a card is up, or the phase took them).
    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool {
        guard active else { return false }
        if hud.data.card != nil {
            if pressed.contains(Key.returnKey) || pressed.contains(Key.space) { pressCard(primary: true) }
            return true
        }
        // Tab skips the caption on screen
        if pressed.contains(Key.tab) { director.skipCaption() }
        return phase?.handleKeys(&pressed, game: game) ?? false
    }

    /// Every frame: runs the phase and publishes the HUD.
    func frame(game: GameController, scene: inout SceneState, dt: Double, frozen: Bool) {
        guard active else { return }
        time += dt
        if let wait = autoCards, hud.data.card != nil, time - cardShownAt >= wait { pressCard(primary: true) }
        let cardFrozen = frozen || hud.data.card != nil
        prompt = nil
        if !cardFrozen, let line = director.tick(dt: dt), logStory {
            // Headless runs read the story from the log
            print("CAMPAIGN \(CampaignState.clockText(director.state.clockHours)) \(line.speaker.rawValue.isEmpty ? "-" : line.speaker.rawValue): \(line.text)")
            fflush(stdout)
        }
        phase?.update(game: game, director: director, scene: &scene, dt: cardFrozen ? 0 : dt, frozen: cardFrozen)
        if director.phaseComplete, phase != nil, hud.data.card == nil, cardAction == nil {
            // A phase that finished without its own end card moves straight on
            advanceToNextPhase(game: game)
        }
        publish(game: game)
    }

    private func publish(game: GameController) {
        var d = hud.data
        d.visible = active && game.front.screen == .playing
        d.phaseTitle = phase.map { "\($0.id.kicker.components(separatedBy: " · ").first ?? "") · \($0.id.title.uppercased())" } ?? ""
        d.clock = CampaignState.clockText(director.state.clockHours)
        d.objectives = director.objectives.items
        d.readouts = director.readouts
        d.caption = director.caption
        d.prompt = prompt
        // Clear of the orbit navball, and of the rover's instruments and key strip
        d.captionLift = game.orbiting ? 260 : (game.driving ? 60 : 0)
        if d != hud.data { hud.data = d }
        let up = active && hud.data.card != nil
        if game.front.storyCard != up {
            game.front.storyCard = up
            // Give the pointer back so the card's buttons can be clicked
            if up { game.setMouseCapture(false) }
        }
    }

    // MARK: Lighting

    /// Sets the Sun (and the Earth) for the scene; undone when the campaign stops.
    func setSky(game: GameController, sunElevationDeg: Double, sunAzimuth: Double? = nil,
                earthAzimuth: Double? = nil, earthElevationDeg: Double? = nil) {
        game.renderer.lighting.sunElevation = sunElevationDeg * .pi / 180
        if let sunAzimuth { game.renderer.lighting.sunAzimuth = sunAzimuth }
        if let earthAzimuth { game.renderer.lighting.earthAzimuth = earthAzimuth }
        if let earthElevationDeg { game.renderer.lighting.earthElevation = earthElevationDeg * .pi / 180 }
    }

    /// The campaign owns the Sun while it runs (the Sun-height setting does not apply).
    var ownsLighting: Bool { active }
}
