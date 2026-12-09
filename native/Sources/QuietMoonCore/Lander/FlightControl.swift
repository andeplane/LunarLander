// Port of src/lander/attitudeControl.ts and engineModel.ts.

import Foundation
import simd

public struct AttitudeCommand: Sendable {
    public var tiltX = 0.0   // + = roll right (D)
    public var tiltY = 0.0   // + = pitch forward (W)
    public var yaw = 0.0     // + = yaw left (Q)
    public init(tiltX: Double = 0, tiltY: Double = 0, yaw: Double = 0) {
        self.tiltX = tiltX; self.tiltY = tiltY; self.yaw = yaw
    }
}

@inline(__always) func clampD(_ v: Double, _ lo: Double, _ hi: Double) -> Double { v < lo ? lo : (v > hi ? hi : v) }

public func moveToward(_ current: Double, _ target: Double, _ maxDelta: Double) -> Double {
    let delta = target - current
    if abs(delta) <= maxDelta { return target }
    return current + (delta > 0 ? maxDelta : -maxDelta)
}

/// Quaternion for three.js Euler(x, y, z, 'YXZ').
public func quaternionYXZ(x: Double, y: Double, z: Double) -> simd_quatd {
    simd_quatd(angle: y, axis: [0, 1, 0]) * simd_quatd(angle: x, axis: [1, 0, 0]) * simd_quatd(angle: z, axis: [0, 0, 1])
}

/// three.js Euler.setFromQuaternion(q, 'YXZ') → (x, y, z).
public func eulerYXZ(_ q: simd_quatd) -> SIMD3<Double> {
    let m = simd_double3x3(q) // columns
    let m11 = m[0][0], m12 = m[1][0], m13 = m[2][0]
    let m21 = m[0][1], m22 = m[1][1], m23 = m[2][1]
    let m31 = m[0][2], m33 = m[2][2]
    let x = asin(-clampD(m23, -1, 1))
    if abs(m23) < 0.9999999 {
        return [x, atan2(m13, m33), atan2(m21, m22)]
    }
    return [x, atan2(-m31, m11), 0]
}

/// Angle-mode attitude controller: PD on the error to a commanded attitude.
public struct AttitudeController: Sendable {
    public private(set) var commandedPitch = 0.0
    public private(set) var commandedRoll = 0.0
    public private(set) var yawHeading = 0.0

    public init() {}

    public mutating func reset(yawHeading: Double) {
        self.yawHeading = yawHeading
        commandedPitch = 0
        commandedRoll = 0
    }

    /// Returns the commanded angular acceleration (world frame, rad/s²).
    public mutating func update(dt: Double, cmd: AttitudeCommand, current: simd_quatd,
                                angularVelocity: SIMD3<Double>) -> SIMD3<Double> {
        yawHeading += clampD(cmd.yaw, -1, 1) * LanderConfig.yawRate * dt
        let targetPitch = clampD(cmd.tiltY, -1, 1) * LanderConfig.maxTiltRad
        let targetRoll = clampD(cmd.tiltX, -1, 1) * LanderConfig.maxTiltRad
        let maxDelta = LanderConfig.tiltSlewRate * dt
        commandedPitch = moveToward(commandedPitch, targetPitch, maxDelta)
        commandedRoll = moveToward(commandedRoll, targetRoll, maxDelta)

        let target = quaternionYXZ(x: -commandedPitch, y: yawHeading, z: -commandedRoll)
        var err = target * current.inverse
        if err.real < 0 { err = simd_quatd(real: -err.real, imag: -err.imag) }
        let v = err.imag
        let sinHalf = (v * v).sum().squareRoot()
        var axis = SIMD3<Double>(repeating: 0)
        if sinHalf > 1e-8 {
            let angle = 2 * atan2(sinHalf, err.real)
            axis = v * (angle / sinHalf)
        }
        let wn = LanderConfig.attitudeOmega, zeta = LanderConfig.attitudeZeta
        return axis * (wn * wn) - angularVelocity * (2 * zeta * wn)
    }
}

public struct EngineInput: Sendable {
    public var throttleHeld = 0.0
    public var throttleAbsolute: Double? = nil
    public var fullThrust = false
    public var cut = false
    public init(throttleHeld: Double = 0, throttleAbsolute: Double? = nil, fullThrust: Bool = false, cut: Bool = false) {
        self.throttleHeld = throttleHeld; self.throttleAbsolute = throttleAbsolute
        self.fullThrust = fullThrust; self.cut = cut
    }
}

public struct EngineStepResult: Sendable {
    public var thrustN: Double
    public var burnedKg: Double
    public var effectiveThrottle: Double
}

public func hoverThrottle(massKg: Double, cosTilt: Double) -> Double {
    let needed = (massKg * LanderConfig.gravity) / (LanderConfig.maxThrust * max(cosTilt, 0.2))
    return min(max(needed, 0), 1)
}

public func hoverHoldThrottle(massKg: Double, cosTilt: Double, verticalSpeed: Double) -> Double {
    let base = hoverThrottle(massKg: massKg, cosTilt: cosTilt)
    return min(max(base - verticalSpeed * 0.25, 0), 1)
}

public struct EngineModel: Sendable {
    public private(set) var lever = 0.0
    public private(set) var fuelKg: Double
    public let capacityKg: Double
    public private(set) var hoverHold = false
    public private(set) var hoverHoldUsed = false

    public init(fuelCapacityKg: Double, fuelKg: Double? = nil) {
        capacityKg = fuelCapacityKg
        self.fuelKg = min(max(fuelKg ?? fuelCapacityKg, 0), fuelCapacityKg)
    }

    public var fuelFraction: Double { capacityKg > 0 ? fuelKg / capacityKg : 0 }

    public mutating func toggleHoverHold() {
        hoverHold.toggle()
        if hoverHold { hoverHoldUsed = true }
    }

    public mutating func step(dt: Double, input: EngineInput, massKg: Double, cosTilt: Double,
                              verticalSpeed: Double) -> EngineStepResult {
        if input.cut {
            lever = 0
            hoverHold = false
        } else if let abs = input.throttleAbsolute {
            lever = min(max(abs, 0), 1)
            hoverHold = false
        } else if input.throttleHeld != 0 {
            lever = min(max(lever + input.throttleHeld * LanderConfig.throttleSlewRate * dt, 0), 1)
            hoverHold = false
        }
        let effective: Double
        if input.fullThrust { effective = 1 }
        else if hoverHold { effective = hoverHoldThrottle(massKg: massKg, cosTilt: cosTilt, verticalSpeed: verticalSpeed) }
        else { effective = lever }
        if fuelKg <= 0 { return EngineStepResult(thrustN: 0, burnedKg: 0, effectiveThrottle: effective) }
        let burn = min(effective * LanderConfig.maxBurnRate * dt, fuelKg)
        fuelKg -= burn
        return EngineStepResult(thrustN: effective * LanderConfig.maxThrust, burnedKg: burn, effectiveThrottle: effective)
    }
}
