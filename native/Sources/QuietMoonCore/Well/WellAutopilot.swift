// Plays the Well phase from start to finish, for headless runs and tests. It reads the phase
// state each frame and decides what to do next, roughly as the book has it: wake the rover, rig
// the line, go down, take the spare line, play the recording, bring a pack up on the harness,
// rig the hoist, go down again for five more, haul them at the middle speed, fetch the case from
// behind the cold wall, climb out, load the trailer, sleep until the battery can do 80 km, roll.

import Foundation
import simd

public struct WellAutopilot: Sendable {
    /// What it is doing, for logs.
    public private(set) var intent = "start"
    /// Alternates the interact key so each press is a fresh press.
    private var pressToggle = false
    /// Which way to go on the line, decided when clipping in at the top (down) or at the foot (up).
    private var ropeDown = true

    public init() {}

    public mutating func input(for phase: WellPhase, dt: Double, terrain: (Double, Double) -> Double) -> WellInput {
        var i = WellInput()
        // Keep the head a little down, like someone watching their footing
        i.look.y = (-0.12 - phase.pitch) * min(1, dt * 3)
        switch phase.mode {
        case .finished, .failed, .task, .resting, .listening:
            return i
        case .knot(_, _, let busy):
            intent = "knot"
            if busy == 0 { i.interact = press() }
            return i
        case .rope:
            intent = ropeDown ? "rappel" : "climb"
            i.move.y = ropeDown ? -1 : 1
            return i
        case .walk(let level):
            if level == .rim { rim(phase, &i, dt: dt, terrain: terrain) } else { floor(phase, &i, dt: dt) }
            return i
        }
    }

    private mutating func press() -> Bool {
        pressToggle.toggle()
        return pressToggle
    }

    /// Packs still wanted on the trailer, counting the ones already on their way.
    private func packsToFetch(_ p: WellPhase) -> Int {
        let committed = p.packs.filter { pack in
            switch pack.place {
            case .cache: return false
            case .ground(let g): return !p.site.isFloor(y: g.y) && !pack.cracked
            default: return !pack.cracked
            }
        }.count
        return max(0, WellPhase.trailerSlots - committed)
    }

    private func floorWork(_ p: WellPhase) -> Bool {
        p.spareLine == .peg || !p.recordingPlayed || !p.coresTaken || packsToFetch(p) > 0
            || (p.hoist.rigged && !p.hoist.clips.isEmpty && !p.hoist.arrived)
    }

    private mutating func rim(_ p: WellPhase, _ i: inout WellInput, dt: Double, terrain: (Double, Double) -> Double) {
        let action = p.availableAction(terrain: terrain)
        func act(_ task: WellTask, at target: SIMD3<Double>, _ name: String) {
            intent = name
            if action?.task == task { i.interact = press() } else { go(p, to: SIMD2(target.x, target.z), &i, dt: dt) }
        }
        if !p.roverWoken { act(.jumper, at: p.crewRover + SIMD3(1.6, 0, 0), "jumper"); return }
        if !p.lineRigged { act(.splice, at: p.winch + SIMD3(1.6, 0, 0), "splice"); return }
        if let carried = p.carriedPack {
            if p.packs[carried].cracked { act(.setDown, at: p.position, "drop cracked") } else {
                let t = p.trailerCenter
                act(.loadTrailer, at: [t.x, 0, t.y], "load trailer")
            }
            return
        }
        if p.hoist.arrived, !p.hoist.clips.isEmpty { act(.unhook, at: p.winch + SIMD3(1.6, 0, 0), "unhook"); return }
        if p.trailerPacks < WellPhase.trailerSlots, let g = rimPack(p) { act(.grabPack, at: g, "fetch rim pack"); return }
        if p.spareLine == .rim, !p.hoist.rigged { act(.rigHoist, at: p.winch + SIMD3(1.6, 0, 0), "rig hoist"); return }
        // A load left hanging part way (battery ran flat): haul it from the rim once charged
        if p.hoist.rigged, !p.hoist.clips.isEmpty, !p.hoist.arrived {
            if p.battery > 0.02 {
                intent = "haul from rim"
                go(p, to: SIMD2(p.winch.x + 3, p.winch.z), &i, dt: dt)
                i.haul = true
            } else {
                restOrWalk(p, &i, dt: dt)
            }
            return
        }
        if floorWork(p) {
            if p.bottle < 6.5, p.spareBottles > 0 {
                intent = "change bottle"
                if p.canChangeBottle { i.changeBottle = press() } else { let b = besideBuggy(p); go(p, to: SIMD2(b.x, b.z), &i, dt: dt) }
                return
            }
            act(.clipIn, at: p.winch + SIMD3(1.6, 0, 0), "go down")
            if action?.task == .clipIn { ropeDown = true }
            return
        }
        if p.intactTrailerPacks >= 4, p.battery >= WellPhase.rollBattery { act(.roll, at: besideBuggy(p), "roll west"); return }
        restOrWalk(p, &i, dt: dt)
    }

    private func besideBuggy(_ p: WellPhase) -> SIMD3<Double> {
        // Beside the buggy on its left, away from the winch when it is rigged as the hoist
        let b = p.buggyPosition - SIMD2(-p.buggyForward.y, p.buggyForward.x) * 1.8
        return [b.x, 0, b.y]
    }

