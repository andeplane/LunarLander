// Lunar dust in vacuum: grains thrown by the descent engine and the rover
// wheels. Nothing slows them and nothing holds them up, so every grain flies
// a parabola under lunar gravity and lands; there are no billowing clouds.
//
// A grain is stored once, at launch (origin, velocity, birth time). The GPU
// evaluates the parabola, so the CPU only writes new grains into a ring.

import Foundation
import simd

/// One grain as the GPU reads it: 12 floats, 48 bytes. Positions are metres from `DustField.anchor`.
public struct DustGrain: Equatable, Sendable {
    public var originX: Float = 0, originY: Float = 0, originZ: Float = 0
    /// Effect-clock time of launch (seconds).
    public var birth: Float = 0
    public var velocityX: Float = 0, velocityY: Float = 0, velocityZ: Float = 0
    /// Seconds of flight until it lands; 0 marks an empty slot.
    public var life: Float = 0
    /// Half width in metres at launch (a clump of fines, not a single particle).
    public var size: Float = 0
    public var seed: Float = 0
    /// Shutter time in seconds: fast grains draw as streaks this long.
    public var stretch: Float = 0
    public var opacity: Float = 0

    public init() {}

    public var origin: SIMD3<Float> { [originX, originY, originZ] }
    public var velocity: SIMD3<Float> { [velocityX, velocityY, velocityZ] }

    /// Where the grain is `age` seconds after launch (what the vertex shader computes).
    public func position(age: Float, gravity: Float = Float(DustField.gravity)) -> SIMD3<Float> {
        origin + velocity * age + SIMD3<Float>(0, -0.5 * gravity * age * age, 0)
    }
}

private extension SIMD3 where Scalar == Double {
    var float32: SIMD3<Float> { SIMD3<Float>(Float(x), Float(y), Float(z)) }
}

