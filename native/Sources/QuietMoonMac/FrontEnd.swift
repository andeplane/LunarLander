// Main menu, pause menu, settings, mode intros, controls panel and first-run
// tips: the macOS counterpart of the web game's MenuMode, GameMenu,
// PlayerSettings and the mode briefing screens.

import AppKit
import QuietMoonCore
import SwiftUI

enum PlayMode: String, CaseIterable {
    case explore, lander, orbit, rover

    var title: String {
        switch self {
        case .explore: return "Explore"
        case .lander: return "Fly the Lander"
        case .orbit: return "Orbital descent"
        case .rover: return "Drive the Rover"
        }
    }

    var subtitle: String {
        switch self {
        case .explore: return "Free flight over the lunar surface"
        case .lander: return "Land on the Moon, from inside the cockpit"
        case .orbit: return "Deorbit the lunar module and fly it to touchdown"
        case .rover: return "Cross the lunar surface in the Apollo LRV"
        }
    }

    /// Key, action rows for the controls panel and the mode intro.
    var controls: [(String, String)] {
        switch self {
        case .explore:
            return [("Click", "Capture the mouse for look"), ("Mouse", "Look around"), ("← → ↑ ↓", "Turn and tilt the head"),
                    ("W / S", "Fly forward / back"), ("A / D", "Strafe left / right"), ("E / Q", "Up / down"),
                    ("Shift", "Speed boost"), ("Scroll", "Adjust speed"), ("?", "Show or hide controls"),
                    ("Esc", "Release the mouse and pause")]
        case .lander:
            return [("W / S", "Tilt forward / back"), ("A / D", "Tilt left / right"), ("Q / E, ← / →", "Yaw"),
                    ("↑ / ↓", "Throttle up / down (tap for 5%)"), ("Space", "Full thrust"), ("X", "Cut the engine"),
                    ("H", "Hover hold"), ("V (hold)", "Glance down at the instruments"), ("C", "Cockpit, belly or chase camera"),
                    ("Drag / scroll", "Orbit and zoom the chase camera"), ("← / →", "Choose the mission (on the briefing)"),
                    ("Return / Space", "Launch / next mission"),
                    ("R", "Restart"), ("M", "Mute"), ("?", "Show or hide controls"), ("Esc", "Pause and menu")]
        case .orbit:
            return [("W / S", "Pitch"), ("A / D", "Yaw"), ("Q / E", "Roll"),
                    ("T", "Attitude hold on / off"), ("Z", "Brake spin"), ("↑ / ↓", "Throttle up / down (5%)"),
                    ("F / X", "Full thrust / cut the engine"), ("1 – 9", "Time warp, 1× to 256×"),
                    ("M or C", "Flight camera or orbit map"), ("Drag / scroll", "Orbit and zoom the camera"),
                    ("H", "Hide or show the instruments"), ("R", "Restart from orbit"),
                    ("?", "Show or hide controls"), ("Esc", "Pause and menu")]
        case .rover:
            return [("W / S  or  ↑ / ↓", "Drive / reverse"), ("A / D  or  ← / →", "Steer"), ("Space", "Brake"),
                    ("C", "Driver's seat or chase camera"), ("Drag", "Orbit the chase camera"),
                    ("Mouse", "Look around from the driver's seat"), ("R", "Recover onto the wheels"),
                    ("?", "Show or hide controls"), ("Esc", "Pause and menu")]
        }
    }

    /// The mode's start panel: kicker, title, one line and the button label.
    var intro: (kicker: String, title: String, line: String, button: String) {
        switch self {
        case .explore: return ("FREE FLIGHT", "EXPLORE", "Fly anywhere. The Moon goes on forever.", "START FLYING")
        case .lander: return ("APOLLO LUNAR MODULE", "FLY THE LANDER", "Land on the Moon, from inside the cockpit.", "BEGIN DESCENT")
        case .orbit:
            return ("APOLLO LUNAR MODULE", "ORBITAL DESCENT",
                    "Leave the 18 km parking orbit, brake, and fly the module down to the surface.", "START DESCENT")
        case .rover: return ("APOLLO LUNAR ROVING VEHICLE", "DRIVE THE ROVER", "Take the LRV out across the regolith.", "START DRIVING")
        }
    }

