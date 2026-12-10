// The low road (The Long Quiet, chapter 15): launch from the Porch in the dark
// on less propellant than a climb to orbit needs, burn it dry, coast on "an
// orbit that is not one", and be caught by Heron before the ground arrives.
//
// The player flies the Plover's pitch by hand (or the autopilot follows the
// guidance cue). Heron is flown by its pilot: after engine stop he solves a
// Lambert transfer onto the Plover's coast, burns, arrives, matches velocity,
// closes the last metres, docks and climbs the stack out. Whether that is
// possible is decided by the physics of the player's coast: how long until
// impact, and how much velocity change Heron needs.
//
// Pure logic, no rendering: hosts call `step` and draw `plover`, `heron`.

import Foundation
import simd

public struct LowRoadConfig: Equatable {
    /// Plover mass without main-tank propellant: stripped ship, pilot, the cores.
    public var ploverDryMass: Double
    /// Main-tank propellant at ignition, kg.
    public var ploverPropellant: Double
    public var ploverThrust = 9_500.0
    public var ploverExhaustSpeed = 311 * 9.80665
    /// Attitude jets only; the lines run dry at engine stop.
    public var ploverRCS = 12.0
    /// Countdown before Teo's "mark", seconds ("I'll count you down from thirty").
    public var countdown = 30.0
    /// Late ignition Teo will still accept before he goes round again.
    public var ignitionGrace = 20.0
    public var target = AscentTarget()

    // Heron, placed relative to a nominal flight so that at engine stop it is
    // "sixty kilometres behind you and a little above", near its own periapsis.
    public var heronBehind = 60_000.0
    public var heronAbove = 1_000.0
    public var heronApoapsis = 100_000.0
    public var heronMass = 9_000.0
    public var heronThrust = 25_000.0
    /// Velocity change Heron can spend on the catch (transfer + match), m/s.
    public var catchBudget = 200.0
    /// Heron plans and burns this long after engine stop.
    public var transferDelay = 45.0
    /// Heron arrives no later than this before impact (it needs room to climb out).
    public var impactMargin = 6.5 * 60.0
    /// "He also said I'd do it in forty": preferred arrival after engine stop.
    public var preferredCatch = 37 * 60.0
    /// Shortest transfer Heron will fly.
    public var shortestTransfer = 6 * 60.0
    /// Final approach from arrival to hard dock, seconds.
    public var approachTime = 150.0
    /// Latching before the climb-out burn, seconds.
    public var latchTime = 20.0
    /// Climb-out ends once the stack's periapsis is this high above the mean radius.
    public var safeClearance = 500.0

    public init(ploverDryMass: Double, ploverPropellant: Double) {
        self.ploverDryMass = ploverDryMass
        self.ploverPropellant = ploverPropellant
    }

    /// The Plover as `OrbitFlight` flies it.
    public var ploverVehicle: OrbitVehicle {
        OrbitVehicle(dryMass: ploverDryMass - ploverRCS, engineForce: ploverThrust,
                     exhaustSpeed: ploverExhaustSpeed, fuelCapacity: max(1, ploverPropellant),
                     rcsCapacity: ploverRCS)
    }

    public var engine: AscentEngine {
        AscentEngine(thrust: ploverThrust, exhaustSpeed: ploverExhaustSpeed, dryMass: ploverDryMass)
    }
}

/// Heron's plan for the catch, in mission seconds.
public struct CatchPlan: Equatable {
    public var transferTime: Double
    public var transferBurn: SIMD3<Double>
    public var arrivalTime: Double
    public var matchBurn: SIMD3<Double>
    public var dockTime: Double
    /// Plover's impact, if it has one.
    public var impactTime: Double?
    public var deltaV: Double { simd_length(transferBurn) + simd_length(matchBurn) }
}

public enum LowRoadEvent: Equatable {
    case countdown(Int)          // whole seconds to the mark, from 30 down
    case mark
    case ignition
    case flame                   // Teo sees it
    case pitchingOver
    case height(Int)             // kilometres above the mean radius, as reached
    case speed(Int)              // m/s, in hundreds, as reached
    case engineStop(speed: Double, height: Double)
    case madeOrbit
    case arc(minutes: Double?)   // time from engine stop to impact; nil = no impact
    case catchPlanned(deltaV: Double, behind: Double, minutes: Double)
    case cannotCatch(minutes: Double?)
    case transferBurn
    case heronInSight
    case approach
    case closing(metres: Int)
    case hardDock(minutes: Double)
    case climbOut
    case lowestPass(metres: Double)
    case safe
    case impact
    case crashed
    case goneRound
}

