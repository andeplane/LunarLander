// Instruments HUD (simplified ADR-0003 layout). The lander's briefing, debrief and
// mission picker take clicks and live in LanderScreens.swift.

import QuietMoonCore
import SwiftUI

struct HUDView: View {
    @ObservedObject var model: HUDModel

    private var d: HUDData { model.data }

    var body: some View {
        ZStack {
            if !d.hideGameHUD { gameHUD }
            if d.showFPS {
            VStack {
                HStack {
                    Spacer()
                    Text(String(format: "%.0f fps  %.1f ms  %.1fM tris  %d chunks%@",
                                d.fps, d.frameMs, Double(d.triangles) / 1e6, d.chunks,
                                d.pendingChunks > 0 ? "  (\(d.pendingChunks) streaming)" : ""))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(8)
                }
                Spacer()
            }
            }
        }
        .foregroundColor(.white)
    }

    @ViewBuilder private var gameHUD: some View {
            if d.explore { exploreOverlay }
            if d.driving { roverOverlay }
            if !d.explore && !d.driving && (d.phase == .flying || d.phase == .landed || d.phase == .crashed) {
                instruments
                LanderInstrumentsOverlay(d: d)
            }
            if !d.explore && !d.driving && d.phase == .crashed, let reason = d.crashReason {
                banner(reason, color: .red)
            }
    }

    private var exploreOverlay: some View {
        VStack {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("EXPLORE").font(.system(size: 13, weight: .semibold)).tracking(3)
                    Text(String(format: "ALT %.0f m   SPD %.0f m/s", d.exploreAltitude, d.exploreSpeed))
                        .font(.system(size: 12, design: .monospaced))
                }
                .padding(10)
                .background(Color.black.opacity(0.35))
                .cornerRadius(6)
                Spacer()
            }
            Spacer()
        }
        .padding(12)
    }

    private var roverOverlay: some View {
        VStack {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LUNAR ROVER").font(.system(size: 13, weight: .semibold)).tracking(3)
                    Text(String(format: "SPD %4.1f km/h   HDG %03.0f°   ODO %.0f m", abs(d.roverSpeed) * 3.6, d.roverBearingDeg, d.roverDistance))
                        .font(.system(size: 12, design: .monospaced))
                    if d.roverWheelsDown < 4 {
                        Text(d.roverWheelsDown == 0 ? "AIRBORNE" : "\(d.roverWheelsDown) WHEELS DOWN")
                            .font(.system(size: 11, design: .monospaced)).foregroundColor(.orange)
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.35))
                .cornerRadius(6)
                Spacer()
            }
            Spacer()
        }
        .padding(12)
    }

    private var vsColor: Color {
        let down = -d.verticalSpeed
        if down <= LanderConfig.HUD.vspeedGreen { return .green }
        if down <= LanderConfig.HUD.vspeedAmber { return .orange }
        return .red
    }

    private var instruments: some View {
        VStack {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    readout("ALT", String(format: "%.1f m", max(d.altitudeAGL, 0)))
                    readout("V/S", String(format: "%+.1f m/s", d.verticalSpeed), color: vsColor)
                    readout("H/S", String(format: "%.1f m/s", d.horizontalSpeed),
                            color: d.horizontalSpeed <= LanderConfig.Touchdown.goodDrift ? .green : .white)
                    readout("TILT", String(format: "%.0f°", d.tiltDeg),
                            color: d.tiltDeg <= LanderConfig.Touchdown.goodTiltDeg ? .white : .orange)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    readout("PAD", String(format: "%.0f m", d.padDistance))
                    readout("BRG", String(format: "%+.0f°", d.padBearingDeg))
                    readout("FUEL", String(format: "%.0f%%  %.0f kg", d.fuelFraction * 100, d.fuelKg),
                            color: d.fuelFraction < 0.15 ? .red : .white)
                    if d.hoverHold { Text("HOVER HOLD").font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundColor(.cyan) }
                    if d.autoplay { Text("AUTOPILOT").font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundColor(.yellow) }
                }
            }
            .padding(20)
            Spacer()
            HStack(alignment: .bottom) {
                throttleBar
                Spacer()
                Text(cameraLabel).font(.system(size: 11, design: .monospaced)).opacity(0.6)
            }
            .padding(20)
        }
    }

    private var cameraLabel: String {
        switch d.cameraMode {
        case .cockpit: return "COCKPIT  (C to change view)"
        case .belly: return "BELLY CAM"
        case .orbit: return "CHASE  (drag to orbit, scroll to zoom)"
        }
    }

    private var throttleBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(format: "THR %3.0f%%", d.throttle * 100)).font(.system(size: 13, design: .monospaced))
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.15)).frame(width: 220, height: 10)
                Rectangle().fill(Color.orange).frame(width: 220 * d.throttle, height: 10)
                Rectangle().fill(Color.white).frame(width: 2, height: 16).offset(x: 220 * d.hoverThrottle - 1)
                Rectangle().fill(Color.cyan).frame(width: 2, height: 14).offset(x: 220 * d.lever - 1)
            }
        }
    }

    private func readout(_ label: String, _ value: String, color: Color = .white) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 12, design: .monospaced)).opacity(0.6)
            Text(value).font(.system(size: 18, weight: .semibold, design: .monospaced)).foregroundColor(color)
        }
        .shadow(color: .black, radius: 2)
    }

    private func banner(_ text: String, color: Color) -> some View {
        VStack {
            Text(text).font(.system(size: 22, weight: .bold)).foregroundColor(color)
                .padding(14).background(Color.black.opacity(0.55)).cornerRadius(8)
                .padding(.top, 120)
            Spacer()
        }
    }
}
