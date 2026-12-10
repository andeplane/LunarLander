// Orbital flight: port of src/orbit/flight.ts, attitude.ts and RCS.ts.
//
// Flight in a nonrotating Moon-centred inertial frame. Distances are metres,
// velocities m/s. Body axes are X right, Y thrust/nose and Z instrument top.
// `position` is the landing-feet contact point.

import Foundation
import simd

public enum OrbitConstants {
    public static let moonRadius = 1_737_400.0
    public static let mu = 4.9048695e12
    public static let startAltitude = 18_000.0
    public static let fuelCapacity = 8_300.0
    /// Apollo LM-class bipropellant jets: 445 N each, about 284 s specific impulse.
    public static let rcsCapacity = 287.0

    static let dryMass = 6_200.0
    static let engineForce = 45_000.0
    static let exhaustSpeed = 311 * 9.80665
    static let propFlow = engineForce / exhaustSpeed
    static let tau = 2 * Double.pi
}

/// Mass and engine of the craft that `OrbitFlight` flies. The default is the
/// Apollo-class descent stage of the Orbital descent mode; the story campaign
/// flies other craft (the Plover's ascent, Heron) through the same physics.
public struct OrbitVehicle: Equatable {
    public var dryMass: Double
    public var engineForce: Double
    public var exhaustSpeed: Double
    public var fuelCapacity: Double
    public var rcsCapacity: Double

    public init(dryMass: Double, engineForce: Double, exhaustSpeed: Double,
                fuelCapacity: Double, rcsCapacity: Double) {
        self.dryMass = dryMass
        self.engineForce = engineForce
        self.exhaustSpeed = exhaustSpeed
        self.fuelCapacity = fuelCapacity
        self.rcsCapacity = rcsCapacity
    }

    public var propFlow: Double { engineForce / exhaustSpeed }

    public static let lunarModule = OrbitVehicle(
        dryMass: OrbitConstants.dryMass, engineForce: OrbitConstants.engineForce,
        exhaustSpeed: OrbitConstants.exhaustSpeed, fuelCapacity: OrbitConstants.fuelCapacity,
        rcsCapacity: OrbitConstants.rcsCapacity)

    /// Ideal velocity change left in the main tank.
    public func deltaV(fuel: Double, rcsFuel: Double) -> Double {
        exhaustSpeed * log1p(fuel / (dryMass + rcsFuel))
    }
}

public enum OrbitRCS {
    public static let quads: [(x: Double, z: Double)] = [(-1, -1), (-1, 1), (1, -1), (1, 1)]
    /// Each quad has upward, downward and two outward-facing nozzle exits (exhaust directions, body axes).
    public static let nozzles: [SIMD3<Double>] = quads.flatMap { quad -> [SIMD3<Double>] in
        [SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(quad.x, 0, 0), SIMD3(0, 0, quad.z)]
    }
    /// rad/s² from a full four-jet couple.
    public static let acceleration = 0.55

    static let flowPerJet = 445 / (284 * 9.80665)   // kg/s
    static let maxRate = 1.2        // rad/s
    static let presetSlew = 0.65    // rad/s
    /// Body rate commanded by a held key while attitude hold is on (about 23°/s).
    public static let holdRate = 0.4   // rad/s
}

public struct OrbitFlightState {
    public enum Status: String { case flying, landed, crashed, escaped }
    public var position: SIMD3<Double>
    public var velocity: SIMD3<Double>
    public var orientation: simd_quatd
    /// Angular rates in body axes, in rad/s.
    public var angularVelocity: SIMD3<Double>
    public var thrustAxis: SIMD3<Double>
    public var throttle: Double
    public var fuel: Double
    public var rcsFuel: Double
    public var rcsFiring: [Float]
    public var arrestingSpin: Bool
    public var elapsed: Double
    public var status: Status