    /// Shown one after another the first time the mode starts.
    var tips: [String] {
        switch self {
        case .explore:
            return ["The mouse now steers your view. W A S D fly, E and Q climb and descend.",
                    "Hold Shift to boost and scroll to change speed. The arrow keys turn your head.",
                    "Press ? any time for the controls, Esc for the menu."]
        case .lander:
            return ["Throttle with ↑ and ↓. The white tick on the throttle bar is the hover setting.",
                    "Touch down below 2 m/s, upright and inside the pad ring for a good score.",
                    "H holds a hover, hold V to glance at the instruments, C changes the camera."]
        case .orbit:
            return ["You are in an 18 km parking orbit. Turn until the ⊗ retrograde marker sits in the amber reticle, then burn with F.",
                    "Keys 1 to 9 warp time while you coast. M opens the orbit map with your coast path and impact point.",
                    "For touchdown, centre the blue ◇ UP marker and ease down below 3 m/s. Press ? for the controls."]
        case .rover:
            return ["W drives, A and D steer, Space brakes.",
                    "Press C to sit in the driver's seat. Drag to swing the chase camera round.",
                    "Stuck or upside down? R puts the rover back on its wheels."]
        }
    }
}

/// Saved player preferences (web PlayerSettings, plus Mac-only options).
struct PlayerSettings: Codable, Equatable {
    var drawRocks = true
    var drawPebbles = true
    var renderScale = 1.0
    var sunElevationDeg = 25.0
    var showFPS = false
    var mouseSensitivity = 1.0
    var invertY = false
    var cockpitLook = true
    var showTips = true
    // Optional so settings saved before these existed still decode
    var hdr: Bool?
    var hdrBrightness: Double?
    var metalFX: Bool?
    var eyeAdaptation: Bool?
    var hdrOn: Bool { hdr ?? true }
    var hdrBrightnessValue: Double { hdrBrightness ?? 1.4 }
    var metalFXOn: Bool { metalFX ?? true }
    var eyeAdaptationOn: Bool { eyeAdaptation ?? true }

    private static let key = "quietmoon.settings"
    static func load(from store: PreferenceStore) -> PlayerSettings {
        guard let data = store.data(key),
              let s = try? JSONDecoder().decode(PlayerSettings.self, from: data) else { return PlayerSettings() }
        return s
    }
    func save(to store: PreferenceStore) {
        if let data = try? JSONEncoder().encode(self) { store.setData(data, Self.key) }
    }
}

final class FrontEndModel: ObservableObject {
    enum Screen { case menu, playing, paused, settings, photo }
    @Published var screen: Screen = .menu
    enum MenuPage { case main, modes }
    @Published var menuPage: MenuPage = .main
    /// The game mode under the mouse on the mode menu: the background shows it.
    @Published var hoverMode: PlayMode?
    /// Where Back from settings goes.
    @Published var settingsReturn: Screen = .menu
    @Published var mode: PlayMode = .lander
    /// The mode's start panel (explore and rover; the lander has its own briefing).
    @Published var intro = false
    @Published var showControls = false
    /// The lander's mission picker is up: it shows its own key hint where the bottom one sits.
    @Published var missionPickerOpen = false
    @Published var tip: String?
    @Published var settings: PlayerSettings {
        didSet { if settings != oldValue { settings.save(to: store) } }
    }
    @Published var muted = false
    /// The window's display can show levels above SDR white (set by GameController).
    @Published var hdrAvailable = false

