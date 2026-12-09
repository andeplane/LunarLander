// The game controller mapping and the hand gestures for each mode, from the
// shared GameMode data.

import SwiftUI
import QuietMoonCore
import QuietMoonVision

struct ControlsView: View {
    @Environment(AppModel.self) private var model
    @Binding var mode: GameMode

    var body: some View {
        List {
            Section {
                Picker("Mode", selection: $mode) {
                    ForEach(GameMode.allCases) { mode in
                        Text(mode.shortTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if handsFirst {
                handSection
                controllerSection
            } else {
                controllerSection
                handSection
            }
        }
        .navigationTitle("Controls")
    }

    /// Without a controller, on a device that tracks hands, the hand gestures come first
    /// (also on a `-fake-hands` run: the simulator can report the Mac's controller as connected).
    private var handsFirst: Bool {
        (model.controllerName == nil || MoonHands.scripted) && model.settings.handControls && MoonHands.isSupported
    }

    @ViewBuilder private var controllerSection: some View {
        Section {
            ForEach(mode.controllerBindings, id: \.input) { binding in
                HStack(spacing: 18) {
                    Image(systemName: binding.input.symbol)
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(binding.action)
                        Text(binding.input.label)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(mode.title)
        } footer: {
            Text(model.controllerName.map { "\($0) connected. PlayStation controllers: A is ✕, B is ○, X is □, Y is △." }
                 ?? "Connect an Xbox, PlayStation or MFi controller in Settings › Bluetooth.")
        }
    }

    @ViewBuilder private var handSection: some View {
        if model.settings.handControls {
            Section {
                ForEach(mode.handBindings(steering: model.settings.handSteering, swapHands: model.settings.swapHands),
                        id: \.gesture) { binding in
                    HStack(spacing: 18) {
                        Image(systemName: binding.symbol)
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(binding.action)
                            Text(binding.gesture)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Hands")
            } footer: {
                Text(MoonHands.isSupported
                     ? "Let go to release a control. Hand controls wait a moment after you touch a controller."
                     : "Hand tracking is not available on this device.")
            }
        }
    }
}
