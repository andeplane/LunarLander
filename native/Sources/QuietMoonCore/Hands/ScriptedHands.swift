// Hands that move by a script. The visionOS simulator has no hand tracking, so
// the `-fake-hands` launch argument plays these through the real gesture code
// instead: a tap to begin, then pinch-and-hold moves for each mode. Tests use
// them too.

import Foundation
import simd

public struct ScriptedHands: Sendable {
    public static let openPinch = 0.07
    public static let closedPinch = 0.006
    /// Where the hands rest, from the head: held up a little, so the guides are inside the
    /// simulator's field of view (about 29 degrees below straight ahead).
    public static let rightRest = SIMD3<Double>(0.2, -0.24, -0.46)
    public static let leftRest = SIMD3<Double>(-0.2, -0.24, -0.46)

    private var time = 0.0
    private var flyingFor = 0.0

    public init() {}

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The hands `dt` later. `head` is the head position in the tracking space; `flying` is
    /// false while the lander waits in its briefing or sits on the ground.
    public mutating func frame(mode: GameMode, dt: Double, head: SIMD3<Double>, flying: Bool = true) -> HandsFrame {
        time += dt
        var left = HandSample(position: head + Self.leftRest, pinchDistance: Self.openPinch)
        var right = HandSample(position: head + Self.rightRest, pinchDistance: Self.openPinch)
        switch mode {
        case .lander:
            guard flying else {
                // A short pinch every 2.5 s until the descent begins
                flyingFor = 0
                let beat = time.truncatingRemainder(dividingBy: 2.5)
                if beat >= 1.0 && beat < 1.12 { right.pinchDistance = Self.closedPinch }
                break
            }
            flyingFor += dt
            if flyingFor > 1.0 {
                // Take the throttle lever and raise it to about half
                left.pinchDistance = Self.closedPinch
                left.position.y += 0.135 * Self.smoothstep(1.2, 3.0, flyingFor)
            }
            if flyingFor > 2.0 {
                // Take the stick and rock it gently
                right.pinchDistance = Self.closedPinch
                let t = max(flyingFor - 2.2, 0)
                let pitch = 14 * Double.pi / 180 * sin(0.9 * t)
                let roll = 12 * Double.pi / 180 * sin(0.6 * t)
                right.orientation = simd_quatd(angle: -pitch, axis: [1, 0, 0]) * simd_quatd(angle: -roll, axis: [0, 0, 1])
            }
        case .explore:
            if time > 1.5 {
                // Push forward and a little up
                right.pinchDistance = Self.closedPinch
                let push = Self.smoothstep(1.7, 2.5, time)
                right.position += SIMD3(0.02 * sin(0.5 * time), 0.03, -0.10) * push
            }
            let beat = time.truncatingRemainder(dividingBy: 8)
            if beat >= 5 && beat < 7 {
                // Now and then, turn to the right
                left.pinchDistance = Self.closedPinch
                left.position.x += 0.07 * Self.smoothstep(5.1, 5.6, beat)
            }
        case .rover:
            if time > 1.5 {
                // Both hands on the wheel: push it away and weave
                left.pinchDistance = Self.closedPinch
                right.pinchDistance = Self.closedPinch
                let turn = 20 * Double.pi / 180 * sin(0.5 * max(time - 2, 0))
                let push = 0.09 * Self.smoothstep(2, 3.5, time)
                let middle = head + SIMD3(0, Self.leftRest.y, Self.leftRest.z - push)
                let half = SIMD3(0.18 * cos(turn), 0.18 * sin(turn), 0)
                left.position = middle - half
                right.position = middle + half
            }
        }
        return HandsFrame(left: left, right: right)
    }
}
