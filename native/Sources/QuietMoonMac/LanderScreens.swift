// Fly the Lander screens that take clicks: the mission picker, the briefing
// with its LAUNCH button and the debrief with Retry / Next Mission / Missions
// (the web game's LanderScreens). The instruments stay in HUDView, which is
// mounted without hit testing; this layer sits above it and only catches the
// mouse where a panel or button is drawn, so chase-camera drags still work
// around the debrief.

import QuietMoonCore
import SwiftUI

/// Colours shared with the web HUD and screens (LanderHUD.css, LanderScreens.css).
enum LanderPalette {
    static let green = Color(red: 0x63 / 255.0, green: 0xe0 / 255.0, blue: 0x8a / 255.0)
    static let amber = Color(red: 0xff / 255.0, green: 0xc9 / 255.0, blue: 0x4d / 255.0)
    static let red = Color(red: 0xff / 255.0, green: 0x5f / 255.0, blue: 0x56 / 255.0)
    static let pad = Color(red: 0x7f / 255.0, green: 0xd4 / 255.0, blue: 0xff / 255.0)
    static let padText = Color(red: 0xbf / 255.0, green: 0xe6 / 255.0, blue: 0xff / 255.0)
    static let assist = Color(red: 0xff / 255.0, green: 0xb3 / 255.0, blue: 0x47 / 255.0)
    static let label = Color(red: 0x9a / 255.0, green: 0xa7 / 255.0, blue: 0xba / 255.0)
    static let star = Color(red: 0xff / 255.0, green: 0xd1 / 255.0, blue: 0x66 / 255.0)
    /// The menu's highlight blue (FrontEnd.swift).
    static let accent = Color(red: 0.55, green: 0.78, blue: 1.0)
}

final class LanderScreensModel: ObservableObject {
    @Published var pickerOpen = false {
        didSet { if pickerOpen != oldValue { pickerChanged(pickerOpen) } }
    }
    @Published var cards: [MissionCard] = []
    /// The card the arrow keys (or the mouse) are on.
    @Published var highlight = 0

    // Actions, set by GameController
    var selectMission: (Int) -> Void = { _ in }
    var backToMenu: () -> Void = {}
    /// Lets the front end hide its bottom key hint under the picker (the picker has its own).
    var pickerChanged: (Bool) -> Void = { _ in }
    var showMissions: () -> Void = {}
    /// LAUNCH and Next Mission: the same as Return.
    var confirm: () -> Void = {}
    /// Retry: the same as R.
    var retry: () -> Void = {}

    /// Button clicks waiting to join the next frame's keyboard input.
    var clickedConfirm = false
    var clickedRestart = false
    /// --snapshot-agl heights not yet written (headless runs).
    var pendingAGLSnapshots: [Double] = []
}

struct LanderScreensView: View {
    @ObservedObject var hud: HUDModel
    @ObservedObject var model: LanderScreensModel

    var body: some View {
        let d = hud.data
        ZStack {
            if !d.hideGameHUD && !d.explore && !d.driving && !d.campaign {
                if model.pickerOpen {
                    MissionPickerView(model: model)
                } else if d.phase == .briefing {
                    LanderBriefingView(d: d, model: model)
                } else if d.phase == .debrief {
                    LanderDebriefView(d: d, model: model)
                }
            }
        }
        .foregroundColor(.white)
    }
}

// MARK: Mission picker

struct MissionPickerView: View {
    @ObservedObject var model: LanderScreensModel