public final class LowRoad {
    public enum Phase: Equatable {
        case countdown, burning, coasting, transfer, approach, docked, climbing, home, impacted, crashed, goneRound
    }

    public let geology: OrbitGeology
    public let site: LowRoadSite
    public let config: LowRoadConfig
    public let ploverFlight: OrbitFlight
    public let guidance: AscentGuidance

    public private(set) var phase: Phase = .countdown
    /// Mission seconds since the countdown started.
    public private(set) var time = 0.0
    public private(set) var plover: OrbitFlightState
    public private(set) var heron: TwoBody.State
    /// Heron's docking-collar axis (inertial), for drawing.
    public private(set) var heronFacing: SIMD3<Double>
    /// Heron's engine is lit (transfer, match or climb-out).
    public private(set) var heronBurning = false
    public private(set) var ignitionTime: Double?
    public private(set) var cutoffTime: Double?
    public private(set) var impactTime: Double?
    public private(set) var plan: CatchPlan?
    public private(set) var dockedAt: Double?
    /// Lowest clearance over the ground after docking, metres.
    public private(set) var lowestClearance = Double.infinity
    /// Pitch from vertical the player commands, degrees.
    public var pitchCommand = 0.0
    /// The guidance cue flies the Plover (--autoplay).
    public var autopilot = false

    /// Heron's coast before the transfer burn: its orbit at the mark.
    public let heronAtMark: TwoBody.State
    public var markTime: Double { config.countdown }

    private var heronAfterTransfer: TwoBody.State?
    private var lastSolve = -1.0
    private var lastCountdown = Int.max
    private var reachedHeight = 0
    private var reachedSpeed = 0
    private var stack: TwoBody.State?
    private var lastClosing = Int.max
    private var nextSafeCheck = 0.0
    private var sightAnnounced = false
    private var arrivalOffset = SIMD3<Double>(repeating: 0)

    public init(geology: OrbitGeology, config: LowRoadConfig, site: LowRoadSite? = nil) {
        self.geology = geology
        self.config = config
        let site = site ?? LowRoadSite.porch(geology: geology)
        self.site = site
        ploverFlight = OrbitFlight(geology: geology, vehicle: config.ploverVehicle)
        guidance = AscentGuidance(engine: config.engine, target: config.target)
        plover = Self.padState(site: site, config: config)
        heronAtMark = Self.heronOrbit(site: site, config: config, guidance: AscentGuidance(engine: config.engine, target: config.target))
        heron = heronAtMark
        heronFacing = simd_normalize(heronAtMark.velocity)
        heron = TwoBody.propagate(heronAtMark, by: -config.countdown)
    }

    static func padState(site: LowRoadSite, config: LowRoadConfig) -> OrbitFlightState {
        let radius = OrbitConstants.moonRadius + site.elevation + 0.02
        return OrbitFlightState(position: site.up * radius, velocity: .zero, orientation: site.padOrientation,
                                thrustAxis: site.up, fuel: config.ploverPropellant, rcsFuel: config.ploverRCS)
    }

    /// The nominal flight (guidance from the pad on this load) fixes where Heron is:
    /// behind and above the nominal engine stop, at the periapsis of an orbit
    /// reaching up to `heronApoapsis`. Returned at the mark (nominal ignition).
    static func heronOrbit(site: LowRoadSite, config: LowRoadConfig, guidance: AscentGuidance) -> TwoBody.State {
        let nominal = nominalBurnout(site: site, config: config, guidance: guidance)
        let r = nominal.burnout.radius + config.heronAbove
        let angle = nominal.angle - config.heronBehind / nominal.burnout.radius
        let apo = OrbitConstants.moonRadius + config.heronApoapsis
        let a = (r + apo) / 2
        let speed = (TwoBody.mu * (2 / r - 1 / a)).squareRoot()
        let atStop = site.state(angle: angle, radius: r, radialSpeed: 0, horizontalSpeed: speed)
        return TwoBody.propagate(atStop, by: -nominal.duration)
    }

