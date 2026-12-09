// The Long Quiet, phase 2: the trail's own HUD, drawn under the shared campaign HUD (objectives,
// gauges, captions, prompt, cards) and over the rover's (speed, trip, heading, keys).

import QuietMoonCore
import SwiftUI
import simd

extension Key {
    static let b: UInt16 = 11, n: UInt16 = 45
}

struct TrailHUDData {
    var visible = false
    var clock = ""
    var radio = ""
    var hearing = false
    var click = false
    var resting = false
    var bogged = false
    var notes: [String] = []
    var showNotes = false
    // Map
    var mapRoute: [SIMD2<Double>] = []
    var sites: [(position: SIMD2<Double>, label: String)] = []
    var bearings: [(station: SIMD2<Double>, degrees: Double)] = []
    var fixes: [SIMD2<Double>] = []
    var rover = SIMD2<Double>(0, 0)
    var roverBearing = 90.0
    var storyKm = 0.0
    var waypoint: SIMD2<Double>?
    var waypointLabel: String?
    var waypointDistance = 0.0
    var waypointBearing = 0.0

    /// What Kaia knows before she sets out: the Porch, and the base from Heron's mapping frames.
    /// The depots are only on the plan as distances; she finds them by their pingers.
    static func knownSites(route: TrailRoute) -> [(position: SIMD2<Double>, label: String)] {
        [(route.site(.plover).position, "Plover"), (route.site(.gnomon).position, "Gnomon")]
    }
}

final class TrailHUDModel: ObservableObject {
    @Published var data = TrailHUDData()
}

/// What the trail adds to the campaign HUD (which has the objectives, gauges, captions, prompt
/// and cards): the radio and the pinger at the top, the track map with the next waypoint at the
/// right, the fender notes (N) and the bivvy veil while resting.
struct TrailHUDView: View {
    @ObservedObject var model: TrailHUDModel
    private var d: TrailHUDData { model.data }

    static let panel = Color(red: 22 / 255, green: 21 / 255, blue: 19 / 255).opacity(0.86)
    static let border = Color(red: 239 / 255, green: 232 / 255, blue: 216 / 255).opacity(0.28)
    static let ink = Color(red: 250 / 255, green: 247 / 255, blue: 237 / 255)
    static let dim = Color(red: 200 / 255, green: 195 / 255, blue: 185 / 255)
    static let amber = Color(red: 255 / 255, green: 207 / 255, blue: 148 / 255)
    static let teo = Color(red: 150 / 255, green: 200 / 255, blue: 255 / 255)

    var body: some View {
        if d.visible {
            GeometryReader { geo in
                let edge = min(max(geo.size.width * 0.025, 14), 36)
                ZStack {
                    if d.resting { restingVeil }
                    VStack(spacing: 8) {
                        status
                        Spacer()
                    }
                    .padding(.top, edge)
                    VStack(alignment: .trailing, spacing: 6) {
                        Spacer()
                        waypoint
                        TrailMapView(d: d).frame(width: 210, height: 210).modifier(Plate())
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, edge)
                    // Under the campaign gauges, above the rover's key strip
                    .padding(.bottom, 84)
                    if d.showNotes { fender.padding(edge) }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .foregroundColor(Self.ink)
        }
    }

    /// The radio, the trail odometer and, when it is heard, the pinger.
    private var status: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Circle().fill(d.radio.hasPrefix("HERON") ? Color.green : Color.gray.opacity(0.6)).frame(width: 7, height: 7)
                Text(d.radio).font(.system(size: 12, design: .monospaced))
                    .foregroundColor(d.radio.hasPrefix("HERON") ? Self.teo : Self.dim)
            }
            Text(String(format: "TRAIL km %.0f / 80", min(80, d.storyKm))).font(.system(size: 12, design: .monospaced))
                .foregroundColor(Self.dim)
            if d.hearing {
                HStack(spacing: 6) {
                    Circle().fill(d.click ? Self.amber : Self.amber.opacity(0.25)).frame(width: 9, height: 9)
                    Text("PINGER").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundColor(Self.amber)
                }
            }
            if d.bogged {
                Text("BOGGED").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundColor(.orange)
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 14)
        .modifier(Plate())
    }

    @ViewBuilder private var waypoint: some View {
        if let label = d.waypointLabel {
            Text(String(format: "▸ %@  %@  %03.0f°", label, Self.distance(d.waypointDistance), d.waypointBearing))
                .font(.system(size: 12, design: .monospaced)).foregroundColor(Self.amber)
                .padding(.vertical, 6).padding(.horizontal, 10)
                .modifier(Plate())
        }
    }

