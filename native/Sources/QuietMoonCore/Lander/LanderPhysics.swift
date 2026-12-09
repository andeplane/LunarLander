// Lander rigid body (replaces Rapier for this one body; ADR-0002).
//
// Compound body: hull box + fuel-tank box (mass drains with fuel) + four
// leg-foot spheres, colliding with the analytic terrain height field.
// Semi-implicit Euler at a fixed 60 Hz step with a sequential-impulse
// contact solver (normal + two friction directions), matching Rapier's
// material settings: friction and restitution averaged with the ground's
// defaults (friction 0.5, restitution 0).

import Foundation
import simd

public struct LanderStepSample: Sendable {
    public var legContactCount = 0
    public var bodyContact = false
    /// Velocity going INTO the step that produced the contacts (positive down).
    public var impactVerticalSpeed = 0.0
    public var impactDriftSpeed = 0.0
    public var tiltDeg = 0.0
    public var speed = 0.0
    public var dt = 0.0
}

private struct Collider {
    enum Shape { case box(SIMD3<Double>), sphere(Double) }
    var shape: Shape
    var offset: SIMD3<Double>   // body-local center
    var mass: Double
    var friction: Double        // already combined with ground
    var restitution: Double
    var isLeg: Bool
}

private struct Contact {
    var point: SIMD3<Double>
    var normal: SIMD3<Double>
    var depth: Double
    var friction: Double
    var restitution: Double
    var r = SIMD3<Double>(repeating: 0)
    var t1 = SIMD3<Double>(repeating: 0)
    var t2 = SIMD3<Double>(repeating: 0)
    var kn = 0.0, kt1 = 0.0, kt2 = 0.0
    var jn = 0.0, jt1 = 0.0, jt2 = 0.0
    var targetVn = 0.0
}

public final class LanderPhysics {
    public let sampler: TerrainHeightSampler

    // State. `position` is the body origin (hull center); velocities are of the COM.
    public private(set) var position = SIMD3<Double>(repeating: 0)
    public private(set) var orientation = simd_quatd(angle: 0, axis: [0, 1, 0])
    public private(set) var velocity = SIMD3<Double>(repeating: 0)
    public private(set) var angularVelocity = SIMD3<Double>(repeating: 0)

    // Previous step state for render interpolation.
    public private(set) var previousPosition = SIMD3<Double>(repeating: 0)
    public private(set) var previousOrientation = simd_quatd(angle: 0, axis: [0, 1, 0])

    public var attitude = AttitudeController()
    public private(set) var engine = EngineModel(fuelCapacityKg: LanderConfig.fuelMass)
    public private(set) var frozen = true
    public private(set) var lastEffectiveThrottle = 0.0
    public private(set) var lastSample = LanderStepSample()

    private var colliders: [Collider] = []
    private var tankIndex = 1
    private var pendingLaunchVelocity = SIMD3<Double>(repeating: 0)
    private var prevStepVel = SIMD3<Double>(repeating: 0)
    private var legTouching = [Bool](repeating: false, count: 4)
    private var hullTouching = false

    // Mass properties (recomputed when fuel changes).
    public private(set) var mass = 0.0
    private var comLocal = SIMD3<Double>(repeating: 0)
    private var inertiaLocal = simd_double3x3(1)
    private var invInertiaLocal = simd_double3x3(1)

    public init(sampler: TerrainHeightSampler) {
        self.sampler = sampler
    }

    public static let feetAngles: [Double] = [Double.pi / 4, 3 * Double.pi / 4, 5 * Double.pi / 4, 7 * Double.pi / 4]

    public static func footOffset(_ i: Int) -> SIMD3<Double> {
        let a = feetAngles[i]
        return [cos(a) * LanderConfig.legRadialOffset, -LanderConfig.gearHeight + LanderConfig.legFootRadius,
                sin(a) * LanderConfig.legRadialOffset]
    }

    /// `fuelKg`: propellant aboard when less than a full tank (campaign flights).
    public func spawn(position: SIMD3<Double>, yawHeading: Double, velocity: SIMD3<Double>, fuelCapacityKg: Double,
                      fuelKg: Double? = nil) {
        let aboard = min(max(fuelKg ?? fuelCapacityKg, 0), fuelCapacityKg)
        let legMass = 50.0
        colliders = [
            Collider(shape: .box(LanderConfig.bodyHalfExtents), offset: .zero, mass: LanderConfig.dryMass - 4 * legMass,
                     friction: (0.8 + 0.5) / 2, restitution: 0, isLeg: false),
            Collider(shape: .box([0.8, 0.6, 0.8]), offset: [0, -0.3, 0], mass: max(aboard, 0.001),
                     friction: 0.5, restitution: 0, isLeg: false),
        ]
        tankIndex = 1
        for i in 0..<4 {
            colliders.append(Collider(shape: .sphere(LanderConfig.legFootRadius), offset: Self.footOffset(i),
                                      mass: legMass, friction: (1.0 + 0.5) / 2, restitution: 0.05 / 2, isLeg: true))
        }
        recomputeMassProperties()
        self.position = position
        orientation = simd_quatd(angle: yawHeading, axis: [0, 1, 0])
        self.velocity = .zero
        angularVelocity = .zero
        previousPosition = position
        previousOrientation = orientation
        attitude.reset(yawHeading: yawHeading)
        engine = EngineModel(fuelCapacityKg: fuelCapacityKg, fuelKg: aboard)
        frozen = true
        lastEffectiveThrottle = 0
        pendingLaunchVelocity = velocity
        prevStepVel = .zero
        lastSample = LanderStepSample()
    }

