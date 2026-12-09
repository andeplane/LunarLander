// Lander instruments drawn over the flight view (the web game's LanderHUD):
// drift scope, attitude ball, pad designator, touchdown readiness strip, SLOPE
// warning, and the fuel and hover-hold-assist readouts HUDView shows beside its
// numbers. HUDView mounts the overlay; nothing here takes clicks.

import QuietMoonCore
import SwiftUI

struct LanderInstrumentsOverlay: View {
    let d: HUDData
    let overlay: LanderOverlayModel

    var body: some View {
        ZStack {
            PadDesignatorView(model: overlay)
            // Left, half way up: where the lander is sliding, and how it is leaning. (The web puts
            // the attitude ball at the bottom centre; here the tip line and key hint live there.)
            VStack(spacing: 22) {
                DriftScope(speed: d.lander.driftSpeed, direction: d.lander.driftDirection)
                AttitudeBall(pitchDeg: d.lander.pitchDeg, rollDeg: d.lander.rollDeg)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.leading, 24)
            // Top centre: readiness pips; the slope warning sits lower, clear of the pad arrow's
            // place near the top edge
            VStack(spacing: 66) {
                if let readiness = d.lander.readiness { ReadinessStrip(readiness: readiness) }
                if d.lander.slopeWarning { SlopeWarning() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 26)
        }
    }
}

extension HUDData {
    /// "62%  740 kg  48s": the last part is the burn time left at the current throttle.
    var fuelReadout: String {
        String(format: "%.0f%%  %.0f kg  %@", fuelFraction * 100, fuelKg, LanderInstrumentMath.burnTimeLabel(lander.fuelBurnTimeS))
    }

    /// Amber at 25% and below, red at 10% and below (the web fuel bar).
    var fuelColor: Color {
        switch FuelBand.band(fuelFraction: fuelFraction) {
        case .normal: return .white
        case .amber: return LanderPalette.amber
        case .red: return LanderPalette.red
        }
    }
}

/// Stays up for the rest of the mission once hover hold has been used: the score is ×0.8.
struct LanderAssistTag: View {
    var body: some View {
        Text("ASSIST ×0.8")
            .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1)
            .foregroundColor(LanderPalette.assist)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(LanderPalette.assist.opacity(0.12))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(LanderPalette.assist.opacity(0.55)))
            .cornerRadius(4)
    }
}

private func instrumentLabel(_ text: String) -> some View {
    Text(text).font(.system(size: 10, weight: .semibold)).tracking(2.5).foregroundColor(LanderPalette.label)
        .shadow(color: .black, radius: 2)
}

/// Drift relative to the nose: the dot rests in the middle, reaches the rim at 3 m/s and
/// turns red outside the dashed 1.5 m/s ring (the Good drift limit). Up is forward.
private struct DriftScope: View {
    let speed: Double
    let direction: Double
    private let face = 88.0
    private let travel = 36.0

    var body: some View {
        let offset = LanderInstrumentMath.driftDotOffset(speed: speed, direction: direction, travel: travel)
        let ring = LanderInstrumentMath.driftRingRadius(travel: travel)
        let over = speed > LanderConfig.Touchdown.goodDrift
        let color = over ? LanderPalette.red : LanderPalette.green
        VStack(spacing: 6) {
            instrumentLabel("DRIFT")
            ZStack {
                Circle().fill(Color.black.opacity(0.45))
                Circle().stroke(Color.white.opacity(0.25))
                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: face * 0.88)
                Rectangle().fill(Color.white.opacity(0.12)).frame(width: face * 0.88, height: 1)
                Circle().stroke(LanderPalette.green.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: ring * 2, height: ring * 2)
                Circle().fill(color).frame(width: 10, height: 10).shadow(color: color.opacity(0.8), radius: 4)
                    .offset(x: offset.x, y: offset.y)
            }
            .frame(width: face, height: face)
            Text(String(format: "%.1f m/s", speed))
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundColor(over ? LanderPalette.red : .white)
                .shadow(color: .black, radius: 2)
        }
    }
}

/// Artificial horizon: rolls against the fixed amber reference and slides with pitch,
/// both clamped at 30°, with the exact angles underneath.
private struct AttitudeBall: View {
    let pitchDeg: Double
    let rollDeg: Double
    private let size = 96.0
    private let maxShift = 30.0

    var body: some View {
        let h = LanderInstrumentMath.horizon(pitchDeg: pitchDeg, rollDeg: rollDeg, maxShift: maxShift)
        VStack(spacing: 5) {
            ZStack {
                Color(red: 24 / 255.0, green: 34 / 255.0, blue: 48 / 255.0).opacity(0.55)   // sky
                VStack(spacing: 0) {
                    Color.clear.frame(height: size - 1)
                    Color.white.opacity(0.9).frame(height: 2)
                    LinearGradient(colors: [Color(red: 150 / 255.0, green: 120 / 255.0, blue: 88 / 255.0).opacity(0.65),
                                            Color(red: 104 / 255.0, green: 82 / 255.0, blue: 58 / 255.0).opacity(0.8)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: size - 1)
                }
                .frame(width: size * 2, height: size * 2)
                .offset(y: h.shift)
                .rotationEffect(.degrees(h.rotationDeg))
                // The lander: fixed while the horizon moves
                Capsule().fill(LanderPalette.amber).frame(width: 34, height: 2)
                Circle().fill(LanderPalette.amber).frame(width: 6, height: 6)
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.25)))
            (Text("P ").foregroundColor(LanderPalette.label).fontWeight(.semibold)
                + Text(LanderInstrumentMath.signedDegrees(pitchDeg))
                + Text("  R ").foregroundColor(LanderPalette.label).fontWeight(.semibold)
                + Text(LanderInstrumentMath.signedDegrees(rollDeg)))
                .font(.system(size: 12, design: .monospaced))
                .shadow(color: .black, radius: 2)
            instrumentLabel("ATTITUDE")
        }
    }
}

/// ◇ with the distance over the pad while it is in view; otherwise an arrow on the
/// screen edge in the pad's direction (top = ahead).
private struct PadDesignatorView: View {
    @ObservedObject var model: LanderOverlayModel

    var body: some View {
        GeometryReader { geo in
            switch model.data.pad {
            case let .marker(x, y):
                VStack(spacing: 0) {
                    Text("◇").font(.system(size: 28)).foregroundColor(LanderPalette.pad)
                        .shadow(color: LanderPalette.pad.opacity(0.7), radius: 6)
                    distance
                }
                .fixedSize()
                .position(x: x * geo.size.width, y: y * geo.size.height)
            case let .arrow(x, y, angleDeg):
                VStack(spacing: 4) {
                    PadArrowHead().fill(LanderPalette.pad).frame(width: 16, height: 22)
                        .shadow(color: LanderPalette.pad.opacity(0.7), radius: 6)
                        .rotationEffect(.degrees(angleDeg))
                    distance
                }
                .fixedSize()
                .position(x: x * geo.size.width, y: y * geo.size.height)
            case nil:
                EmptyView()
            }
        }
    }

    private var distance: some View {
        Text(model.data.padDistance).font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundColor(LanderPalette.padText).shadow(color: .black, radius: 2)
    }
}

/// A slim arrowhead pointing up. The web's ▲ glyph is close to equilateral, which reads the
/// same every 120°; this one shows which way it points at any angle.
private struct PadArrowHead: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.28))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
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
