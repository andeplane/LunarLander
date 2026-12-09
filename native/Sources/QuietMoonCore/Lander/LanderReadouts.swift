// What the lander instruments show beyond the raw numbers: ports of
// src/lander/bearing.ts, the HUD part of LanderMode.updateMarkersAndHud, the
// instrument geometry in LanderHUD.ts and MissionMarkers.updateImpactReticle.
// Pure functions, so the thresholds and the screen maths are unit-tested.

import Foundation
import simd

// MARK: Bearings (bearing.ts)

/// Wraps an angle to (-π, π].
public func normalizeAngle(_ a: Double) -> Double {
    var r = a
    while r > Double.pi { r -= 2 * Double.pi }
    while r <= -Double.pi { r += 2 * Double.pi }
    return r
}

/// World bearing of a horizontal direction: 0 = along -Z, +π/2 = along +X.
public func worldBearing(x: Double, z: Double) -> Double { atan2(x, -z) }

/// Bearing of a world direction relative to the nose: 0 = ahead, +π/2 = right, ±π = behind.
/// A craft yawed by `heading` points its nose at bearing -heading, hence the sum.
public func bearingRelativeToHeading(x: Double, z: Double, heading: Double) -> Double {
    normalizeAngle(worldBearing(x: x, z: z) + heading)
}

// MARK: Readouts

/// Touchdown readiness pips: each is lit while inside the Good limit.
public struct TouchdownReadiness: Equatable, Sendable {
    public var vspeed: Bool
    public var drift: Bool
    public var tilt: Bool
    public init(vspeed: Bool, drift: Bool, tilt: Bool) {
        self.vspeed = vspeed
        self.drift = drift
        self.tilt = tilt
    }
}

/// Fuel gauge colour bands (LanderHUD.updateFuel): amber at 25% and below, red at 10% and below.
public enum FuelBand: Equatable, Sendable {
    case normal, amber, red

    public static func band(fuelFraction: Double) -> FuelBand {
        let pct = Int(jsRound(min(1, max(0, fuelFraction)) * 100))
        return pct <= 10 ? .red : pct <= 25 ? .amber : .normal
    }
}

/// The state the readouts are computed from.
public struct LanderFlightState: Sendable {
    public var phase: LanderPhase
    public var velocity: SIMD3<Double>
    public var orientation: simd_quatd
    public var altitudeAGL: Double
    public var tiltDeg: Double
    /// What the engine is doing: the effective throttle in flight, the lever otherwise.
    public var throttle: Double
    public var fuelKg: Double
    public var hoverHoldUsed: Bool

    public init(phase: LanderPhase, velocity: SIMD3<Double>, orientation: simd_quatd, altitudeAGL: Double,
                tiltDeg: Double, throttle: Double, fuelKg: Double, hoverHoldUsed: Bool) {
        self.phase = phase
        self.velocity = velocity
        self.orientation = orientation
        self.altitudeAGL = altitudeAGL
        self.tiltDeg = tiltDeg
        self.throttle = throttle
        self.fuelKg = fuelKg
        self.hoverHoldUsed = hoverHoldUsed
    }
}

public struct LanderReadouts: Equatable, Sendable {
    /// Horizontal speed (m/s).
    public var driftSpeed = 0.0
    /// Direction of the drift relative to the nose (radians): 0 = forward, +π/2 = right.
    public var driftDirection = 0.0
    /// Attitude relative to upright (degrees): + = pitched forward, + = rolled right.
    public var pitchDeg = 0.0
    public var rollDeg = 0.0
    /// Seconds of burn left at the current throttle; nil while the engine is (nearly) off.
    public var fuelBurnTimeS: Double? = nil
    /// Hover hold was engaged at some point this mission (score ×0.8).
    public var hoverHoldUsed = false
    /// Nil above the reveal height and outside flight.
    public var readiness: TouchdownReadiness? = nil
    /// The ground below is steeper than the Good slope limit, on final descent.
    public var slopeWarning = false

    public init() {}