    public init(position: SIMD3<Double>, velocity: SIMD3<Double>, orientation: simd_quatd,
                angularVelocity: SIMD3<Double> = .zero, thrustAxis: SIMD3<Double>,
                throttle: Double = 0, fuel: Double = OrbitConstants.fuelCapacity,
                rcsFuel: Double = OrbitConstants.rcsCapacity,
                rcsFiring: [Float] = [Float](repeating: 0, count: 16),
                arrestingSpin: Bool = false, elapsed: Double = 0, status: Status = .flying) {
        self.position = position
        self.velocity = velocity
        self.orientation = orientation
        self.angularVelocity = angularVelocity
        self.thrustAxis = thrustAxis
        self.throttle = throttle
        self.fuel = fuel
        self.rcsFuel = rcsFuel
        self.rcsFiring = rcsFiring
        self.arrestingSpin = arrestingSpin
        self.elapsed = elapsed
        self.status = status
    }
}

public enum OrbitAttitude { case retrograde, prograde, upright, pitch, guided, inertial }

public struct OrbitControls {
    public var attitude: OrbitAttitude = .inertial
    public var lever = 0.0, pitchDeg = 0.0
    public var pitchInput = 0.0, yawInput = 0.0, rollInput = 0.0
    /// Inertial mode only: hold attitude when no rotation key is pressed.
    public var hold = false
    /// Pitch mode only: the horizontal direction the nose tips towards. Nil uses the
    /// direction of travel, which is undefined at rest (a launch from the ground).
    public var pitchHeading: SIMD3<Double>?

    public init(attitude: OrbitAttitude = .inertial, lever: Double = 0, hold: Bool = false) {
        self.attitude = attitude
        self.lever = lever
        self.hold = hold
    }
}

public struct OrbitPath {
    public var points: [SIMD3<Double>]
    public var periapsis: SIMD3<Double>?
    public var apoapsis: SIMD3<Double>?
    public var impact: SIMD3<Double>?
    /// Osculating apsis elevations above mean lunar radius, in metres.
    public var periAltitude: Double
    public var apoAltitude: Double?

    public init(points: [SIMD3<Double>] = [], periapsis: SIMD3<Double>? = nil, apoapsis: SIMD3<Double>? = nil,
                impact: SIMD3<Double>? = nil, periAltitude: Double = 0, apoAltitude: Double? = nil) {
        self.points = points
        self.periapsis = periapsis
        self.apoapsis = apoapsis
        self.impact = impact
        self.periAltitude = periAltitude
        self.apoAltitude = apoAltitude
    }
}

public final class OrbitFlight {
    public let geology: OrbitGeology
    public let vehicle: OrbitVehicle

    public init(geology: OrbitGeology, vehicle: OrbitVehicle = .lunarModule) {
        self.geology = geology
        self.vehicle = vehicle
    }

    /// Keyboard slots 1-9, in order. Clearance is radar height above local terrain.
    public static let warpLevels: [(rate: Double, clearance: Double)] = [
        (1, 0), (2, 50), (4, 150), (8, 400), (16, 1_000), (32, 2_500), (64, 5_000), (96, 7_500), (256, 10_000),
    ]

    public static func launch(inclinationDegrees: Double = 0) -> OrbitFlightState {
        let x = OrbitConstants.moonRadius + OrbitConstants.startAltitude
        let angle = (inclinationDegrees * Double.pi) / 180
        let speed = (OrbitConstants.mu / x).squareRoot()
        let radial = SIMD3<Double>(1, 0, 0)
        let downrange = SIMD3<Double>(0, sin(angle), cos(angle))
        let normal = V3.cross(radial, downrange)
        let thrust = -downrange
        return OrbitFlightState(
            position: SIMD3(x, 0, 0),
            velocity: SIMD3(0, downrange.y * speed, downrange.z * speed),
            orientation: Quat.fromBasis(normal, thrust, radial),
            thrustAxis: thrust)
    }