    /// A campaign story card (title, note, result) is up: the game waits behind it.
    @Published var storyCard = false
    /// A saved campaign exists (the menu offers Continue).
    @Published var hasSavedCampaign = false
    /// The campaign is running (the pause menu offers a restart from the checkpoint).
    @Published var campaignActive = false

    /// Keyboard highlight on the menu and pause buttons (MenuKeys.swift).
    @Published var menu = MenuNavigator<MenuItem>()
    /// Where the mouse rested when the keyboard took the menu over.
    var menuMouse: CGPoint?

    /// Saved settings and tips-seen counts: UserDefaults, or memory only in headless runs.
    let store: PreferenceStore

    init(store: PreferenceStore) {
        self.store = store
        settings = PlayerSettings.load(from: store)
    }

    var blocksGame: Bool { screen != .playing || intro || storyCard }
    /// The mode's HUD is hidden behind every menu and behind a mode's start panel.
    var hidesGameHUD: Bool { screen != .playing || intro }

    // Actions, set by GameController
    var start: (PlayMode) -> Void = { _ in }
    /// Starts the story campaign: true = a new game, false = continue the saved one.
    var startCampaign: (Bool) -> Void = { _ in }
    var restartCheckpoint: () -> Void = {}
    var beginMode: () -> Void = {}
    var resume: () -> Void = {}
    var mainMenu: () -> Void = {}
    var enterPhoto: () -> Void = {}
    var toggleMute: () -> Void = {}
    var quit: () -> Void = { NSApp.terminate(nil) }

    // First-run tips (TipSequence in QuietMoonCore): a tip is marked seen when it is put up,
    // and its clock only runs while the game does
    private var tips = TipSequence()
    private var tipMode: PlayMode?
    private var tipProgress: TipProgress { TipProgress(store: store) }

    /// Queues the tips of `mode` that have not been shown yet.
    func queueTips(for mode: PlayMode) {
        guard settings.showTips else { return }
        let seen = tipProgress.seen(mode: mode.rawValue, total: mode.tips.count)
        guard seen < mode.tips.count else { return }
        tips.queue(mode.tips, seen: seen)
        tipMode = mode
    }

    func resetTips() {
        tipProgress.reset(modes: PlayMode.allCases.map(\.rawValue))
        // A sequence still running would store its old count over the reset: it starts over
        if let tipMode { tips.rewind(tipMode.tips) }
    }

    /// Advances the tip line; called every frame with the frame time. Paused, photo-mode and
    /// intro-panel time does not count against a tip.
    func updateTips(dt: Double) {
        if let seen = tips.advance(dt: dt, running: !blocksGame), let mode = tipMode {
            tipProgress.markSeen(seen, mode: mode.rawValue, total: mode.tips.count)
        }
        if tip != tips.current { tip = tips.current }
    }

    func clearTips() {
        tips.clear()
        tip = nil
    }
}

// MARK: Views

private let accent = Color(red: 0.55, green: 0.78, blue: 1.0)

/// Menus and screens that take clicks. Shown only while a menu is up.
struct FrontEndView: View {
    @ObservedObject var model: FrontEndModel

    var body: some View {
        ZStack {
            switch model.screen {
            case .menu: mainMenu
            case .paused: pauseMenu
            case .settings: SettingsView(model: model)
            case .photo: EmptyView()   // PhotoOverlay (PhotoPanel.swift) draws the photo panel
            case .playing:
                if model.intro { intro(model.mode) }
            }
        }
        // Moving the mouse hands the menus back to it (the keyboard highlight goes away)
        .onContinuousHover { phase in
            if case let .active(point) = phase { model.mouseMoved(to: point) }
        }
    }

