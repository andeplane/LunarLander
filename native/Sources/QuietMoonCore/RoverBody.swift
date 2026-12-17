// Apollo LRV driving dynamics (port of src/rover/RoverBody.ts).
//
// The web game drives Rapier's DynamicRayCastVehicleController, a port of
// Bullet's btRaycastVehicle. This is the same model on a hand-rolled rigid
// body: four suspension rays along the chassis down axis, spring and damper
// forces scaled by chassis mass, side friction from a damped bilateral
// constraint, engine and brake impulses along the rolling direction, and a
// friction-slip budget that makes the wheels skid. The chassis boxes collide
// with the ground through a small sequential-impulse corner solver so the
// rover can bump boulders and come to rest on its back.
//
// Local forward is -Z, up is +Y, as in the web game.

import Foundation
import simd

/// What the rover drives on. `raycast` defaults to marching the height field.
public protocol RoverGround: AnyObject {
    func height(_ x: Double, _ z: Double) -> Double
    /// First hit along `origin + t * direction` for t in 0...maxDistance: distance and unit normal.
    func raycast(origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double) -> (t: Double, normal: SIMD3<Double>)?
    /// Signed distance above the surface (negative inside) and the surface normal, for chassis contacts.
    func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>)
    /// Suspension contact of one wheel. Defaults to the centre ray (`raycast`); grounds with
    /// obstacles let the whole tyre disc ride over them (see RoverRockGround).
    func wheelcast(_ wheel: RoverWheelRay) -> (t: Double, normal: SIMD3<Double>)?
    /// Rigid contacts of the chassis and wheels with obstacles on the ground (none on bare terrain).
    func obstacleContacts(_ rover: RoverContactQuery) -> [RoverObstacleContact]
    /// Top of whatever stands at (x, z): the ground itself, or an obstacle resting on it.
    func surfaceHeight(_ x: Double, _ z: Double) -> Double
}

/// One wheel's suspension query: the hard point on the chassis and the wheel's frame.
public struct RoverWheelRay {
    /// Suspension hard point (ray origin) and the unit chassis-down axis.
    public var origin, down: SIMD3<Double>
    /// Unit rolling direction and axle of the steered wheel.
    public var forward, axle: SIMD3<Double>
    public var maxDistance, radius: Double
    public init(origin: SIMD3<Double>, down: SIMD3<Double>, forward: SIMD3<Double>, axle: SIMD3<Double>,
                maxDistance: Double, radius: Double) {
        self.origin = origin; self.down = down; self.forward = forward; self.axle = axle
        self.maxDistance = maxDistance; self.radius = radius
    }
}

/// The rover's pose for obstacle contacts: chassis transform and the four wheels where they are drawn.
public struct RoverContactQuery {
    public var position: SIMD3<Double>
    public var orientation: simd_quatd
    /// Wheel centres, unit axles and whether the suspension is at its compression stop.
    public var hubs, axles: [SIMD3<Double>]
    public var bottomed: [Bool]
    public init(position: SIMD3<Double>, orientation: simd_quatd, hubs: [SIMD3<Double>], axles: [SIMD3<Double>], bottomed: [Bool]) {
        self.position = position; self.orientation = orientation
        self.hubs = hubs; self.axles = axles; self.bottomed = bottomed
    }
}

/// A rigid contact for the chassis solver: `normal` pushes the rover, `depth` is negative inside.
public struct RoverObstacleContact {
    public var point, normal: SIMD3<Double>
    public var depth, friction: Double
    public init(point: SIMD3<Double>, normal: SIMD3<Double>, depth: Double, friction: Double) {
        self.point = point; self.normal = normal; self.depth = depth; self.friction = friction
    }
}

public extension RoverGround {
    func normal(_ x: Double, _ z: Double, baseline: Double = 0.12) -> SIMD3<Double> {
        let h = baseline / 2
        let gx = (height(x + h, z) - height(x - h, z)) / baseline
        let gz = (height(x, z + h) - height(x, z - h)) / baseline
        return simd_normalize(SIMD3(-gx, 1, -gz))
    }