    /// Elevation above the mean lunar radius, in metres.
    public static func altitude(_ p: SIMD3<Double>) -> Double {
        jsHypot(p) - OrbitConstants.moonRadius
    }

    /// Radial clearance of the landing feet above the same relief used by the surface mesh.
    public func groundClearance(_ p: SIMD3<Double>) -> Double {
        let r = jsHypot(p)
        return r - OrbitConstants.moonRadius - geology.height(SIMD3(p.x / r, p.y / r, p.z / r))
    }

    public static func velocities(_ s: OrbitFlightState) -> (radial: Double, tangent: Double) {
        let p = s.position, v = s.velocity
        let r = jsHypot(p)
        let radial = (p.x * v.x + p.y * v.y + p.z * v.z) / r
        let tangent = jsHypot(v.x - (radial * p.x) / r, v.y - (radial * p.y) / r, v.z - (radial * p.z) / r)
        return (radial, tangent)
    }

    /// Local radial / downrange basis of the instantaneous osculating plane.
    /// A vertical trajectory has no downrange, so use local east (or +Z at a pole).
    public static func groundFrame(_ s: OrbitFlightState)
        -> (radial: SIMD3<Double>, downrange: SIMD3<Double>, normal: SIMD3<Double>) {
        let radial = V3.normalize(s.position)
        var downrange = s.velocity
        downrange = V3.addScaled(downrange, radial, -V3.dot(downrange, radial))
        if V3.lengthSq(downrange) < 1e-14 {
            downrange = SIMD3(radial.z, 0, -radial.x)
            if V3.lengthSq(downrange) < 1e-14 {
                downrange = V3.addScaled(SIMD3(0, 0, 1), radial, -radial.z)
            }
        }
        downrange = V3.normalize(downrange)
        return (radial, downrange, V3.cross(radial, downrange))
    }

    public static func deltaV(fuel: Double, rcsFuel: Double = OrbitConstants.rcsCapacity) -> Double {
        OrbitConstants.exhaustSpeed * log1p(fuel / (OrbitConstants.dryMass + rcsFuel))
    }

    public static func fullThrustAcceleration(_ s: OrbitFlightState) -> Double {
        OrbitConstants.engineForce / (OrbitConstants.dryMass + s.fuel + s.rcsFuel)
    }

    /// Full-throttle acceleration of this flight's vehicle.
    public func thrustAcceleration(_ s: OrbitFlightState) -> Double {
        vehicle.engineForce / (vehicle.dryMass + s.fuel + s.rcsFuel)
    }

    /// Request opposing jet thrust until the body comes to rest.
    public static func killRotation(_ s: inout OrbitFlightState) {
        s.arrestingSpin = s.rcsFuel > 0 && V3.lengthSq(s.angularVelocity) > 1e-16
    }

    // MARK: RCS (RCS.ts)

    /// Mix a requested body rate change into physical jet couples, limited by
    /// valve duty and available impulse. Perpendicular couples have zero net force.
    static func fireRCS(_ s: inout OrbitFlightState, delta: SIMD3<Double>, dt: Double) {
        for i in 0..<s.rcsFiring.count { s.rcsFiring[i] = 0 }
        if s.rcsFuel <= 0 || V3.lengthSq(delta) < 1e-24 { return }
        let maxChange = OrbitRCS.acceleration * dt
        let verticalScale = 1 / max(maxChange, abs(delta.x) + abs(delta.z))
        let pitch = delta.x * verticalScale
        let yaw = delta.z * verticalScale
        let roll = max(-1, min(1, delta.y / maxChange))
        var dutySum = 0.0
        for i in 0..<OrbitRCS.quads.count {
            let x = OrbitRCS.quads[i].x, z = OrbitRCS.quads[i].z
            // Positive X torque pushes down on the +Z pair, positive Z pushes up on +X.
            let upForce = x * yaw - z * pitch
            s.rcsFiring[i * 4 + (upForce > 0 ? 1 : 0)] = Float(abs(upForce))
            // Horizontal nozzles exhaust outward; choose the one giving the desired Y torque.
            s.rcsFiring[i * 4 + (x * z * roll > 0 ? 3 : 2)] = Float(abs(roll))
            dutySum += abs(upForce) + abs(roll)
        }
        let demand = dutySum * OrbitRCS.flowPerJet * dt
        let used = min(s.rcsFuel, demand)
        let fraction = used / demand
        if fraction < 1 {
            for i in 0..<s.rcsFiring.count { s.rcsFiring[i] = Float(Double(s.rcsFiring[i]) * fraction) }
        }
        s.rcsFuel -= used
        s.angularVelocity.x += pitch * maxChange * fraction
        s.angularVelocity.y += roll * maxChange * fraction
        s.angularVelocity.z += yaw * maxChange * fraction
    }

