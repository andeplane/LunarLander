// Instruments for the orbital descent: the SwiftUI counterpart of orbit.html,
// src/orbit/orbit.css and the drawing half of src/orbit/Navball.ts (the
// navball maths lives in QuietMoonCore.OrbitNavball).
//
// Panels with buttons take clicks; everything else lets the mouse through to
// the Metal view so dragging still orbits the camera.

import QuietMoonCore
import SwiftUI

// MARK: Palette (orbit.css)

private func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
    Color(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
          blue: Double(hex & 0xff) / 255, opacity: alpha)
}

private let hudText = rgb(0xe2e9e6)
private let hudMint = rgb(0x9cddc8)
private let hudAmber = rgb(0xf2c177)
private let hudMuted = rgb(0xa4b5b4)
private let cueGreen = rgb(0xa2f7bb)
private let cueBlue = rgb(0x84ccff)

private func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .monospaced)
}

/// The .instrument panel: dark glass with a thin edge.
private struct InstrumentPanel: ViewModifier {
    var horizontal: CGFloat = 11
    var vertical: CGFloat = 9
    var radius: CGFloat = 6

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontal).padding(.vertical, vertical)
            .background(LinearGradient(stops: [.init(color: rgb(0x202b2c, 0.925), location: 0),
                                               .init(color: rgb(0x0b1115, 0.91), location: 0.75)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(rgb(0x647373, 0.58), lineWidth: 1))
            .cornerRadius(radius)
            .shadow(color: .black.opacity(0.33), radius: 4, x: 0, y: 2)
    }
}

private extension View {
    func instrument(horizontal: CGFloat = 11, vertical: CGFloat = 9, radius: CGFloat = 6) -> some View {
        modifier(InstrumentPanel(horizontal: horizontal, vertical: vertical, radius: radius))
    }
}

/// Runs of differently styled text as one Text (long `+` chains are slow to type-check).
private func joined(_ parts: [Text]) -> Text {
    var result = Text("")
    for part in parts { result = result + part }
    return result
}

private func keycap(_ key: String) -> Text { Text(key).font(mono(11)) }

/// Small uppercase heading (h2, .caption, .met in the stylesheet).
private func caption(_ text: String) -> some View {
    Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.95).foregroundColor(hudMuted)
}

/// A flight-deck button; `pressed` is the amber latched state.
private struct OrbitButton: View {
    let title: String
    var key: String?
    var pressed = false
    var enabled = true
    var expand = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if let key { Text(key).font(mono(10)).foregroundColor(pressed ? rgb(0xffe3af, 0.8) : hudMuted) }
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: expand ? .infinity : nil)
            .foregroundColor(pressed ? rgb(0xffe3af) : hudText)
            .background(pressed ? rgb(0x5b5036) : (hovered && enabled ? rgb(0x3a494b) : rgb(0x293336)))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(pressed ? rgb(0xc59a5c) : rgb(0x647370, 0.67), lineWidth: 1))
            .cornerRadius(3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .onHover { hovered = $0 }
    }
}

// MARK: HUD

struct OrbitHUDView: View {
    @ObservedObject var model: OrbitHUDModel
    @ObservedObject var front: FrontEndModel

    private var d: OrbitHUDData { model.data }
    private var flying: Bool { d.status == .flying }