    func raycast(origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double) -> (t: Double, normal: SIMD3<Double>)? {
        func above(_ t: Double) -> Double {
            let p = origin + direction * t
            return p.y - height(p.x, p.z)
        }
        var t0 = 0.0, f0 = above(0)
        if f0 <= 0 { return (0, normal(origin.x, origin.z)) }
        let steps = 6
        for s in 1...steps {
            let t1 = maxDistance * Double(s) / Double(steps)
            let f1 = above(t1)
            if f1 <= 0 {
                var lo = t0, hi = t1, flo = f0
                for _ in 0..<12 {
                    let mid = (lo + hi) / 2, fm = above(mid)
                    if (fm > 0) == (flo > 0) { lo = mid; flo = fm } else { hi = mid }
                }
                let p = origin + direction * hi
                return (hi, normal(p.x, p.z))
            }
            t0 = t1; f0 = f1
        }
        return nil
    }

    func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) {
        let n = normal(p.x, p.z, baseline: 0.3)
        return ((p.y - height(p.x, p.z)) * n.y, n)
    }

    func wheelcast(_ wheel: RoverWheelRay) -> (t: Double, normal: SIMD3<Double>)? {
        raycast(origin: wheel.origin, direction: wheel.down, maxDistance: wheel.maxDistance)
    }

    func obstacleContacts(_ rover: RoverContactQuery) -> [RoverObstacleContact] { [] }

    func surfaceHeight(_ x: Double, _ z: Double) -> Double { height(x, z) }
}

/// The streamed terrain as rover ground.
public final class TerrainRoverGround: RoverGround {
    public let sampler: TerrainHeightSampler
    public init(sampler: TerrainHeightSampler) { self.sampler = sampler }
    public func height(_ x: Double, _ z: Double) -> Double { sampler.height(x, z) }
}

public enum RoverConfig {
    public static let wheelRadius = 0.406
    public static let restLength = 0.24
    /// Apollo LRV wheelbase 2.3 m, track 1.83 m.
    public static let wheels: [SIMD3<Double>] = [[-0.915, 0, -1.15], [0.915, 0, -1.15], [-0.915, 0, 1.15], [0.915, 0, 1.15]]
    public static let gravity = 1.62
    static let stiffness = 9.0, compression = 1.55, relaxation = 1.9
    static let maxTravel = 0.19, maxSuspensionForce = 1700.0
    static let frictionSlip = 1.05, sideFrictionStiffness = 0.9
    static let angularDamping = 0.09
    static let chassisFriction = 0.65
    /// Half the width of the tyre tread (RoverModel.ts wheel profile).
    public static let treadHalfWidth = 0.052
    /// Body-local boxes: (centre, half extents, mass).
    static let boxes: [(SIMD3<Double>, SIMD3<Double>, Double)] = [
        ([0, 0, 0], [0.6, 0.12, 1.25], 365),
        ([0, 0.38, 0.93], [0.48, 0.29, 0.27], 55),
    ]
    /// Body-local boxes (centre, half extents) around what the model shows beyond the two mass
    /// boxes: the batteries, console and camera on the nose. They weigh nothing and only meet
    /// boulders, so the terrain dynamics stay those of the web's two cuboids.
    static let equipmentBoxes: [(SIMD3<Double>, SIMD3<Double>)] = [
        ([0, 0.43, -1.2], [0.58, 0.42, 0.4]),
    ]
    /// Body-local points over the faces of every box, at most 0.2 m apart, tested against boulders
    /// (a rock's flat face can meet a chassis face between its corners).
    static let obstaclePoints: [SIMD3<Double>] = {
        var out: [SIMD3<Double>] = []
        for (center, half) in boxes.map({ ($0.0, $0.1) }) + equipmentBoxes {
            let n = (0..<3).map { max(1, Int((2 * half[$0] / 0.2).rounded(.up))) }
            for i in 0...n[0] {
                for j in 0...n[1] {
                    for k in 0...n[2] where i == 0 || i == n[0] || j == 0 || j == n[1] || k == 0 || k == n[2] {
                        let unit = SIMD3(Double(i) / Double(n[0]), Double(j) / Double(n[1]), Double(k) / Double(n[2]))
                        out.append(center + half * (2 * unit - 1))
                    }
                }
            }
        }
        return out
    }()
    /// Camera seat in the cab, body-local.
    public static let driverEye = SIMD3<Double>(-0.33, 1.12, 0.08)
    public static let cabRestPitch = atan2(-1.38, 8.08)
}