/// xorshift64*: small, fast and the same on every platform (the tests rely on it).
public struct DustRandom: Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    public mutating func nextBits() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D
    }

    /// Uniform in [0, 1).
    public mutating func unit() -> Double { Double(nextBits() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
    public mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
}

/// A fixed pool of ballistic grains. New grains overwrite the oldest.
public final class DustField {
    public static let gravity = 1.62

    public let capacity: Int
    public private(set) var grains: [DustGrain]
    /// World position the grain origins are relative to (keeps them accurate in floats).
    public private(set) var anchor = SIMD3<Double>(repeating: 0)
    private var anchored = false
    /// Effect time in seconds; it stops while the game is paused.
    public private(set) var clock = 0.0
    /// Next slot to write.
    public private(set) var head = 0
    /// Clock time at which the last grain in flight lands.
    public private(set) var liveUntil = 0.0
    public private(set) var emitted = 0
    private var dirtyStart = 0
    private var dirtyCount = 0
    public var random: DustRandom

    public init(capacity: Int = 32768, seed: UInt64 = 0x51ED_D057) {
        self.capacity = max(capacity, 1)
        grains = [DustGrain](repeating: DustGrain(), count: self.capacity)
        random = DustRandom(seed: seed)
    }

    public var hasLiveGrains: Bool { clock < liveUntil }

    public func advance(dt: Double) {
        clock += max(dt, 0)
        // Float seconds lose precision after hours: start the clock again whenever the sky is clear.
        if clock > 900 && !hasLiveGrains { clear() }
    }

    public func clear() {
        for i in 0..<capacity { grains[i] = DustGrain() }
        clock = 0
        liveUntil = 0
        head = 0
        dirtyStart = 0
        dirtyCount = capacity
    }

    /// Re-expresses the grains still in flight relative to a new anchor (a rover that has driven
    /// kilometres keeps its rooster tail), or starts afresh when nothing is flying.
    private func moveAnchor(to next: SIMD3<Double>) {
        guard hasLiveGrains else { clear(); return }
        let shift = (anchor - next).float32
        for i in 0..<capacity where grains[i].life > 0 {
            if Double(grains[i].birth) + Double(grains[i].life) <= clock {
                grains[i].life = 0   // already landed: mark the slot empty rather than carry it along
                continue
            }
            grains[i].originX += shift.x
            grains[i].originY += shift.y
            grains[i].originZ += shift.z
        }
        dirtyStart = 0
        dirtyCount = capacity
    }

    /// Launches one grain. `age` back-dates it within the frame so a steady stream has no bands.
    public func emit(position: SIMD3<Double>, velocity: SIMD3<Double>, life: Double, size: Double,
                     stretch: Double, opacity: Double, age: Double = 0) {
        guard life > 0, opacity > 0 else { return }
        if !anchored || simd_length_squared(position - anchor) > 4000 * 4000 {
            let next = SIMD3(position.x.rounded(), position.y.rounded(), position.z.rounded())
            if anchored { moveAnchor(to: next) }
            anchor = next
            anchored = true
        }
        let rel = position - anchor
        var g = DustGrain()
        g.originX = Float(rel.x); g.originY = Float(rel.y); g.originZ = Float(rel.z)
        g.birth = Float(clock - age)
        g.velocityX = Float(velocity.x); g.velocityY = Float(velocity.y); g.velocityZ = Float(velocity.z)
        g.life = Float(life)
        g.size = Float(size)
        g.seed = Float(random.unit())
        g.stretch = Float(stretch)
        g.opacity = Float(opacity)
        grains[head] = g
        if dirtyCount == 0 { dirtyStart = head }
        dirtyCount = min(dirtyCount + 1, capacity)
        head = (head + 1) % capacity
        emitted += 1
        liveUntil = max(liveUntil, clock - age + life)
    }

    /// Slot ranges written since the last call (two when the ring wrapped), for the GPU upload.
    public func drainDirty() -> [Range<Int>] {
        guard dirtyCount > 0 else { return [] }
        defer { dirtyCount = 0 }
        if dirtyCount >= capacity { return [0..<capacity] }
        let end = dirtyStart + dirtyCount
        if end <= capacity { return [dirtyStart..<end] }
        return [dirtyStart..<capacity, 0..<(end - capacity)]
    }

    /// Seconds until a grain launched at height `above` over level ground with upward speed `vy` lands.
    public static func flightTime(above: Double, vy: Double) -> Double {
        let disc = vy * vy + 2 * gravity * max(above, 0)
        return (vy + disc.squareRoot()) / gravity
    }

    /// Flight time over real ground: lands where the parabola meets `ground`, checking for a rise on the way.
    public static func flightTime(from p: SIMD3<Double>, velocity v: SIMD3<Double>, limit: Double,
                                  ground: (Double, Double) -> Double) -> Double {
        var t = min(flightTime(above: p.y - ground(p.x, p.z), vy: v.y), limit)
        // Refine once against the ground height where it comes down
        let landing = ground(p.x + v.x * t, p.z + v.z * t)
        let disc = v.y * v.y + 2 * gravity * (p.y - landing)
        if disc >= 0 { t = min((v.y + disc.squareRoot()) / gravity, limit) }
        // A crater rim or a slope in the way stops it early
        for fraction in [0.35, 0.7] {
            let s = t * fraction
            let y = p.y + v.y * s - 0.5 * gravity * s * s
            if y < ground(p.x + v.x * s, p.z + v.z * s) { return max(s, 0.02) }
        }
        return max(t, 0.02)
    }
}

/// Where the descent engine's exhaust meets the ground, and how hard it blows.
public struct BlastState: Equatable, Sendable {
    /// Where the thrust axis meets the ground.
    public var center: SIMD3<Double>
    /// Distance from the nozzle to `center` along the thrust axis (m).
    public var height: Double
    /// Erosion strength, 0...1.
    public var strength: Double
    public init(center: SIMD3<Double>, height: Double, strength: Double) {
        self.center = center; self.height = height; self.strength = strength
    }
    /// Radius of the ring where the exhaust scours hardest; inside it the ground is swept clean.
    public var ringRadius: Double { EngineBlast.ringRadius(height: height) }
}

public enum EngineBlast {
    /// The exhaust starts to move dust when the nozzle is this close to the ground (Apollo crews
    /// called it out between 30 and 40 m).
    public static let onsetHeight = 40.0
    /// The dust sheet is drawn out to this radius.
    public static let sheetRadius = 64.0
    /// Speed of the sheet along the ground (m/s).
    public static let sheetSpeed = 28.0
    /// Nozzle exit below the lander origin, and its radius (m).
    public static let nozzleDrop = 2.3
    public static let nozzleRadius = 0.7

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 0 above `onsetHeight`, rising as the nozzle nears the ground and with throttle.
    public static func strength(throttle: Double, height: Double) -> Double {
        guard throttle > 0.01, height < onsetHeight else { return 0 }
        // A thin sheet from about 35 m, clear by 15 m, digging hardest in the last few metres
        let onset = smoothstep(onsetHeight, 28, height)
        let close = 0.38 + 0.62 * pow(smoothstep(30, 2, height), 1.2)
        return pow(min(throttle, 1), 0.6) * onset * close
    }

    public static func ringRadius(height: Double) -> Double { 0.9 + 0.55 * max(height, 0) }

    /// Marches the thrust axis from the nozzle to the ground.
    public static func impingement(nozzle: SIMD3<Double>, axis: SIMD3<Double>, maxDistance: Double,
                                   ground: (Double, Double) -> Double) -> (point: SIMD3<Double>, distance: Double)? {
        guard axis.y < -0.05 else { return nil }
        var t = 0.0
        for _ in 0..<48 {
            let p = nozzle + axis * t
            let above = p.y - ground(p.x, p.z)
            if above <= 0.01 { return (SIMD3(p.x, p.y - above, p.z), t) }
            // The vertical gap is at most the distance left along the axis
            t += max(above * 0.9, 0.02)
            if t > maxDistance { return nil }
        }
        let p = nozzle + axis * t
        return (SIMD3(p.x, ground(p.x, p.z), p.z), t)
    }

    /// The blast for a lander pose, or nil when the engine is off or too high.
    public static func state(landerPosition: SIMD3<Double>, orientation: simd_quatd, throttle: Double,
                             ground: (Double, Double) -> Double) -> BlastState? {
        guard throttle > 0.01 else { return nil }
        let up = orientation.act(SIMD3<Double>(0, 1, 0))
        let nozzle = landerPosition - up * nozzleDrop
        guard let hit = impingement(nozzle: nozzle, axis: -up, maxDistance: onsetHeight + 4, ground: ground) else { return nil }
        let s = strength(throttle: throttle, height: hit.distance)
        return s > 0 ? BlastState(center: hit.point, height: hit.distance, strength: s) : nil
    }

    /// Grains per second at full strength.
    public static let grainRate = 12000.0

    /// Throws the grains for one frame: a low, fast, radial spray from the scour ring.
    /// `carry` keeps the fractional grain between frames.
    public static func emit(into field: DustField, blast: BlastState, dt: Double, carry: inout Double,
                            ground: (Double, Double) -> Double) {
        guard dt > 0 else { return }
        carry += grainRate * blast.strength * dt
        let count = Int(carry)
        carry -= Double(count)
        let ring = blast.ringRadius
        for _ in 0..<count {
            let angle = field.random.range(0, 2 * .pi)
            let dir = SIMD3<Double>(cos(angle), 0, sin(angle))
            let u = field.random.unit()
            let radius = ring * (0.5 + 1.2 * u * u)
            var p = blast.center + dir * radius
            let here = ground(p.x, p.z)
            p.y = here + 0.03
            // Grains leave along the ground, then a few degrees above it
            let ahead = ground(p.x + dir.x * 0.6, p.z + dir.z * 0.6)
            let slope = atan((ahead - here) / 0.6)
            let lift = field.random.unit()
            let elevation = min(max(slope, -0.3), 0.5) + (0.3 + 4.0 * lift * lift) * .pi / 180
            let fast = field.random.unit()
            let speed = (9 + 38 * pow(fast, 1.5)) * (0.55 + 0.45 * blast.strength)
            let swirl = field.random.range(-0.035, 0.035)
            let side = SIMD3<Double>(-dir.z, 0, dir.x)
            let v = (dir + side * swirl) * (cos(elevation) * speed) + SIMD3<Double>(0, sin(elevation) * speed, 0)
            let life = DustField.flightTime(from: p, velocity: v, limit: 2.6, ground: ground)
            field.emit(position: p, velocity: v, life: life,
                       size: field.random.range(0.012, 0.035),
                       stretch: 1.0 / 45,
                       opacity: field.random.range(0.5, 1.0) * (0.6 + 0.4 * blast.strength),
                       age: field.random.unit() * dt)
        }
    }

    /// A footpad hitting the ground kicks a small ring of dust out sideways.
    public static func emitFootPuff(into field: DustField, foot: SIMD3<Double>, impactSpeed: Double,
                                    ground: (Double, Double) -> Double) {
        let hit = min(max(impactSpeed, 0), 4)
        guard hit > 0.15 else { return }
        let count = Int(40 + 110 * hit)
        for _ in 0..<count {
            let angle = field.random.range(0, 2 * .pi)
            let dir = SIMD3<Double>(cos(angle), 0, sin(angle))
            var p = foot + dir * field.random.range(0.25, 0.5)
            p.y = ground(p.x, p.z) + 0.02
            let elevation = field.random.range(8, 42) * .pi / 180
            let speed = field.random.range(0.5, 1.6) * (0.5 + hit)
            let v = dir * (cos(elevation) * speed) + SIMD3<Double>(0, sin(elevation) * speed, 0)
            let life = DustField.flightTime(from: p, velocity: v, limit: 5, ground: ground)
            field.emit(position: p, velocity: v, life: life, size: field.random.range(0.012, 0.035),
                       stretch: 1.0 / 60, opacity: field.random.range(0.18, 0.45))
        }
    }
}

/// Dust thrown by a rolling wheel: grains ride the tread up the back of the wheel and leave it
/// on the way, so behind the rover they rise in a rooster tail and fall back on parabolas.
public enum WheelSpray {
    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Grains per second per wheel at full speed.
    public static let grainRate = 5000.0
    public static let fullSpeed = 3.6

    /// `forward` is the rolling direction on the ground (unit), `speed` the signed speed along it,
    /// `axle` the wheel axis (unit), `normal` the ground normal under the wheel.
    public static func emit(into field: DustField, contact: SIMD3<Double>, forward: SIMD3<Double>, axle: SIMD3<Double>,
                            normal: SIMD3<Double>, speed: Double, wheelRadius: Double, dt: Double, carry: inout Double,
                            ground: (Double, Double) -> Double) {
        let rolling = abs(speed)
        guard dt > 0, rolling > 0.45 else { return }
        let drive = min((rolling - 0.45) / (fullSpeed - 0.45), 1.3)
        carry += grainRate * drive * drive * dt
        let count = Int(carry)
        carry -= Double(count)
        // Rolling direction of travel: grains leave behind the wheel whichever way it goes
        let travel = speed >= 0 ? forward : -forward
        // Share of grains the tread flings: they leave higher up the back of the wheel with more of
        // its speed and fly the arcs of a rooster tail (Apollo 16 "Grand Prix"). None at a crawl.
        let flung = 0.07 * smoothstep(0.35, 1.0, drive)
        for _ in 0..<count {
            let thrown = field.random.unit() < flung
            // Where on the rim the grain lets go, measured from the contact patch towards the rear.
            // Fines mostly let go low; flung clumps ride up to about axle height. Anything higher is
            // caught by the fender.
            // Clumps leave from a few set places on the rim (where the chevrons of the tread let go),
            // each with nearly the same share of its speed, so seen from the rover each set follows one
            // curve: a fan of arcs rather than a cloud
            let jet = Double(Int(field.random.unit() * 3))
            let release = (thrown ? 31 + 9.5 * jet + field.random.range(-1.2, 1.2) : field.random.range(20, 34)) * .pi / 180
            // Loose fines pick up only part of the tread's speed, packed clumps most of it
            let grip = thrown ? field.random.range(0.73, 0.79) : field.random.range(0.48, 0.62)
            let across = field.random.range(-0.105, 0.105)
            let fine = field.random.unit()
            // Grains leave all through the step, each from where the wheel was at that moment;
            // launched together from one spot they would hang behind the wheel as a row of curtains
            let age = field.random.unit() * dt
            let p = contact - travel * (wheelRadius * sin(release) + rolling * age)
                + normal * (wheelRadius * (1 - cos(release)) + 0.015) + axle * across
            // Ground-frame velocity of the rim there (rolling without slip): zero at the contact
            // patch, forward and up at the back of the wheel
            let rim = (travel * (1 - cos(release)) + normal * sin(release)) * grip
            let v = rim * rolling + axle * field.random.range(thrown ? -0.06 : -0.12, thrown ? 0.06 : 0.12)
                + normal * field.random.range(0, thrown ? 0.06 : 0.25)
            let life = DustField.flightTime(from: p, velocity: v, limit: 6, ground: ground)
            if thrown {
                // Clumps big and bright enough to follow by eye, drawn as long streaks so they read as arcs
                field.emit(position: p, velocity: v, life: life, size: 0.003 + 0.004 * fine * fine,
                           stretch: 1.0 / 20, opacity: field.random.range(0.45, 0.8), age: age)
            } else {
                field.emit(position: p, velocity: v, life: life,
                           // Mostly fines that read as a haze
                           size: 0.002 + 0.005 * fine * fine,
                           stretch: 1.0 / 160,
                           opacity: field.random.range(0.35, 0.8),
                           age: age)
            }
        }
    }
}