    var body: some View {
        GeometryReader { geo in
            let pad = min(max(8, geo.size.width * 0.0125), 20)
            ZStack {
                if d.visible {
                    if d.mapView { OrbitMapLabelsView(model: model.map) }
                    if !d.clean { instruments(size: geo.size, pad: pad) }
                    tools
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(pad)
                    if !flying { ending }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .foregroundColor(hudText)
        .font(.system(size: 15))
    }

    @ViewBuilder private func instruments(size: CGSize, pad: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            mission
            if d.mapView { mapData }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(pad)

        altimeter
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(pad)

        if front.showControls && front.screen == .playing {
            guide
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(pad)
        }

        engine(width: min(max(146, size.width * 0.15), 205))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(pad)

        navStation(side: min(max(127, size.height * 0.19), 204))
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 3)

        piloting
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(pad)

        if let warning = d.warning {
            Text(warning)
                .font(.system(size: 11.5)).foregroundColor(hudAmber)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(rgb(0x101616, 0.86)).cornerRadius(4)
                .position(x: size.width / 2, y: size.height * 0.18)
                .allowsHitTesting(false)
        }
    }

    // MARK: Panels

    /// Time, camera and warp (.mission).
    private var mission: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                caption("MET")
                Text(d.met).font(mono(11.7)).foregroundColor(hudMint)
                Spacer(minLength: 8)
                if d.autoplay { Text("AUTO").font(mono(9.5, .bold)).foregroundColor(hudAmber) }
                OrbitButton(title: "Ⅱ", enabled: flying) { model.pause() }
            }
            HStack(spacing: 3) {
                OrbitButton(title: "Flight", pressed: !d.mapView, expand: true) { model.chooseView(.flight) }
                OrbitButton(title: "Orbit map", pressed: d.mapView, expand: true) { model.chooseView(.map) }
            }
            HStack(spacing: 5) {
                caption("Warp")
                OrbitButton(title: "−", enabled: flying && d.warp > 1) { model.stepWarp(-1) }
                Text("\(Int(d.warp))×").font(mono(11)).frame(minWidth: 34)
                OrbitButton(title: "+", enabled: flying && d.warp < 256) { model.stepWarp(1) }
                if let limit = d.warpLimit {
                    Text("\(Int(limit))× max").font(mono(9.5)).foregroundColor(hudAmber)
                }
            }
        }
        .frame(width: 176, alignment: .leading)
        .instrument(horizontal: 6, vertical: 6)
    }

    /// Radar altimeter (.altimeter).
    private var altimeter: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                caption("Radar alt")
                Text(d.height).font(mono(26, .semibold)).foregroundColor(rgb(0xdaeedf))
            }
            HStack(spacing: 16) {
                joined([Text("↕ "), Text(d.vertical).font(mono(11.2))])
                joined([Text("↔ "), Text(d.horizontal).font(mono(11.2))])
            }
            .font(.system(size: 11.2)).foregroundColor(rgb(0xd0deda))
        }
        .frame(minWidth: 185)
        .instrument(radius: 8)
    }

    /// Throttle and propellant (.engine).
    private func engine(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                caption("Throttle")
                Spacer()
                Text("\(d.power)%").font(mono(13, .semibold)).foregroundColor(hudAmber)
            }
            lever
            HStack(spacing: 4) {
                OrbitButton(title: "Cut", key: "X", enabled: flying && !d.autoplay, expand: true) { model.setThrottle(0); model.refocus() }
                OrbitButton(title: "Full", key: "F", enabled: flying && !d.autoplay, expand: true) { model.setThrottle(1); model.refocus() }
            }
            tank("Descent", d.fuelText, d.fuelFraction)
            Text(d.deltaV).font(mono(9.5)).foregroundColor(hudMuted)
            tank("RCS", d.rcsText, d.rcsFraction)
        }
        .frame(width: width - 22, alignment: .leading)
        .instrument()
    }

    /// The throttle lever: click or drag along the track.
    private var lever: some View {
        GeometryReader { g in
            let w = max(g.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(rgb(0x10181b)).frame(height: 6)
                Capsule().fill(hudAmber.opacity(0.85)).frame(width: max(0, w * d.lever), height: 6)
                Circle().fill(hudAmber).frame(width: 12, height: 12).offset(x: (w - 12) * d.lever)
            }
            .frame(width: w, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in model.setThrottle(Double(value.location.x / w)) }
                .onEnded { _ in model.refocus() })
        }
        .frame(height: 16)
        .opacity(flying ? 1 : 0.55)
    }

    private func tank(_ name: String, _ value: String, _ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                caption(name)
                Spacer()
                Text(value).font(mono(10.5))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(rgb(0x10181b))
                    Rectangle().fill(fraction < 0.1 ? hudAmber : hudMint)
                        .frame(width: g.size.width * min(max(fraction, 0), 1))
                }
            }
            .frame(height: 8)
            .cornerRadius(2)
        }
    }

    /// Surface speed, navball and the marker key (.nav-station).
    private func navStation(side: CGFloat) -> some View {
        VStack(spacing: -2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("SURFACE").font(.system(size: 9.3, weight: .semibold)).tracking(0.8).foregroundColor(hudMint)
                Text(d.speed).font(mono(13)).foregroundColor(rgb(0xe3f4ed))
            }
            .instrument(horizontal: 9, vertical: 3, radius: 5)
            .zIndex(1)
            OrbitNavballView(model: model.nav).frame(width: side, height: side)
            joined([Text("⊙").foregroundColor(cueGreen), Text(" PRO  "), Text("⊗").foregroundColor(cueGreen), Text(" RET  "),
                    Text("◇").foregroundColor(cueBlue), Text(" UP")])
                .font(mono(9.3)).foregroundColor(rgb(0xe3f4ed))
                .instrument(horizontal: 9, vertical: 3, radius: 5)
        }
    }

    /// Attitude thrusters (.piloting).
    private var piloting: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                caption("Rotation")
                Spacer(minLength: 12)
                Text(d.spinRate).font(mono(11)).foregroundColor(hudMint)
            }
            HStack(spacing: 5) {
                OrbitButton(title: "Hold", key: "T", pressed: d.hold, enabled: flying && !d.autoplay) { model.toggleHold() }
                OrbitButton(title: "Brake spin", key: "Z", pressed: d.arrestingSpin, enabled: flying && !d.autoplay) { model.brakeSpin() }
            }
        }
        .fixedSize()
        .instrument()
    }

    /// Orbit readings in the map view (.map-data).
    private var mapData: some View {
        VStack(alignment: .leading, spacing: 5) {
            caption("Lunar orbit")
            VStack(spacing: 2) {
                mapRow("Ap", d.ap)
                mapRow("Pe", d.pe)
                mapRow("Speed", d.speed)
            }
            HStack(spacing: 4) {
                Rectangle().fill(hudMint).frame(width: 12, height: 2)
                Text("Coast path")
                Text("◆").foregroundColor(hudAmber).padding(.leading, 3)
                Text("Impact")
            }
            .font(.system(size: 9.3)).foregroundColor(hudMuted)
            HStack(spacing: 4) {
                OrbitButton(title: "Focus LM", expand: true) { model.focusVessel() }
                OrbitButton(title: "Moon", expand: true) { model.focusMoon() }
            }
        }
        .frame(width: 166, alignment: .leading)
        .instrument(horizontal: 8, vertical: 8)
    }

    private func mapRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).font(.system(size: 10.8))
            Spacer()
            Text(value).font(mono(10.8))
        }
    }

    /// Top-right buttons (.tools): the controls guide and the HUD switch.
    private var tools: some View {
        HStack(spacing: 5) {
            if !d.clean { OrbitButton(title: "?", pressed: front.showControls) { model.toggleHelp() } }
            OrbitButton(title: "HUD", key: "H", pressed: d.clean) { model.toggleHUD() }
        }
    }

    /// How to read the navball (the paragraphs of the web's flight controls guide;
    /// the key list itself is in the shared controls panel).
    private var guide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Flight controls").font(.system(size: 14, weight: .semibold)).foregroundColor(hudAmber)
            joined([Text("Press "), keycap("1"), Text(" for real time or "), keycap("9"),
                    Text(" for 256× in orbit. Warp steps down near terrain and returns to your selected rate as you climb.")])
            joined([Text("⊙").foregroundColor(cueGreen), Text(" Prograde points along your velocity. Follow the "),
                    Text("⊗").foregroundColor(cueGreen), Text(" retrograde marker to slow down. If it says "), Text("AFT").bold(),
                    Text(", follow its rim arrow. Directly aft, either turn direction works. Center it in the amber reticle, then burn.")])
            joined([Text("Attitude hold is on by default: release a rotation key and the RCS stops the turn and holds that angle. Press "),
                    keycap("T"), Text(" to turn it off and coast freely, then brake spin with "), keycap("Z"),
                    Text(". For touchdown, center the blue "), Text("◇").foregroundColor(cueBlue),
                    Text(" UP marker. Ease down below 3 m/s with less than 1.5 m/s of sideways speed.")])
        }
        .font(.system(size: 11.7)).foregroundColor(rgb(0xd2dedb))
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 261, alignment: .leading)
        .instrument(horizontal: 12, vertical: 12)
    }

    /// Touchdown, impact or escape (#overlay).
    private var ending: some View {
        ZStack {
            rgb(0x030507, 0.18).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 10) {
                Text(d.overlayTitle).font(.system(size: 15, weight: .semibold)).foregroundColor(hudAmber)
                Text(d.overlayBody).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    OrbitButton(title: "Restart from orbit", key: "R") { model.restart() }
                    Text("Esc for the menu").font(.system(size: 11)).foregroundColor(hudMuted)
                }
            }
            .frame(maxWidth: 352, alignment: .leading)
            .instrument(horizontal: 19, vertical: 19)
            // Above the module rather than over it (the web centres the card on the craft)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 150)
        }
    }
}

