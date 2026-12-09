// The photo mode panel and toast, in the style of the menus in FrontEnd.swift.
//
// The sliders and buttons are plain SwiftUI shapes with gestures rather than
// AppKit controls: they never take keyboard focus from the game view (so the
// camera keys keep working), and they can be drawn offscreen for checks.

import QuietMoonCore
import SwiftUI

private let photoAccent = Color(red: 0.55, green: 0.78, blue: 1.0)

/// Photo mode keys, for the controls help and the panel.
enum PhotoKeys {
    /// Added to every mode's list on the controls panel (?).
    static let helpRows: [(String, String)] = [("P", "Photo mode")]

    static let summary = "In photo mode: W A S D move, Q / E down and up, Shift fast, Option slow, drag to look, "
        + "scroll for speed, H hides the panel, Return saves a photo, Esc or P leaves."

    /// Compact two-column hint on the panel: (key, action, key, action).
    static func hint(speed: Double) -> [(String, String, String, String)] {
        [("W A S D", "move", "Q / E", "down / up"),
         ("Shift", "fast", "⌥", "slow"),
         ("Drag", "look", "Scroll", "speed \(speedText(speed))"),
         ("Return", "save", "H", "hide panel"),
         ("Esc / P", "leave", "", "")]
    }

    static func speedText(_ speed: Double) -> String {
        String(format: speed < 10 ? "%.1f m/s" : "%.0f m/s", speed)
    }
}

/// Everything photo mode draws over the game: the panel and the toast.
struct PhotoOverlay: View {
    let controller: GameController
    @ObservedObject private var front: FrontEndModel
    @ObservedObject private var model: PhotoPanelModel

    init(controller: GameController) {
        self.controller = controller
        front = controller.front
        model = controller.photo.model
    }

    var body: some View {
        ZStack {
            if front.screen == .photo {
                if !model.panelHidden {
                    panel
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(20)
                }
                if let toast = model.toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Color.black.opacity(0.7))
                            .cornerRadius(20)
                    }
                    .padding(.bottom, 44)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PHOTO MODE").font(.system(size: 12, weight: .semibold)).tracking(3).foregroundColor(photoAccent)
            slider("Sun height", sunText, value: model.sunElevationDeg, range: PhotoConfig.sunElevationRange) {
                model.sunElevationDeg = $0.rounded()
            }
            slider("Sun direction", String(format: "%03.0f°", model.sunAzimuthDeg), value: model.sunAzimuthDeg,
                   range: PhotoConfig.sunAzimuthRange) {
                model.sunAzimuthDeg = $0.rounded()
            }
            slider("Field of view", String(format: "%.0f°  ·  %.0f mm", model.fovDeg, PhotoConfig.focalLengthMM(fovDeg: model.fovDeg)),
                   value: model.fovDeg, range: PhotoConfig.fovRange) {
                model.fovDeg = $0.rounded()
            }
            // (+ 0 turns a rounded -0 into 0)
            slider("Roll", String(format: "%.0f°", model.rollDeg.rounded() + 0), value: model.rollDeg, range: PhotoConfig.rollRange) {
                model.rollDeg = PhotoConfig.snappedRoll($0.rounded())
            }
            HStack(spacing: 8) {
                PhotoButton(title: "Save photo", primary: true) {
                    controller.photo.saveRequested = true
                    controller.focusGame()
                }
                PhotoButton(title: "Hide panel") {
                    controller.togglePhotoPanel()
                    controller.focusGame()
                }
                PhotoButton(title: "Done") { controller.exitPhotoMode() }
            }
            .padding(.top, 2)
            Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 4) {
                ForEach(Array(PhotoKeys.hint(speed: model.speed).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        keyChip(row.0)
                        Text(row.1).font(.system(size: 11)).opacity(0.75)
                        keyChip(row.2).padding(.leading, 8)
                        Text(row.3).font(.system(size: 11)).opacity(0.75)
                    }
                }
            }
        }
        .foregroundColor(.white)
        .padding(18)
        .frame(width: 310)
        .background(Color.black.opacity(0.74))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.15)))
        .cornerRadius(12)
        // Swallow clicks and drags on the panel's empty parts so they never reach the game view
        // behind it and turn the camera (the sliders' and buttons' own gestures still win).
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0))
    }

    private var sunText: String {
        let d = model.sunElevationDeg
        return d < 0 ? String(format: "%.0f°  below the horizon", -d) : String(format: "%.0f°", d)
    }

    @ViewBuilder private func keyChip(_ key: String) -> some View {
        if key.isEmpty {
            Color.clear.frame(width: 1, height: 1)
        } else {
            Text(key).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.white.opacity(0.12)).cornerRadius(4)
        }
    }

    private func slider(_ title: String, _ value: String, value current: Double, range: ClosedRange<Double>,
                        set: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                Text(value).font(.system(size: 12, design: .monospaced)).opacity(0.75)
            }
            PhotoSlider(value: current, range: range, onChange: set) { controller.focusGame() }
        }
    }
}

/// A slider drawn in the menu style. A value outside the range (a roll of 120° inherited from
/// a tumbling lander, say) shows at the nearest end and is left alone until the thumb is dragged.
struct PhotoSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var hovered = false

    private let thumb: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound
            let travel = max(geo.size.width - thumb, 1)
            let t = CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16)).frame(height: 4)
                Capsule().fill(photoAccent.opacity(0.9)).frame(width: thumb / 2 + t * travel, height: 4)
                Circle().fill(Color.white).frame(width: thumb, height: thumb)
                    .shadow(color: photoAccent.opacity(hovered ? 0.7 : 0), radius: 5)
                    .offset(x: t * travel)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let x = Double(min(max((drag.location.x - thumb / 2) / travel, 0), 1))
                    onChange(range.lowerBound + x * span)
                }
                .onEnded { _ in onEnd() })
        }
        .frame(height: 20)
        .onHover { hovered = $0 }
    }
}

/// Panel button, after the pause menu's buttons.
struct PhotoButton: View {
    let title: String
    var primary = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: primary ? .infinity : nil)
                .background(primary ? photoAccent.opacity(hovered ? 1 : 0.8) : Color.white.opacity(hovered ? 0.24 : 0.1))
                .foregroundColor(primary ? .black : .white)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(hovered ? 0.5 : 0)))
                .cornerRadius(7)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .focusable(false)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}
