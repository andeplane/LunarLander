// The hoist Kaia rigs at the Well (chapter 10): the buggy backed up to the lip and strapped to
// the winch's foot, its left rear wheel jacked clear, the crew's spare line tied to a spoke and
// laid over the winch arm. "A wheel that turns in the air with a line on it is a winch."
//
// Packs are clipped to the line on the floor two metres apart and lift off one after another.
// The risk is the throat: for its top 34 m the wall is straight and only an arm's reach from the
// line, so a pack that swings more than that strikes the rock. There is no air to damp a swing;
// only the line's own friction takes it out slowly. Running the wheel fast builds swing (the
// packs spin and kick on a long line), and every start and stop jerks them. A pack that strikes
// twice cracks its fitting and is worth nothing. Slow is safe and costs bottle time.

import Foundation

public struct WellHoist: Sendable, Equatable {
    public static let maxClips = 5
    public static let clipSpacing = 2.0
    /// Line speeds of the three wheel settings (m/s).
    public static let speeds = [0.6, 1.2, 2.0]
    /// Wheel acceleration (m/s²): starting and stopping take a moment, and jerk the packs.
    public static let acceleration = 3.0
    /// Swing growth at line speed v: kick · v² (m/s). With the damping below, a steady run
    /// settles at kick · v² / damping: 0.6 m slow, 2.3 m medium (just inside the clearance,
    /// so a smooth medium haul is safe and a jerky one is not) and 6.4 m fast.
    public static let swingKick = 0.024
    public static let damping = 0.015
    /// Each m/s of speed change adds this much swing (m).
    public static let jerkSwing = 0.3
    /// Swing a pack starts with as it drags off the floor, plus a share of the line speed.
    public static let liftOffSwing = 0.25
    /// Room between a hanging pack and the throat's wall (the arm's reach less the pack's radius).
    public static let clearance = WellSite.armReach - 0.25
    /// Battery used per metre of line per pack on it (a full five-pack haul of ~95 m: about 0.29).
    public static let batteryPerPackMetre = 0.0006

    public struct Clip: Sendable, Equatable {
        public var pack: Int
        public var amplitude = 0.0
        public var phase = 0.0
        public var lifted = false
    }

    /// The line runs over the arm and down to the floor.
    public var rigged = false
    public var clips: [Clip] = []
    /// Metres of line taken in since this load started.
    public var reeled = 0.0
    /// Height of the hoist pulley above the hoist line's foot.
    public var lift: Double
    public var speedSetting = 1
    /// Current line speed (m/s, up).
    public private(set) var speed = 0.0
    /// The load is up: every clipped pack hangs under the arm.
    public private(set) var arrived = false

    public init(lift: Double) { self.lift = lift }

    public enum Event: Sendable, Equatable {
        case liftOff(clip: Int)
        case strike(clip: Int, cracked: Bool)
        case arrived
        case batteryFlat
    }

    /// Height of clip `j`'s pack above the floor at the hoist's foot.
    public func height(ofClip j: Int) -> Double {
        min(max(reeled - Double(j) * Self.clipSpacing, 0), lift - 0.8 - Double(j) * Self.clipSpacing)
    }

    /// Sideways offset of clip `j` from the plumb line, towards the wall positive (m).
    public func swingOffset(ofClip j: Int) -> Double {
        let c = clips[j]
        return c.lifted ? c.amplitude * sin(c.phase) : 0
    }

    /// Depth of clip `j` below the rim, given the pulley's height above the rim.
    public func depthBelowRim(ofClip j: Int, pulleyAboveRim: Double) -> Double {
        lift - pulleyAboveRim - height(ofClip: j)
    }

    public var canRun: Bool { rigged && !clips.isEmpty && !arrived }

    /// Starts a new load: the line end goes back down to the floor.
    public mutating func lowerLine() {
        clips.removeAll()
        reeled = 0
        speed = 0
        arrived = false
    }

    /// Clips a pack to the next free clip on the floor. Returns false if the line is full or moving.
    public mutating func clip(pack: Int) -> Bool {
        guard rigged, clips.count < Self.maxClips, reeled == 0, !arrived else { return false }
        var c = Clip(pack: pack)
        c.phase = Double(clips.count) * 1.3
        clips.append(c)
        return true
    }

    /// Advances the hoist by `dt`. `run` is the wheel's switch (held). `damage(pack)` is called for strikes.
    public mutating func step(dt: Double, run: Bool, battery: inout Double, pulleyAboveRim: Double,
                              strike: (Int) -> Bool) -> [Event] {
        var events: [Event] = []
        guard rigged, !clips.isEmpty else { speed = 0; return events }
        var wanted = run && !arrived ? Self.speeds[speedSetting] : 0
        if battery <= 0 { wanted = 0 }
        let before = speed
        let dv = max(-Self.acceleration * dt, min(Self.acceleration * dt, wanted - speed))
        speed += dv
        // Starting or stopping (or changing setting) jerks every pack off the floor
        let jerk = abs(speed - before)
        let lifted = clips.filter(\.lifted).count
        if speed > 0 {
            let used = Self.batteryPerPackMetre * Double(max(lifted, 1)) * speed * dt
            let had = battery
            battery = max(0, battery - used)
            // Once, as the last of the charge goes (the wheel still runs down for a moment)
            if had > 0, battery == 0 { events.append(.batteryFlat) }
        }
        reeled += speed * dt
        let top = lift - 0.8
        if reeled >= top {
            reeled = top
            if !arrived {
                arrived = true
                speed = 0
                events.append(.arrived)
            }
        }
        for j in clips.indices {
            var c = clips[j]
            let h = height(ofClip: j)
            if !c.lifted && h > 0 {
                c.lifted = true
                c.amplitude = Self.liftOffSwing + 0.35 * speed
                events.append(.liftOff(clip: j))
            }
            guard c.lifted else { clips[j] = c; continue }
            if arrived {
                // Up under the arm the line is short and Kaia steadies each pack as she unclips it
                c.amplitude *= exp(-dt * 0.8)
            } else {
                c.amplitude += (Self.swingKick * speed * speed - Self.damping * c.amplitude) * dt + jerk * Self.jerkSwing
            }
            let length = max(lift - h, 0.6)
            c.phase += (1.62 / length).squareRoot() * dt
            let depth = lift - pulleyAboveRim - h
            // The swing goes on after the wheel stops, and so does the rock
            let x = c.amplitude * sin(c.phase)
            if !arrived, c.lifted, depth > 0.5, depth < WellSite.shaftDepth, x > Self.clearance {
                // Bounces back off the rock with most of its swing gone
                c.amplitude *= 0.35
                c.phase = .pi - c.phase
                let cracked = strike(c.pack)
                events.append(.strike(clip: j, cracked: cracked))
            }
            clips[j] = c
        }
        return events
    }

    /// Unclips the hanging pack nearest the arm. Returns its pack index.
    public mutating func unclipTop() -> Int? {
        guard arrived, !clips.isEmpty else { return nil }
        let c = clips.removeFirst()
        if clips.isEmpty { lowerLine() } else {
            // The rest ride up one clip spacing
            reeled = lift - 0.8
        }
        return c.pack
    }
}