    // MARK: Attitude (attitude.ts)

    private static let bodyUp = SIMD3<Double>(0, 1, 0)
    private static let bodyRight = SIMD3<Double>(1, 0, 0)

    @discardableResult
    static func updateThrustAxis(_ s: inout OrbitFlightState) -> SIMD3<Double> {
        let current = V3.rotate(bodyUp, by: s.orientation)
        s.thrustAxis = current
        return current
    }

    /// Turns the craft with its jets for one step; returns the alignment (cosine) of the thrust axis with `target`.
    static func rotateCraft(_ s: inout OrbitFlightState, controls: OrbitControls, target: SIMD3<Double>, dt: Double) -> Double {
        var oldRate = s.angularVelocity
        var requested: SIMD3<Double>
        if controls.attitude == .inertial && controls.hold {
            // Stability assist: keys command a body rate, and every axis without input
            // is driven to rest, so the craft stops at the angle where a key is released.
            // The RCS jets pay for this, so corrections draw from the RCS tank.
            s.arrestingSpin = false
            requested = SIMD3(controls.pitchInput, controls.rollInput, -controls.yawInput) * OrbitRCS.holdRate
                - s.angularVelocity
        } else if controls.attitude == .inertial {
            requested = SIMD3(controls.pitchInput, controls.rollInput, -controls.yawInput)
            if V3.lengthSq(requested) > 0 {
                s.arrestingSpin = false
                requested = requested * (OrbitRCS.acceleration * dt) + s.angularVelocity
                // clampLength(0, maxRate)
                let length = V3.length(requested)
                requested = V3.divide(requested, length == 0 ? 1 : length) * max(0, min(OrbitRCS.maxRate, length))
                requested = requested - s.angularVelocity
            } else if s.arrestingSpin {
                requested = -s.angularVelocity
            }
        } else {
            s.arrestingSpin = false
            // Aim the thrust axis by the shortest turn. Leave the current roll intact.
            let current = V3.rotate(bodyUp, by: s.orientation)
            requested = V3.cross(current, target)
            let sine = V3.length(requested)
            let angle = atan2(sine, V3.dot(current, target))
            if sine < 1e-8 {
                requested = bodyRight   // ambiguous 180-degree turn, in body axes
            } else {
                requested = V3.rotate(V3.divide(requested, sine), by: Quat.conjugate(s.orientation))
            }
            // Reserve room to brake. The proportional term damps small tracking errors.
            let speed = min(OrbitRCS.presetSlew, (OrbitRCS.acceleration * angle).squareRoot(), 2 * angle)
            requested = requested * speed - s.angularVelocity
        }
        fireRCS(&s, delta: requested, dt: dt)
        if s.arrestingSpin && V3.lengthSq(s.angularVelocity) < 1e-16 {
            s.angularVelocity = .zero
            s.arrestingSpin = false
        }
        if s.rcsFuel <= 0 { s.arrestingSpin = false }
        // Angular velocity integrates through the step, even when no jet can fire.
        oldRate = (oldRate + s.angularVelocity) * 0.5
        let rate = V3.length(oldRate)
        if rate > 0 {
            let spin = Quat.axisAngle(V3.divide(oldRate, rate), rate * dt)
            s.orientation = Quat.normalize(Quat.multiply(s.orientation, spin))
        }
        return V3.dot(updateThrustAxis(&s), target)
    }