    /// `slopeDeg` is only asked for below the reveal height (it samples the terrain).
    public static func make(_ s: LanderFlightState, slopeDeg: () -> Double) -> LanderReadouts {
        typealias T = LanderConfig.Touchdown
        var r = LanderReadouts()
        r.driftSpeed = (s.velocity.x * s.velocity.x + s.velocity.z * s.velocity.z).squareRoot()
        let e = eulerYXZ(s.orientation)
        r.driftDirection = bearingRelativeToHeading(x: s.velocity.x, z: s.velocity.z, heading: e.y)
        // YXZ decomposition: y = heading, x = -pitch, z = -roll (LanderBody.getPitchRollDeg)
        r.pitchDeg = -e.x * 180 / .pi
        r.rollDeg = -e.z * 180 / .pi
        r.fuelBurnTimeS = s.throttle > 0.01 ? s.fuelKg / (s.throttle * LanderConfig.maxBurnRate) : nil
        r.hoverHoldUsed = s.hoverHoldUsed
        if s.phase == .flying && s.altitudeAGL < LanderConfig.HUD.readinessRevealAGL {
            r.readiness = TouchdownReadiness(vspeed: -s.velocity.y <= T.goodVSpeed,
                                             drift: r.driftSpeed <= T.goodDrift,
                                             tilt: s.tiltDeg <= T.goodTiltDeg)
            r.slopeWarning = slopeDeg() > T.goodSlopeDeg
        }
        return r
    }
}

public extension LanderGame {
    /// Instrument readouts for the current frame.
    var readouts: LanderReadouts {
        let p = body.position
        let state = LanderFlightState(
            phase: phase, velocity: body.velocity, orientation: body.orientation, altitudeAGL: body.altitudeAGL,
            tiltDeg: body.tiltDeg, throttle: phase == .flying ? body.lastEffectiveThrottle : body.engine.lever,
            fuelKg: body.engine.fuelKg, hoverHoldUsed: body.engine.hoverHoldUsed)
        return LanderReadouts.make(state) { sampler.slope(p.x, p.z) }
    }
}

// MARK: Instrument geometry and text (LanderHUD.ts)

public enum LanderInstrumentMath {
    /// Full-scale drift on the scope face (m/s); the safe ring sits at the Good drift limit.
    public static let driftFullScale = 3.0
    /// Pitch and roll shown on the attitude ball are clamped to this (degrees).
    public static let attitudeClampDeg = 30.0
    /// Offset of the drift dot from the scope centre (+x right, +y down); `travel` is the
    /// dot's reach at full scale. Forward drift moves the dot up.
    public static func driftDotOffset(speed: Double, direction: Double, travel: Double) -> SIMD2<Double> {
        let r = min(max(speed, 0), driftFullScale) / driftFullScale * travel
        return SIMD2(sin(direction) * r, -cos(direction) * r)
    }

    /// Radius of the safe ring for a scope whose dot travels `travel`.
    public static func driftRingRadius(travel: Double) -> Double {
        LanderConfig.Touchdown.goodDrift / driftFullScale * travel
    }

    /// Roll (degrees, clamped) and horizon shift for the attitude ball. The horizon is
    /// counter-rotated by the roll, then moved along its own vertical by `shift`
    /// (+ = down), reaching `maxShift` at the pitch clamp. It moves the same way as the real
    /// horizon in the cockpit window: nose down (P +) raises it, nose up lowers it.
    /// The web game (LanderHUD.ts) has the pitch shift the other way round.
    public static func horizon(pitchDeg: Double, rollDeg: Double, maxShift: Double) -> (rotationDeg: Double, shift: Double) {
        let pitch = min(max(pitchDeg, -attitudeClampDeg), attitudeClampDeg)
        let roll = min(max(rollDeg, -attitudeClampDeg), attitudeClampDeg)
        return (-roll, -pitch / attitudeClampDeg * maxShift)
    }

    /// "+3°", "-12°", "+0°".
    public static func signedDegrees(_ value: Double) -> String {
        let d = Int(jsRound(value))
        return "\(d >= 0 ? "+" : "")\(d)°"
    }

    /// "48s", capped at 999; "--" while the engine is off.
    public static func burnTimeLabel(_ seconds: Double?) -> String {
        guard let seconds else { return "--" }
        return "\(Int(min(999, jsRound(seconds))))s"
    }

    /// "640 m" below a kilometre, "1.2 km" above.
    public static func distanceLabel(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(jsRound(meters))) m" : String(format: "%.1f km", meters / 1000)
    }
}

// MARK: Screen projection (pad designator, impact reticle)

/// The camera as the projection needs it (the renderer's camera, without Metal).
public struct ProjectionCamera: Sendable {
    public var position: SIMD3<Double>
    public var orientation: simd_quatd
    public var fovYRadians: Double
    /// Width over height.
    public var aspect: Double

    public init(position: SIMD3<Double>, orientation: simd_quatd, fovYRadians: Double, aspect: Double) {
        self.position = position
        self.orientation = orientation
        self.fovYRadians = fovYRadians
        self.aspect = aspect
    }

