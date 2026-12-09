// The game controller mapping for each mode, from the shared GameMode data.

import SwiftUI
import QuietMoonCore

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
        .navigationTitle("Controls")
    }
}
