// Instruments for the low road (The Long Quiet, chapter 15) and the mirror
// signal at the Porch (chapter 14). The campaign HUD draws the objectives,
// the CLIMB gauge and the radio; this view adds what only this phase needs:
// the flight director (where the nose is against the cue), the countdown,
// height and speed, the "ground in" clock, Heron's range and marker, and the
// beam and the moving star during the three flashes. Nothing here takes clicks.

import QuietMoonCore
import SwiftUI

private func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
    Color(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
          blue: Double(hex & 0xff) / 255, opacity: alpha)
}

private let hudText = rgb(0xe2e9e6)
private let hudMint = rgb(0x9cddc8)
private let hudAmber = rgb(0xf2c177)
private let hudRed = rgb(0xff6a5a)
private let hudMuted = rgb(0xa4b5b4)
private let cueGreen = rgb(0xa2f7bb)

private func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .monospaced)
}

private extension View {
    func lowRoadPanel() -> some View {
        padding(.horizontal, 12).padding(.vertical, 10)
            .background(LinearGradient(stops: [.init(color: rgb(0x202b2c, 0.9), location: 0),
                                               .init(color: rgb(0x0b1115, 0.88), location: 0.75)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(rgb(0x647373, 0.58), lineWidth: 1))
            .cornerRadius(6)
    }
}

struct LowRoadHUDView: View {
    @ObservedObject var model: LowRoadHUDModel

    var body: some View {
        let d = model.data
        GeometryReader { geo in
            ZStack {
                if d.visible {
                    flight(d, size: geo.size)
                }
                if let signal = d.signal {
                    SignalOverlay(signal: signal, size: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .foregroundColor(hudText)
        .allowsHitTesting(false)
    }

    @ViewBuilder private func flight(_ d: LowRoadHUDData, size: CGSize) -> some View {
        // Stage and countdown, top centre
        VStack(spacing: 6) {
            Text(d.stage).font(.system(size: 12, weight: .semibold)).tracking(1.4).foregroundColor(hudMint)
            if let countdown = d.countdown {
                Text(countdown).font(mono(38, .semibold)).foregroundColor(countdown == "LIGHT IT" ? hudAmber : hudText)
            }
            if let arc = d.arc {
                Text(arc).font(mono(20, .semibold)).foregroundColor(d.arcWarning ? hudRed : hudAmber)
            }
            if let heron = d.heron {
                Text(heron).font(mono(13)).foregroundColor(cueGreen)
            }
            if d.warp > 1 {
                Text("\(Int(d.warp))× warp").font(mono(11)).foregroundColor(hudMuted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 22)

        // Height and speed, bottom left
        VStack(alignment: .leading, spacing: 4) {
            Text("HEIGHT").font(.system(size: 9.5, weight: .semibold)).tracking(0.9).foregroundColor(hudMuted)
            Text(d.height).font(mono(24, .semibold))
            Text("SPEED").font(.system(size: 9.5, weight: .semibold)).tracking(0.9).foregroundColor(hudMuted).padding(.top, 4)
            Text(d.speed).font(mono(20, .semibold))
            Text("↕ " + d.vertical).font(mono(12)).foregroundColor(rgb(0xd0deda))
        }
        .frame(width: 170, alignment: .leading)
        .lowRoadPanel()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(20)

        // Flight director, bottom right: pitch from vertical, the nose against the cue
        PitchTape(pitch: d.pitch, command: d.command, cue: d.cue)
            .frame(width: 112, height: 250)
            .lowRoadPanel()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(20)

        // Heron, where it is on screen
        if let marker = d.heronMarker {
            VStack(spacing: 2) {
                Circle().stroke(cueGreen, lineWidth: 1.5).frame(width: 18, height: 18)
                Text("HERON " + d.heronMarkerLabel).font(mono(10.5)).foregroundColor(cueGreen)
            }
            .position(x: marker.x * size.width, y: marker.y * size.height + 12)
        }

        // The caption strip for standalone runs (the campaign HUD has its own)
        if d.showCaptions, let line = d.caption {
            Text((line.speaker.rawValue.isEmpty ? "" : line.speaker.rawValue + "  ") + line.text)
                .font(.system(size: 16)).multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.black.opacity(0.55)).cornerRadius(6)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 70)
        }

        if !d.overlayTitle.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(d.overlayTitle).font(.system(size: 18, weight: .semibold)).tracking(1.2).foregroundColor(hudAmber)
                Text(d.overlayBody).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 360, alignment: .leading)
            .lowRoadPanel()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 190)
        }
    }
}

/// A vertical tape of pitch from vertical (0 straight up at the top, 90 level at the bottom): the
/// nose (white), the commanded pitch (outline) and the guidance cue (green).
private struct PitchTape: View {
    let pitch: Double
    let command: Double
    let cue: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PITCH").font(.system(size: 9.5, weight: .semibold)).tracking(0.9).foregroundColor(hudMuted)
            GeometryReader { geo in
                let h = geo.size.height
                let y = { (deg: Double) in CGFloat(min(100, max(0, deg)) / 100) * h }
                ZStack(alignment: .topLeading) {
                    ForEach([0, 30, 60, 90], id: \.self) { mark in
                        HStack(spacing: 4) {
                            Rectangle().fill(hudMuted.opacity(0.6)).frame(width: 10, height: 1)
                            Text("\(mark)°").font(mono(9)).foregroundColor(hudMuted)
                        }
                        .offset(y: y(Double(mark)) - 6)
                    }
                    Rectangle().fill(hudMuted.opacity(0.35)).frame(width: 2, height: h).offset(x: 54)
                    if let cue {
                        Rectangle().fill(cueGreen).frame(width: 36, height: 4).offset(x: 37, y: y(cue) - 2)
                    }
                    Rectangle().stroke(hudText.opacity(0.7), lineWidth: 1).frame(width: 30, height: 8).offset(x: 40, y: y(command) - 4)
                    Triangle().fill(hudText).frame(width: 12, height: 12).offset(x: 72, y: y(pitch) - 6)
                }
            }
            HStack(spacing: 4) {
                Text(String(format: "%.0f°", pitch)).font(mono(13, .semibold))
                if let cue { Text(String(format: "cue %.0f°", cue)).font(mono(10.5)).foregroundColor(cueGreen) }
            }
        }
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// The three flashes: the moving star, the mirror's beam, the count.
private struct SignalOverlay: View {
    let signal: SignalHUDData
    let size: CGSize

    var body: some View {
        ZStack {
            if let heron = signal.heron {
                ZStack {
                    Circle().fill(Color.white).frame(width: 4, height: 4)
                        .shadow(color: .white, radius: 3)
                    Text("HERON").font(mono(10)).foregroundColor(cueGreen.opacity(0.85)).offset(y: 16)
                }
                .position(x: heron.x * size.width, y: heron.y * size.height)
            }
            if let beam = signal.beam {
                ZStack {
                    Circle().stroke(signal.onTarget ? hudAmber : hudText.opacity(0.75), lineWidth: signal.onTarget ? 2.5 : 1.2)
                        .frame(width: 46, height: 46)
                    Circle().fill(hudAmber.opacity(signal.onTarget ? 0.35 : 0.08)).frame(width: 46, height: 46)
                }
                .position(x: beam.x * size.width, y: beam.y * size.height)
            }
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle().fill(i < signal.flashes ? hudAmber : Color.white.opacity(0.18)).frame(width: 14, height: 14)
                    }
                }
                Text(signal.hint).font(.system(size: 13, weight: .medium)).foregroundColor(hudText)
            }
            .lowRoadPanel()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 24)
        }
    }
}