    // MARK: Flight (flight.ts)

    private func pointEngine(_ s: inout OrbitFlightState, controls: OrbitControls, dt: Double) {
        let r = jsHypot(s.position)
        let frame = Self.groundFrame(s)
        let up = frame.radial, downrange = frame.downrange
        var target = up
        var power = controls.lever
        if controls.attitude == .guided {
            let v = Self.velocities(s)
            let radial = v.radial, tangent = v.tangent
            let maxAccel = thrustAcceleration(s)
            // Reserve altitude while arresting orbital velocity. The horizontal demand
            // points opposite the full tangent velocity, including any crossrange drift.
            let room = max(0, groundClearance(s.position) - 0.0059 * tangent * tangent)
            let sink = min(52, max(0.7, (0.65 * room).squareRoot()))
            let lift = max(0, min(maxAccel, OrbitConstants.mu / (r * r) - (tangent * tangent) / r + (-sink - radial) * 0.65))
            let lateral = -min(max(0, maxAccel * maxAccel - lift * lift).squareRoot(), tangent * 0.7)
            target = V3.addScaled(target * lift, downrange, lateral)
            power = V3.length(target) / maxAccel
        } else if controls.attitude == .pitch {
            let pitch = (controls.pitchDeg * Double.pi) / 180
            var heading = downrange
            if let wanted = controls.pitchHeading {
                let level = V3.addScaled(wanted, up, -V3.dot(wanted, up))
                if V3.lengthSq(level) > 1e-12 { heading = V3.normalize(level) }
            }
            target = V3.addScaled(target * cos(pitch), heading, sin(pitch))
        } else if controls.attitude == .prograde || controls.attitude == .retrograde {
            target = s.velocity
            if controls.attitude == .retrograde { target = -target }
        }
        if V3.lengthSq(target) < 1e-14 { target = up }
        target = V3.normalize(target)
        let alignment = Self.rotateCraft(&s, controls: controls, target: target, dt: dt)
        if controls.attitude == .guided { power *= max(0, min(1, (alignment - 0.9) / 0.09)) }
        s.throttle = s.fuel > 0 ? max(0, min(1, power)) : 0
    }

    /// Search in flight order. An entire interval is clear if its minimum radius is
    /// above all relief, or above the tallest ground reachable from its starting
    /// height under the terrain's slope bound. This also finds intervening ridges
    /// when both endpoints are clear. Sub-decimetre grazing is below mesh precision.
    private static func firstGroundCrossing(end: Double, minimumAt: Double, minimumRadius: Double,
                                            groundMetresPerUnit: Double,
                                            radiusAt: (Double) -> Double,
                                            heightAt: (Double) -> Double) -> Double? {
        let moonRadius = OrbitConstants.moonRadius
        func search(_ lo: Double, _ hi: Double, _ rLo: Double, _ rHi: Double, _ knownHeight: Double?) -> Double? {
            let rMin = minimumAt >= lo && minimumAt <= hi ? minimumRadius : min(rLo, rHi)
            if rMin > moonRadius + OrbitGeology.maxHeight { return nil }
            let ground = knownHeight ?? heightAt(lo)
            if rLo <= moonRadius + ground { return lo }
            let distance = (hi - lo) * groundMetresPerUnit
            if rMin > moonRadius + ground + distance * OrbitGeology.maxSlope { return nil }
            if distance <= 0.1 {
                if rHi > moonRadius + heightAt(hi) { return nil }
                // A near-vertical trajectory can cover the last vertical kilometre within
                // centimetres of surface arc, so refine even very short angular intervals.
                var clear = lo
                var contact = hi
                for _ in 0..<36 {
                    let mid = (clear + contact) * 0.5
                    if radiusAt(mid) > moonRadius + heightAt(mid) { clear = mid } else { contact = mid }
                }
                return contact
            }
            let mid = (lo + hi) * 0.5
            let rMid = radiusAt(mid)
            return search(lo, mid, rLo, rMid, ground) ?? search(mid, hi, rMid, rHi, nil)
        }
        return search(0, end, radiusAt(0), radiusAt(end), nil)
    }