// MARK: Map markers (OrbitView.ts marker sprites)

struct OrbitMapLabelsView: View {
    @ObservedObject var model: OrbitMapModel

    var body: some View {
        Canvas { context, size in
            for label in model.labels {
                var g = context
                g.opacity = label.dimmed ? 0.45 : 1
                let p = CGPoint(x: label.x * size.width, y: label.y * size.height)
                let color: Color = label.id == "LM" ? .white : (label.id == "IMPACT" ? rgb(0xffad79) : rgb(0x9cdacd))
                let dot = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                g.fill(dot, with: .color(rgb(0x111b20)))
                g.stroke(dot, with: .color(color), lineWidth: 1.75)
                let font = mono(11.5, .bold)
                let outline = g.resolve(Text(label.id).font(font).foregroundColor(rgb(0x10181c)))
                for (dx, dy) in NavballPainter.outlineOffsets {
                    g.draw(outline, at: CGPoint(x: p.x + 8 + dx, y: p.y + dy), anchor: .leading)
                }
                g.draw(Text(label.id).font(font).foregroundColor(color), at: CGPoint(x: p.x + 8, y: p.y), anchor: .leading)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: Navball (Navball.ts drawing)

struct OrbitNavballView: View {
    @ObservedObject var model: OrbitNavModel

    var body: some View {
        Canvas { context, size in
            guard let frame = model.frame else { return }
            NavballPainter.draw(context, size: size, frame: frame)
        }
    }
}

private enum NavballPainter {
    static let R = OrbitNavball.radius
    static let cardinals = ["N", "E", "S", "W"]
    static let blue = rgb(0x84ccff)
    static let mint = rgb(0x9dffd1)
    /// Eight copies around a glyph stand in for canvas strokeText (a dark outline).
    static let outlineOffsets: [(Double, Double)] = (0..<8).map { (i: Int) -> (Double, Double) in
        let a = Double(i) * Double.pi / 4
        return (1.2 * cos(a), 1.2 * sin(a))
    }

    struct GridLine {
        let points: [SIMD3<Double>]
        let color: Color
        let width: CGFloat
    }

    /// Meridians every 30° and parallels every 15°, in local east / elevation / north components.
    static let grid: [GridLine] = {
        var lines: [GridLine] = []
        for heading in stride(from: 0, to: 360, by: 30) {
            let points = stride(from: -90, through: 90, by: 5).map {
                OrbitNavball.localDirection(heading: Double(heading), pitch: Double($0))
            }
            lines.append(GridLine(points: points, color: heading % 90 == 0 ? rgb(0xb8d3cc, 0.5) : rgb(0xb8d3cc, 0.196), width: 0.9))
        }
        for pitch in stride(from: -75, through: 75, by: 15) {
            let points = stride(from: 0, through: 360, by: 5).map {
                OrbitNavball.localDirection(heading: Double($0), pitch: Double(pitch))
            }
            let color = pitch == 0 ? rgb(0xffe2a9) : (pitch % 30 == 0 ? rgb(0xd5e3d9, 0.61) : rgb(0xd5e3d9, 0.275))
            lines.append(GridLine(points: points, color: color, width: pitch == 0 ? 1.8 : 0.9))
        }
        return lines
    }()

    static func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
    static func circle(_ radius: Double, at center: CGPoint = .zero) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    }
    static func rounded(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }

    static func draw(_ context: GraphicsContext, size: CGSize, frame: OrbitNavball.Frame) {
        var g = context
        let scale = min(size.width, size.height) / 200
        g.translateBy(x: size.width / 2, y: size.height / 2)
        g.scaleBy(x: scale, y: scale)

        let bezel = circle(98)
        g.fill(bezel, with: .color(rgb(0x121c22)))
        g.stroke(bezel, with: .color(rgb(0x657078)), lineWidth: 1)

        var ball = g
        ball.clip(to: circle(R))
        drawGround(ball, up: frame.up)
        drawGrid(ball, frame)
        ball.fill(Path(CGRect(x: -R, y: -R, width: 2 * R, height: 2 * R)),
                  with: .radialGradient(Gradient(stops: [.init(color: rgb(0x0a121d, 0), location: 0),
                                                         .init(color: rgb(0x0a121d, 0.333), location: 1)]),
                                        center: point(-12, -18), startRadius: 30, endRadius: R + 20))
        drawLabels(ball, frame)

        var ticks = Path()
        for i in 0..<36 {
            let a = Double(i) * 2 * .pi / 36
            let r: Double = i % 3 == 0 ? 93 : 89
            ticks.move(to: point(86 * sin(a), 86 * cos(a)))
            ticks.addLine(to: point(r * sin(a), r * cos(a)))
        }
        g.stroke(ticks, with: .color(rgb(0x859092)), style: rounded(1.3))

        drawCues(g, frame)

        // Fixed reticle: the thrust axis
        let amber = rgb(0xffcd77)
        var reticle = Path()
        reticle.move(to: point(-22, 1))
        reticle.addLine(to: point(-12, 1))
        reticle.addLine(to: point(-8, 5))
        reticle.move(to: point(8, 5))
        reticle.addLine(to: point(12, 1))
        reticle.addLine(to: point(22, 1))
        g.stroke(reticle, with: .color(amber), style: rounded(2.5))
        g.fill(circle(1.5), with: .color(amber))
    }

    static func drawGround(_ context: GraphicsContext, up: SIMD3<Double>) {
        context.fill(Path(CGRect(x: -R, y: -R, width: 2 * R, height: 2 * R)), with: .color(rgb(0x654637)))
        // The horizon projects to a half ellipse with minor radius |up.z|. The
        // opposite half of the sky outline is the visible limb of the sphere.
        var g = context
        g.rotate(by: .radians(atan2(-up.y, up.x)))
        var sky = Path()
        for step in 0...40 {
            // The right-hand limb, from the top round to the bottom (canvas arc -90°...90°)
            let a = -Double.pi / 2 + Double(step) * .pi / 40
            let p = point(R * cos(a), R * sin(a))
            if step == 0 { sky.move(to: p) } else { sky.addLine(to: p) }
        }
        for step in 0...40 {
            let a = Double(step) * .pi / 40
            sky.addLine(to: point(-up.z * R * sin(a), R * cos(a)))
        }
        sky.closeSubpath()
        g.fill(sky, with: .color(rgb(0x285363)))
    }

    static func drawGrid(_ g: GraphicsContext, _ frame: OrbitNavball.Frame) {
        for line in grid {
            var path = Path()
            var previous: SIMD3<Double>?
            for sample in line.points {
                let p = OrbitNavball.onDisplay(sample, frame)
                if let previous, (previous.z >= 0) != (p.z >= 0) {
                    let t = previous.z / (previous.z - p.z)
                    let crossing = point(R * (previous.x + t * (p.x - previous.x)), -R * (previous.y + t * (p.y - previous.y)))
                    if previous.z >= 0 { path.addLine(to: crossing) } else { path.move(to: crossing) }
                }
                if p.z >= 0 {
                    if previous == nil { path.move(to: point(R * p.x, -R * p.y)) } else { path.addLine(to: point(R * p.x, -R * p.y)) }
                }
                previous = p
            }
            g.stroke(path, with: .color(line.color), style: rounded(line.width))
        }
    }

    static func label(_ g: GraphicsContext, _ value: String, _ x: Double, _ y: Double, _ color: Color, size: CGFloat) {
        let font = mono(size, .bold)
        let outline = g.resolve(Text(value).font(font).foregroundColor(rgb(0x142127)))
        for (dx, dy) in outlineOffsets { g.draw(outline, at: point(x + dx, y + dy), anchor: .center) }
        g.draw(Text(value).font(font).foregroundColor(color), at: point(x, y), anchor: .center)
    }

    static func drawLabels(_ g: GraphicsContext, _ frame: OrbitNavball.Frame) {
        // Move the cardinal labels toward the near pole when looking straight up or down.
        let labelPitch: Double = abs(frame.up.z) > 0.88 ? (frame.up.z > 0 ? 25 : -25) : 7
        for i in 0..<cardinals.count {
            let heading = Double(i) * 90
            let cardinal = OrbitNavball.onDisplay(OrbitNavball.localDirection(heading: heading, pitch: labelPitch), frame)
            if cardinal.z > 0.25 { label(g, cardinals[i], R * cardinal.x, -R * cardinal.y, rgb(0xfff0d2), size: 12) }
            for pitch in [-60.0, -30.0, 30.0, 60.0] {
                let tick = OrbitNavball.onDisplay(OrbitNavball.localDirection(heading: heading + 22.5, pitch: pitch + 3), frame)
                if tick.z > 0.62 && tick.z < 0.99 {
                    label(g, pitch > 0 ? "+\(Int(pitch))" : "\(Int(pitch))", R * tick.x, -R * tick.y, rgb(0xedf5ea), size: 9)
                }
            }
        }
    }

    /// Prograde: ring with three ticks and a centre dot. Retrograde: ring with a cross.
    static func vectorSymbol(_ g: GraphicsContext, prograde: Bool, size: Double, color: Color) {
        var path = circle(size)
        if prograde {
            for i in 0..<3 {
                let a = -Double.pi / 2 + Double(i) * 2 * .pi / 3
                path.move(to: point(size * cos(a), size * sin(a)))
                path.addLine(to: point((size + 3) * cos(a), (size + 3) * sin(a)))
            }
        } else {
            let d = size * 0.71
            path.move(to: point(-d, -d))
            path.addLine(to: point(d, d))
            path.move(to: point(-d, d))
            path.addLine(to: point(d, -d))
        }
        g.stroke(path, with: .color(color), style: rounded(1.8))
        if prograde { g.fill(circle(1), with: .color(color)) }
    }

    static func drawCues(_ g: GraphicsContext, _ frame: OrbitNavball.Frame) {
        let cues = OrbitNavball.navigationCues(frame)
        for group in cues.groups {
            guard let first = group.first else { continue }
            let shared = group.count > 1 ? rgb(0xedf4f6) : (first.name == "UP" ? blue : mint)
            if first.aft, let bearing = group.first(where: { $0.arrow }) {
                // Dashed rim arrow: turn this way to bring an aft target into view
                var a = g
                a.rotate(by: .radians(atan2(bearing.y, bearing.x)))
                var arrow = Path()
                arrow.move(to: point(93, -4))
                arrow.addLine(to: point(97, 0))
                arrow.addLine(to: point(93, 4))
                a.stroke(arrow, with: .color(shared),
                         style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round, dash: [2, 1.4]))
            }
            for mark in group {
                var m = g
                m.translateBy(x: mark.x, y: mark.y)
                m.addFilter(.shadow(color: rgb(0x061710), radius: 2))
                let color = mark.name == "UP" ? blue : mint
                let size = mark.aft ? 3.6 : 5.5
                if mark.name == "UP" {
                    // Enclose a coincident velocity ring so both shapes remain visible.
                    let r = group.count > 1 ? size + 4 : size
                    var diamond = Path()
                    diamond.move(to: point(0, -r))
                    diamond.addLine(to: point(r, 0))
                    diamond.addLine(to: point(0, r))
                    diamond.addLine(to: point(-r, 0))
                    diamond.closeSubpath()
                    m.stroke(diamond, with: .color(color), style: rounded(1.8))
                } else {
                    vectorSymbol(m, prograde: mark.name == "PRO", size: size, color: color)
                }
            }
        }
        for caption in cues.captions {
            let color = caption.names.count > 1 ? rgb(0xedf4f6) : (caption.names.first == "UP" ? blue : mint)
            label(g, caption.text, caption.x, caption.y, color, size: 9)
        }
    }
}
