// Settings for Vision Pro: what the Moon looks like, comfort, controls and
// tips. Saved through the shared GameSettings (the Mac's format and key) and
// applied live, also while playing.

import SwiftUI
import QuietMoonCore
import QuietMoonVision

struct SettingsForm: View {
    @Environment(AppModel.self) private var model
    @State private var tipsReset = false

    private static let flightSpeeds: [Double] = [5, 10, 20, 40, 80, 160]

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle(isOn: $model.settings.drawRocks) {
                    Text("Boulders")
                    Text("Rocks and boulder fields across the surface.")
                }
                Toggle(isOn: $model.settings.drawPebbles) {
                    Text("Pebbles")
                    Text("Raised stones and chips close to you.")
                }
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("Sun height") {
                        Text("\(Int(model.settings.sunElevationDeg.rounded()))°")
                            .monospacedDigit()
                    }
                    Slider(value: $model.settings.sunElevationDeg, in: GameSettings.sunElevationRange, step: 1) {
                        Text("Sun height")
                    } minimumValueLabel: {
                        Image(systemName: "sunrise")
                    } maximumValueLabel: {
                        Image(systemName: "sun.max")
                    }
                    Text("A low sun gives the long, hard shadows of the Apollo photographs.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Text("The Moon")
            }

            Section {
                Picker("Turning", selection: $model.settings.snapTurn) {
                    Text("Smooth").tag(false)
                    Text("30° steps").tag(true)
                }
                Picker("Rover view", selection: $model.settings.roverChaseView) {
                    Text("Driver's seat").tag(false)
                    Text("Chase").tag(true)
                }
                Picker("Flight speed", selection: $model.settings.flightSpeed) {
                    ForEach(Self.flightSpeeds, id: \.self) { speed in
                        Text("\(Int(speed)) m/s").tag(speed)
                    }
                    if !Self.flightSpeeds.contains(model.settings.flightSpeed) {
                        Text("\(Int(model.settings.flightSpeed)) m/s").tag(model.settings.flightSpeed)
                    }
                }
            } header: {
                Text("Comfort")
            } footer: {
                Text("Explore starts at the flight speed; the d-pad changes it in flight. Step turns are easier on the stomach.")
            }

            Section {
                Toggle(isOn: $model.settings.handControls) {
                    Text("Hand controls")
                    Text("Pinch and hold to take the controls. Works next to a game controller.")
                }
                Picker("Lander steering", selection: $model.settings.handSteering) {
                    Text("Tilt your hand").tag(HandSteering.tilt)
                    Text("Move your hand").tag(HandSteering.move)
                }
                .disabled(!model.settings.handControls)
                Toggle(isOn: $model.settings.swapHands) {
                    Text("Swap hands")
                    Text("Steer with the left hand; throttle and turn with the right.")
                }
                .disabled(!model.settings.handControls)
            } header: {
                Text("Hands")
            } footer: {
                Text(!MoonHands.isSupported
                     ? "Hand tracking is not available on this device."
                     : model.handsAvailable
                     ? "Quiet Moon asks to follow your hands the first time you play. With hand controls on, pinch twice quickly to pause."
                     : "Hand tracking is turned off for Quiet Moon. Allow it in the Settings app under Privacy & Security › Hand Tracking.")
            }

            Section {
                Toggle(isOn: $model.settings.invertY) {
                    Text("Invert lander tilt")
                    Text("Pull the left stick back to tilt forward, like a flight stick.")
                }
            } header: {
                Text("Controller")
            }

            Section {
                Toggle(isOn: $model.settings.showTips) {
                    Text("Tips")
                    Text("A short how-to the first time each mode starts.")
                }
                Button(tipsReset ? "Tips will show again" : "Show tips again") {
                    model.store.resetTips()
                    tipsReset = true
                }
                .disabled(tipsReset)
            } header: {
                Text("Help")
            }
        }
        .formStyle(.grouped)
    }
}