    private func contactFraction(_ p: SIMD3<Double>, _ dx: Double, _ dy: Double, _ dz: Double) -> Double? {
        let distanceSquared = dx * dx + dy * dy + dz * dz
        let closest = distanceSquared != 0
            ? max(0, min(1, -(p.x * dx + p.y * dy + p.z * dz) / distanceSquared))
            : 0
        let radiusAt: (Double) -> Double = { t in jsHypot(p.x + t * dx, p.y + t * dy, p.z + t * dz) }
        let minimum = radiusAt(closest)
        if minimum > OrbitConstants.moonRadius + OrbitGeology.maxHeight { return nil }
        let geology = self.geology
        let heightAt: (Double) -> Double = { t in
            let x = p.x + t * dx, y = p.y + t * dy, z = p.z + t * dz
            let r = jsHypot(x, y, z)
            return geology.height(SIMD3(x / r, y / r, z / r))
        }
        let arcBound = (distanceSquared.squareRoot() * OrbitConstants.moonRadius) / minimum
        return Self.firstGroundCrossing(end: 1, minimumAt: closest, minimumRadius: minimum,
                                        groundMetresPerUnit: arcBound, radiusAt: radiusAt, heightAt: heightAt)
    }

    public func advance(_ s: inout OrbitFlightState, controls: OrbitControls, seconds: Double, requestedWarp: Double = 1) {
        let mu = OrbitConstants.mu, moonRadius = OrbitConstants.moonRadius
        var remaining = seconds
        while s.status == .flying && remaining > 1e-9 {
            // Re-evaluate warp at each physics step so a slow render frame cannot skip the approach limit.
            let warp = safeWarp(s, requested: requestedWarp)
            let dt = min(remaining * warp, 0.1)
            let previousRcsFuel = s.rcsFuel
            let previousOrientation = s.orientation
            let previousRates = s.angularVelocity
            pointEngine(&s, controls: controls, dt: dt)
            let used = min(s.fuel, s.throttle * vehicle.propFlow * dt)
            let meanMass = vehicle.dryMass + s.fuel - used / 2 + (previousRcsFuel + s.rcsFuel) / 2
            let thrust = (used * vehicle.exhaustSpeed) / (dt * meanMass)
            let g0 = -mu / pow(jsHypot(s.position), 3)
            let ax = g0 * s.position.x + thrust * s.thrustAxis.x
            let ay = g0 * s.position.y + thrust * s.thrustAxis.y
            let az = g0 * s.position.z + thrust * s.thrustAxis.z
            let dx = (s.velocity.x + 0.5 * ax * dt) * dt
            let dy = (s.velocity.y + 0.5 * ay * dt) * dt
            let dz = (s.velocity.z + 0.5 * az * dt) * dt
            let hit = contactFraction(s.position, dx, dy, dz)
            let fraction = hit ?? 1
            s.position.x += dx * fraction
            s.position.y += dy * fraction
            s.position.z += dz * fraction
            let g1 = -mu / pow(jsHypot(s.position), 3)
            s.velocity.x += 0.5 * (ax + g1 * s.position.x + thrust * s.thrustAxis.x) * dt * fraction
            s.velocity.y += 0.5 * (ay + g1 * s.position.y + thrust * s.thrustAxis.y) * dt * fraction
            s.velocity.z += 0.5 * (az + g1 * s.position.z + thrust * s.thrustAxis.z) * dt * fraction
            s.fuel = max(0, s.fuel - used * fraction)
            if s.fuel < 1e-7 {
                s.fuel = 0
                s.throttle = 0
            }
            s.elapsed += dt * fraction
            remaining -= dt / warp
            if hit != nil {
                // Stop the attitude integrator at contact too; the remaining part of the
                // last step must not tip a marginally upright touchdown past its limit.
                s.rcsFuel = previousRcsFuel + (s.rcsFuel - previousRcsFuel) * fraction
                s.orientation = Quat.slerp(previousOrientation, s.orientation, fraction)
                s.angularVelocity = SIMD3(
                    previousRates.x + (s.angularVelocity.x - previousRates.x) * fraction,
                    previousRates.y + (s.angularVelocity.y - previousRates.y) * fraction,
                    previousRates.z + (s.angularVelocity.z - previousRates.z) * fraction)
                Self.updateThrustAxis(&s)
                let v = Self.velocities(s)
                let upright = (s.thrustAxis.x * s.position.x + s.thrustAxis.y * s.position.y + s.thrustAxis.z * s.position.z)
                    / jsHypot(s.position)
                s.status = abs(v.radial) <= LanderConfig.Touchdown.goodVSpeed
                    && abs(v.tangent) <= LanderConfig.Touchdown.goodDrift
                    && upright >= cos((LanderConfig.Touchdown.goodTiltDeg * Double.pi) / 180)
                    ? .landed : .crashed
                s.throttle = 0
            } else if jsHypot(s.position) > moonRadius * 5
                && (s.velocity.x * s.velocity.x + s.velocity.y * s.velocity.y + s.velocity.z * s.velocity.z) / 2
                    >= mu / jsHypot(s.position) {
                s.status = .escaped
                s.throttle = 0
            }
            if s.status != .flying {
                for i in 0..<s.rcsFiring.count { s.rcsFiring[i] = 0 }
                s.arrestingSpin = false
            }
        }
    }