public final class RoverBody {
    public let ground: RoverGround

    // State: `position` is the body origin, velocities are of the centre of mass.
    public private(set) var position = SIMD3<Double>(repeating: 0)
    public private(set) var orientation = simd_quatd(angle: 0, axis: [0, 1, 0])
    public var velocity = SIMD3<Double>(repeating: 0)
    public var angularVelocity = SIMD3<Double>(repeating: 0)
    public private(set) var previousPosition = SIMD3<Double>(repeating: 0)
    public private(set) var previousOrientation = simd_quatd(angle: 0, axis: [0, 1, 0])

    // Controls
    public var throttle = 0.0
    public var steer = 0.0
    public var brake = false

    // Telemetry and pose for the model
    public private(set) var speed = 0.0
    public private(set) var distance = 0.0
    public private(set) var grounded = 0
    public private(set) var elapsed = 0.0
    public private(set) var lengths = [Double](repeating: RoverConfig.restLength, count: 4)
    public private(set) var angles = [Double](repeating: 0, count: 4)
    public private(set) var spins = [Double](repeating: 0, count: 4)
    public private(set) var contacting = [Bool](repeating: false, count: 4)
    public private(set) var contacts = [SIMD3<Double>](repeating: .zero, count: 4)
    public private(set) var chassisContact = false

    private var steering = 0.0
    public let mass: Double
    private let centerOfMass: SIMD3<Double>   // body-local
    private let inertia: SIMD3<Double>        // principal, about the COM (boxes are axis-aligned)
    private let corners: [SIMD3<Double>]      // body-local chassis contact points