    /// Heading of the view (rotation about +Y), stable even looking straight down.
    public var heading: Double {
        let right = orientation.act(SIMD3<Double>(1, 0, 0))
        return atan2(-right.z, right.x)
    }

    /// Projects a world point to normalised screen coordinates (x right, y up, both -1...1
    /// inside the view). Nil when the point is behind the camera. The terrain is drawn
    /// dropped by d²/2R away from the camera, so the point is dropped the same way.
    public func project(_ world: SIMD3<Double>, planetRadius: Double) -> ScreenPoint? {
        var rel = world - position
        if planetRadius > 0 { rel.y -= (rel.x * rel.x + rel.z * rel.z) / (2 * planetRadius) }
        let v = orientation.inverse.act(rel)
        guard v.z < -1e-6 else { return nil }
        let tanY = tan(fovYRadians / 2)
        let x = v.x / (-v.z) / (tanY * aspect)
        let y = v.y / (-v.z) / tanY
        return ScreenPoint(x: x, y: y, onScreen: abs(x) <= 1 && abs(y) <= 1)
    }
}

public struct ScreenPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var onScreen: Bool
    public init(x: Double, y: Double, onScreen: Bool) {
        self.x = x
        self.y = y
        self.onScreen = onScreen
    }
}

/// How the pad is pointed out: a marker over it, or an arrow at the screen edge.
/// Positions are fractions of the view from its top-left corner.
public enum PadDesignator: Equatable, Sendable {
    case marker(x: Double, y: Double)
    /// `angleDeg` turns the ▲ glyph clockwise from straight up.
    case arrow(x: Double, y: Double, angleDeg: Double)

    /// How far the edge arrow sits from the screen centre, as fractions of the view's width and
    /// height. The web puts it on a box 42% out; here it rides an ellipse, which keeps it inside
    /// the Mac HUD's corner readouts and its left instrument column.
    public static let arrowReach = SIMD2<Double>(0.39, 0.40)

    /// `bearing` is the pad's bearing relative to the view heading (radians): the arrow sits
    /// near the screen edge in that direction (0 = ahead = top of the screen) and points outward.
    public static func make(screen: ScreenPoint?, bearing: Double, reach: SIMD2<Double> = arrowReach) -> PadDesignator {
        if let s = screen, s.onScreen {
            // Quantised to 0.1% of the view, like the web HUD
            return .marker(x: jsRound((s.x + 1) * 500) / 1000, y: jsRound((1 - s.y) * 500) / 1000)
        }
        let deg = jsRound(bearing * 180 / .pi)
        let rad = deg * .pi / 180
        return .arrow(x: 0.5 + sin(rad) * reach.x, y: 0.5 - cos(rad) * reach.y, angleDeg: deg)
    }
}

// MARK: Impact prediction (MissionMarkers.updateImpactReticle)

public enum ImpactPrediction {
    /// The reticle shows while sinking faster than this (m/s).
    public static let minSinkRate = 0.5

    /// Where the lander touches down if it falls freely from here: solves
    /// y + vy·t − g/2·t² = ground twice, since the ground height moves with the
    /// horizontal travel. Nil unless flying and sinking faster than `minSinkRate`.
    public static func point(phase: LanderPhase, position: SIMD3<Double>, velocity: SIMD3<Double>,
                             ground: (Double, Double) -> Double) -> SIMD3<Double>? {
        guard phase == .flying, velocity.y < -minSinkRate else { return nil }
        let g = LanderConfig.gravity
        var groundY = ground(position.x, position.z)
        var t = 0.0
        for _ in 0..<2 {
            let drop = position.y - LanderConfig.gearHeight - groundY
            if drop <= 0 { t = 0; break }
            // 0.5·g·t² − vy·t − drop = 0 → t = (vy + √(vy² + 2·g·drop)) / g
            t = (velocity.y + (velocity.y * velocity.y + 2 * g * drop).squareRoot()) / g
            groundY = ground(position.x + velocity.x * t, position.z + velocity.z * t)
        }
        let x = position.x + velocity.x * t, z = position.z + velocity.z * t
        return SIMD3(x, ground(x, z), z)
    }
}

public extension LanderGame {
    /// Predicted touchdown point for the impact reticle, or nil when it should hide.
    var impactPoint: SIMD3<Double>? {
        ImpactPrediction.point(phase: phase, position: body.position, velocity: body.velocity) { sampler.height($0, $1) }
    }
}
