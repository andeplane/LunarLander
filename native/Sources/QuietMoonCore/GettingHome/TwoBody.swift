// Two-body orbital mechanics for the low road (The Long Quiet, phase 4):
// exact Kepler propagation and a single-revolution Lambert solver, both with
// universal variables (Curtis, Orbital Mechanics for Engineering Students,
// algorithms 3.4 and 5.2). Inertial Moon-centred metres and seconds, the same
// frame as OrbitFlight.

import Foundation
import simd

public enum TwoBody {
    public static let mu = OrbitConstants.mu

    public struct State: Equatable {
        public var position: SIMD3<Double>
        public var velocity: SIMD3<Double>

        public init(position: SIMD3<Double>, velocity: SIMD3<Double>) {
            self.position = position
            self.velocity = velocity
        }
    }

    // MARK: Stumpff functions

    static func stumpffC(_ z: Double) -> Double {
        if z > 1e-8 { return (1 - cos(z.squareRoot())) / z }
        if z < -1e-8 { return (cosh((-z).squareRoot()) - 1) / -z }
        return 0.5 - z / 24
    }

    static func stumpffS(_ z: Double) -> Double {
        if z > 1e-8 {
            let s = z.squareRoot()
            return (s - sin(s)) / (s * s * s)
        }
        if z < -1e-8 {
            let s = (-z).squareRoot()
            return (sinh(s) - s) / (s * s * s)
        }
        return 1.0 / 6 - z / 120
    }

    // MARK: Kepler

    /// Coast for `dt` seconds (negative runs backwards) under point-mass gravity.
    public static func propagate(_ s: State, by dt: Double) -> State {
        if dt == 0 { return s }
        let r0v = s.position, v0v = s.velocity
        let r0 = simd_length(r0v), v0 = simd_length(v0v)
        let vr0 = simd_dot(r0v, v0v) / r0
        let alpha = 2 / r0 - v0 * v0 / mu
        let sqrtMu = mu.squareRoot()
        // Newton on the universal anomaly.
        var chi = sqrtMu * abs(alpha) * dt
        if !chi.isFinite || chi == 0 { chi = sqrtMu * dt / r0 }
        for _ in 0..<60 {
            let z = alpha * chi * chi
            let c = stumpffC(z), sS = stumpffS(z)
            let f = r0 * vr0 / sqrtMu * chi * chi * c + (1 - alpha * r0) * chi * chi * chi * sS + r0 * chi - sqrtMu * dt
            let df = r0 * vr0 / sqrtMu * chi * (1 - z * sS) + (1 - alpha * r0) * chi * chi * c + r0
            let step = f / df
            chi -= step
            if abs(step) < 1e-10 * max(1, abs(chi)) { break }
        }
        let z = alpha * chi * chi
        let c = stumpffC(z), sS = stumpffS(z)
        let f = 1 - chi * chi / r0 * c
        let g = dt - chi * chi * chi * sS / sqrtMu
        let rv = f * r0v + g * v0v
        let r = simd_length(rv)
        let fDot = sqrtMu / (r * r0) * (z * sS - 1) * chi
        let gDot = 1 - chi * chi / r * c
        return State(position: rv, velocity: fDot * r0v + gDot * v0v)
    }

    // MARK: Lambert

