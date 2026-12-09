// Kaia on foot: a first-person walker in lunar gravity. Walking is about
// 1.3 m/s; holding Shift gives the Apollo bunny-hop lope, Space jumps. The
// ground is a height closure, so any host (Mac, Vision) and any phase can use
// it over the procedural terrain or its own geometry.

import Foundation
import simd

public struct OnFootInput: Sendable {
    /// -1...1: forward/back and right/left.
    public var forward = 0.0
    public var strafe = 0.0
    public var lope = false
    public var jump = false
    public init(forward: Double = 0, strafe: Double = 0, lope: Bool = false, jump: Bool = false) {
        self.forward = forward
        self.strafe = strafe
        self.lope = lope
        self.jump = jump
    }
}

public struct OnFootWalker: Sendable {
    public static let gravity = 1.62
    public static let eyeHeight = 1.55
    public static let walkSpeed = 1.3
    public static let lopeSpeed = 2.6
    public static let jumpSpeed = 1.6
    /// How fast the feet reach the wanted speed on the ground (1/s); far less in the air.
    public static let groundGrip = 4.0
    public static let airGrip = 0.25
    /// Steeper ground than this (rise over run) cannot be walked up.
    public static let maxClimb = 0.75

    /// Feet position (on or above the ground).
    public var position: SIMD3<Double>
    /// Heading in radians (forward = (-sin yaw, 0, -cos yaw), the Explore convention) and head pitch.
    public var yaw: Double
    public var pitch = 0.0
    public var velocity = SIMD3<Double>(repeating: 0)
    public private(set) var grounded = true
    /// Distance walked on the ground, metres (step counts, footprints).
    public private(set) var distance = 0.0
    /// Gait phase for a slight head bob (radians, advances with distance).
    public private(set) var gait = 0.0

    public init(position: SIMD3<Double>, yaw: Double) {
        self.position = position
        self.yaw = yaw
    }

    public var forwardVector: SIMD3<Double> { SIMD3(-sin(yaw), 0, -cos(yaw)) }
    public var rightVector: SIMD3<Double> { SIMD3(cos(yaw), 0, -sin(yaw)) }

    /// The camera: eye height plus a small bob while walking.
    public var eye: SIMD3<Double> {
        let speed = simd_length(SIMD2(velocity.x, velocity.z))
        let bob = grounded ? sin(gait * 2) * 0.03 * min(1, speed / Self.walkSpeed) : 0
        return position + SIMD3(0, Self.eyeHeight + bob, 0)
    }

    public var horizontalSpeed: Double { simd_length(SIMD2(velocity.x, velocity.z)) }

    public mutating func look(dYaw: Double, dPitch: Double) {
        yaw += dYaw
        pitch = min(max(pitch + dPitch, -1.4), 1.4)
    }

    public mutating func step(input: OnFootInput, dt: Double, groundHeight: (Double, Double) -> Double,
                              blocked: ((Double, Double) -> Bool)? = nil) {
        guard dt > 0 else { return }
        var move = forwardVector * max(-1, min(1, input.forward)) + rightVector * max(-1, min(1, input.strafe))
        if simd_length(move) > 1 { move = simd_normalize(move) }
        let speed = input.lope ? Self.lopeSpeed : Self.walkSpeed
        let want = move * speed
        let grip = grounded ? Self.groundGrip : Self.airGrip
        let k = 1 - exp(-grip * dt)
        velocity.x += (want.x - velocity.x) * k
        velocity.z += (want.z - velocity.z) * k
        if grounded && input.jump {
            velocity.y = Self.jumpSpeed
            grounded = false
        }
        // The lope is a run of low hops: keep leaving the ground while moving fast
        if grounded && input.lope && simd_length(move) > 0.1 && horizontalSpeed > Self.walkSpeed * 1.2 {
            velocity.y = 0.55
            grounded = false
        }
        velocity.y -= Self.gravity * dt

        let here = groundHeight(position.x, position.z)
        var next = position + velocity * dt
        let ahead = groundHeight(next.x, next.z)
        let run = simd_length(SIMD2(next.x - position.x, next.z - position.z))
        let tooSteep = run > 1e-6 && (ahead - here) / run > Self.maxClimb && ahead > position.y + 0.05
        if tooSteep || (blocked?(next.x, next.z) ?? false) {
            next.x = position.x
            next.z = position.z
            velocity.x = 0
            velocity.z = 0
        }
        let ground = groundHeight(next.x, next.z)
        if next.y <= ground {
            next.y = ground
            if velocity.y < 0 { velocity.y = 0 }
            grounded = true
        } else if grounded && next.y - ground < 0.12 && velocity.y <= 0 {
            // Walking down a slope: stay on the ground instead of skipping off every bump
            next.y = ground
            velocity.y = 0
        } else {
            grounded = false
        }
        let walked = simd_length(SIMD2(next.x - position.x, next.z - position.z))
        if grounded {
            distance += walked
            gait += walked / 0.8 * .pi
        }
        position = next
    }
}