    private var rows: [[MissionCard]] {
        stride(from: 0, to: model.cards.count, by: MissionSelect.columns).map {
            Array(model.cards[$0..<min($0 + MissionSelect.columns, model.cards.count)])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Text("LUNAR DESCENT").font(.system(size: 12, weight: .semibold)).tracking(4).foregroundColor(LanderPalette.accent)
            Text("MISSIONS").font(.system(size: 46, weight: .thin)).tracking(14).padding(.top, 4)
            Text("Pick a mission. Land to unlock the next one.")
                .font(.system(size: 16)).foregroundColor(.white.opacity(0.65)).padding(.top, 6)
            grid.padding(.top, 28)
            MenuButton(title: "Menu") { model.backToMenu() }.padding(.top, 26)
            Text("Arrow keys and Return, or click a card")
                .font(.system(size: 12)).foregroundColor(.white.opacity(0.45)).padding(.top, 14)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.45))
    }

    @ViewBuilder private var grid: some View {
        let cards = VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    ForEach(row) { card in
                        MissionCardButton(card: card, highlighted: card.index == model.highlight,
                                          hover: { model.highlight = card.index },
                                          action: { model.selectMission(card.index) })
                            .id(card.index)
                    }
                }
            }
        }
        // Without a score store every mission is open: far more cards than fit
        if rows.count > 5 {
            // The arrow keys can move the highlight past the visible rows: keep it in view
            ScrollViewReader { proxy in
                ScrollView { cards.padding(6) }
                    .frame(maxHeight: 5 * 116)
                    .onChange(of: model.highlight) { _, index in
                        withAnimation(.easeInOut(duration: 0.15)) { proxy.scrollTo(index) }
                    }
            }
        } else {
            cards
        }
    }
}

private struct MissionCardButton: View {
    let card: MissionCard
    let highlighted: Bool
    let hover: () -> Void
    let action: () -> Void

    var body: some View {
        let lit = highlighted && !card.locked
        Button(action: action) {
            VStack(spacing: 5) {
                Text(verbatim: "\(card.index + 1)").font(.system(size: 30, weight: .bold))
                if card.locked {
                    Image(systemName: "lock.fill").font(.system(size: 13)).opacity(0.8)
                } else {
                    stars(card.best?.stars ?? 0)
                }
                Text(verbatim: card.best.map { "\(Int($0.score))" } ?? " ")
                    .font(.system(size: 12, design: .monospaced)).foregroundColor(LanderPalette.label)
            }
            .frame(width: 132, height: 104)
            .background(lit ? LanderPalette.accent.opacity(0.28) : Color.black.opacity(0.45))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(lit ? LanderPalette.accent : Color.white.opacity(0.18), lineWidth: lit ? 1.5 : 1))
            .cornerRadius(8)
            .scaleEffect(lit ? 1.04 : 1)
            .opacity(card.locked ? 0.4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(card.locked)
        .focusable(false)
        .onHover { if $0 && !card.locked { hover() } }
        .animation(.easeOut(duration: 0.15), value: lit)
    }

    private func stars(_ filled: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Text("★").font(.system(size: 14)).foregroundColor(i < filled ? LanderPalette.star : Color.white.opacity(0.25))
            }
        }
    }
}

// MARK: Briefing

struct LanderBriefingView: View {
    let d: HUDData
    let model: LanderScreensModel

    var body: some View {
        landerPanel {
            HStack(spacing: 16) {
                Text("◀").opacity(d.missionIndex > 0 ? 0.8 : 0.15)
                Text("Mission \(d.missionIndex + 1)").font(.system(size: 28, weight: .bold))
                Text("▶").opacity(d.missionIndex < d.highestUnlocked ? 0.8 : 0.15)
            }
            if let best = d.bestScore {
                Text("Best \(Int(best))  " + String(repeating: "★", count: d.bestStars) + String(repeating: "☆", count: 3 - d.bestStars))
                    .foregroundColor(.yellow).opacity(0.9)
            }
            Text(String(format: "Pad %.0f m away  ·  fuel %.0f kg  ·  pad bonus ×%.1f", d.padDistance, d.fuelKg, d.padMultiplier))
                .opacity(0.8)
            Divider().background(Color.white.opacity(0.3))
            keyList
            LanderScreenButton(title: d.terrainReady ? "LAUNCH" : "Preparing terrain…", key: d.terrainReady ? "Return" : nil,
                               primary: true, enabled: d.terrainReady, wide: true) { model.confirm() }
            Text("Return or Space to launch  ·  ? for all controls  ·  Esc menu").font(.system(size: 12)).opacity(0.6)
        }
    }

    /// Every flying key, plus what the arrows and Space do before launch.
    private var keyList: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("W/S A/D  tilt (release to level)    Q/E or ←/→  yaw")
            Text("↑/↓  throttle    Space  full thrust    X  cut")
            Text("H  hover hold    V  glance down    C  camera    R  restart")
            Text("Before launch:  ←/→  choose mission    Return or Space  launch")
                .foregroundColor(LanderPalette.accent)
        }
        .font(.system(size: 13, design: .monospaced))
        .opacity(0.85)
    }
}