    public func safeWarp(_ s: OrbitFlightState, requested: Double) -> Double {
        if requested <= 1 { return 1 }
        let levels = Self.warpLevels
        let highest = levels[levels.count - 1]
        if Self.altitude(s.position) >= OrbitGeology.maxHeight + highest.clearance {
            return min(requested, highest.rate)
        }
        let h = groundClearance(s.position)
        var i = levels.count - 1
        while i > 0 {
            if h >= levels[i].clearance { return min(requested, levels[i].rate) }
            i -= 1
        }
        return 1
    }

    /// Sample the osculating conic (engines off), starting at the craft and ending at the
    /// first impact, one revolution, or the outgoing five-radius chart boundary.
    public func predictPath(_ s: OrbitFlightState) -> OrbitPath {
        let mu = OrbitConstants.mu, moonRadius = OrbitConstants.moonRadius, tau = OrbitConstants.tau
        let r = jsHypot(s.position)
        let frame = Self.groundFrame(s)
        let up = frame.radial, downrange = frame.downrange
        let v = Self.velocities(s)
        let radial = v.radial, tangent = v.tangent
        let momentum = r * abs(tangent)
        let p = (momentum * momentum) / mu
        // In the current radial / downrange basis, r(theta) = p / (1 + ec*cos + es*sin).
        let ec = p / r - 1
        let es = (-momentum * radial) / mu
        let ecc = jsHypot(ec, es)
        let periRadius = p / (1 + ecc)
        // Energy remains well conditioned as angular momentum tends to zero.
        let inverseAxis = 2 / r - (radial * radial + tangent * tangent) / mu
        let apoRadius: Double? = inverseAxis > 0 ? 2 / inverseAxis - periRadius : nil
        var path = OrbitPath(points: [s.position], periapsis: nil, apoapsis: nil, impact: nil,
                             periAltitude: periRadius - moonRadius,
                             apoAltitude: apoRadius.map { $0 - moonRadius })
        if s.status != .flying { return path }
        if tangent < 1e-8 {
            // With vanishing angular momentum the ellipse collapses to a line through the centre.
            let energy = (radial * radial) / 2 - mu / r
            let apex: Double? = energy < 0 ? -mu / energy : nil
            path.apoAltitude = apex.map { $0 - moonRadius }
            if radial > 0 && (apex == nil || apex! > moonRadius * 5) {
                path.points.append(up * (moonRadius * 5))
                return path
            }
            if radial > 0, let apex {
                let apoapsis = up * apex
                path.apoapsis = apoapsis
                path.points.append(apoapsis)
            }
            let impact = up * (moonRadius + geology.height(up))
            path.impact = impact
            path.points.append(impact)
            return path
        }
        let phase = atan2(es, ec)
        func positive(_ angle: Double) -> Double {
            (angle.truncatingRemainder(dividingBy: tau) + tau).truncatingRemainder(dividingBy: tau)
        }
        func point(_ theta: Double, _ radius: Double) -> SIMD3<Double> {
            let c = cos(theta), sn = sin(theta)
            return SIMD3(radius * (up.x * c + downrange.x * sn),
                         radius * (up.y * c + downrange.y * sn),
                         radius * (up.z * c + downrange.z * sn))
        }
        func crossing(_ radius: Double, descending: Bool) -> Double {
            // Solve for tan(theta/2). Subtracting near-equal angles around pi would
            // lose the short arc between the craft and terrain on a steep approach.
            let c = (p * (radius - r)) / (r * radius)
            let a = c - 2 * ec
            let b = 2 * es
            let discriminant = b * b - 4 * a * c
            if discriminant < 0 { return .infinity }
            let q = -0.5 * (b + (b >= 0 ? 1 : -1) * discriminant.squareRoot())
            var next = Double.infinity
            for t in [q / a, c / q] {
                let theta = 2 * atan(t)
                let radialSign = ec * sin(theta) - es * cos(theta)
                if (descending ? radialSign < 0 : radialSign >= 0) {
                    let candidate = positive(theta)
                    if candidate < next { next = candidate }
                }
            }
            return next
        }
        var end = tau
        if apoRadius == nil || apoRadius! > moonRadius * 5 {
            end = min(end, crossing(moonRadius * 5, descending: false))
        }
        // Stop the search at the deepest possible terrain. Beyond that point the
        // craft must already have struck, even when the mean sphere is still clear.
        if periRadius <= moonRadius + OrbitGeology.minHeight {
            end = min(end, crossing(moonRadius + OrbitGeology.minHeight, descending: true))
        }
        // Half-angle form avoids cancellation for a nearly radial trajectory (ec ≈ -1).
        let radiusAt: (Double) -> Double = { theta in
            p / (p / r - 2 * ec * pow(sin(theta / 2), 2) + es * sin(theta))
        }
        let periTheta = positive(phase)
        if periRadius <= moonRadius + OrbitGeology.maxHeight {
            let geology = self.geology
            let heightAt: (Double) -> Double = { theta in geology.height(point(theta, 1)) }
            if let hit = Self.firstGroundCrossing(end: end, minimumAt: periTheta, minimumRadius: periRadius,
                                                  groundMetresPerUnit: moonRadius, radiusAt: radiusAt, heightAt: heightAt) {
                end = hit
                path.impact = point(hit, radiusAt(hit))
            }
        }
        let segments = 240
        path.points.reserveCapacity(segments + 1)
        for i in 1...segments {
            let theta = (end * Double(i)) / Double(segments)
            let radius = radiusAt(theta)
            if i == segments, let impact = path.impact {
                path.points.append(impact)
            } else {
                path.points.append(point(theta, radius))
            }
        }
        if ecc > 1e-5 {
            if periTheta <= end { path.periapsis = point(phase, periRadius) }
            if positive(phase + Double.pi) <= end, let apoRadius, apoRadius <= moonRadius * 5 {
                path.apoapsis = point(phase + Double.pi, apoRadius)
            }
        }
        return path
    }
}