    public func launch() {
        guard frozen else { return }
        velocity = pendingLaunchVelocity
        frozen = false
    }

    private func recomputeMassProperties() {
        var m = 0.0
        var c = SIMD3<Double>(repeating: 0)
        for col in colliders { m += col.mass; c += col.offset * col.mass }
        c /= m
        var I = simd_double3x3(0)
        for col in colliders {
            var local: simd_double3x3
            switch col.shape {
            case .box(let h):
                let k = col.mass / 3
                local = simd_double3x3(diagonal: [k * (h.y * h.y + h.z * h.z), k * (h.x * h.x + h.z * h.z), k * (h.x * h.x + h.y * h.y)])
            case .sphere(let r):
                local = simd_double3x3(diagonal: SIMD3(repeating: 0.4 * col.mass * r * r))
            }
            let d = col.offset - c
            let dd = simd_dot(d, d)
            let parallel = simd_double3x3(diagonal: SIMD3(repeating: dd)) - simd_double3x3(rows: [d * d.x, d * d.y, d * d.z])
            I += local + parallel * col.mass
        }
        mass = m
        comLocal = c
        inertiaLocal = I
        invInertiaLocal = I.inverse
    }

    // MARK: Queries

    public var up: SIMD3<Double> { orientation.act([0, 1, 0]) }
    public var cosTilt: Double { clampD(up.y, -1, 1) }
    public var tiltDeg: Double { acos(cosTilt) * 180 / .pi }
    public var heading: Double { eulerYXZ(orientation).y }
    public var legContactCount: Int { legTouching.filter { $0 }.count }

    /// Radar altitude above terrain minus gear height.
    public var altitudeAGL: Double {
        position.y - sampler.height(position.x, position.z) - LanderConfig.gearHeight
    }

    public var hoverThrottleNow: Double { hoverThrottle(massKg: mass, cosTilt: max(up.y, 0)) }

    public func interpolated(alpha: Double) -> (SIMD3<Double>, simd_quatd) {
        let p = previousPosition + (position - previousPosition) * alpha
        return (p, simd_slerp(previousOrientation, orientation, alpha))
    }

    // MARK: Step

    /// One fixed physics step. Returns the grading sample (contacts from the previous step).
    @discardableResult
    public func step(dt: Double, command: AttitudeCommand, engineInput: EngineInput, toggleHoverHold: Bool) -> LanderStepSample {
        previousPosition = position
        previousOrientation = orientation
        if frozen { return lastSample }

        // Grading sample from the contacts of the previous step (LanderBody.beforePhysicsStep)
        var sample = LanderStepSample()
        sample.legContactCount = legContactCount
        sample.bodyContact = hullTouching
        sample.impactVerticalSpeed = -prevStepVel.y
        sample.impactDriftSpeed = (prevStepVel.x * prevStepVel.x + prevStepVel.z * prevStepVel.z).squareRoot()
        sample.tiltDeg = tiltDeg
        sample.speed = simd_length(velocity)
        sample.dt = dt
        lastSample = sample
        prevStepVel = velocity

        if toggleHoverHold { engine.toggleHoverHold() }
        let result = engine.step(dt: dt, input: engineInput, massKg: mass, cosTilt: max(cosTilt, 0), verticalSpeed: velocity.y)
        lastEffectiveThrottle = result.effectiveThrottle
        if result.burnedKg > 0 {
            colliders[tankIndex].mass = max(engine.fuelKg, 0.001)
            recomputeMassProperties()
        }
        // Main engine along local up
        velocity += up * (result.thrustN * dt / mass)
        // Attitude assist: torque = I·alpha, so Δω = alpha·dt
        let alpha = attitude.update(dt: dt, cmd: command, current: orientation, angularVelocity: angularVelocity)
        angularVelocity += alpha * dt

        // Gravity
        velocity.y -= LanderConfig.gravity * dt

        solveContacts(dt: dt)
        integrate(dt: dt)
        updateTouching()
        return sample
    }

    private var invInertiaWorld: simd_double3x3 {
        let R = simd_double3x3(orientation)
        return R * invInertiaLocal * R.transpose
    }

    private var comWorld: SIMD3<Double> { position + orientation.act(comLocal) }

