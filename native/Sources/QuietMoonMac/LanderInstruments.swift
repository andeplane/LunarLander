// Lander instruments drawn over the flight view (the web game's LanderHUD):
// the touchdown readiness strip and the SLOPE warning. HUDView mounts this
// next to its number readouts; nothing here takes clicks.

import QuietMoonCore
import SwiftUI

struct LanderInstrumentsOverlay: View {
    let d: HUDData

    var body: some View {
        ZStack {
            // Top centre: readiness pips, with the slope warning under them
            VStack(spacing: 12) {
                if let readiness = d.lander.readiness { ReadinessStrip(readiness: readiness) }
                if d.lander.slopeWarning { SlopeWarning() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 26)
        }
    }
}

/// VSPD, DRIFT and TILT pips: green inside the Good touchdown limit, red outside.
private struct ReadinessStrip: View {
    let readiness: TouchdownReadiness

    var body: some View {
        HStack(spacing: 16) {
            pip("VSPD", readiness.vspeed)
            pip("DRIFT", readiness.drift)
            pip("TILT", readiness.tilt)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(Color.black.opacity(0.5))
        .overlay(Capsule().stroke(Color.white.opacity(0.15)))
        .clipShape(Capsule())
    }

    private func pip(_ label: String, _ ok: Bool) -> some View {
        let color = ok ? LanderPalette.green : LanderPalette.red
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 10, height: 10).shadow(color: color.opacity(0.7), radius: 4)
            Text(label).font(.system(size: 11, weight: .semibold)).tracking(2).foregroundColor(.white.opacity(0.8))
        }
    }
}

/// Set for --hud-snapshot renders: a still picture shows blinking things lit.
private struct StillFrameKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var landerStillFrame: Bool {
        get { self[StillFrameKey.self] }
        set { self[StillFrameKey.self] = newValue }
    }
}

/// Blinks while the ground below is too steep to land on.
private struct SlopeWarning: View {
    @Environment(\.landerStillFrame) private var still
    @State private var dim = false

    var body: some View {
        Text("SLOPE")
            .font(.system(size: 17, weight: .heavy)).tracking(6)
            .foregroundColor(LanderPalette.red)
            .padding(.leading, 6)   // balances the tracking after the last letter
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color.black.opacity(0.6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(LanderPalette.red.opacity(0.6)))
            .cornerRadius(6)
            .opacity(dim && !still ? 0.2 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.35).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}