    private var restingVeil: some View {
        ZStack {
            Color.black.opacity(0.62)
            VStack(spacing: 8) {
                Text("IN THE BIVVY").font(.system(size: 13, weight: .semibold)).tracking(3).foregroundColor(Self.dim)
                Text(d.clock).font(.system(size: 30, weight: .light)).monospacedDigit()
                Text("helmet off · panels charging · \(d.radio)").font(.system(size: 12)).foregroundColor(Self.dim)
            }
        }
    }

    private var fender: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("THE LEFT FENDER").font(.system(size: 11, weight: .semibold)).tracking(2).foregroundColor(Self.dim)
            Text("For fifty").font(.system(size: 16, design: .serif).italic())
            ForEach(Array(d.notes.enumerated()), id: \.offset) { i, note in
                Text("\(i + 1). \(note)").font(.system(size: 15, design: .serif).italic())
            }
            if d.notes.isEmpty { Text("Nothing yet.").foregroundColor(Self.dim) }
        }
        .padding(18)
        .frame(maxWidth: 460, alignment: .leading)
        .modifier(Plate())
    }

    static func distance(_ m: Double) -> String { m < 1000 ? "\(Int(m.rounded())) m" : String(format: "%.1f km", m / 1000) }

    struct Plate: ViewModifier {
        func body(content: Content) -> some View {
            content
                .background(TrailHUDView.panel)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(TrailHUDView.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }
}

/// North-up track map: the crew's line, the buggy, bearing lines, fixes and the next waypoint.
/// It frames the buggy and its waypoint, never less than 600 m across.
struct TrailMapView: View {
    let d: TrailHUDData

    var body: some View {
        Canvas { ctx, size in
            let center = d.waypoint.map { (d.rover + $0) / 2 } ?? d.rover
            let span = max(600, (d.waypoint.map { simd_distance(d.rover, $0) } ?? 0) * 1.5)
            let scale = Double(min(size.width, size.height)) / span
            func pt(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x: Double(size.width) / 2 + (p.x - center.x) * scale, y: Double(size.height) / 2 + (p.y - center.y) * scale)
            }
            // The crew's ruts
            var ruts = Path()
            for (i, p) in d.mapRoute.enumerated() { if i == 0 { ruts.move(to: pt(p)) } else { ruts.addLine(to: pt(p)) } }
            ctx.stroke(ruts, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            // Bearings: long lines from each station
            for b in d.bearings {
                let r = b.degrees * .pi / 180
                var line = Path()
                line.move(to: pt(b.station))
                line.addLine(to: pt(b.station + SIMD2(sin(r), -cos(r)) * 600))
                ctx.stroke(line, with: .color(TrailHUDView.amber.opacity(0.75)), lineWidth: 1.2)
                ctx.fill(Path(ellipseIn: CGRect(x: pt(b.station).x - 2.5, y: pt(b.station).y - 2.5, width: 5, height: 5)),
                         with: .color(TrailHUDView.amber))
            }
            for f in d.fixes {
                let c = pt(f)
                var x = Path()
                x.move(to: CGPoint(x: c.x - 6, y: c.y - 6)); x.addLine(to: CGPoint(x: c.x + 6, y: c.y + 6))
                x.move(to: CGPoint(x: c.x - 6, y: c.y + 6)); x.addLine(to: CGPoint(x: c.x + 6, y: c.y - 6))
                ctx.stroke(x, with: .color(TrailHUDView.amber), lineWidth: 2)
            }
            for s in d.sites {
                let c = pt(s.position)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(.white.opacity(0.8)))
                ctx.draw(Text(s.label).font(.system(size: 10)).foregroundColor(.white.opacity(0.75)), at: CGPoint(x: c.x, y: c.y - 10))
            }
            if let w = d.waypoint {
                let c = pt(w)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(TrailHUDView.amber), lineWidth: 1.5)
            }
            // The buggy: a small arrowhead along its bearing
            let r = d.roverBearing * .pi / 180
            let fwd = SIMD2(sin(r), -cos(r)), side = SIMD2(cos(r), sin(r))
            let p0 = pt(d.rover)
            func off(_ v: SIMD2<Double>) -> CGPoint { CGPoint(x: p0.x + v.x, y: p0.y + v.y) }
            var arrow = Path()
            arrow.move(to: off(fwd * 9)); arrow.addLine(to: off(-fwd * 6 + side * 5)); arrow.addLine(to: off(-fwd * 3))
            arrow.addLine(to: off(-fwd * 6 - side * 5)); arrow.closeSubpath()
            ctx.fill(arrow, with: .color(.white))
            ctx.draw(Text("N").font(.system(size: 10, weight: .bold)).foregroundColor(TrailHUDView.dim), at: CGPoint(x: size.width - 12, y: 12))
        }
    }
}
