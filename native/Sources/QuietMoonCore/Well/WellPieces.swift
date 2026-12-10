// What moves in the Well, as a list of simple pieces for the renderer: the packs wherever they
// are, the lines (Kaia's spliced descent line, the hoist line from the buggy's wheel over the
// arm, the strap of a pack on her harness), the trailer, the spare coil, the sample case, and
// the small lights that come on (the crew rover's radio, the recorder's screen).

import Foundation
import simd

public struct WellPiece: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case pack, cylinder, box, coil }
    public var kind: Kind
    /// World position of the mesh origin (a pack's base centre, a cylinder's start, a box's centre).
    public var position: SIMD3<Double>
    public var rotation: simd_quatd
    public var scale: SIMD3<Double>
    /// Multiplies the mesh's own colour.
    public var color: SIMD3<Float>
    /// Replaces the mesh's material when set.
    public var material: WellMaterial?
    public var emissive: SIMD3<Float> = .zero

    public init(kind: Kind, position: SIMD3<Double>, rotation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]),
                scale: SIMD3<Double> = [1, 1, 1], color: SIMD3<Float> = [1, 1, 1], material: WellMaterial? = nil,
                emissive: SIMD3<Float> = .zero) {
        self.kind = kind
        self.position = position
        self.rotation = rotation
        self.scale = scale
        self.color = color
        self.material = material
        self.emissive = emissive
    }

    /// A thin cylinder from `a` to `b` (a length of line or a bar).
    public static func line(_ a: SIMD3<Double>, _ b: SIMD3<Double>, radius: Double, color: SIMD3<Float>,
                            material: WellMaterial = .line) -> WellPiece? {
        // Always point the cylinder upward-ish: a line hanging straight down would otherwise need
        // the half-turn rotation, which has no unique axis
        let (from, to) = b.y >= a.y ? (a, b) : (b, a)
        let d = to - from
        let len = simd_length(d)
        guard len > 1e-4 else { return nil }
        let q = simd_quatd(from: [0, 1, 0], to: d / len)
        return WellPiece(kind: .cylinder, position: from, rotation: q, scale: [radius, len, radius], color: color, material: material)
    }

    public static func box(_ center: SIMD3<Double>, size: SIMD3<Double>, yaw: Double, color: SIMD3<Float>,
                           material: WellMaterial = .metal, emissive: SIMD3<Float> = .zero) -> WellPiece {
        WellPiece(kind: .box, position: center, rotation: simd_quatd(angle: yaw, axis: [0, 1, 0]), scale: size,
                  color: color, material: material, emissive: emissive)
    }
}

extension WellPhase {
    /// Heading (yaw) that faces the pit's axis from a floor point.
    func yawToAxis(_ p: SIMD3<Double>) -> Double {
        atan2(p.x - site.center.x, p.z - site.center.y)
    }

    /// World position of a wheel hub of the buggy (local wheel index as RoverConfig.wheels:
    /// 0 front left, 1 front right, 2 rear left, 3 rear right).
    public func buggyWheel(_ i: Int, terrain: (Double, Double) -> Double) -> SIMD3<Double> {
        let local: [SIMD3<Double>] = [[-0.915, 0, -1.15], [0.915, 0, -1.15], [-0.915, 0, 1.15], [0.915, 0, 1.15]]
        let q = simd_quatd(angle: buggy.z, axis: [0, 1, 0])
        let p = SIMD3(buggy.x, terrain(buggy.x, buggy.y) + 0.406, buggy.y) + q.act(local[i])
        // The jacked wheel turns in the air
        return hoist.rigged && i == 3 ? p + SIMD3(0, 0.12, 0) : p
    }

