// Closed-loop ascent guidance for the Plover's climb from the Porch (The Long
// Quiet, chapter 15). Linear-tangent steering, tan(flight-path pitch) = a - b·t,
// is the fuel-optimal law for a burn into a flat target; the two constants are
// re-solved by shooting from the current state every replan so that the burn
// ends, when the tank runs dry, at the target height and with no vertical speed.
// With more propellant than the target needs, the burn stops once the coast is
// a real orbit instead.
//
// The same law drives the autopilot (--autoplay) and the flight-director cue
// that the player follows by hand.

import Foundation
import simd

public struct AscentTarget: Equatable {
    /// Burnout height above the mean radius (Jonah's sheet: sixteen kilometres).
    public var height: Double
    /// Seconds of straight-up rise before pitching over (clears the crest).
    public var rise: Double
    /// Seconds over which the cue eases from vertical onto the steering law. Any ramp costs
    /// arc: 5 s of it took 14 minutes off the coast in the simulation (the jets slew fast enough).
    public var pitchOverRamp = 0.0
    /// Fully formed orbits stop the engine once periapsis is this high (m above mean).
    public var orbitPeriapsis: Double

    public init(height: Double = 16_100, rise: Double = 6, orbitPeriapsis: Double = 13_000) {
        self.height = height
        self.rise = rise
        self.orbitPeriapsis = orbitPeriapsis
    }
}

/// In-plane state the guidance works with: radius, radial and horizontal speed.
public struct AscentPlaneState: Equatable {
    public var radius: Double
    public var radialSpeed: Double
    public var horizontalSpeed: Double
    public var propellant: Double

    public init(radius: Double, radialSpeed: Double, horizontalSpeed: Double, propellant: Double) {
        self.radius = radius
        self.radialSpeed = radialSpeed
        self.horizontalSpeed = horizontalSpeed
        self.propellant = propellant
    }
}

public struct AscentEngine: Equatable {
    public var thrust: Double
    public var exhaustSpeed: Double
    /// Mass without main-tank propellant (structure, pilot, cargo, RCS).
    public var dryMass: Double

    public init(thrust: Double, exhaustSpeed: Double, dryMass: Double) {
        self.thrust = thrust
        self.exhaustSpeed = exhaustSpeed
        self.dryMass = dryMass
    }

    public var flow: Double { thrust / exhaustSpeed }
}

public final class AscentGuidance {
    public let engine: AscentEngine
    public let target: AscentTarget
    /// Linear-tangent constants of the last good solution, in time since `solvedAt`.
    public private(set) var a = 0.55
    public private(set) var b = 0.0028
    public private(set) var solvedAt = 0.0
    public private(set) var converged = false
    /// Burnout the last solution predicts.
    public private(set) var predicted: AscentPlaneState?

    public init(engine: AscentEngine, target: AscentTarget = AscentTarget()) {
        self.engine = engine
        self.target = target
    }

    /// Integrate the burn in the plane with tan(pitch) = a - b·t until the tank is dry.
    /// Returns the burnout state (radius, radial and horizontal speed).
    public func shoot(from s: AscentPlaneState, a: Double, b: Double, dt: Double = 1) -> AscentPlaneState {
        shootTrack(from: s, a: a, b: b, dt: dt).burnout
    }

