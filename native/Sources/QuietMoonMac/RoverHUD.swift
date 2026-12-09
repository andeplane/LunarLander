// The driving HUD (port of src/rover/RoverHUD.ts and RoverHUD.css): speed,
// trip and heading bottom left, the keys bottom right, and a status line
// while the rover is being prepared. The web's Menu, Driver view and Recover
// buttons are the Esc, C and R keys here, so the key strip names them.

import QuietMoonCore
import SwiftUI

struct RoverHUDView: View {
    let d: HUDData

    private static let panel = Color(red: 22 / 255, green: 21 / 255, blue: 19 / 255).opacity(0.89)
    private static let border = Color(red: 239 / 255, green: 232 / 255, blue: 216 / 255).opacity(0.32)
    private static let ink = Color(red: 250 / 255, green: 247 / 255, blue: 237 / 255)
    private static let unit = Color(red: 232 / 255, green: 223 / 255, blue: 208 / 255)
    private static let label = Color(red: 200 / 255, green: 195 / 255, blue: 185 / 255)
    private static let key = Color(red: 255 / 255, green: 207 / 255, blue: 148 / 255)

    var body: some View {
        GeometryReader { geo in
            // --edge: clamp(14px, 2.5vw, 36px)
            let edge = min(max(geo.size.width * 0.025, 14), 36)
            ZStack(alignment: .top) {
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        instruments
                        Spacer()
                        keys
                    }
                }
                .padding(edge)
                if !d.roverStatus.isEmpty {
                    Text(d.roverStatus)
                        .font(.system(size: 13.6))
                        .padding(.vertical, 8.8).padding(.horizontal, 16)
                        .modifier(Plate())
                        .padding(.top, max(72, geo.size.height * 0.12))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .foregroundColor(Self.ink)
    }

    private var instruments: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(RoverHUDText.speed(d.roverSpeed))
                    .font(.system(size: 32, weight: .medium)).monospacedDigit().tracking(-1).foregroundColor(.white)
                Text("km/h").font(.system(size: 12)).foregroundColor(Self.unit)
            }
            HStack(spacing: 18) {
                reading("Trip", RoverHUDText.trip(d.roverDistance))
                reading("Heading", RoverHUDText.heading(d.roverBearingDeg))
            }
            if d.roverWheelsDown < 4 && d.roverStatus.isEmpty {
                Text(d.roverWheelsDown == 0 ? "Airborne" : "\(d.roverWheelsDown) wheels down")
                    .font(.system(size: 11.7)).foregroundColor(.orange)
            }
        }
        .padding(.top, 10).padding(.horizontal, 16).padding(.bottom, 12)
        .modifier(Plate())
    }

    private func reading(_ name: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundColor(Self.label)
            Text(value).fontWeight(.medium).monospacedDigit().foregroundColor(.white)
        }
        .font(.system(size: 11.7))
    }

    private var keys: some View {
        HStack(spacing: 10) {
            hint(["W", "S"], "Drive")
            hint(["A", "D"], "Steer")
            hint(["Space"], "Brake")
            hint(["C"], d.roverCab ? "Chase view" : "Driver view")
            hint(["R"], "Recover")
            // Chase: drag to orbit. Driver's seat: the mouse looks around, when that setting is on.
            if !d.roverCab { Text("Drag to orbit") } else if d.roverMouseLook { Text("Move mouse to look") }
        }
        .font(.system(size: 11.7))
        .padding(.vertical, 8).padding(.horizontal, 12)
        .modifier(Plate())
    }

    private func hint(_ keys: [String], _ action: String) -> some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { Text($0).foregroundColor(Self.key) }
            Text(action)
        }
    }

    /// .rover-instruments / .rover-keys / .rover-status background.
    private struct Plate: ViewModifier {
        func body(content: Content) -> some View {
            content
                .background(RoverHUDView.panel)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(RoverHUDView.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}
