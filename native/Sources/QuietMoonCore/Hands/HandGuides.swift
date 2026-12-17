// Small glowing guides drawn by the hands while they hold a control: an
// attitude plate over the steering hand, a throttle rail by the lever hand, a
// rubber band from where a flying or driving grab began, the bar of the
// rover's steering wheel. They are plain boxes in the seat's tracking space;
// the host places them in the world with the same rig as the eyes, so they
// sit exactly where the player's real hands are.

import Foundation
import simd

/// One box of a guide, in the tracking space (metres).
public struct HandGuideShape: Sendable {
    public var center: SIMD3<Double>
    public var orientation: simd_quatd
    public var size: SIMD3<Double>
    /// Linear emissive colour.
    public var color: SIMD3<Float>

    public init(center: SIMD3<Double>, orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]),
                size: SIMD3<Double>, color: SIMD3<Float>) {
        self.center = center
        self.orientation = orientation
        self.size = size
        self.color = color
    }

    /// A thin bar from one point to another.
    public static func bar(from a: SIMD3<Double>, to b: SIMD3<Double>, thickness: Double,
                           color: SIMD3<Float>) -> HandGuideShape {
        let along = b - a
        let length = simd_length(along)
        var turn = simd_quatd(angle: 0, axis: [0, 1, 0])
        if length > 1e-6 {
            let direction = along / length
            turn = direction.y < -0.9999
                ? simd_quatd(angle: .pi, axis: [1, 0, 0])
                : simd_quatd(from: [0, 1, 0], to: direction)
        }
        return HandGuideShape(center: (a + b) / 2, orientation: turn,
                              size: [thickness, max(length, thickness), thickness], color: color)
    }
}

public enum HandGuideColor {
    // Scene-linear, before the renderer's exposure (about 2x) and tone curve: kept low so the
    // guides read as coloured lines, not as white blobs with bloom.
    public static let dim: SIMD3<Float> = [0.020, 0.055, 0.070]
    public static let line: SIMD3<Float> = [0.065, 0.20, 0.26]
    public static let bright: SIMD3<Float> = [0.30, 0.37, 0.42]
    /// Throttle, boost and full deflection.
    public static let hot: SIMD3<Float> = [0.46, 0.17, 0.03]
}

public extension HandControls {
    /// Guides for the grabs of the last `lander` call.
    func landerGuides(_ command: LanderHandCommand) -> [HandGuideShape] {
        typealias C = HandGuideColor
        let state = guideState
        var shapes: [HandGuideShape] = []
        if let grab = state.main {
            // A level cross with a plate over it that tilts the way the lander is told to
            let centre = grab.start.position + SIMD3(0, 0.09, 0)
            shapes.append(.bar(from: centre - SIMD3(0.05, 0, 0), to: centre + SIMD3(0.05, 0, 0), thickness: 0.002, color: C.dim))
            shapes.append(.bar(from: centre - SIMD3(0, 0, 0.05), to: centre + SIMD3(0, 0, 0.05), thickness: 0.002, color: C.dim))
            let full = config.tiltFullAngle
            let attitude = quaternionYXZ(x: -command.tiltY * full, y: command.yaw * 0.6, z: -command.tiltX * full)
            let pegged = max(abs(command.tiltX), abs(command.tiltY)) >= 1
            shapes.append(HandGuideShape(center: centre, orientation: attitude, size: [0.07, 0.004, 0.07],
                                         color: pegged ? C.hot : C.line))
            shapes.append(.bar(from: centre + attitude.act([0, 0.004, 0]), to: centre + attitude.act([0, 0.004, -0.05]),
                               thickness: 0.005, color: C.bright))
        }
        if let grab = state.off, let lever = state.lever {
            // A rail the height of the lever's travel, filled up to where the lever stands
            let rail = grab.start.position + SIMD3(state.offIsLeft ? 0.07 : -0.07, 0, 0)
            let travel = config.throttleTravel
            func point(_ value: Double) -> SIMD3<Double> { rail + SIMD3(0, (value - lever.base) * travel, 0) }
            shapes.append(.bar(from: point(0), to: point(1), thickness: 0.003, color: C.dim))
            if lever.now > 0.005 {
                shapes.append(.bar(from: point(0), to: point(lever.now), thickness: 0.008, color: C.hot))
            }
            shapes.append(HandGuideShape(center: point(0), size: [0.024, 0.003, 0.008], color: C.line))
            shapes.append(HandGuideShape(center: point(1), size: [0.024, 0.003, 0.008], color: C.line))
            shapes.append(HandGuideShape(center: point(lever.now), size: [0.04, 0.007, 0.014], color: C.bright))
        }
        return shapes
    }

    /// Guides for the grabs of the last `explore` call.
    func exploreGuides(_ command: ExploreHandCommand) -> [HandGuideShape] {
        typealias C = HandGuideColor
        let state = guideState
        var shapes: [HandGuideShape] = []
        if let grab = state.main {
            shapes += Self.band(from: grab.start.position, to: grab.current.position, color: command.boost ? C.hot : C.line)
        }
        if let grab = state.off {
            let start = grab.start.position
            shapes += Self.band(from: start, to: start + SIMD3(grab.travel.x, 0, 0), color: C.line)
        }
        return shapes
    }

    /// Guides for the grabs of the last `rover` call.
    func roverGuides(_ command: RoverHandCommand) -> [HandGuideShape] {
        typealias C = HandGuideColor
        let state = guideState
        var shapes: [HandGuideShape] = []
        if let left = state.left, let right = state.right {
            let a = left.current.position, b = right.current.position
            let middle = (a + b) / 2
            shapes.append(.bar(from: a, to: b, thickness: 0.004, color: abs(command.steer) >= 1 ? C.hot : C.line))
            shapes.append(HandGuideShape(center: middle, size: [0.016, 0.016, 0.016], color: C.bright))
            if let centre = state.wheelCentre {
                // How far the wheel is pushed or pulled from where it was taken
                let pushed = SIMD3(middle.x, middle.y, centre.z)
                if simd_distance(pushed, middle) > 0.004 {
                    shapes.append(.bar(from: pushed, to: middle, thickness: 0.006, color: C.hot))
                }
            }
        } else if let grab = state.left ?? state.right, let origin = state.stickOrigin {
            shapes += Self.band(from: origin, to: grab.current.position, color: C.line)
        }
        return shapes
    }

    /// A dot where a grab began and a band to where the hand is now.
    private static func band(from origin: SIMD3<Double>, to hand: SIMD3<Double>, color: SIMD3<Float>) -> [HandGuideShape] {
        var shapes = [HandGuideShape(center: origin, size: [0.014, 0.014, 0.014], color: HandGuideColor.bright)]
        if simd_distance(origin, hand) > 0.006 {
            shapes.append(.bar(from: origin, to: hand, thickness: 0.004, color: color))
        }
        return shapes
    }
}