    /// Burnout of a guided flight lit exactly at the mark: in-plane state, downrange
    /// angle and seconds from ignition.
    public static func nominalBurnout(site: LowRoadSite, config: LowRoadConfig, guidance: AscentGuidance)
        -> (burnout: AscentPlaneState, angle: Double, duration: Double) {
        // Straight-up rise, then the linear-tangent law solved once from there.
        var r = OrbitConstants.moonRadius + site.elevation
        var vr = 0.0
        var prop = config.ploverPropellant
        let engine = config.engine
        let dt = 0.01
        var t = 0.0
        while t < config.target.rise && prop > 0 {
            let used = min(prop, engine.flow * dt)
            let accel = used * engine.exhaustSpeed / (dt * (engine.dryMass + prop - used / 2))
            vr += (accel - TwoBody.mu / (r * r)) * dt
            r += vr * dt
            prop -= used
            t += dt
        }
        let start = AscentPlaneState(radius: r, radialSpeed: vr, horizontalSpeed: 0, propellant: prop)
        guidance.solve(from: start, at: 0)
        let track = guidance.shootTrack(from: start, a: guidance.a, b: guidance.b, dt: 0.05)
        return (track.burnout, track.angle, t + track.duration)
    }

    // MARK: Readouts

    public var heightAboveMean: Double { simd_length(plover.position) - OrbitConstants.moonRadius }
    public var clearance: Double { ploverFlight.groundClearance(plover.position) }
    public var speed: Double { simd_length(plover.velocity) }

    /// The guidance cue, pitch from vertical in degrees (nil before ignition).
    public var cuePitch: Double? {
        guard let ignition = ignitionTime, phase == .burning else { return nil }
        return guidance.pitchFromVertical(at: time, sinceLiftoff: time - ignition)
    }

    /// Seconds to impact from now on the current coast, if any.
    public var timeToImpact: Double? { impactTime.map { $0 - time } }

    public var countdownRemaining: Double { max(0, markTime - time) }
    /// The engine lights at most this long before the mark.
    public static let earliestIgnition = 1.0

    // MARK: Control

    /// Light the engine. Ignored before the last second of the count (Heron is placed for a
    /// lift-off on the mark), once lit, or after Teo has gone round.
    public func ignite() {
        guard phase == .countdown, countdownRemaining <= Self.earliestIgnition else { return }
        ignitionTime = time
        phase = .burning
        lastSolve = -1
        pitchCommand = 0
    }

    /// Advance by `seconds` of real time at up to `warp` times speed. Returns what happened.
    @discardableResult
    public func step(seconds: Double, warp requestedWarp: Double = 1) -> [LowRoadEvent] {
        var events: [LowRoadEvent] = []
        var remaining = seconds
        while remaining > 1e-9 {
            let warp = allowedWarp(requestedWarp)
            let slice = min(remaining, max(0.02, 0.1 / warp))
            stepOnce(simSeconds: slice * warp, into: &events)
            remaining -= slice
            if phase == .home || phase == .impacted || phase == .crashed || phase == .goneRound { break }
        }
        return events
    }

    /// Time warp allowed now: none under power, near events, or close to the ground.
    public func allowedWarp(_ requested: Double) -> Double {
        switch phase {
        case .countdown, .burning, .approach, .docked, .climbing, .home, .impacted, .crashed, .goneRound:
            return 1
        case .coasting, .transfer:
            var limit = min(requested, 32)
            // Each event still ahead, with how long before it the warp must already be off
            let events: [(at: Double, lead: Double)] = [
                plan.map { ($0.transferTime, 0) }, plan.map { ($0.arrivalTime, 120) }, impactTime.map { ($0, 120) },
            ].compactMap { $0 }.filter { $0.at > time }
            for event in events {
                let gap = event.at - event.lead - time
                if gap < 60 { limit = 1 } else if gap < 300 { limit = min(limit, 4) }
            }
            return max(1, limit)
        }
    }