    /// Everything that moves, in world coordinates.
    public func pieces(terrain: (Double, Double) -> Double) -> [WellPiece] {
        var out: [WellPiece] = []
        // Dusty, worn lines: pale ones blaze white in the lamp a hand-span from the visor
        let lineColor = SIMD3<Float>(0.46, 0.40, 0.25)
        let crewLine = SIMD3<Float>(0.40, 0.39, 0.36)
        let lineRadius = 0.008
        let feet = position
        let armY = site.rimY + WellSite.armHeight

        // Packs
        for (i, pack) in packs.enumerated() {
            var at: SIMD3<Double>
            var yaw = 0.0
            switch pack.place {
            case .cache(let slot):
                at = site.cacheSlot(slot)
                yaw = yawToAxis(at)
            case .carried:
                let fwd = SIMD3(-sin(self.yaw), 0, -cos(self.yaw))
                at = feet + fwd * 0.45 + SIMD3(0, onRope ? 0.4 : 0.62, 0)
                yaw = self.yaw
            case .ground(let g):
                at = g
                yaw = Double(i) * 0.7
            case .harness:
                at = feet - SIMD3(0, 2.0 + 0.62, 0)
                yaw = self.yaw
                if let l = WellPiece.line(feet, at + SIMD3(0, 0.62, 0), radius: 0.012, color: [0.2, 0.18, 0.15], material: .fabric) {
                    out.append(l)
                }
            case .hoist:
                guard let j = hoist.clips.firstIndex(where: { $0.pack == i }) else { continue }
                if hoist.clips[j].lifted {
                    let p = site.hoistPulley
                    at = [p.x + hoist.swingOffset(ofClip: j), site.hoistFoot.y + hoist.height(ofClip: j) - 0.7, p.z]
                } else {
                    // Lying on the floor along the line, waiting their turn
                    let foot = site.hoistFoot
                    let x = foot.x - 0.6 - Double(j) * 0.55
                    at = [x, site.floorY(x, foot.z), foot.z]
                }
                yaw = Double(j) * 0.5
            case .trailer(let slot):
                let s = trailerSlot(slot)
                at = [s.x, terrain(s.x, s.y) + 0.58, s.y]
                yaw = buggy.z
            }
            let tint: SIMD3<Float> = pack.cracked ? [0.62, 0.6, 0.58] : (pack.strikes > 0 ? [0.85, 0.84, 0.82] : [1, 1, 1])
            out.append(WellPiece(kind: .pack, position: at, rotation: simd_quatd(angle: yaw, axis: [0, 1, 0]), color: tint))
        }

        // The descent line: from its anchor at the winch's foot along the arm to the pulley, then down
        if lineRigged {
            let pulley = site.descentPulley
            let anchor = SIMD3(winch.x + 0.3, terrain(winch.x, winch.z) + 0.15, pulley.z)
            let armRoot = SIMD3(winch.x + 0.8, armY + 0.05, pulley.z)
            out += [WellPiece.line(anchor, armRoot, radius: lineRadius, color: lineColor),
                    WellPiece.line(armRoot, pulley, radius: lineRadius, color: lineColor)].compactMap { $0 }
            let knotY = pulley.y - Self.knotDepth
            let foot = site.lineFoot
            if onRope {
                let harness = feet + SIMD3(0, 0.95, 0)
                let top = SIMD3(pulley.x, harness.y + 0.3, pulley.z)
                // Kaia hangs beside the line: it runs through her brake and on below
                out += [WellPiece.line(pulley, top, radius: lineRadius, color: lineColor),
                        WellPiece.line(top, harness, radius: lineRadius, color: lineColor),
                        WellPiece.line(harness, [pulley.x, foot.y, pulley.z], radius: lineRadius,
                                       color: belowKnot ? crewLine : lineColor)].compactMap { $0 }
            } else {
                // Her line above the knot, the crew's below
                out += [WellPiece.line(pulley, [pulley.x, knotY, pulley.z], radius: lineRadius, color: lineColor),
                        WellPiece.line([pulley.x, knotY, pulley.z], foot, radius: lineRadius, color: crewLine)].compactMap { $0 }
            }
            out.append(.box([pulley.x, knotY, pulley.z], size: [0.07, 0.09, 0.07], yaw: 0, color: lineColor, material: .line))
            // A coil of slack where the line meets the rubble
            out.append(WellPiece(kind: .coil, position: foot + SIMD3(0.3, 0.03, 0.2),
                                 rotation: simd_quatd(angle: -.pi / 2, axis: [1, 0, 0]), scale: [1.3, 1.3, 1.3], color: [0.95, 0.95, 0.95]))
        }

        // The hoist: the crew's spare line from the jacked wheel, over the arm, down to the packs
        if hoist.rigged {
            let hub = buggyWheel(3, terrain: terrain)
            let pulley = site.hoistPulley
            let armRoot = SIMD3(winch.x + 0.8, armY + 0.05, pulley.z)
            out += [WellPiece.line(hub, armRoot, radius: lineRadius, color: crewLine),
                    WellPiece.line(armRoot, pulley, radius: lineRadius, color: crewLine)].compactMap { $0 }
            var last = pulley
            for j in hoist.clips.indices where hoist.clips[j].lifted {
                let p = site.hoistPulley
                let top = SIMD3(p.x + hoist.swingOffset(ofClip: j) * 0.98, site.hoistFoot.y + hoist.height(ofClip: j) + 0.05, p.z)
                if let l = WellPiece.line(last, top, radius: lineRadius, color: crewLine) { out.append(l) }
                last = top - SIMD3(0, 0.12, 0)
            }
            if !hoist.arrived || hoist.clips.isEmpty {
                if let l = WellPiece.line(last, site.hoistFoot, radius: lineRadius, color: crewLine) { out.append(l) }
            }
        }

        // The spare line paying out below her as she climbs with it
        if spareLine == .carried, onRope {
            let harness = feet + SIMD3(0, 0.9, 0)
            if let l = WellPiece.line(harness + SIMD3(0.15, 0, 0.1), site.lineFoot + SIMD3(0.2, 0, 0.3), radius: lineRadius,
                                      color: crewLine) { out.append(l) }
        }
        // The coil: on its peg, then at the rim
        switch spareLine {
        case .peg:
            let peg = site.sparePeg
            let inward = SIMD3(site.center.x - peg.x, 0, site.center.y - peg.z) / max(site.radius(peg.x, peg.z), 1)
            out.append(WellPiece(kind: .coil, position: peg + SIMD3(0, 1.15, 0) - inward * 0.25,
                                 rotation: simd_quatd(from: [0, 0, 1], to: inward)))
        case .rim:
            let w = winch + SIMD3(1.3, 0, 1.2)
            out.append(WellPiece(kind: .coil, position: [w.x, terrain(w.x, w.z) + 0.03, w.z],
                                 rotation: simd_quatd(angle: -.pi / 2, axis: [1, 0, 0])))
        case .carried, .hoist:
            break
        }

        // The sample case on the alcove's top shelf
        if !coresTaken {
            let a = site.alcove
            let inward = SIMD3(site.center.x - a.x, 0, site.center.y - a.z) / max(site.radius(a.x, a.z), 1)
            let shelf = a - inward * 0.9
            out.append(.box([shelf.x, site.floorY(shelf.x, shelf.z) + 1.64, shelf.z], size: [0.42, 0.24, 0.3],
                            yaw: yawToAxis(a), color: [0.5, 0.48, 0.44]))
        }

        // The trailer: a flat bed on two wheels behind the buggy
        let f = buggyForward, right = SIMD2(-f.y, f.x)
        let tc = trailerCenter
        let bedY = terrain(tc.x, tc.y) + 0.5
        out.append(.box([tc.x, bedY, tc.y], size: [1.45, 0.12, 1.75], yaw: buggy.z, color: [0.45, 0.45, 0.43]))
        for side in [-1.0, 1.0] {
            let w = tc + right * (side * 0.85)
            let hub = SIMD3(w.x, terrain(w.x, w.y) + 0.3, w.y)
            let axle = SIMD3(right.x, 0, right.y) * 0.08
            if let l = WellPiece.line(hub - axle, hub + axle, radius: 0.3, color: [0.3, 0.3, 0.3], material: .metal) { out.append(l) }
        }
        let hitchFront = buggyPosition - f * 1.6, hitchBack = tc + f * 0.9
        if let l = WellPiece.line([hitchBack.x, bedY, hitchBack.y], [hitchFront.x, terrain(hitchFront.x, hitchFront.y) + 0.45, hitchFront.y],
                                  radius: 0.03, color: [0.35, 0.35, 0.36], material: .metal) { out.append(l) }

        // Lights: the crew rover's radio once woken, the recorder's screen once powered
        if roverWoken {
            let q = simd_quatd(angle: Self.crewRoverYaw, axis: [0, 1, 0])
            let screen = SIMD3(crewRover.x, terrain(crewRover.x, crewRover.z), crewRover.z) + q.act([0.25, 1.12, -0.63])
            out.append(.box(screen, size: [0.26, 0.16, 0.02], yaw: Self.crewRoverYaw, color: [0, 0, 0], material: .glow,
                            emissive: [1.6, 0.9, 0.25]))
            // Jumper leads from the buggy's nose to the rover's
            let nose = buggyPosition + f * 1.5
            let leadEnd = SIMD3(crewRover.x, terrain(crewRover.x, crewRover.z) + 0.75, crewRover.z) + q.act([0.3, 0, -1.4])
            for (dz, color) in [(0.0, SIMD3<Float>(0.5, 0.05, 0.04)), (0.12, SIMD3<Float>(0.03, 0.03, 0.03))] {
                let a = SIMD3(nose.x, terrain(nose.x, nose.y) + 0.7, nose.y + dz)
                if hoist.rigged { break }
                let mid = (a + leadEnd) / 2 - SIMD3(0, 0.45, 0)
                out += [WellPiece.line(a, mid, radius: 0.01, color: color, material: .fabric),
                        WellPiece.line(mid, leadEnd + SIMD3(0, 0, dz), radius: 0.01, color: color, material: .fabric)].compactMap { $0 }
            }
        }
        if recordingPlayed || mode == .listening {
            let post = site.listeningPost
            out.append(.box(post + SIMD3(0, 0.4, 0), size: [0.18, 0.02, 0.1], yaw: yawToAxis(post) + .pi / 2,
                            color: [0, 0, 0], material: .glow, emissive: [1.4, 0.8, 0.2]))
        }
        return out
    }
}