    public init(ground: RoverGround, spawn: SIMD3<Double>, yaw: Double = 0) {
        self.ground = ground
        var m = 0.0, c = SIMD3<Double>(repeating: 0)
        for (center, _, mass) in RoverConfig.boxes { m += mass; c += center * mass }
        c /= m
        var inertia = SIMD3<Double>(repeating: 0)
        var corners: [SIMD3<Double>] = []
        for (center, half, mass) in RoverConfig.boxes {
            let s = half * 2
            let d = center - c
            // Box inertia about its own centre, plus the parallel-axis term (split up for the type checker)
            let s2: SIMD3<Double> = s * s, d2: SIMD3<Double> = d * d
            let own = SIMD3<Double>(s2.y + s2.z, s2.x + s2.z, s2.x + s2.y)
            let shift = SIMD3<Double>(d2.y + d2.z, d2.x + d2.z, d2.x + d2.y)
            inertia += (mass / 12) * own + mass * shift
            for i in 0..<8 {
                let sign = SIMD3<Double>(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
                corners.append(center + half * sign)
            }
            // Mid-points of the long bottom and top edges keep the deck from sinking into crests.
            for sy in [-1.0, 1.0] { for sx in [-1.0, 1.0] { corners.append(center + half * SIMD3(sx, sy, 0)) } }
        }
        mass = m
        centerOfMass = c
        self.inertia = inertia
        self.corners = corners
        reset(spawn: spawn, yaw: yaw)
    }

    public func reset(spawn: SIMD3<Double>, yaw: Double = 0) {
        position = spawn
        orientation = simd_quatd(angle: yaw, axis: [0, 1, 0])
        previousPosition = position
        previousOrientation = orientation
        velocity = .zero
        angularVelocity = .zero
        speed = 0
        steering = 0
        angles = [Double](repeating: 0, count: 4)
        lengths = [Double](repeating: RoverConfig.restLength, count: 4)
    }

    /// A new drive starts where the rover stands: it is at rest and the trip distance is zero
    /// (the web builds a new body on every entry).
    public func beginTrip() {
        distance = 0
        velocity = .zero
        angularVelocity = .zero
        speed = 0
    }

    func setOrientationForTesting(_ q: simd_quatd) {
        orientation = q
        previousOrientation = q
    }

    public var forward: SIMD3<Double> { orientation.act([0, 0, -1]) }
    /// Compass bearing (rad): 0 = -Z (north), positive towards +X.
    public var bearing: Double { let f = forward; return atan2(f.x, -f.z) }

    public func interpolatedPosition(_ alpha: Double) -> SIMD3<Double> { previousPosition + (position - previousPosition) * alpha }
    public func interpolatedOrientation(_ alpha: Double) -> simd_quatd { simd_slerp(previousOrientation, orientation, alpha) }

    // MARK: rigid body helpers

    private var comWorld: SIMD3<Double> { position + orientation.act(centerOfMass) }

    private func applyInverseInertia(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let local = orientation.inverse.act(v)
        return orientation.act(local / inertia)
    }

    private func velocity(at point: SIMD3<Double>) -> SIMD3<Double> {
        velocity + simd_cross(angularVelocity, point - comWorld)
    }

    private func applyImpulse(_ impulse: SIMD3<Double>, at point: SIMD3<Double>) {
        velocity += impulse / mass
        angularVelocity += applyInverseInertia(simd_cross(point - comWorld, impulse))
    }

    /// 1 / effective mass of the chassis along `normal` at `point`.
    private func impulseDenominator(_ point: SIMD3<Double>, _ normal: SIMD3<Double>) -> Double {
        let rn = simd_cross(point - comWorld, normal)
        return 1 / mass + simd_dot(rn, applyInverseInertia(rn))
    }

    // MARK: step

    public func step(dt: Double) {
        previousPosition = position
        previousOrientation = orientation
        elapsed += dt

        let fwd = forward
        speed = simd_dot(fwd, velocity)
        let absSpeed = abs(speed)
        let targetSteer = steer * 0.46 / (1 + 0.16 * absSpeed)
        steering += (targetSteer - steering) * (1 - exp(-5.5 * dt))
        let opposing = throttle * speed < -0.14
        let stopping = brake || opposing
        // Torque-limited at low speed, power-limited higher up; the governor tapers near 14 km/h.
        let maxSpeed = throttle < 0 ? 1.65 : 3.9
        let motor = min(90, 186 / max(1, absSpeed)) * min(max((maxSpeed - absSpeed) / 0.45, 0), 1)
        let drive = stopping ? 0 : throttle * motor
        let brakeImpulse = stopping ? 150 * dt : (throttle == 0 ? 6 * dt : 0)

        updateVehicle(dt: dt, drive: drive, brakeImpulse: brakeImpulse)

        // Gravity, chassis contacts, integration
        velocity.y -= RoverConfig.gravity * dt
        angularVelocity *= 1 / (1 + dt * RoverConfig.angularDamping)
        solveChassisContacts(dt: dt)
        integrate(dt: dt)
        distance += simd_length(SIMD2(velocity.x, velocity.z)) * dt
    }

    private func updateVehicle(dt: Double, drive: Double, brakeImpulse: Double) {
        let up = orientation.act([0, 1, 0])
        let down = -up
        var suspensionForce = [Double](repeating: 0, count: 4)
        var normals = [SIMD3<Double>](repeating: up, count: 4)
        var axles = [SIMD3<Double>](repeating: .zero, count: 4)
        grounded = 0

        let turn = tan(steering)
        for i in 0..<4 {
            let w = RoverConfig.wheels[i]
            // Counter-steering axles with concentric inside/outside wheel paths.
            angles[i] = atan(-w.z * turn / (1.15 + w.x * turn))
            axles[i] = orientation.act(simd_quatd(angle: angles[i], axis: [0, 1, 0]).act([1, 0, 0]))

            let hard = position + orientation.act(w)
            let rayLength = RoverConfig.restLength + RoverConfig.wheelRadius
            let wheel = RoverWheelRay(origin: hard, down: down, forward: simd_cross(axles[i], down), axle: axles[i],
                                      maxDistance: rayLength, radius: RoverConfig.wheelRadius)
            guard let hit = ground.wheelcast(wheel) else {
                lengths[i] = RoverConfig.restLength
                contacting[i] = false
                continue
            }
            var length = hit.t - RoverConfig.wheelRadius
            length = min(max(length, RoverConfig.restLength - RoverConfig.maxTravel), RoverConfig.restLength + RoverConfig.maxTravel)
            lengths[i] = length
            let contact = hard + down * hit.t
            contacts[i] = contact
            contacting[i] = true
            normals[i] = hit.normal
            grounded += 1

            let denominator = simd_dot(hit.normal, down)
            var relativeVelocity = 0.0, clippedInv = 10.0
            if denominator < -0.1 {
                let inv = -1 / denominator
                relativeVelocity = simd_dot(hit.normal, velocity(at: contact)) * inv
                clippedInv = inv
            }
            var force = RoverConfig.stiffness * (RoverConfig.restLength - length) * clippedInv
            force -= (relativeVelocity < 0 ? RoverConfig.compression : RoverConfig.relaxation) * relativeVelocity
            suspensionForce[i] = min(max(force * mass, 0), RoverConfig.maxSuspensionForce)
        }

        // Suspension impulses
        for i in 0..<4 where contacting[i] {
            applyImpulse(normals[i] * suspensionForce[i] * dt, at: contacts[i])
        }

        // Friction (btRaycastVehicle::updateFriction)
        var side = [Double](repeating: 0, count: 4)
        var forwardImpulse = [Double](repeating: 0, count: 4)
        var forwardDirs = [SIMD3<Double>](repeating: .zero, count: 4)
        var skid = [Double](repeating: 1, count: 4)
        var sliding = false
        for i in 0..<4 where contacting[i] {
            let n = normals[i]
            var axle = axles[i] - n * simd_dot(axles[i], n)
            axle = simd_normalize(axle)
            axles[i] = axle
            forwardDirs[i] = simd_normalize(simd_cross(n, axle))
            // Damped bilateral constraint against the static ground
            let lateral = simd_dot(axle, velocity(at: contacts[i]))
            side[i] = -0.2 * lateral / impulseDenominator(contacts[i], axle) * RoverConfig.sideFrictionStiffness

            if drive != 0 {
                forwardImpulse[i] = drive * dt
            } else {
                let along = simd_dot(forwardDirs[i], velocity(at: contacts[i]))
                let rolling = -along / impulseDenominator(contacts[i], forwardDirs[i]) / Double(max(grounded, 1))
                forwardImpulse[i] = min(max(rolling, -brakeImpulse), brakeImpulse)
            }
            let maxImpulse = suspensionForce[i] * dt * RoverConfig.frictionSlip
            let x = forwardImpulse[i] * 0.5, y = side[i]
            let squared = x * x + y * y
            if squared > maxImpulse * maxImpulse {
                sliding = true
                skid[i] = maxImpulse / squared.squareRoot()
            }
        }
        if sliding {
            for i in 0..<4 where side[i] != 0 && skid[i] < 1 {
                forwardImpulse[i] *= skid[i]
                side[i] *= skid[i]
            }
        }
        for i in 0..<4 where contacting[i] {
            if forwardImpulse[i] != 0 { applyImpulse(forwardDirs[i] * forwardImpulse[i], at: contacts[i]) }
            if side[i] != 0 { applyImpulse(axles[i] * side[i], at: contacts[i]) }
        }

        // Wheel spin from the ground speed under each hub (positive about +X rolls backwards).
        let chassisZ = orientation.act([0, 0, 1])
        for i in 0..<4 {
            let hub = position + orientation.act(RoverConfig.wheels[i]) + down * lengths[i]
            if contacting[i] {
                var axis = chassisZ - normals[i] * simd_dot(chassisZ, normals[i])
                axis = simd_normalize(axis)
                spins[i] += simd_dot(axis, velocity(at: hub)) * dt / RoverConfig.wheelRadius
            }
        }
    }

    private struct CornerContact {
        var point: SIMD3<Double>, normal: SIMD3<Double>, depth: Double
        var t1: SIMD3<Double>, t2: SIMD3<Double>
        var kn: Double, k1: Double, k2: Double
        var jn = 0.0, j1 = 0.0, j2 = 0.0
        var bias: Double
        var friction = RoverConfig.chassisFriction
    }

    /// Where the wheels are right now, for obstacle contacts.
    private var contactQuery: RoverContactQuery {
        let down = orientation.act([0, -1, 0])
        let minLength = RoverConfig.restLength - RoverConfig.maxTravel
        return RoverContactQuery(
            position: position, orientation: orientation,
            hubs: (0..<4).map { position + orientation.act(RoverConfig.wheels[$0]) + down * lengths[$0] },
            axles: (0..<4).map { orientation.act(simd_quatd(angle: angles[$0], axis: [0, 1, 0]).act([1, 0, 0])) },
            bottomed: (0..<4).map { contacting[$0] && lengths[$0] <= minLength + 1e-9 })
    }

    private func solveChassisContacts(dt: Double) {
        var list: [CornerContact] = []
        for c in corners {
            let p = position + orientation.act(c)
            let (depth, n) = ground.penetration(p)
            guard depth < 0.02 else { continue }
            let t1 = simd_normalize(abs(n.y) < 0.9 ? simd_cross(n, [0, 1, 0]) : simd_cross(n, [1, 0, 0]))
            let t2 = simd_cross(n, t1)
            list.append(CornerContact(point: p, normal: n, depth: depth, t1: t1, t2: t2,
                                      kn: 1 / impulseDenominator(p, n), k1: 1 / impulseDenominator(p, t1),
                                      k2: 1 / impulseDenominator(p, t2),
                                      bias: depth < -0.005 ? -0.25 * (depth + 0.005) / dt : 0))
        }
        // Boulders against the chassis faces and the tyres (nothing on bare terrain)
        for c in ground.obstacleContacts(contactQuery) {
            let n = c.normal
            let t1 = simd_normalize(abs(n.y) < 0.9 ? simd_cross(n, [0, 1, 0]) : simd_cross(n, [1, 0, 0]))
            let t2 = simd_cross(n, t1)
            list.append(CornerContact(point: c.point, normal: n, depth: c.depth, t1: t1, t2: t2,
                                      kn: 1 / impulseDenominator(c.point, n), k1: 1 / impulseDenominator(c.point, t1),
                                      k2: 1 / impulseDenominator(c.point, t2),
                                      bias: c.depth < -0.005 ? -0.25 * (c.depth + 0.005) / dt : 0, friction: c.friction))
        }
        chassisContact = !list.isEmpty
        guard !list.isEmpty else { return }
        for _ in 0..<8 {
            for k in list.indices {
                var c = list[k]
                let v = velocity(at: c.point)
                let vn = simd_dot(v, c.normal)
                // Speculative: only push once the corner would reach the surface this step
                let target = c.depth > 0 ? -c.depth / dt : c.bias
                let jn = max(c.jn + (target - vn) * c.kn, 0)
                applyImpulse(c.normal * (jn - c.jn), at: c.point)
                c.jn = jn
                let limit = c.friction * c.jn
                let v2 = velocity(at: c.point)
                let j1 = min(max(c.j1 - simd_dot(v2, c.t1) * c.k1, -limit), limit)
                applyImpulse(c.t1 * (j1 - c.j1), at: c.point)
                c.j1 = j1
                let v3 = velocity(at: c.point)
                let j2 = min(max(c.j2 - simd_dot(v3, c.t2) * c.k2, -limit), limit)
                applyImpulse(c.t2 * (j2 - c.j2), at: c.point)
                c.j2 = j2
                list[k] = c
            }
        }
    }

    private func integrate(dt: Double) {
        let com = comWorld + velocity * dt
        let w = angularVelocity
        let angle = simd_length(w) * dt
        if angle > 1e-12 {
            orientation = simd_normalize(simd_quatd(angle: angle, axis: w / simd_length(w)) * orientation)
        }
        position = com - orientation.act(centerOfMass)
    }
}
