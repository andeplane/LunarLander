// Free flight over the surface (Explore mode), input-agnostic: a port of the
// movement in src/camera/FlightController.ts as the Mac's explore camera does
// it, so a keyboard, a game controller or a headset can drive it.
//
// The velocity eases toward the wished velocity (rate 5), the boost triples
// the speed, all speed shrinks near the ground (groundSpeedFactor, keeping the
// direction), descent slows further near the ground and the flyer never goes
// below 0.5 m above it.

import Foundation
import simd

public final class FreeFlight {
    public var position: SIMD3<Double>
    public var velocity = SIMD3<Double>(repeating: 0)
    /// Heading about +Y; 0 looks down -Z, positive turns left (as the Mac's exploreYaw).
    public var yaw: Double
    /// Base speed in m/s.
    public var baseSpeed: Double

    public static let groundClearance = 0.5
    public static let boostFactor = 3.0
    public static let speedRange = 1.0...1000.0
    /// Velocity easing rate (1/s).
    public static let response = 5.0

    /// Height above the ground at the last step.
    public private(set) var altitude = 0.0

    public init(position: SIMD3<Double>, yaw: Double = 0, baseSpeed: Double = 50) {
        self.position = position
        self.yaw = yaw
        self.baseSpeed = baseSpeed
    }

    public var speed: Double { simd_length(velocity) }
    /// Horizontal heading direction.
    public var forward: SIMD3<Double> { SIMD3(-sin(yaw), 0, -cos(yaw)) }
    public var right: SIMD3<Double> { SIMD3(cos(yaw), 0, -sin(yaw)) }
    public var orientation: simd_quatd { simd_quatd(angle: yaw, axis: [0, 1, 0]) }

    /// Puts the flyer `distance` behind and `height` above `target`, facing along `heading`.
    public func place(behind target: SIMD3<Double>, heading: Double, distance: Double = 12, height: Double = 6) {
        yaw = heading
        position = target + SIMD3(sin(heading) * distance, height, cos(heading) * distance)
        velocity = .zero
    }

    /// Multiplies the base speed, kept inside `speedRange`.
    public func scaleSpeed(by factor: Double) {
        baseSpeed = min(max(baseSpeed * factor, Self.speedRange.lowerBound), Self.speedRange.upperBound)
    }

    /// Fraction of the commanded flight speed allowed at `altitude` metres above the ground,
    /// 1 - exp(-(h + 3) / 60), as groundSpeedFactor in src/camera/FlightController.ts: with a
    /// 50 m/s base about 3 m/s at the 0.5 m floor, 10 m/s at 10 m, 30 m/s at 50 m, 41 m/s at
    /// 100 m and full speed from a few hundred metres up.
    public static func groundSpeedFactor(altitude agl: Double) -> Double {
        1 - exp(-(max(agl, 0) + 3) / 60)
    }

    /// Fraction of the commanded descent speed allowed at `altitude` metres above the ground:
    /// 100% from 50 m, 50% at 5 m, 25% at 1 m, nothing at the 0.5 m floor.
    public static func descentFactor(altitude agl: Double) -> Double {
        let floor = groundClearance
        if agl <= floor { return 0 }
        if agl <= 1 { return 0.25 * (agl - floor) / (1 - floor) }
        if agl <= 5 { return 0.25 + 0.25 * (agl - 1) / 4 }
        if agl <= 50 { return 0.5 + 0.5 * (agl - 5) / 45 }
        return 1
    }

    /// Advances one frame. `move` is the wished direction in world space (its length is
    /// clamped to 1, so an analog stick gives partial speed); `ground` gives the terrain height.
    public func step(dt: Double, move: SIMD3<Double>, boost: Bool = false, ground: (Double, Double) -> Double) {
        var wish = move
        let length = simd_length(wish)
        if length > 1 { wish /= length }
        let speed = baseSpeed * (boost ? Self.boostFactor : 1)
        let here = ground(position.x, position.z)
        let ySpeed = wish.y < 0 ? Self.descentFactor(altitude: position.y - here) : 1
        // The whole wish is scaled, so flying where you look keeps its angle near the ground
        let scaled = speed * Self.groundSpeedFactor(altitude: position.y - here)
        let target = SIMD3(wish.x * scaled, wish.y * scaled * ySpeed, wish.z * scaled)
        velocity += (target - velocity) * (1 - exp(-Self.response * dt))
        position.y = max(position.y, here + Self.groundClearance)
        var next = position + velocity * dt
        let nextGround = ground(next.x, next.z)
        if next.y < nextGround + Self.groundClearance {
            next.y = nextGround + Self.groundClearance
            if velocity.y < 0 { velocity.y = 0 }
        }
        position = next
        altitude = next.y - nextGround
    }
}
