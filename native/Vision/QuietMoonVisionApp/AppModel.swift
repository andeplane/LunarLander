// Front-end state for the Vision Pro app: which window or space is up, the
// pause and intro panel, saved settings, menu pictures and the controller.
// Window and space changes go through the SwiftUI scene actions, which the
// windows hand over when they appear.

import CoreGraphics
import GameController
import Observation
import SwiftUI
import QuietMoonCore
import QuietMoonVision

/// The small window shown in the immersive space.
enum Panel: Equatable {
    case paused
    case intro(GameMode)
}

/// SwiftUI's window and immersive space actions, captured from a window's environment.
struct SceneActions {
    let openWindow: OpenWindowAction
    let dismissWindow: DismissWindowAction
    let openImmersiveSpace: OpenImmersiveSpaceAction
    let dismissImmersiveSpace: DismissImmersiveSpaceAction
}

enum SceneID {
    static let menu = "menu"
    static let panel = "panel"
    static let moon = "moon"
}

@MainActor
@Observable
final class AppModel {
    enum Phase { case menu, opening, immersive, leaving }

    let launch = LaunchOptions.current
    @ObservationIgnored let store = GameSettingsStore()
    @ObservationIgnored let session: MoonSession
    @ObservationIgnored private let previewLoader = MoonPreviewLoader()

    private(set) var phase: Phase = .menu
    /// The mode the menu backdrop shows when nothing is hovered (the last one played).
    var featured: GameMode = .lander
    /// Drawn as hovered without a gaze (the -menu-hover screenshots).
    var highlighted: GameMode?
    private(set) var previews: [GameMode: CGImage] = [:]
    var settings: GameSettings {
        didSet {
            guard settings != oldValue else { return }
            store.save(settings)
            session.update(settings: settings)
        }
    }
    var showSettings = false
    var showControls = false
    var controlsMode: GameMode = .lander
    private(set) var panel: Panel?
    var status = MoonStatus()
    private(set) var controllerName: String?

    @ObservationIgnored private var actions: SceneActions?
    @ObservationIgnored var menuOpen = false
    @ObservationIgnored var panelOpen = false
    @ObservationIgnored private var launched = false

