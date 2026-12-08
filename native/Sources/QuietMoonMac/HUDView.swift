// Instruments HUD and mission screens (simplified ADR-0003 layout).

import QuietMoonCore
import SwiftUI

struct HUDView: View {
    @ObservedObject var model: HUDModel

    private var d: HUDData { model.data }

    var body: some View {
        ZStack {
            if d.explore { exploreOverlay }
            if d.driving { roverOverlay }
            if !d.explore && !d.driving && (d.phase == .flying || d.phase == .landed || d.phase == .crashed) {
                instruments
            }
            if !d.explore && !d.driving && d.phase == .briefing { briefing }
            if !d.explore && !d.driving && d.phase == .crashed, let reason = d.crashReason {
                banner(reason, color: .red)
            }
            if !d.explore && !d.driving && d.phase == .debrief { debrief }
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
        .foregroundColor(.white)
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
            Text("W A S D fly · Q / E down / up · Shift boost · drag to look · scroll speed · Tab lander")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.6))
                .padding(.bottom, 10)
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
            Text("W / S drive · A / D steer · Space brake · C \(d.roverCab ? "chase view" : "driver's seat") · R recover · drag to orbit · V lander · Tab explore")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.6))
                .padding(.bottom, 10)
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

    private var briefing: some View {
        panel {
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
            controlsHelp
            Text(d.terrainReady ? "Press Return to begin descent" : "Preparing terrain…")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(d.terrainReady ? .green : .orange)
        }
    }

    private var controlsHelp: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("W/S A/D  tilt (release to level)    Q/E  yaw")
            Text("↑/↓  throttle    Space  full thrust    X  cut")
            Text("H  hover hold    C  camera    R  restart    M  mute")
        }
        .font(.system(size: 13, design: .monospaced))
        .opacity(0.85)
    }

    private var debrief: some View {
        panel {
            if let s = d.score {
                Text(s.grade == .crash ? "Crashed" : s.grade.rawValue.capitalized)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(s.grade == .crash ? .red : (s.grade == .hard ? .orange : .green))
                if let reason = d.crashReason, s.grade == .crash { Text(reason).opacity(0.85) }
                if s.grade != .crash {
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
                Text(s.grade == .crash ? "Return to retry  ·  R restart" : "Return for the next mission  ·  R retry")
                    .font(.system(size: 16, weight: .semibold)).foregroundColor(.green)
            }
        }
    }

    private func row(_ label: String, _ value: Double) -> some View {
        HStack { Text(label); Spacer(); Text("\(Int(value.rounded()))") }.frame(width: 260)
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12, content: content)
            .padding(28)
            .background(Color.black.opacity(0.65))
            .cornerRadius(12)
            .frame(maxWidth: 560)
    }
}