    private var mainMenu: some View {
        VStack(spacing: 0) {
            Spacer()
            Text("QUIET MOON").font(.system(size: 64, weight: .thin)).tracking(18).foregroundColor(.white)
            Text(model.menuPage == .main ? "Explore a procedural Moon" : "Choose how to explore")
                .font(.system(size: 16)).foregroundColor(.white.opacity(0.65)).padding(.top, 6)
            Group {
                if model.menuPage == .main {
                    VStack(spacing: 12) {
                        MenuButton(title: "Play", primary: true, lit: model.lit(.play)) { model.activate(.play) }
                        MenuButton(title: "Settings", lit: model.lit(.settings)) { model.activate(.settings) }
                        MenuButton(title: "Quit", lit: model.lit(.quit)) { model.activate(.quit) }
                    }
                } else {
                    VStack(spacing: 10) {
                        CampaignMenuCard(model: model)
                            .padding(.bottom, 6)
                        ModeButton(mode: .explore, key: "1", model: model)
                        ModeButton(mode: .lander, key: "2", model: model)
                        ModeButton(mode: .orbit, key: "3", model: model)
                        ModeButton(mode: .rover, key: "4", model: model)
                        MenuButton(title: "Back", lit: model.lit(.back)) { model.activate(.back) }
                            .padding(.top, 8)
                    }
                }
            }
            .padding(.top, 36)
            Spacer()
            Text(model.menuPage == .main ? "Return to play  ·  ↑ ↓ choose" : "Press 1-5, or ↑ ↓ and Return  ·  Esc back")
                .font(.system(size: 12)).foregroundColor(.white.opacity(0.45)).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [.black.opacity(0.45), .clear, .black.opacity(0.45)],
                                   startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
        .animation(.easeInOut(duration: 0.2), value: model.menuPage)
    }

    private var pauseMenu: some View {
        dialog {
            Text("Paused").font(.system(size: 30, weight: .semibold))
            VStack(spacing: 10) {
                wideButton("Continue", primary: true, lit: model.lit(.resume)) { model.activate(.resume) }
                if model.campaignActive {
                    wideButton("Restart from checkpoint", lit: model.lit(.restartCheckpoint)) { model.activate(.restartCheckpoint) }
                }
                wideButton("Controls", lit: model.lit(.controls)) { model.activate(.controls) }
                if model.mode != .orbit { wideButton("Photo mode", lit: model.lit(.photo)) { model.activate(.photo) } }
                wideButton("Settings", lit: model.lit(.pauseSettings)) { model.activate(.pauseSettings) }
                wideButton("Main menu", lit: model.lit(.mainMenu)) { model.activate(.mainMenu) }
            }
            Text(model.mode == .orbit ? "Esc to continue  ·  ↑ ↓ and Return choose" : "Esc to continue  ·  ↑ ↓ and Return choose  ·  P photo mode")
                .font(.system(size: 12)).opacity(0.5)
        }
    }

    private func intro(_ mode: PlayMode) -> some View {
        dialog {
            Text(mode.intro.kicker)
                .font(.system(size: 12, weight: .semibold)).tracking(3).foregroundColor(accent)
            Text(mode.intro.title).font(.system(size: 34, weight: .bold)).tracking(4)
            Text(mode.intro.line)
                .opacity(0.8)
            ControlsGrid(rows: mode.controls).padding(.vertical, 6)
            wideButton(mode.intro.button, primary: true) { model.beginMode() }
            Text("Return to start").font(.system(size: 12)).opacity(0.5)
        }
    }
}

/// The story campaign on the mode menu: a wide card with New game and Continue.
struct CampaignMenuCard: View {
    @ObservedObject var model: FrontEndModel
    @State private var hovered = false