    init() {
        let store = GameSettingsStore()
        let saved = store.load()
        settings = saved
        session = MoonSession(settings: saved, autoplay: LaunchOptions.current.autoplay)
        featured = launch.menuHover ?? launch.mode ?? .lander
        highlighted = launch.menuHover
        controlsMode = launch.controlsMode ?? launch.menuHover ?? .lander
        session.onEvent = { [weak self] event in self?.handle(event) }
        updateController()
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCControllerDidBecomeCurrent] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateController() }
            }
        }
        loadPreviews()
    }

    func bind(_ actions: SceneActions) {
        self.actions = actions
    }

    // MARK: Menu

    /// Runs once, from the first menu window: the launch-argument shortcuts.
    func launchSequence() async {
        guard !launched else { return }
        launched = true
        if launch.menuSettings { showSettings = true }
        if launch.menuControls { showControls = true }
        if launch.immerse {
            try? await Task.sleep(for: .milliseconds(600))
            await play(launch.mode ?? .lander)
        }
    }

    func preview(_ mode: GameMode) -> CGImage? { previews[mode] }

    private func loadPreviews() {
        var missing: [GameMode] = []
        for mode in GameMode.allCases where previews[mode] == nil {
            if !launch.freshPreviews, let image = previewLoader.cached(mode) {
                previews[mode] = image
            } else {
                missing.append(mode)
            }
        }
        // The featured mode first, so the backdrop fills in soonest
        missing.sort { a, _ in a == featured }
        let started = previewLoader.render(missing) { [weak self] mode, image in
            withAnimation(.easeInOut(duration: 0.6)) { self?.previews[mode] = image }
        }
        if !started {
            // A cancelled render is still finishing its frame: try again in a moment
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if self?.phase == .menu { self?.loadPreviews() }
            }
        }
    }

    private func updateController() {
        let pad = GCController.current ?? GCController.controllers().first
        controllerName = pad.map { $0.vendorName ?? "Game controller" }
    }

    // MARK: Playing

    private func wantsIntro(_ mode: GameMode) -> Bool {
        if let forced = launch.tips { return forced }
        return settings.showTips && !store.tipsSeen(mode)
    }

    /// Opens the Moon in `mode` and puts the menu window away.
    func play(_ mode: GameMode) async {
        guard phase == .menu, let actions else { return }
        phase = .opening
        previewLoader.cancel()
        withAnimation { featured = mode }
        showSettings = false
        showControls = false
        let intro = wantsIntro(mode)
        session.start(mode)
        session.setHeld(intro)
        switch await actions.openImmersiveSpace(id: SceneID.moon) {
        case .opened:
            phase = .immersive
            highlighted = nil
            actions.dismissWindow(id: SceneID.menu)
            if intro { show(.intro(mode)) }
            if let delay = launch.pauseAfter {
                // A task of its own: this one may belong to the menu window just dismissed, and a
                // cancelled sleep returns at once
                Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard let self, phase == .immersive, panel == nil else { return }
                    pause()
                }
            }
        default:
            phase = .menu
            session.setHeld(true)
        }
    }

    private func show(_ panel: Panel) {
        if launch.autoplay { NSLog("QuietMoon show panel %@ in phase %@", "\(panel)", "\(phase)") }
        self.panel = panel
        session.setHeld(true)
        if !panelOpen { actions?.openWindow(id: SceneID.panel) }
    }

    private func closePanel() {
        panel = nil
        session.setHeld(false)
        if panelOpen { actions?.dismissWindow(id: SceneID.panel) }
    }

    func pause() {
        guard phase == .immersive, panel == nil else { return }
        status = session.currentStatus
        show(.paused)
    }

    func resume() {
        guard phase == .immersive else { return }
        if case .intro(let mode) = panel { store.markTipsSeen(mode) }
        closePanel()
    }

    func restart() {
        session.restart()
        resume()
    }

    func change(to mode: GameMode) {
        guard phase == .immersive else { return }
        featured = mode
        session.start(mode)
        if wantsIntro(mode) {
            panel = .intro(mode)
        } else {
            closePanel()
        }
    }

    /// Back to the main menu window.
    func leave() async {
        guard phase == .immersive, let actions else { return }
        phase = .leaving
        panel = nil
        session.setHeld(true)
        if !menuOpen { actions.openWindow(id: SceneID.menu) }
        if panelOpen { actions.dismissWindow(id: SceneID.panel) }
        await actions.dismissImmersiveSpace()
        phase = .menu
        loadPreviews()
    }

    /// The panel only belongs over the Moon: if the system brings it up on its own (say, restoring
    /// the last session), swap it for the main menu.
    func panelAppeared() {
        if launch.autoplay { NSLog("QuietMoon panel appeared in phase %@", "\(phase)") }
        panelOpen = true
        guard phase == .menu else { return }
        // After this pass of onAppear, so the panel has handed over its scene actions
        Task { @MainActor [weak self] in
            guard let self, phase == .menu, let actions else { return }
            panel = nil
            if !menuOpen { actions.openWindow(id: SceneID.menu) }
            actions.dismissWindow(id: SceneID.panel)
        }
    }

    /// The panel window went away without a button (its close control): carry on playing.
    func panelClosed() {
        panelOpen = false
        guard phase == .immersive, panel != nil else { return }
        resume()
    }

    private func handle(_ event: MoonEvent) {
        if launch.autoplay { NSLog("QuietMoon event: %@", "\(event)") }
        switch event {
        case .menuButton:
            switch panel {
            case nil: pause()
            case .some: resume()
            }
        case .confirm:
            if panel != nil { resume() }
        case .pinch:
            if panel == nil { pause() }
        case .ended:
            // The system closed the space (the Digital Crown): bring the menu back
            guard phase == .immersive || phase == .opening else { return }
            phase = .menu
            panel = nil
            session.setHeld(true)
            if panelOpen { actions?.dismissWindow(id: SceneID.panel) }
            if !menuOpen { actions?.openWindow(id: SceneID.menu) }
            loadPreviews()
        }
    }
}

/// Hands the window's scene actions to the model.
struct BindSceneActions: ViewModifier {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    func body(content: Content) -> some View {
        content.onAppear {
            model.bind(SceneActions(openWindow: openWindow, dismissWindow: dismissWindow,
                                    openImmersiveSpace: openImmersiveSpace, dismissImmersiveSpace: dismissImmersiveSpace))
        }
    }
}

extension View {
    func bindSceneActions(_ model: AppModel) -> some View { modifier(BindSceneActions(model: model)) }
}
