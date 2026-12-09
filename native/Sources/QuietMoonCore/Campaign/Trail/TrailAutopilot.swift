// The Long Quiet, phase 2: a driver that plays the whole trail on its own (headless runs and
// tests). It follows the crew's line, triangulates each depot with two bearings, investigates
// every site, rests through Teo's passes, eases through the hollow ground by the Petrel, and
// follows the cable to the rim.

import Foundation
import simd

/// The autopilot's hands: the rover's controls plus the phase's presses.
public struct TrailControls: Sendable, Equatable {
    public var throttle = 0.0
    public var steer = 0.0
    public var brake = false
    public var interact = false
    public var bearing = false
    public var rest = false
    /// Put the buggy back on its wheels (stuck or rolled).
    public var recover = false
    /// Close the clue card on screen.
    public var dismiss = false
    public init() {}
}

public final class TrailAutopilot {
    /// Pure pursuit lookahead along the line, metres.
    public var lookahead = 14.0
    /// Real seconds a clue card stays open before the autopilot reads on.
    public var cardSeconds = 3.0
    private var cardOpen = 0.0
    /// Which second-bearing station is being tried, per depot, and seconds spent standing at it.
    private var stationAttempts: [TrailSiteID: Int] = [:]
    private var atStation = 0.0
    private var frameDt = 1.0 / 60
    /// Progress watchdog: real seconds without getting closer to the goal.
    private var stuckTime = 0.0
    private var lastGoalDistance = Double.infinity
    private var pressCooldown = 0.0
    private var reverseTime = 0.0

    public init() {}

    /// `forward` is the buggy's unit heading (x, z); `dt` the real frame time.
    public func controls(phase: TrailPhase, rover: TrailRover, forward: SIMD2<Double>, dt: Double) -> TrailControls {
        var c = TrailControls()
        frameDt = dt
        pressCooldown = max(0, pressCooldown - dt)
        if phase.completed || phase.failure != nil { c.brake = true; return c }
        if phase.openClue != nil {
            cardOpen += dt
            c.brake = true
            if cardOpen >= cardSeconds { c.dismiss = true; cardOpen = 0 }
            return c
        }
        cardOpen = 0
        if phase.resting || phase.speedLimit == 0 { c.brake = true; return c }
        let p = rover.ground

        // Act where the phase offers something
        if let prompt = phase.prompt, pressCooldown == 0 {
            if prompt.hasPrefix("E ") || prompt.hasPrefix("Z ") || prompt.hasPrefix("B ") {
                guard rover.stopped else { c.brake = true; return c }
                pressCooldown = 0.5
                if prompt.hasPrefix("E ") { c.interact = true }
                if prompt.hasPrefix("Z ") && wantsRest(phase) { c.rest = true }
                if prompt.hasPrefix("B ") && phase.progress.bearings.filter({ $0.target == phase.huntedDepot }).isEmpty {
                    c.bearing = true
                }
                if c.interact || c.rest || c.bearing { c.brake = true; return c }
            }
        }

        // Where to go
        guard let goal = goal(phase: phase, rover: rover) else { c.brake = true; return c }
        if goal.stop {
            if rover.stopped {
                // At a second bearing station: take it
                if let depot = phase.huntedDepot, phase.hearing == depot, phase.progress.fixes[depot] == nil, pressCooldown == 0 {
                    pressCooldown = 0.5
                    c.bearing = true
                }
                if phase.isActive("rest"), wantsRest(phase), pressCooldown == 0 {
                    pressCooldown = 0.5
                    c.rest = true
                }
            }
            c.brake = true
            return c
        }

        // Watchdog: no progress for a while means a rock or a hole; back off, then recover
        let d = simd_distance(p, goal.point)
        if d < lastGoalDistance - 0.5 { lastGoalDistance = d; stuckTime = 0 } else { stuckTime += dt }
        if reverseTime > 0 {
            reverseTime -= dt
            c.throttle = -1
            c.steer = 0.8
            return c
        }
        if stuckTime > 8 {
            stuckTime = 0
            lastGoalDistance = .infinity
            reverseTime = 2.5
            return c
        }
        if stuckTime > 6, abs(rover.speed) < 0.2 { c.recover = true }

        // Steer at the goal (RoverSupport.script's rule: left of the nose is (f.z, -f.x))
        let to = simd_normalize(goal.point - p)
        let left = SIMD2(forward.y, -forward.x)
        let ahead = simd_dot(to, forward)
        c.steer = min(max(3 * simd_dot(to, left), -1), 1)
        if ahead < 0 { c.steer = simd_dot(to, left) >= 0 ? 1 : -1 }
        let want = min(goal.speed, 3.9 * phase.speedLimit)
        let speed = rover.speed
        if speed < want - 0.15 { c.throttle = ahead < 0 ? 0.5 : 1 }
        else if speed > want + 0.3 { c.brake = true }
        return c
    }

