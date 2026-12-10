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
    /// Where to put it down, when not where it is: a little further on toward the goal, past
    /// whatever held it (the autopilot only; a player's R recovers in place).
    public var recoverAt: SIMD2<Double>?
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
    private var stuckEpisodes = 0
    private var anchorDistance = Double.infinity
    private var lastGoalPoint = SIMD2<Double>(.infinity, .infinity)
    private var overturnedTime = 0.0
    /// The second-bearing station being driven to (this frame's goal), and the last one tried per depot.
    private var currentStation: Int?
    private var triedStation: [TrailSiteID: Int] = [:]
    private var stationCache: [TrailSiteID: [SIMD2<Double>]] = [:]
    /// Depots whose fix the buggy has reached: from there it heads for the stake itself.
    private var closingIn: Set<TrailSiteID> = []
    /// Times the autopilot asked for the buggy to be put back on its wheels.
    public private(set) var recoveries = 0
    /// What the autopilot is doing, for logs.
    public private(set) var debug = ""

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

        // Act where the phase offers something the autopilot wants (a bearing prompt it has
        // already answered must not hold the buggy: it has to drive on to a second station)
        if let prompt = phase.prompt, pressCooldown == 0 {
            var press = TrailControls()
            if prompt.hasPrefix("E ") { press.interact = true }
            if prompt.hasPrefix("Z ") && wantsRest(phase) { press.rest = true }
            if prompt.hasPrefix("B "), let depot = phase.huntedDepot,
               phase.progress.bearings.allSatisfy({ $0.target != depot }) {
                press.bearing = true
            }
            if press.interact || press.rest || press.bearing {
                c.brake = true
                guard rover.stopped else { debug = "braking for \(prompt)"; return c }
                pressCooldown = 0.5
                c.interact = press.interact
                c.rest = press.rest
                c.bearing = press.bearing
                debug = "press \(prompt)"
                return c
            }
        }

        // Where to go
        guard let goal = goal(phase: phase, rover: rover) else { c.brake = true; debug = "no goal"; return c }
        debug = goal.label.isEmpty ? "to \(phase.objectives.first { $0.state == .active }?.id ?? "-")" : goal.label
        if goal.stop {
            if rover.stopped {
                // At a second bearing station: take it, once per station
                if let depot = phase.huntedDepot, phase.hearing == depot, phase.progress.fixes[depot] == nil, pressCooldown == 0,
                   let station = currentStation, triedStation[depot] != station {
                    pressCooldown = 0.5
                    triedStation[depot] = station
                    c.bearing = true
                }
                if phase.isActive("rest"), wantsRest(phase), pressCooldown == 0 {
                    pressCooldown = 0.5
                    c.rest = true
                }
            }
            c.brake = true
            stuckTime = 0
            lastGoalDistance = .infinity
            return c
        }

        // Overturned: put it back on its wheels once it has settled
        if rover.overturned {
            overturnedTime += dt
            if overturnedTime > 2 {
                overturnedTime = -3   // give the reset time to land before looking again
                recoveries += 1
                c.recover = true
                debug = "recover (overturned)"
            }
            return c
        }
        overturnedTime = min(overturnedTime + dt, 0)

        // Watchdog: no progress for a while means a rock or a hole. Back off and turn first; only
        // when that fails twice in a row put the buggy back on its wheels (it costs story time).
        // Episodes only reset after real progress (10 m closer) or on a new goal.
        let d = goal.remaining
        if simd_distance(goal.point, lastGoalPoint) > 20 {
            anchorDistance = .infinity
            lastGoalDistance = .infinity
            stuckEpisodes = 0
        }
        lastGoalPoint = goal.point
        if d < lastGoalDistance - 0.5 { lastGoalDistance = d; stuckTime = 0 } else { stuckTime += dt }
        if d < anchorDistance - 10 { anchorDistance = d; stuckEpisodes = 0 }
        if reverseTime > 0 {
            reverseTime -= dt
            c.throttle = -1
            c.steer = 0.8
            return c
        }
        if stuckTime > 8 {
            stuckTime = 0
            lastGoalDistance = .infinity
            stuckEpisodes += 1
            if stuckEpisodes >= 3 {
                // Backing off has not got it out (it rocks in a hollow, or sits on a rock): lift
                // it out a little way on toward the goal
                stuckEpisodes = 0
                anchorDistance = .infinity
                recoveries += 1
                c.recover = true
                let ahead = simd_distance(p, goal.point)
                if ahead > 12 { c.recoverAt = p + simd_normalize(goal.point - p) * min(25, ahead - 6) }
                debug = "recover"
                return c
            }
            reverseTime = 2.5
            debug = "reverse"
            return c
        }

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

    /// Places for the second bearing, best first: in earshot of the stake, at least 40 m from the
    /// first station, and seen from the stake 40 to 70 degrees away from it, so the two lines cross
    /// well over the 20 degrees a fix needs. The autopilot knows where the stake is; a player
    /// learns it by driving across the line.
    public static func secondStations(first: TrailBearing, stake: SIMD2<Double>,
                                      height: (Double, Double) -> Double) -> [SIMD2<Double>] {
        let out = first.station - stake
        guard simd_length(out) > 1 else { return [] }
        let back = simd_normalize(out)
        let reach = simd_length(out)
        var result: [SIMD2<Double>] = []
        for degrees in [40.0, -40, 55, -55, 70, -70] {
            let a = degrees * .pi / 180
            let dir = SIMD2(back.x * cos(a) - back.y * sin(a), back.x * sin(a) + back.y * cos(a))
            for r in [reach * 0.8, reach * 0.6, reach * 0.95, reach * 0.4] where r >= 30 {
                let q = stake + dir * r
                if simd_distance(q, first.station) >= TrailPinger.minimumBaseline + 5,
                   TrailPinger.audible(receiver: q, stake: stake, height: height) {
                    result.append(q)
                    break
                }
            }
        }
        // Nearest to the first station first: the shortest drive
        return result.sorted { simd_distance($0, first.station) < simd_distance($1, first.station) }
    }

    /// Rest whenever the phase wants the night spent, and the clock is short of the last pass.
    private func wantsRest(_ phase: TrailPhase) -> Bool {
        guard let last = HeronPasses.passes.last else { return false }
        return phase.isActive("rest") && phase.hours < last.set
    }

    fileprivate struct Goal {
        var point: SIMD2<Double>
        var speed: Double
        var stop: Bool
        var label = ""
        /// How far there is still to go (along the line while following it), for the stuck
        /// watchdog: the steering point itself runs ahead of the buggy at the same distance.
        var remaining = 0.0
    }

    private func goal(phase: TrailPhase, rover: TrailRover) -> Goal? {
        let p = rover.ground
        currentStation = nil
        let route = phase.route
        let cruise = 3.7
        func along(to target: SIMD2<Double>) -> Goal {
            // Follow the line while the target is further along it; leave it for the last stretch
            let here = route.project(p).distance
            let there = route.project(target).distance
            let direct = simd_distance(p, target)
            if direct < 70 || there <= here + lookahead {
                return Goal(point: target, speed: direct < 12 ? 1.2 : cruise, stop: false, remaining: direct)
            }
            return Goal(point: route.point(at: here + lookahead), speed: cruise, stop: false, remaining: there - here + 70)
        }
        func arrive(_ target: SIMD2<Double>, within r: Double, speed: Double = cruise) -> Goal {
            if simd_distance(p, target) <= r { return Goal(point: target, speed: 0, stop: true) }
            var g = along(to: target)
            g.speed = min(g.speed, speed)
            return g
        }

        if phase.isActive("strip") { return arrive(route.site(.plover).position, within: 34).named("to the Plover") }
        // The night at Depot Two
        if phase.isActive("rest"), wantsRest(phase) { return Goal(point: p, speed: 0, stop: true, label: "rest") }
        if let depot = phase.huntedDepot {
            let stake = route.site(depot).position
            if let fix = phase.progress.fixes[depot] {
                // Near the cross the stake itself is in sight: drive up beside it
                // (and stays on it: a fix 30 m out must not have the buggy swing between the two)
                if simd_distance(p, fix) < 25 { closingIn.insert(depot) }
                let target = closingIn.contains(depot) ? stake : fix
                return arrive(target, within: min(4, TrailPhase.reach[depot]! - 2), speed: 2.5).named("to the fix")
            }
            let mine = phase.progress.bearings.filter { $0.target == depot }
            if let first = mine.first {
                // A second station where the stake is still heard and the lines will cross steeply
                var candidates = stationCache[depot] ?? Self.secondStations(first: first, stake: stake, height: phase.groundHeight)
                stationCache[depot] = candidates
                if candidates.isEmpty {
                    let dir = TrailPinger.direction(first.degrees)
                    candidates = [first.station + SIMD2(-dir.y, dir.x) * 80]
                }
                let index = (stationAttempts[depot] ?? 0) % candidates.count
                let station = candidates[index]
                if simd_distance(p, station) <= 4.5, rover.stopped {
                    // A station that hears nothing, or whose line crosses too shallowly: try the next one
                    atStation += frameDt
                    if atStation > 2 { atStation = 0; stationAttempts[depot] = index + 1 }
                } else {
                    atStation = 0
                }
                currentStation = stationAttempts[depot] ?? 0
                return arrive(station, within: 4, speed: 3).named("to station \(index) of \(candidates.count)")
            }
            // Stop where the clicks are first heard (the prompt then asks for a bearing)
            if phase.hearing == depot { return Goal(point: p, speed: 0, stop: true, label: "stop for the first bearing") }
            let km = depot == .depotTwo ? TrailRoute.depotTwoKm : TrailRoute.depotOneKm
            let d = km / TrailRoute.storyLength * route.worldLength
            let plan = route.point(at: d)
            // Past the plan's mark without a click: the ground hides it, so go and look
            if route.project(p).distance > d - 15 {
                return arrive(stake, within: TrailPhase.reach[depot]! - 2, speed: 3).named("looking for the stake")
            }
            return along(to: plan).named("along the line")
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

private extension TrailAutopilot.Goal {
    func named(_ label: String) -> Self { var g = self; g.label = label; return g }
}