    var body: some View {
        // Keyboard highlight (Return then continues or begins the story), else the mouse
        let lit = model.lit(.campaign) ?? hovered
        return HStack(spacing: 14) {
            Text("5").font(.system(size: 13, weight: .semibold, design: .monospaced))
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(lit ? 0.3 : 0.12)).cornerRadius(4)
            VStack(alignment: .leading, spacing: 3) {
                Text("STORY").font(.system(size: 10, weight: .bold)).tracking(2).foregroundColor(accent)
                Text("The Long Quiet").font(.system(size: 21, weight: .semibold))
                Text("Fly down to a mirror on the far side, then find a way home").font(.system(size: 13)).opacity(0.7)
            }
            Spacer()
            VStack(spacing: 6) {
                if model.hasSavedCampaign {
                    smallButton("Continue", primary: true) { model.startCampaign(false) }
                    smallButton("New game", primary: false) { model.startCampaign(true) }
                } else {
                    smallButton("Begin", primary: true) { model.startCampaign(true) }
                }
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(width: 460)
        .background(lit ? accent.opacity(0.22) : Color.black.opacity(0.55))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(lit ? accent : accent.opacity(0.45), lineWidth: lit ? 1.5 : 1))
        .cornerRadius(8)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }

    private func smallButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(1.5)
                .frame(width: 104).padding(.vertical, 6)
                .background(primary ? accent : Color.white.opacity(0.14))
                .foregroundColor(primary ? .black : .white)
                .cornerRadius(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Main menu entry with hover and press states.
struct MenuButton: View {
    let title: String
    var primary = false
    /// Keyboard highlight: nil while the mouse is in charge (then hovering lights the button).
    var lit: Bool? = nil
    let action: () -> Void
    @State private var mouseOver = false

    var body: some View {
        let hovered = lit ?? mouseOver
        Button(action: action) {
            Text(title.uppercased())
                .font(.system(size: 17, weight: .semibold)).tracking(4)
                .frame(width: 300).padding(.vertical, 13)
                .foregroundColor(hovered ? .black : .white)
                .background(hovered ? accent : Color.black.opacity(primary ? 0.55 : 0.4))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(hovered ? accent : Color.white.opacity(primary ? 0.45 : 0.2)))
                .cornerRadius(8)
                .scaleEffect(hovered ? 1.04 : 1)
                .shadow(color: accent.opacity(hovered ? 0.5 : 0), radius: 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { mouseOver = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}

/// A game mode card: hovering it turns the background to that mode.
struct ModeButton: View {
    let mode: PlayMode?
    let key: String
    @ObservedObject var model: FrontEndModel
    @State private var hovered = false

    var body: some View {
        let enabled = mode != nil
        let lit = (mode.flatMap { model.lit(.mode($0)) } ?? hovered) && enabled
        Button { if let mode { model.activate(.mode(mode)) } } label: {
            HStack(spacing: 14) {
                Text(key).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(key.isEmpty ? 0 : (lit ? 0.3 : 0.12))).cornerRadius(4)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(mode?.title ?? "Orbital descent").font(.system(size: 19, weight: .semibold))
                        if !enabled {
                            Text("COMING SOON").font(.system(size: 9, weight: .bold)).tracking(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.white.opacity(0.15)).cornerRadius(3)
                        }
                    }
                    Text(mode?.subtitle ?? "Deorbit the lunar module and fly it to touchdown").font(.system(size: 13)).opacity(0.7)
                }
                Spacer()
                if enabled { Text("›").font(.system(size: 26, weight: .light)).opacity(lit ? 1 : 0.3) }
            }
            .foregroundColor(.white.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(width: 460)
            .background(lit ? accent.opacity(0.28) : Color.black.opacity(0.45))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(lit ? accent : Color.white.opacity(0.18), lineWidth: lit ? 1.5 : 1))
            .cornerRadius(8)
            .scaleEffect(lit ? 1.03 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .onHover { inside in
            hovered = inside
            if inside { model.hoverMode = mode } else if model.hoverMode == mode { model.hoverMode = nil }
        }
        // The mouse took over from the keyboard while the pointer rests on this card: no new
        // hover event comes, so show this card's mode again
        .onChange(of: model.menu.highlighted == nil) { _, mouseLeads in
            if mouseLeads && hovered { model.hoverMode = mode }
        }
        .animation(.easeOut(duration: 0.15), value: lit)
    }
}

/// Slight push-in while the mouse button is down.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1).opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct ControlsGrid: View {
    let rows: [(String, String)]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0).font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.white.opacity(0.12)).cornerRadius(4)
                        .gridColumnAlignment(.trailing)
                    Text(row.1).font(.system(size: 13)).opacity(0.85)
                }
            }
        }
    }
}

