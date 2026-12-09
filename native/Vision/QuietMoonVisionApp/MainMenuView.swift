// The main menu window: a picture of the Moon that fades into the window's
// glass, the title, and a card per mode. Looking at a card highlights it and
// swaps the big picture for that mode's (a hover effect group: the system
// draws it, the app never learns where the eyes are). A bottom ornament holds
// the controller status, Controls and Settings.

import SwiftUI
import QuietMoonCore

struct MainMenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismissThisWindow
    @Namespace private var hoverGroups
    /// A second menu window (the system restoring one while the app opens another) closes itself.
    @State private var isSpare = false

    static let size = CGSize(width: 1200, height: 740)

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .topLeading) {
            Backdrop(groups: hoverGroups)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("QUIET MOON")
                        .font(.system(size: 62, weight: .thin))
                        .tracking(17)
                    Text("A procedural Moon to fly over, land on and drive across.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .shadow(color: .black.opacity(0.45), radius: 12)
                Spacer(minLength: 0)
                HStack(alignment: .top, spacing: 22) {
                    ForEach(GameMode.allCases) { mode in
                        ModeCard(mode: mode, groups: hoverGroups)
                    }
                }
            }
            .padding(.horizontal, 46)
            .padding(.top, 50)
            .padding(.bottom, 44)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ornament(attachmentAnchor: .scene(.bottom), contentAlignment: .top) {
            MenuOrnament()
                .padding(.top, 24)
        }
        .sheet(isPresented: $model.showSettings) {
            NavigationStack {
                SettingsForm()
                    .navigationTitle("Settings")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showSettings = false }
                        }
                    }
            }
            .frame(width: 640, height: 720)
        }
        .sheet(isPresented: $model.showControls) {
            NavigationStack {
                ControlsView(mode: $model.controlsMode)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showControls = false }
                        }
                    }
            }
            .frame(width: 640, height: 720)
        }
        .bindSceneActions(model)
        .onAppear {
            if model.menuOpen {
                isSpare = true
                dismissThisWindow()
            } else {
                model.menuOpen = true
            }
        }
        .onDisappear { if !isSpare { model.menuOpen = false } }
        .task { await model.launchSequence() }
    }
}

/// The big picture: the featured mode, with each mode's picture on top, shown while its card is looked at.
private struct Backdrop: View {
    @Environment(AppModel.self) private var model
    let groups: Namespace.ID
    /// A slow push in and out, so the Moon feels alive behind the glass.
    @State private var drift = false

    var body: some View {
        ZStack {
            ZStack {
                MoonPicture(mode: model.highlighted ?? model.featured)
                    .id(model.highlighted ?? model.featured)
                    .transition(.opacity)
                ForEach(GameMode.allCases) { mode in
                    MoonPicture(mode: mode)
                        .hoverEffect(in: HoverEffectGroup(id: mode.rawValue, in: groups, behavior: .followsGroup)) { effect, isActive, _ in
                            effect.opacity(isActive ? 1 : 0)
                        }
                }
            }
            .scaleEffect(drift ? 1.06 : 1, anchor: .center)
            .onAppear {
                withAnimation(.easeInOut(duration: 40).repeatForever(autoreverses: true)) { drift = true }
            }
            // Darken the top left a little for the title
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0),
                                   .init(color: .black.opacity(0.0), location: 0.6)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        // Fade into the window's glass behind the cards
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black, location: 0.5),
                                   .init(color: .black.opacity(0), location: 0.86)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A mode: its picture, name and one line, as one big button.
private struct ModeCard: View {
    @Environment(AppModel.self) private var model
    let mode: GameMode
    let groups: Namespace.ID

    private static let corner: CGFloat = 30

    var body: some View {
        let lit = model.highlighted == mode
        Button {
            Task { await model.play(mode) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                MoonPicture(mode: mode)
                    .frame(height: 168)
                    .overlay(alignment: .topLeading) {
                        Label(mode.kicker.uppercased(), systemImage: mode.symbol)
                            .font(.caption.weight(.semibold))
                            .tracking(1.2)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: .capsule)
                            .padding(14)
                    }
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(mode.title)
                            .font(.title3.weight(.semibold))
                        Text(mode.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2, reservesSpace: true)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill")
                        .font(.title3)
                        .frame(width: 50, height: 50)
                        .background(lit ? AnyShapeStyle(.white.opacity(0.28)) : AnyShapeStyle(.thinMaterial), in: .circle)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
            .overlay {
                // The look of a gazed-at card, for the -menu-hover screenshots
                if lit {
                    RoundedRectangle(cornerRadius: Self.corner)
                        .fill(.white.opacity(0.08))
                    RoundedRectangle(cornerRadius: Self.corner)
                        .strokeBorder(.white.opacity(0.6), lineWidth: 2)
                }
            }
            .clipShape(.rect(cornerRadius: Self.corner))
            .scaleEffect(lit ? 1.035 : 1)
            .shadow(color: .black.opacity(lit ? 0.45 : 0.25), radius: lit ? 24 : 12, y: lit ? 10 : 6)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.roundedRectangle(radius: Self.corner))
        .contentShape(.hoverEffect, .rect(cornerRadius: Self.corner))
        .hoverEffect(.highlight, in: HoverEffectGroup(id: mode.rawValue, in: groups))
        .hoverEffect { effect, isActive, _ in
            effect.scaleEffect(isActive ? 1.035 : 1)
        }
        .accessibilityLabel(mode.title)
        .accessibilityHint(mode.subtitle)
    }
}

/// Bottom ornament: is a controller connected, and the Controls and Settings panels.
private struct MenuOrnament: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Label(model.controllerName.map { "\($0) connected" } ?? "Connect a game controller to play",
                  systemImage: model.controllerName == nil ? "gamecontroller" : "gamecontroller.fill")
                .font(.callout)
                .foregroundStyle(model.controllerName == nil ? .secondary : .primary)
                .padding(.leading, 18)
                .padding(.trailing, 10)
            Divider()
                .frame(height: 30)
            Button {
                model.showControls = true
            } label: {
                Label("Controls", systemImage: "list.bullet.rectangle")
            }
            Button {
                model.showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .controlSize(.large)
        .padding(10)
        .glassBackgroundEffect(in: .capsule)
    }
}