// MARK: Debrief

struct LanderDebriefView: View {
    let d: HUDData
    let model: LanderScreensModel

    var body: some View {
        landerPanel {
            if let s = d.score {
                let crashed = s.grade == .crash
                Text(crashed ? "Crashed" : s.grade.rawValue.capitalized)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(crashed ? .red : (s.grade == .hard ? .orange : .green))
                if let reason = d.crashReason, crashed { Text(reason).opacity(0.85) }
                if !crashed {
                    Text(String(repeating: "★", count: s.stars) + String(repeating: "☆", count: 3 - s.stars))
                        .font(.system(size: 26)).foregroundColor(.yellow)
                    VStack(alignment: .leading, spacing: 3) {
                        row("Touchdown", s.touchdownPoints)
                        row("Softness", s.softness)
                        row("Precision", s.precision)
                        row("Fuel", s.fuelBonus)
                        if s.padMultiplier != 1 { Text(String(format: "Pad multiplier ×%.2f", s.padMultiplier)) }
                        if s.assistMultiplier != 1 { Text(String(format: "Hover hold ×%.2f", s.assistMultiplier)) }
                        if s.instrumentsBonus > 0 { row("Instruments only", s.instrumentsBonus) }
                    }
                    .font(.system(size: 14, design: .monospaced))
                    Text("Score \(Int(s.total))").font(.system(size: 24, weight: .bold))
                    if d.isNewBest {
                        Text("NEW BEST").font(.system(size: 16, weight: .heavy)).foregroundColor(.yellow)
                    }
                    if let best = d.previousBest {
                        Text("Best: \(Int(best.score)) " + String(repeating: "★", count: best.stars)).opacity(0.75)
                    } else if d.isNewBest {
                        Text("First landing on this mission").opacity(0.75)
                    }
                }
                Text(String(format: "Impact %.1f m/s  ·  drift %.1f m/s  ·  tilt %.0f°  ·  %.1f m from pad",
                            d.stats.maxVerticalSpeed, d.stats.maxDriftSpeed, d.stats.maxTiltDeg, d.stats.distanceToPadCenter))
                    .font(.system(size: 12)).opacity(0.7)
                // After a crash the natural action is Retry; a crash does not unlock the next mission
                HStack(spacing: 10) {
                    LanderScreenButton(title: "Retry", key: "R", primary: crashed) { model.retry() }
                    LanderScreenButton(title: "Next Mission", key: "Return", primary: !crashed, enabled: !crashed) { model.confirm() }
                    LanderScreenButton(title: "Missions", key: nil) { model.showMissions() }
                }
                .padding(.top, 4)
            }
        }
    }

    private func row(_ label: String, _ value: Double) -> some View {
        HStack { Text(label); Spacer(); Text("\(Int(value.rounded()))") }.frame(width: 260)
    }
}

// MARK: Shared pieces

/// The briefing and debrief card (the look HUDView's panels had).
private func landerPanel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(spacing: 12, content: content)
        .padding(28)
        .background(Color.black.opacity(0.65))
        .cornerRadius(12)
        .frame(maxWidth: 600)
}

/// A screen button with its key shown beside the title. Disabled buttons dim and ignore clicks.
struct LanderScreenButton: View {
    let title: String
    let key: String?
    var primary = false
    var enabled = true
    var wide = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let lit = hovered && enabled
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: wide ? 17 : 15, weight: .semibold)).tracking(wide ? 3 : 0.5)
                if let key {
                    Text(key).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(primary ? Color.black.opacity(0.45) : Color.white.opacity(0.35)))
                        .opacity(0.85)
                }
            }
            .frame(width: wide ? 300 : 170).padding(.vertical, wide ? 12 : 10)
            .foregroundColor(primary ? .black : .white)
            .background(primary ? LanderPalette.accent.opacity(lit ? 1 : 0.82) : Color.white.opacity(lit ? 0.24 : 0.1))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(lit ? 0.5 : (primary ? 0 : 0.2))))
            .cornerRadius(7)
            .scaleEffect(lit ? 1.03 : 1)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .focusable(false)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}