private func dialog<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(spacing: 14, content: content)
        .foregroundColor(.white)
        .padding(30)
        .frame(minWidth: 380)
        .background(Color.black.opacity(0.78))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.15)))
        .cornerRadius(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.25))
}

private func wideButton(_ title: String, primary: Bool = false, lit: Bool? = nil, action: @escaping () -> Void) -> some View {
    WideButton(title: title, primary: primary, lit: lit, action: action)
}

private struct WideButton: View {
    let title: String
    let primary: Bool
    /// Keyboard highlight: nil while the mouse is in charge.
    var lit: Bool? = nil
    let action: () -> Void
    @State private var mouseOver = false
    var body: some View {
        let hovered = lit ?? mouseOver
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: .semibold)).tracking(primary ? 2 : 0)
                .frame(width: 260).padding(.vertical, 10)
                .background(primary ? accent.opacity(hovered ? 1 : 0.8) : Color.white.opacity(hovered ? 0.24 : 0.1))
                .foregroundColor(primary ? .black : .white)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(lit == true ? 0.95 : (hovered ? 0.5 : 0)),
                                                                  lineWidth: lit == true ? 2 : 1))
                .cornerRadius(7)
                .scaleEffect(hovered ? 1.03 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { mouseOver = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}

struct SettingsView: View {
    @ObservedObject var model: FrontEndModel
    @State private var tab = "Video"

    var body: some View {
        dialog {
            Text("Settings").font(.system(size: 28, weight: .semibold))
            Picker("", selection: $tab) {
                ForEach(["Video", "Audio", "Controls", "General"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 400)
            VStack(alignment: .leading, spacing: 14) {
                switch tab {
                case "Video": video
                case "Audio": audio
                case "Controls": controls
                default: general
                }
            }
            .frame(width: 420, alignment: .leading)
            .frame(minHeight: 230, alignment: .top)
            wideButton("Back", primary: true) { model.screen = model.settingsReturn }
        }
    }

    @ViewBuilder private var video: some View {
        row("Boulders", "Rocks and boulder fields across the surface.") { Toggle("", isOn: $model.settings.drawRocks).labelsHidden() }
        row("Pebbles", "Raised stones and chips close to the camera.") { Toggle("", isOn: $model.settings.drawPebbles).labelsHidden() }
        row("Render scale", "Lower the 3D resolution for smoother play.") {
            Picker("", selection: $model.settings.renderScale) {
                Text("50%").tag(0.5); Text("67%").tag(0.67); Text("75%").tag(0.75); Text("100%").tag(1.0)
            }.labelsHidden().frame(width: 110)
        }
        row("MetalFX upscaling", "Sharpens the picture when the render scale is below 100%.") {
            Toggle("", isOn: Binding(get: { model.settings.metalFXOn }, set: { model.settings.metalFX = $0 })).labelsHidden()
        }
        row("HDR", model.hdrAvailable ? "Sunlit ground, the Earth and engine glow brighter than white on this display."
                                      : "This display has no HDR range, so the picture stays in SDR.") {
            Toggle("", isOn: Binding(get: { model.settings.hdrOn }, set: { model.settings.hdr = $0 })).labelsHidden()
                .disabled(!model.hdrAvailable)
        }
        if model.hdrAvailable && model.settings.hdrOn {
            row("HDR brightness", String(format: "%.1f× exposure for the HDR picture.", model.settings.hdrBrightnessValue)) {
                Slider(value: Binding(get: { model.settings.hdrBrightnessValue }, set: { model.settings.hdrBrightness = $0 }),
                       in: 1...2.5).frame(width: 140)
            }
        }
        row("Eye adaptation", "The view darkens towards the Sun and Earth, and stars fade in daylight.") {
            Toggle("", isOn: Binding(get: { model.settings.eyeAdaptationOn }, set: { model.settings.eyeAdaptation = $0 })).labelsHidden()
        }
        row("Sun height", String(format: "%.0f° above the horizon. Low sun gives long Apollo-style shadows.", model.settings.sunElevationDeg)) {
            Slider(value: $model.settings.sunElevationDeg, in: 5...75).frame(width: 140)
        }
        row("Frame rate counter", "Show fps and triangle counts in the corner.") { Toggle("", isOn: $model.settings.showFPS).labelsHidden() }
    }

    @ViewBuilder private var audio: some View {
        row("Mute sound", "Applies to lander engines, thrusters and impacts. M toggles it in flight.") {
            Toggle("", isOn: Binding(get: { model.muted }, set: { if $0 != model.muted { model.toggleMute() } })).labelsHidden()
        }
    }

    @ViewBuilder private var controls: some View {
        row("Mouse sensitivity", String(format: "%.1f×", model.settings.mouseSensitivity)) {
            Slider(value: $model.settings.mouseSensitivity, in: 0.3...3).frame(width: 140)
        }
        row("Invert vertical look", "Move the mouse up to look down.") { Toggle("", isOn: $model.settings.invertY).labelsHidden() }
        row("Cockpit mouse look", "Move the mouse to look around from the rover seat.") { Toggle("", isOn: $model.settings.cockpitLook).labelsHidden() }
        Text("Press ? in any mode to see its keys.").font(.system(size: 12)).opacity(0.6)
    }

    @ViewBuilder private var general: some View {
        row("Tips", "Short hints the first time each mode starts.") { Toggle("", isOn: $model.settings.showTips).labelsHidden() }
        row("Show tips again", "Replay the first-run hints in every mode.") {
            Button("Reset") { model.resetTips() }
        }
    }

    private func row<Control: View>(_ title: String, _ detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 11)).opacity(0.6).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            control()
        }
    }
}