    private mutating func restOrWalk(_ p: WellPhase, _ i: inout WellInput, dt: Double) {
        intent = "rest"
        if p.canRest { i.rest = true } else { let b = besideBuggy(p); go(p, to: SIMD2(b.x, b.z), &i, dt: dt) }
    }

    private func rimPack(_ p: WellPhase) -> SIMD3<Double>? {
        for pack in p.packs where !pack.cracked {
            if case .ground(let g) = pack.place, !p.site.isFloor(y: g.y) { return g }
        }
        return nil
    }

    private mutating func floor(_ p: WellPhase, _ i: inout WellInput, dt: Double) {
        let site = p.site
        let action = p.availableAction(terrain: { _, _ in 0 })
        func act(_ task: WellTask, at target: SIMD3<Double>, _ name: String) {
            intent = name
            if action?.task == task { i.interact = press() } else { go(p, to: SIMD2(target.x, target.z), &i, dt: dt) }
        }
        let towards = site.hoistFoot - site.lineFoot
        if let carried = p.carriedPack {
            if p.packs[carried].cracked { act(.setDown, at: p.position, "drop cracked"); return }
            if p.hoist.rigged, p.hoist.clips.count < WellHoist.maxClips, !p.hoist.arrived, p.hoist.reeled == 0 {
                act(.clipToHoist, at: site.hoistFoot + towards * 0.8, "clip to hoist")
            } else {
                act(.hangOnHarness, at: site.lineFoot - towards * 0.8, "harness")
            }
            return
        }
        if p.spareLine == .peg { act(.takeLine, at: site.sparePeg, "spare line"); return }
        if !p.recordingPlayed { act(.listen, at: site.listeningPost, "listening post"); return }
        let fetch = packsToFetch(p)
        if p.hoist.rigged {
            // Fill the hoist (up to what the trailer still needs), then haul
            if fetch > 0, p.hoist.clips.count < WellHoist.maxClips, p.hoist.reeled == 0, let slot = cachePack(p) {
                act(.grabPack, at: slot, "fetch pack")
                return
            }
            if !p.hoist.clips.isEmpty, !p.hoist.arrived, p.battery > 0.001 {
                intent = "haul"
                go(p, to: SIMD2(site.hoistFoot.x - 4, site.hoistFoot.z), &i, dt: dt)
                i.haul = true
                return
            }
        } else if p.harnessPack == nil, fetch > 0, let slot = cachePack(p) {
            act(.grabPack, at: slot, "fetch pack for the harness")
            return
        }
        if !p.coresTaken, p.bottle > 3.2 { act(.takeCores, at: site.alcove, "cold wall"); return }
        act(.climb, at: site.lineFoot, "climb out")
        if action?.task == .climb { ropeDown = false }
    }

    private func cachePack(_ p: WellPhase) -> SIMD3<Double>? {
        for pack in p.packs {
            if case .cache(let slot) = pack.place { return p.site.cacheSlot(slot) }
        }
        return nil
    }

    /// Turns towards a point and walks to it.
    private mutating func go(_ p: WellPhase, to target: SIMD2<Double>, _ i: inout WellInput, dt: Double) {
        let d = target - SIMD2(p.position.x, p.position.z)
        let dist = simd_length(d)
        guard dist > 0.4 else { return }
        let want = atan2(-d.x, -d.y)
        var delta = (want - p.yaw).truncatingRemainder(dividingBy: 2 * .pi)
        if delta > .pi { delta -= 2 * .pi }
        if delta < -.pi { delta += 2 * .pi }
        i.look.x = max(-3 * dt, min(3 * dt, delta))
        i.move.y = abs(delta) < 0.5 ? 1 : 0.15
        i.run = dist > 12 && p.carriedPack == nil
    }
}

/// Places in the phase a saved game can restart from (the campaign checkpoint id is the raw value).
public enum WellStage: String, CaseIterable, Sendable {
    /// First time on the floor, the crew's camp in front of her.
    case floor
    /// The hoist is rigged over the lip; the packs are still below.
    case hoist
    /// Four or more packs on the trailer; what is left is the climb out and the roll west.
    case loaded

    /// The latest stage the phase has reached, if any.
    public static func reached(by phase: WellPhase) -> WellStage? {
        if phase.intactTrailerPacks >= 4 { return .loaded }
        if phase.hoist.rigged { return .hoist }
        if phase.reachedFloor { return .floor }
        return nil
    }

    fileprivate var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// Plays the phase with the autopilot until this stage is reached and Kaia stands still on
    /// her feet: how a restart from a checkpoint puts the world back. Nil if it never gets there.
    public func fastForward(_ phase: WellPhase, terrain: (Double, Double) -> Double) -> WellPhase? {
        var p = phase
        var pilot = WellAutopilot()
        let dt = 1.0 / 30
        for _ in 0..<(3600 * 30) {
            if let at = Self.reached(by: p), at.order >= order, case .walk = p.mode {
                p.clearCaptions()
                return p
            }
            let input = pilot.input(for: p, dt: dt, terrain: terrain)
            _ = p.step(dt: dt, input: input, terrain: terrain)
            switch p.mode {
            case .finished, .failed: return nil
            default: break
            }
        }
        return nil
    }
}