    /// As `shoot`, also returning the downrange angle travelled (radians) and the burn time.
    public func shootTrack(from s: AscentPlaneState, a: Double, b: Double, dt: Double = 1)
        -> (burnout: AscentPlaneState, angle: Double, duration: Double) {
        var x = s.radius, y = 0.0
        var vx = s.radialSpeed, vy = s.horizontalSpeed
        var prop = s.propellant
        var t = 0.0
        let flow = engine.flow
        while prop > 1e-9 {
            let h = min(dt, prop / flow)
            let r = (x * x + y * y).squareRoot()
            let ux = x / r, uy = y / r
            let pitch = max(-0.3, atan(a - b * (t + 0.5 * h)))
            let dx = ux * sin(pitch) - uy * cos(pitch)
            let dy = uy * sin(pitch) + ux * cos(pitch)
            let used = flow * h
            let accel = used * engine.exhaustSpeed / (h * (engine.dryMass + prop - used / 2))
            let g = -TwoBody.mu / (r * r * r)
            // Midpoint step.
            let mx = x + 0.5 * h * vx, my = y + 0.5 * h * vy
            let mr = (mx * mx + my * my).squareRoot()
            let mg = -TwoBody.mu / (mr * mr * mr)
            let avx = vx + 0.5 * h * (g * x + accel * dx), avy = vy + 0.5 * h * (g * y + accel * dy)
            vx += h * (mg * mx + accel * dx)
            vy += h * (mg * my + accel * dy)
            x += h * avx
            y += h * avy
            prop -= used
            t += h
        }
        let r = (x * x + y * y).squareRoot()
        let radial = (x * vx + y * vy) / r
        let horizontal = (x * vy - y * vx) / r
        return (AscentPlaneState(radius: r, radialSpeed: radial, horizontalSpeed: horizontal, propellant: 0),
                atan2(y, x), t)
    }

    /// Re-solve (a, b) from the current state by Newton shooting. Keeps the old
    /// solution if the step fails, so the cue never jumps.
    @discardableResult
    public func solve(from s: AscentPlaneState, at time: Double) -> Bool {
        let flow = engine.flow
        let goal = OrbitConstants.moonRadius + target.height
        // Shift the old law to the new time origin.
        var a0 = a - b * (time - solvedAt)
        var b0 = b
        if s.propellant / flow < 12 {
            // Too close to burnout for a stable solve: fly the last law to the end.
            return converged
        }
        var ok = false
        for _ in 0..<12 {
            let f = shoot(from: s, a: a0, b: b0)
            let e0 = f.radius - goal, e1 = f.radialSpeed
            if abs(e0) < 15 && abs(e1) < 0.2 { ok = true; predicted = f; break }
            let da = 1e-3, db = 1e-5
            let fa = shoot(from: s, a: a0 + da, b: b0)
            let fb = shoot(from: s, a: a0, b: b0 + db)
            let j00 = (fa.radius - f.radius) / da, j01 = (fb.radius - f.radius) / db
            let j10 = (fa.radialSpeed - f.radialSpeed) / da, j11 = (fb.radialSpeed - f.radialSpeed) / db
            let det = j00 * j11 - j01 * j10
            guard abs(det) > 1e-12, det.isFinite else { break }
            let stepA = -(j11 * e0 - j01 * e1) / det
            let stepB = -(-j10 * e0 + j00 * e1) / det
            a0 += max(-0.5, min(0.5, stepA))
            b0 += max(-0.003, min(0.003, stepB))
        }
        if ok {
            a = a0
            b = b0
            solvedAt = time
            converged = true
        }
        return ok
    }

    /// Commanded pitch from vertical, in degrees (0 = straight up, 90 = level).
    public func pitchFromVertical(at time: Double, sinceLiftoff: Double) -> Double {
        if sinceLiftoff < target.rise { return 0 }
        let pitch = max(-0.3, atan(a - b * (time - solvedAt)))
        let law = 90 - pitch * 180 / Double.pi
        let ramp = min(1, (sinceLiftoff - target.rise) / max(1e-6, target.pitchOverRamp))
        return law * ramp
    }

    /// The 2D state of a 3D flight, about the site's orbit normal.
    public static func planeState(position p: SIMD3<Double>, velocity v: SIMD3<Double>, propellant: Double) -> AscentPlaneState {
        let r = simd_length(p)
        let up = p / r
        let radial = simd_dot(v, up)
        let horizontal = simd_length(v - radial * up)
        return AscentPlaneState(radius: r, radialSpeed: radial, horizontalSpeed: horizontal, propellant: propellant)
    }
}