    private func stepOnce(simSeconds dt: Double, into events: inout [LowRoadEvent]) {
        switch phase {
        case .countdown:
            time += dt
            heron = heronState(at: time)
            heronFacing = simd_normalize(heron.velocity)
            let left = Int(ceil(markTime - time))
            if left < lastCountdown && left >= 0 && left <= Int(config.countdown) {
                lastCountdown = left
                events.append(left == 0 ? .mark : .countdown(left))
            }
            if time > markTime + config.ignitionGrace {
                phase = .goneRound
                events.append(.goneRound)
            }
        case .burning:
            fly(dt, into: &events)
        case .coasting, .transfer:
            coast(dt, into: &events)
        case .approach:
            approach(dt, into: &events)
        case .docked, .climbing:
            climb(dt, into: &events)
        case .home, .impacted, .crashed, .goneRound:
            break
        }
    }

    private func fly(_ dt: Double, into events: inout [LowRoadEvent]) {
        guard let ignition = ignitionTime else { return }
        if time - ignition < 1e-9 { events.append(.ignition) }
        // Replan once per simulated second after the rise.
        if time - ignition >= config.target.rise && (lastSolve < 0 || time - lastSolve >= 1) {
            let s = AscentGuidance.planeState(position: plover.position, velocity: plover.velocity, propellant: plover.fuel)
            guidance.solve(from: s, at: time)
            lastSolve = time
        }
        let cue = guidance.pitchFromVertical(at: time, sinceLiftoff: time - ignition)
        if autopilot { pitchCommand = cue }
        var controls = OrbitControls(attitude: .pitch, lever: 1)
        controls.pitchDeg = pitchCommand
        controls.pitchHeading = site.west
        let before = plover.elapsed
        ploverFlight.advance(&plover, controls: controls, seconds: dt)
        let advanced = plover.elapsed - before
        time += advanced
        heron = heronState(at: time)
        heronFacing = simd_normalize(heron.velocity)

        let t = time - ignition
        if t >= 2 && t - advanced < 2 { events.append(.flame) }
        if t >= 30 && t - advanced < 30 { events.append(.pitchingOver) }
        let km = Int((heightAboveMean / 1000).rounded(.down))
        if km > reachedHeight && km >= 1 {
            reachedHeight = km
            if [1, 5, 9, 12, 15].contains(km) { events.append(.height(km)) }
        }
        let hundreds = Int((speed / 100).rounded(.down))
        if hundreds > reachedSpeed {
            reachedSpeed = hundreds
            if hundreds >= 10 { events.append(.speed(hundreds * 100)) }
        }

        if plover.status == .crashed || plover.status == .landed {
            phase = .crashed
            events.append(.crashed)
            return
        }
        let state = TwoBody.State(position: plover.position, velocity: plover.velocity)
        let madeOrbit = TwoBody.apsides(state).periapsis - OrbitConstants.moonRadius >= config.target.orbitPeriapsis
        if plover.fuel <= 0 || madeOrbit {
            engineStop(madeOrbit: madeOrbit, into: &events)
        }
    }

    private func engineStop(madeOrbit: Bool, into events: inout [LowRoadEvent]) {
        cutoffTime = time
        plover.throttle = 0
        // The lines are dry: a slow roll picked up at engine stop, nothing to stop it with.
        plover.rcsFuel = 0
        plover.angularVelocity = SIMD3(0, 2 * Double.pi / 120, 0)
        phase = .coasting
        events.append(.engineStop(speed: speed, height: heightAboveMean))
        if madeOrbit { events.append(.madeOrbit) }
        let state = TwoBody.State(position: plover.position, velocity: plover.velocity)
        let horizon = (TwoBody.period(state) ?? 7_000) * 1.05
        impactTime = TwoBody.impactTime(state, geology: geology, horizon: horizon).map { time + $0 }
        events.append(.arc(minutes: impactTime.map { ($0 - time) / 60 }))
        plan = planCatch(from: state, at: time)
        if let plan {
            let toHeron = heron.position - plover.position
            events.append(.catchPlanned(deltaV: plan.deltaV, behind: simd_length(toHeron),
                                        minutes: (plan.dockTime - time) / 60))
        } else {
            events.append(.cannotCatch(minutes: impactTime.map { ($0 - time) / 60 }))
        }
    }

