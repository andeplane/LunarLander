// Eye adaptation that follows where the camera looks. Line port of
// src/rendering/viewAdaptation.ts; keep the constants in step.
//
// The base exposure follows the sun's height (exposureForSun). On top of that the eye stops
// down when the Sun (strongly) or the Earth (mildly) is in view, and the star field washes out
// whenever the eye is light adapted: in daylight with sunlit ground in view, and most of all
// with the Sun in view. Only a dark-adapted eye (night side, looking away from a bright Earth)
// sees the full star field.

import Foundation
import simd

public struct ViewAdaptation {
    /// What the camera sees this frame. Directions are unit vectors, local up is +y.
    public struct View {
        public var forward: SIMD3<Double>
        /// Vertical field of view, radians.
        public var fovY: Double
        /// Viewport width / height.
        public var aspect: Double
        public var sunDirection: SIMD3<Double>
        /// 0 when the Sun is below the horizon, 1 when it is fully up.
        public var sunHorizonFade: Double
        public var earthDirection: SIMD3<Double>
        public init(forward: SIMD3<Double>, fovY: Double, aspect: Double, sunDirection: SIMD3<Double>,
                    sunHorizonFade: Double, earthDirection: SIMD3<Double>) {
            self.forward = forward; self.fovY = fovY; self.aspect = aspect
            self.sunDirection = sunDirection; self.sunHorizonFade = sunHorizonFade; self.earthDirection = earthDirection
        }
    }

    /// The light levels the eye adapts to, each 0...1.
    public struct Levels: Equatable {
        /// The Sun in view: 1 when it sits in the middle of the picture.
        public var sun: Double
        /// The Earth in view, weighted by how much of its disc is lit.
        public var earth: Double
        /// Sunlit ground around the observer, more of it when looking down.
        public var ground: Double
        public init(sun: Double, earth: Double, ground: Double) { self.sun = sun; self.earth = earth; self.ground = ground }
    }

    public struct Output: Equatable {
        /// Multiplies the tone mapping exposure (1 = unchanged, below 1 = darker).
        public var exposureScale: Double
        /// Multiplies the star map brightness (1 = the full dark-adapted star field).
        public var starVisibility: Double
        public static let neutral = Output(exposureScale: 1, starVisibility: 1)
    }

    /// Stops the exposure drops by with the Sun centred in view.
    public static let sunStops = 1.0
    /// Stops the exposure drops by with a full Earth centred in view.
    public static let earthStops = 0.4
    /// Star brightness that is left when the eye is fully light adapted.
    public static let starFloor = 0.06
    static let starWashout = 2.2
    static let starSunWeight = 4.0
    static let starEarthWeight = 0.35
    /// Seconds to adapt to a brighter view (the eye stops down quickly)...
    public static let lightAdaptTime = 0.3
    /// ...and back to a darker one (opening up again is slower).
    public static let darkAdaptTime = 1.0

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func angle(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        acos(min(max(simd_dot(a, b), -1), 1))
    }

    /// How bright the view is right now (before the eye has adapted to it). Every term changes
    /// smoothly with the view direction, so sweeping the camera across the Sun never steps the exposure.
    public static func targetLevels(_ view: View) -> Levels {
        let halfY = view.fovY / 2
        // Half the diagonal field of view: the Sun in a corner still counts
        let halfDiagonal = atan(tan(halfY) * (1 + view.aspect * view.aspect).squareRoot())
        let reach = halfDiagonal + 0.15

        let sunUp = min(max(view.sunHorizonFade, 0), 1)
        let sun = sunUp * (1 - smoothstep(0.05, reach, angle(view.forward, view.sunDirection)))

        // Earth phase: lit fraction of the disc seen from the Moon
        let earthLit = (1 - simd_dot(view.sunDirection, view.earthDirection)) / 2
        let earthUp = smoothstep(-0.05, 0.05, view.earthDirection.y)
        let earth = earthUp * (0.2 + 0.8 * earthLit)
            * (1 - smoothstep(0.03, reach * 0.85, angle(view.forward, view.earthDirection)))

        // Sunlit ground: the whole landscape glows in daylight (a low sun leaves more of it in
        // shadow), and more of it fills the view when looking down
        let pitch = asin(min(max(view.forward.y, -1), 1))
        let groundInView = smoothstep(-halfY - 0.1, halfY + 0.1, -pitch)
        let daylight = sunUp * (0.35 + 0.65 * smoothstep(0, 0.5, view.sunDirection.y))
        let ground = daylight * (0.5 + 0.5 * groundInView)
        return Levels(sun: sun, earth: earth, ground: ground)
    }

    /// Exposure and star brightness for (adapted) light levels.
    public static func output(_ l: Levels) -> Output {
        let stops = sunStops * l.sun + earthStops * l.earth
        let adaptation = 1.2 * l.ground + starSunWeight * l.sun + starEarthWeight * l.earth
        return Output(exposureScale: pow(2, -stops),
                      starVisibility: starFloor + (1 - starFloor) * exp(-starWashout * adaptation))
    }

    /// Critically damped approach to `target` (smooth start and finish, no overshoot), stable for
    /// any time step. Returns the new value and velocity.
    public static func smoothDamp(_ current: Double, _ target: Double, velocity: Double,
                                  smoothTime: Double, dt: Double) -> (Double, Double) {
        guard dt > 0 else { return (current, velocity) }
        let omega = 2 / max(smoothTime, 1e-4)
        let x = omega * dt
        let decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
        let change = current - target
        let temp = (velocity + omega * change) * dt
        var nextVelocity = (velocity - omega * temp) * decay
        var next = target + (change + temp) * decay
        // Never overshoot the target
        if (target - current > 0) == (next > target) {
            next = target
            nextVelocity = 0
        }
        return (next, nextVelocity)
    }

    public var enabled = true
    /// Current eased levels (nil before the first update).
    public private(set) var levels: Levels?
    private var velocity = Levels(sun: 0, earth: 0, ground: 0)
    public private(set) var output = Output.neutral

    public init() {}

    /// Jump straight to the view's levels on the next update (after a cut).
    public mutating func reset() { levels = nil }

    @discardableResult
    public mutating func update(_ view: View, dt: Double) -> Output {
        guard enabled else {
            levels = nil
            output = .neutral
            return output
        }
        let target = Self.targetLevels(view)
        guard var l = levels else {
            levels = target
            velocity = Levels(sun: 0, earth: 0, ground: 0)
            output = Self.output(target)
            return output
        }
        let step = min(max(dt, 0), 0.25)
        func ease(_ value: inout Double, _ v: inout Double, _ goal: Double) {
            let time = goal > value ? Self.lightAdaptTime : Self.darkAdaptTime
            (value, v) = Self.smoothDamp(value, goal, velocity: v, smoothTime: time, dt: step)
        }
        ease(&l.sun, &velocity.sun, target.sun)
        ease(&l.earth, &velocity.earth, target.earth)
        ease(&l.ground, &velocity.ground, target.ground)
        levels = l
        output = Self.output(l)
        return output
    }
}
