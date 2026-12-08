// A simple guidance loop that flies the lander to the pad and lands it.
// Used for unattended test runs (`--autoplay`) and as a demo; it only
// produces inputs, the flight model is the same one the player uses.

import Foundation
import simd

public struct Autopilot {
    public init() {}

    public func input(for game: LanderGame) -> LanderInput {
        var input = LanderInput()
        let body = game.body
        let agl = body.altitudeAGL
        let v = body.velocity
        let toPad = SIMD2<Double>(game.pad.x - body.position.x, game.pad.z - body.position.z)
        let distance = simd_length(toPad)

        // Horizontal: approach speed proportional to distance, capped
        let approachSpeed = min(distance * 0.06, 14)
        let desiredH = distance > 0.5 ? toPad / distance * approachSpeed : .zero
        let errH = desiredH - SIMD2<Double>(v.x, v.z)
        let h = body.heading
        let forward = SIMD2<Double>(-sin(h), -cos(h))
        let right = SIMD2<Double>(cos(h), -sin(h))
        input.tiltYAxis = clampD(simd_dot(errH, forward) * 0.35, -1, 1)
        input.tiltXAxis = clampD(simd_dot(errH, right) * 0.35, -1, 1)

        // Vertical: hold altitude until close, then descend slowing towards the ground
        let desiredVy: Double
        if distance > 40 {
            desiredVy = agl > 80 ? -4 : (agl < 50 ? 2 : 0)
        } else {
            desiredVy = -clampD(agl * 0.15, 0.7, 12)
        }
        let throttle = body.hoverThrottleNow + (desiredVy - v.y) * 0.25
        input.throttleAbsolute = clampD(throttle, 0, 1)
        return input
    }
}