    /// Velocities at both ends of the coast from `r1` to `r2` taking `dt` seconds,
    /// travelling the way `normal` points (right-hand rule) and less than one turn.
    /// Nil when no such conic exists.
    public static func lambert(from r1v: SIMD3<Double>, to r2v: SIMD3<Double>, time dt: Double,
                               normal: SIMD3<Double>) -> (departure: SIMD3<Double>, arrival: SIMD3<Double>)? {
        guard dt > 0 else { return nil }
        let r1 = simd_length(r1v), r2 = simd_length(r2v)
        let cosTheta = max(-1, min(1, simd_dot(r1v, r2v) / (r1 * r2)))
        var theta = acos(cosTheta)
        if simd_dot(simd_cross(r1v, r2v), normal) < 0 { theta = 2 * Double.pi - theta }
        if theta < 1e-9 || abs(theta - Double.pi) < 1e-9 { return nil }
        let a = sin(theta) * (r1 * r2 / (1 - cos(theta))).squareRoot()
        let sqrtMu = mu.squareRoot()
        func y(_ z: Double) -> Double {
            r1 + r2 + a * (z * stumpffS(z) - 1) / stumpffC(z).squareRoot()
        }
        // F rises with z across the single-revolution range; y < 0 means too little time.
        func timeError(_ z: Double) -> Double {
            let yz = y(z)
            if yz < 0 { return -.infinity }
            let c = stumpffC(z)
            return pow(yz / c, 1.5) * stumpffS(z) + a * yz.squareRoot() - sqrtMu * dt
        }
        var lo = -4 * Double.pi * Double.pi
        var hi = 4 * Double.pi * Double.pi - 1e-9
        // Widen into the hyperbolic range if even the lower bound takes too long.
        var tries = 0
        while timeError(lo) > 0 && tries < 40 { lo *= 2; tries += 1 }
        guard timeError(lo) <= 0, timeError(hi) >= 0 else { return nil }
        for _ in 0..<200 {
            let mid = 0.5 * (lo + hi)
            if timeError(mid) < 0 { lo = mid } else { hi = mid }
            if hi - lo < 1e-12 { break }
        }
        let z = 0.5 * (lo + hi)
        let yz = y(z)
        guard yz > 0 else { return nil }
        let f = 1 - yz / r1
        let g = a * (yz / mu).squareRoot()
        let gDot = 1 - yz / r2
        let v1 = (r2v - f * r1v) / g
        let v2 = (gDot * r2v - r1v) / g
        guard v1.x.isFinite, v2.x.isFinite else { return nil }
        return (v1, v2)
    }

    // MARK: Elements

    /// Osculating periapsis and apoapsis radii (apoapsis nil when unbound).
    public static func apsides(_ s: State) -> (periapsis: Double, apoapsis: Double?) {
        let r = simd_length(s.position), v2 = simd_length_squared(s.velocity)
        let energy = v2 / 2 - mu / r
        let h = simd_length(simd_cross(s.position, s.velocity))
        let e = max(0, 1 + 2 * energy * h * h / (mu * mu)).squareRoot()
        if energy >= 0 { return (h * h / mu / (1 + e), nil) }
        let a = -mu / (2 * energy)
        return (a * (1 - e), a * (1 + e))
    }

    public static func period(_ s: State) -> Double? {
        let r = simd_length(s.position), v2 = simd_length_squared(s.velocity)
        let energy = v2 / 2 - mu / r
        guard energy < 0 else { return nil }
        let a = -mu / (2 * energy)
        return 2 * Double.pi * (a * a * a / mu).squareRoot()
    }

    /// First time within `horizon` seconds at which the coast meets the terrain,
    /// or nil. Samples every `step` seconds below the highest relief, then bisects.
    /// `margin`: count passing closer than this to the ground as an impact.
    public static func impactTime(_ s: State, geology: OrbitGeology, horizon: Double, step: Double = 4,
                                  margin: Double = 0) -> Double? {
        let moonRadius = OrbitConstants.moonRadius
        func clearance(_ p: SIMD3<Double>) -> Double {
            let r = simd_length(p)
            return r - moonRadius - geology.height(p / r) - margin
        }
        if clearance(s.position) <= 0 { return 0 }
        var t = 0.0
        var last = s
        while t < horizon {
            // Low over the ground, step short enough that no ridge fits between two samples
            // (slopes under about 30°); high above every mountain, the full step.
            var h = step
            if simd_length(last.position) - moonRadius <= OrbitGeology.maxHeight + margin + 2_000 {
                let speed = max(1, simd_length(last.velocity))
                h = min(step, max(0.25, clearance(last.position) / (0.6 * speed)))
            }
            let next = min(horizon, t + h)
            let state = propagate(s, by: next)
            let r = simd_length(state.position)
            if r - moonRadius <= OrbitGeology.maxHeight + margin + 50, clearance(state.position) <= 0 {
                var lo = t, hi = next
                var loState = last
                for _ in 0..<30 {
                    let mid = 0.5 * (lo + hi)
                    let m = propagate(loState, by: mid - lo)
                    if clearance(m.position) > 0 { lo = mid; loState = m } else { hi = mid }
                }
                return hi
            }
            t = next
            last = state
        }
        return nil
    }
}