    /// Rest whenever the phase wants the night spent, and the clock is short of the last pass.
    private func wantsRest(_ phase: TrailPhase) -> Bool {
        guard let last = HeronPasses.passes.last else { return false }
        return phase.isActive("rest") && phase.hours < last.set
    }

    private struct Goal { var point: SIMD2<Double>; var speed: Double; var stop: Bool }

    private func goal(phase: TrailPhase, rover: TrailRover) -> Goal? {
        let p = rover.ground
        let route = phase.route
        let cruise = 3.7
        func along(to target: SIMD2<Double>) -> Goal {
            // Follow the line while the target is further along it; leave it for the last stretch
            let here = route.project(p).distance
            let there = route.project(target).distance
            if simd_distance(p, target) < 70 || there <= here + lookahead {
                return Goal(point: target, speed: simd_distance(p, target) < 12 ? 1.2 : cruise, stop: false)
            }
            return Goal(point: route.point(at: here + lookahead), speed: cruise, stop: false)
        }
        func arrive(_ target: SIMD2<Double>, within r: Double, speed: Double = cruise) -> Goal {
            if simd_distance(p, target) <= r { return Goal(point: target, speed: 0, stop: true) }
            var g = along(to: target)
            g.speed = min(g.speed, speed)
            return g
        }

        if phase.isActive("strip") { return arrive(route.site(.plover).position, within: 34) }
        // The night at Depot Two
        if phase.isActive("rest"), wantsRest(phase) { return Goal(point: p, speed: 0, stop: true) }
        if let depot = phase.huntedDepot {
            let stake = route.site(depot).position
            if let fix = phase.progress.fixes[depot] {
                // Near the cross the stake itself is in sight: drive up beside it
                let target = simd_distance(p, fix) < 25 ? stake : fix
                return arrive(target, within: min(4, TrailPhase.reach[depot]! - 2), speed: 2.5)
            }
            let mine = phase.progress.bearings.filter { $0.target == depot }
            if let first = mine.first {
                // Drive square across the first line to a second station, on ground where it still hears
                let dir = TrailPinger.direction(first.degrees)
                let across = SIMD2(-dir.y, dir.x)
                var candidates: [SIMD2<Double>] = []
                for (a, b) in [(60.0, 0.0), (-60, 0), (45, 30), (-45, 30), (90, 0), (-90, 0), (40, -20), (-40, -20)] {
                    let q = first.station + across * a + dir * b
                    if TrailPinger.audible(receiver: q, stake: stake, height: phase.groundHeight) { candidates.append(q) }
                }
                if candidates.isEmpty { candidates = [first.station + across * 60] }
                let index = (stationAttempts[depot] ?? 0) % candidates.count
                let station = candidates[index]
                if simd_distance(p, station) <= 4.5, rover.stopped {
                    // A station that hears nothing, or whose line crosses too shallowly: try the next one
                    atStation += frameDt
                    if atStation > 2 { atStation = 0; stationAttempts[depot] = index + 1 }
                } else {
                    atStation = 0
                }
                return arrive(station, within: 4, speed: 3)
            }
            // Stop where the clicks are first heard (the prompt then asks for a bearing)
            if phase.hearing == depot { return Goal(point: p, speed: 0, stop: true) }
            let km = depot == .depotTwo ? TrailRoute.depotTwoKm : TrailRoute.depotOneKm
            let d = km / TrailRoute.storyLength * route.worldLength
            let plan = route.point(at: d)
            // Past the plan's mark without a click: the ground hides it, so go and look
            if route.project(p).distance > d - 15 { return arrive(stake, within: 30, speed: 3) }
            return along(to: plan)
        }
        let base = phase.base
        if phase.isActive("stakes") { return arrive(route.site(.stakes).position, within: 10) }
        if phase.isActive("petrel") {
            // Around the hollows, slowly: approach from the north-east, away from the broken ground
            let petrel = route.site(.petrel).position
            let approach = petrel + SIMD2(10, -12)
            if simd_distance(p, petrel) > 40 { return arrive(approach, within: 6, speed: 3) }
            return arrive(petrel + SIMD2(6, -8), within: 6, speed: 0.9)
        }
        if phase.isActive("shelter") { return arrive(route.site(.shelter).position, within: 10) }
        if phase.isActive("kettle") { return arrive(route.site(.kettle).position, within: 9) }
        if phase.isActive("cable") { return arrive(route.site(.cablePlate).position, within: 5) }
        if phase.isActive("well") { return arrive(base.wellRim, within: 0, speed: 3) }
        return nil
    }
}