    /// Heron's catch: the cheapest arrival no later than `preferredCatch` after engine
    /// stop and `impactMargin` before impact, within the Δv budget.
    public func planCatch(from ploverState: TwoBody.State, at stop: Double) -> CatchPlan? {
        let transfer = stop + config.transferDelay
        let heronThen = heronState(at: transfer)
        let impact = impactTime
        let normal = site.north
        let latest = impact.map { $0 - config.impactMargin } ?? (stop + 3 * 3_600)
        let earliest = transfer + config.shortestTransfer
        guard latest >= earliest else { return nil }
        func candidate(_ arrival: Double) -> CatchPlan? {
            let target = TwoBody.propagate(ploverState, by: arrival - stop)
            guard let arc = TwoBody.lambert(from: heronThen.position, to: target.position + Self.standOff(target),
                                            time: arrival - transfer, normal: normal) else { return nil }
            let plan = CatchPlan(transferTime: transfer, transferBurn: arc.departure - heronThen.velocity,
                                 arrivalTime: arrival, matchBurn: target.velocity - arc.arrival,
                                 dockTime: arrival + config.approachTime, impactTime: impact)
            return plan.deltaV <= config.catchBudget ? plan : nil
        }
        let preferred = min(latest, max(earliest, stop + config.preferredCatch))
        if let plan = candidate(preferred) { return plan }
        // Too costly that early: try later arrivals (cheaper), up to the latest.
        var arrival = preferred + 30
        while arrival <= latest {
            if let plan = candidate(arrival) { return plan }
            arrival += 30
        }
        return nil
    }

    /// Heron's position and velocity at mission time `t`, following the plan.
    public func heronState(at t: Double) -> TwoBody.State {
        if let plan, let after = heronAfterTransfer, t >= plan.transferTime {
            return TwoBody.propagate(after, by: t - plan.transferTime)
        }
        return TwoBody.propagate(heronAtMark, by: t - markTime)
    }

    private func coast(_ dt: Double, into events: inout [LowRoadEvent]) {
        let before = plover.elapsed
        ploverFlight.advance(&plover, controls: OrbitControls(attitude: .inertial, lever: 0), seconds: dt)
        time += plover.elapsed - before
        if plover.status != .flying {
            phase = .impacted
            events.append(.impact)
            return
        }
        if let plan {
            if phase == .coasting && time >= plan.transferTime {
                let at = TwoBody.propagate(heronAtMark, by: plan.transferTime - markTime)
                heronAfterTransfer = TwoBody.State(position: at.position, velocity: at.velocity + plan.transferBurn)
                phase = .transfer
                events.append(.transferBurn)
            }
            heron = heronState(at: time)
            heronBurning = phase == .transfer && time - plan.transferTime < 4
            let toPlover = plover.position - heron.position
            heronFacing = phase == .transfer && time - plan.transferTime > 30
                ? simd_normalize(toPlover) : simd_normalize(heron.velocity)
            if !sightAnnounced && phase == .transfer && plan.arrivalTime - time < 8 * 60 {
                sightAnnounced = true
                events.append(.heronInSight)
            }
            if time >= plan.arrivalTime {
                // Match velocity; keep the small miss between Heron's exact coast and
                // the Plover's integrated one, and close it over the approach.
                arrivalOffset = heron.position - plover.position
                phase = .approach
                heronBurning = true
                events.append(.approach)
            }
        } else {
            heron = heronState(at: time)
            heronFacing = simd_normalize(heron.velocity)
        }
    }

    /// Height of the Plover's docking port (the top of the cabin) above the body centre, metres.
    /// The orbit renderer draws the body centre `LanderConfig.gearHeight` above the state's
    /// position along the local vertical (OrbitRenderer.bodyCentre), whatever the attitude.
    /// LanderModel scales the drawn LM to gearHeight + bodyHalfExtents.y + 0.3 from the feet,
    /// so its roof is bodyHalfExtents.y + 0.3 (1.4 m) above the body centre.
    public static let ploverPortHeight = LanderConfig.bodyHalfExtents.y + 0.3

    /// The Plover's own up axis (the cabin roof points this way).
    public var ploverUp: SIMD3<Double> { V3.rotate(SIMD3(0, 1, 0), by: plover.orientation) }

    /// Where Heron's docking collar (`heron.position`) sits relative to the Plover's
    /// state position when docked: nose to nose on top of the cabin.
    public var dockOffset: SIMD3<Double> {
        let radial = simd_normalize(plover.position)
        return radial * LanderConfig.gearHeight + ploverUp * Self.ploverPortHeight
    }