/// Controls panel (?) and tip line; drawn without hit testing over the game.
struct HelpOverlay: View {
    @ObservedObject var model: FrontEndModel

    var body: some View {
        ZStack {
            if model.screen == .playing && !model.intro {
                if model.showControls {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(model.mode.title.uppercased()) · CONTROLS").font(.system(size: 12, weight: .semibold)).tracking(2)
                            .foregroundColor(accent)
                        ControlsGrid(rows: model.mode.controls + (model.mode == .orbit ? [] : PhotoKeys.helpRows))
                        if model.mode != .orbit {
                            Text(PhotoKeys.summary).font(.system(size: 11)).opacity(0.6).frame(maxWidth: 330, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("? hides this").font(.system(size: 11)).opacity(0.5)
                    }
                    .foregroundColor(.white)
                    .padding(18)
                    .background(Color.black.opacity(0.7))
                    .cornerRadius(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, 20)
                }
                VStack {
                    Spacer()
                    if let tip = model.tip {
                        Text(tip)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Color.black.opacity(0.65))
                            .cornerRadius(20)
                            .transition(.opacity)
                    }
                    if !model.showControls && model.mode != .orbit && !(model.mode == .lander && model.missionPickerOpen) {
                        Text("?  controls    P  photo    Esc  menu").font(.system(size: 11)).foregroundColor(.white.opacity(0.45))
                    }
                }
                // The navball sits at the bottom centre in orbit; the rover's key strip reaches the
                // centre in a narrow window
                .padding(.bottom, model.mode == .orbit ? 300 : (model.mode == .rover ? 72 : 44))
                .animation(.easeInOut(duration: 0.3), value: model.tip)
            }
        }
    }
}