    private func integrate(dt: Double) {
        let com = comWorld + velocity * dt
        let w = angularVelocity
        let wLen = simd_length(w)
        if wLen > 1e-12 {
            orientation = simd_normalize(simd_quatd(angle: wLen * dt, axis: w / wLen) * orientation)
        }
        position = com - orientation.act(comLocal)
    }

    /// Probe points for a collider: (world point, radius) pairs.
    private func probes(_ col: Collider) -> [(SIMD3<Double>, Double)] {
        switch col.shape {
        case .sphere(let r):
            return [(position + orientation.act(col.offset), r)]
        case .box(let h):
            var pts: [SIMD3<Double>] = []
            for sx in [-1.0, 1.0] { for sy in [-1.0, 1.0] { for sz in [-1.0, 1.0] { pts.append([sx * h.x, sy * h.y, sz * h.z]) } } }
            pts.append([0, -h.y, 0])
            pts.append([h.x, -h.y, 0]); pts.append([-h.x, -h.y, 0])
            pts.append([0, -h.y, h.z]); pts.append([0, -h.y, -h.z])
            return pts.map { (position + orientation.act(col.offset + $0), 0) }
        }
    }

    private func gatherContacts(margin: Double) -> [(Int, Contact)] {
        var out: [(Int, Contact)] = []
        // Cheap reject: far above the ground
        let ground = sampler.height(position.x, position.z)
        if position.y - ground > 12 { return out }
        for (ci, col) in colliders.enumerated() where ci != tankIndex {
            for (p, radius) in probes(col) {
                let h = sampler.height(p.x, p.z)
                let n = sampler.normal(p.x, p.z)
                let separation = (p.y - h) * n.y - radius
                if separation < margin {
                    let point = p - n * radius
                    out.append((ci, Contact(point: point, normal: n, depth: -separation,
                                            friction: col.friction, restitution: col.restitution)))
                }
            }
        }
        return out
    }

    private func solveContacts(dt: Double) {
        var contacts = gatherContacts(margin: 0.02).map { $0.1 }
        if contacts.isEmpty { return }
        let invMass = 1 / mass
        let invI = invInertiaWorld
        let com = comWorld
        for i in contacts.indices {
            var c = contacts[i]
            c.r = c.point - com
            let n = c.normal
            c.t1 = simd_normalize(abs(n.x) < 0.9 ? simd_cross(n, [1, 0, 0]) : simd_cross(n, [0, 0, 1]))
            c.t2 = simd_cross(n, c.t1)
            func k(_ d: SIMD3<Double>) -> Double {
                let rc = simd_cross(c.r, d)
                return invMass + simd_dot(simd_cross(invI * rc, c.r), d)
            }
            c.kn = 1 / k(n); c.kt1 = 1 / k(c.t1); c.kt2 = 1 / k(c.t2)
            let vn = simd_dot(velocity + simd_cross(angularVelocity, c.r), n)
            c.targetVn = (vn < -1 && c.depth >= 0) ? -c.restitution * vn : 0
            contacts[i] = c
        }
        let beta = 0.2, slop = 0.005
        for _ in 0..<12 {
            for i in contacts.indices {
                var c = contacts[i]
                func apply(_ impulse: SIMD3<Double>) {
                    velocity += impulse * invMass
                    angularVelocity += invI * simd_cross(c.r, impulse)
                }
                // Normal
                let vrel = velocity + simd_cross(angularVelocity, c.r)
                let vn = simd_dot(vrel, c.normal)
                // Speculative contact: while still separated, allow closing the gap this step
                // (otherwise the body hovers at the gather margin and feet never register).
                let target = c.depth < 0 ? c.depth / dt : max(c.targetVn, beta / dt * max(c.depth - slop, 0))
                var dj = c.kn * (target - vn)
                let old = c.jn
                c.jn = max(old + dj, 0)
                dj = c.jn - old
                apply(c.normal * dj)
                // Friction
                let maxF = c.friction * c.jn
                for axis in 0..<2 {
                    let t = axis == 0 ? c.t1 : c.t2
                    let kt = axis == 0 ? c.kt1 : c.kt2
                    let vt = simd_dot(velocity + simd_cross(angularVelocity, c.r), t)
                    var djt = -vt * kt
                    if axis == 0 {
                        let o = c.jt1; c.jt1 = clampD(o + djt, -maxF, maxF); djt = c.jt1 - o
                    } else {
                        let o = c.jt2; c.jt2 = clampD(o + djt, -maxF, maxF); djt = c.jt2 - o
                    }
                    apply(t * djt)
                }
                contacts[i] = c
            }
        }
    }

    private func updateTouching() {
        legTouching = [false, false, false, false]
        hullTouching = false
        for (ci, _) in gatherContacts(margin: 0.01) {
            if colliders[ci].isLeg { legTouching[ci - 2] = true } else { hullTouching = true }
        }
    }
}