    /// Heron aims its transfer at this point beside the Plover: behind and a little above.
    static func standOff(_ s: TwoBody.State) -> SIMD3<Double> {
        let up = simd_normalize(s.position)
        return -simd_normalize(s.velocity) * 250 + up * 40
    }

    private func approach(_ dt: Double, into events: inout [LowRoadEvent]) {
        guard let plan else { return }
        let before = plover.elapsed
        ploverFlight.advance(&plover, controls: OrbitControls(attitude: .inertial, lever: 0), seconds: dt)
        time += plover.elapsed - before
        if plover.status != .flying {
            phase = .impacted
            events.append(.impact)
            return
        }
        // Close from the stand-off point: fast at first, then "stopped dead" a few metres
        // out, then the last metres to contact.
        let u = min(1, max(0, (time - plan.arrivalTime) / config.approachTime))
        let remaining = pow(1 - u, 3)
        let offset = dockOffset + (arrivalOffset - dockOffset) * remaining
        heron = TwoBody.State(position: plover.position + offset, velocity: plover.velocity)
        // Turn to face down onto the cabin roof as it closes
        let w = min(1, u * 2)
        heronFacing = simd_normalize((1 - w) * simd_normalize(-offset) - w * ploverUp)
        heronBurning = u < 0.04
        let metres = Int(simd_length(offset - dockOffset).rounded())
        if metres < lastClosing && [6, 3, 2].contains(metres) {
            lastClosing = metres
            events.append(.closing(metres: metres))
        }
        if u >= 1 {
            phase = .docked
            dockedAt = time
            heronBurning = false
            stack = TwoBody.State(position: plover.position, velocity: plover.velocity)
            events.append(.hardDock(minutes: (time - (cutoffTime ?? time)) / 60))
        }
    }

    /// Docked: latch, then Heron climbs the stack out, prograde and pitched up.
    private func climb(_ dt: Double, into events: inout [LowRoadEvent]) {
        guard var s = stack, let docked = dockedAt else { return }
        let accel = config.heronThrust / (config.heronMass + config.ploverDryMass)
        var remaining = dt
        while remaining > 1e-9 {
            let h = min(remaining, 0.05)
            let burning = phase == .climbing
            let r = simd_length(s.position)
            let up = s.position / r
            let horizontal = simd_normalize(s.velocity - simd_dot(s.velocity, up) * up)
            let sink = simd_dot(s.velocity, up)
            // Kill the sink first, then prograde with the nose a little up
            let pitchUp = sink < 0 ? min(0.9, max(0.25, -sink / 25)) : 0.1
            let thrustDir = simd_normalize(cos(pitchUp) * horizontal + sin(pitchUp) * up)
            let gravity = -TwoBody.mu / (r * r * r) * s.position
            let a = gravity + (burning ? accel * thrustDir : .zero)
            s.velocity += a * h
            s.position += s.velocity * h
            time += h
            remaining -= h
            let clear = ploverFlight.groundClearance(s.position)
            lowestClearance = min(lowestClearance, clear)
            if clear <= 0 {
                phase = .impacted
                events.append(.impact)
                break
            }
            if phase == .docked && time - docked >= config.latchTime {
                phase = .climbing
                heronBurning = true
                events.append(.climbOut)
            }
            // Safe once a whole revolution clears every mountain by the margin (checked every 4 s)
            var safe = false
            if phase == .climbing && sink >= 0 && time >= nextSafeCheck {
                nextSafeCheck = time + 4
                let horizon = TwoBody.period(s) ?? 3 * 3600
                safe = TwoBody.impactTime(s, geology: geology, horizon: horizon, step: 8, margin: config.safeClearance) == nil
            }
            if safe {
                phase = .home
                heronBurning = false
                events.append(.lowestPass(metres: lowestClearance))
                events.append(.safe)
                break
            }
        }
        stack = s
        plover.position = s.position
        plover.velocity = s.velocity
        // The roll stops with the latches: Heron holds the stack.
        plover.angularVelocity = .zero
        heron = TwoBody.State(position: s.position + dockOffset, velocity: s.velocity)
        heronFacing = -ploverUp
    }
}
