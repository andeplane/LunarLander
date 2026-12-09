// The small glass window that floats in the immersive space: the pause menu
// (Menu button, a pinch in the space) and the first-run intro of a mode.
// Settings and Controls push onto the same window.

import SwiftUI
import QuietMoonCore
import QuietMoonVision

enum PanelRoute: Hashable {
    case settings, controls
}

struct PanelView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [PanelRoute] = []
    @State private var controlsMode: GameMode = .lander

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch model.panel {
                case .intro(let mode)?:
                    IntroPanel(mode: mode, path: $path)
                default:
                    PausePanel(path: $path)
                }
            }
            .navigationDestination(for: PanelRoute.self) { route in
                switch route {
                case .settings:
                    SettingsForm().navigationTitle("Settings")
                case .controls:
                    ControlsView(mode: $controlsMode)
                }
            }
        }
        .frame(width: 520, height: 700)
        .bindSceneActions(model)
        .onAppear {
            model.panelAppeared()
            controlsMode = model.session.currentMode
        }
        .onDisappear { model.panelClosed() }
        .onChange(of: model.panel) { _, _ in
            path = []
            controlsMode = model.session.currentMode
        }
        .task(id: model.panel) {
            while !Task.isCancelled, model.panel == .paused {
                model.status = model.session.currentStatus
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

private struct PausePanel: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [PanelRoute]

    private var mode: GameMode { model.session.currentMode }

    private var statusLine: String {
        let s = model.status
        switch mode {
        case .lander:
            let mission = "Mission \(s.missionIndex + 1)"
            switch s.landerPhase {
            case .briefing: return "\(mission) · ready to begin the descent"
            case .flying: return String(format: "%@ · %.0f m up · %.1f m/s down", mission, max(s.altitude, 0), s.speed)
            case .landed: return "\(mission) · landed"
            case .crashed: return "\(mission) · crashed"
            case .debrief: return "\(mission) · on the surface"
            }
        case .explore:
            return String(format: "%.0f m above the ground · %.0f m/s", s.altitude, s.speed)
        case .rover:
            let distance = s.distance >= 1000 ? String(format: "%.2f km", s.distance / 1000) : String(format: "%.0f m", s.distance)
            return String(format: "%@ driven · %.1f km/h", distance, s.speed * 3.6)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(systemName: mode.symbol)
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                Text("Paused")
                    .font(.extraLargeTitle2)
                Text(mode.title)
                    .font(.title3)
                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.bottom, 26)

            VStack(spacing: 12) {
                Button {
                    model.resume()
                } label: {
                    Label("Resume", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)

                Button {
                    model.restart()
                } label: {
                    Label(mode == .lander ? "Restart Mission" : "Start Over", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)

                HStack(spacing: 10) {
                    ForEach(GameMode.allCases) { other in
                        Button {
                            model.change(to: other)
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: other.symbol)
                                    .font(.title3)
                                Text(other.shortTitle)
                                    .font(.callout)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonBorderShape(.roundedRectangle(radius: 18))
                        .disabled(other == mode)
                        .opacity(other == mode ? 0.55 : 1)
                    }
                }
                .padding(.top, 6)

                HStack(spacing: 10) {
                    Button {
                        path.append(.settings)
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                            .frame(maxWidth: .infinity)
                    }
                    Button {
                        path.append(.controls)
                    } label: {
                        Label("Controls", systemImage: "list.bullet.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                }
                .controlSize(.large)
                .padding(.top, 6)

                Button(role: .destructive) {
                    Task { await model.leave() }
                } label: {
                    Label("Leave the Moon", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .padding(.top, 6)
            }

            Spacer(minLength: 16)
            Text(model.status.controllerConnected || model.controllerName != nil
                 ? "Menu on the controller resumes"
                 : model.status.handGestures
                 ? "Pinch twice quickly while playing to come back here"
                 : "Look anywhere on the Moon and pinch to come back here")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 36)
        .padding(.top, 34)
        .padding(.bottom, 26)
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct IntroPanel: View {
    @Environment(AppModel.self) private var model
    let mode: GameMode
    @Binding var path: [PanelRoute]

    private var startTitle: String {
        switch mode {
        case .lander: return "Take the Controls"
        case .explore: return "Start Flying"
        case .rover: return "Start Driving"
        }
    }

    /// Without a controller, on a device that tracks hands, the tips teach the hand gestures
    /// (also on a `-fake-hands` run: the simulator can report the Mac's controller as connected).
    private var handsFirst: Bool {
        (model.controllerName == nil || MoonHands.scripted) && model.settings.handControls && MoonHands.isSupported
    }

    private var tips: [String] {
        handsFirst
            ? mode.handTips(steering: model.settings.handSteering, swapHands: model.settings.swapHands)
            : mode.controllerTips
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.preview(mode) != nil {
                MoonPicture(mode: mode)
                    .frame(height: 170)
                    .clipShape(.rect(cornerRadius: 24))
                    .padding(.bottom, 22)
            }
            Label(mode.kicker.uppercased(), systemImage: mode.symbol)
                .font(.callout.weight(.semibold))
                .tracking(1.4)
                .foregroundStyle(.secondary)
            Text(mode.title)
                .font(.extraLargeTitle2)
                .padding(.top, 8)
            Text(mode.pitch)
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)

            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(tips.enumerated()), id: \.offset) { index, tip in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Image(systemName: "\(index + 1).circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text(tip)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 28)

            Spacer(minLength: 20)

            Button {
                model.resume()
            } label: {
                Label(startTitle, systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)

            HStack {
                Button {
                    path.append(.controls)
                } label: {
                    Label("All Controls", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.borderless)
                Spacer()
                if !handsFirst {
                    Text("or press A")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 38)
        .padding(.top, 36)
        .padding(.bottom, 28)
        .toolbar(.hidden, for: .navigationBar)
    }
}
