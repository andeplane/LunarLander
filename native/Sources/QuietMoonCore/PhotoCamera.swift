// Photo mode logic that needs no graphics: the free camera, the seat test,
// the headless --photo script, photo file names and the saved session.

import Foundation
import simd

public enum PhotoConfig {
    /// The camera never moves closer to the terrain than this (metres).
    public static let groundClearance = 0.2
    /// Base move speed in m/s; the scroll wheel scales it between the two limits.
    public static let defaultSpeed = 4.0
    public static let minSpeed = 0.25
    public static let maxSpeed = 400.0
    public static let fastFactor = 6.0
    public static let slowFactor = 0.15
    /// Velocity eases towards the keys at this rate (1/s): soft starts, quick stops.
    public static let responsiveness = 10.0
    /// Mouse-drag look at a 60° field of view; narrower lenses turn proportionally slower.
    public static let lookRadiansPerPoint = 0.004
    public static let pitchLimit = Double.pi / 2 - 0.01
    public static let fovRange = 10.0...120.0
    public static let rollRange = -90.0...90.0
    /// A roll this close to level snaps to exactly level (degrees).
    public static let rollSnap = 2.0
    public static let sunElevationRange = -10.0...90.0
    public static let sunAzimuthRange = 0.0...360.0
    /// The lander cockpit shell reaches 0.65 to 0.85 m from the eye: the ship is drawn from
    /// outside once the camera is this far from the seat, just before it meets the shell.
    public static let landerSeatRadius = 0.6
    /// The rover driver's helmet and shoulders sit within this distance of the eye.
    public static let roverSeatRadius = 0.4

    /// Degrees wrapped into 0..<360.
    public static func wrapDegrees(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// Roll slider value: level when close to level.
    public static func snappedRoll(_ degrees: Double) -> Double {
        abs(degrees) < rollSnap ? 0 : degrees
    }

    /// Full-frame (24 mm tall sensor) focal length with the same vertical field of view.
    public static func focalLengthMM(fovDeg: Double) -> Double {
        12 / tan(fovDeg * .pi / 360)
    }
}

/// Which way the photographer wants to move, from the keys.
public struct PhotoMove: Equatable, Sendable {
    /// Each axis is -1, 0 or 1: along the view, to the right, and straight up.
    public var forward = 0.0, right = 0.0, up = 0.0
    public var fast = false, slow = false

    public init() {}

    public init(forward: Bool, back: Bool, left: Bool, right: Bool, up: Bool, down: Bool, fast: Bool = false, slow: Bool = false) {
        self.forward = (forward ? 1 : 0) - (back ? 1 : 0)
        self.right = (right ? 1 : 0) - (left ? 1 : 0)
        self.up = (up ? 1 : 0) - (down ? 1 : 0)
        self.fast = fast
        self.slow = slow
    }
}

/// The free photo camera. Angles are radians in yaw (about +Y), pitch (about the camera's X),
/// roll (about the view axis) order, the same convention as the game cameras.
public struct PhotoCamera: Equatable, Sendable {
    public var position: SIMD3<Double>
    public var yaw: Double
    public var pitch: Double
    public var roll: Double
    public var fovDeg: Double
    public var velocity = SIMD3<Double>(repeating: 0)
    /// Base move speed (m/s) before the fast and slow modifiers.
    public var speed = PhotoConfig.defaultSpeed

    /// Starts at an existing view: same position, orientation and field of view.
    public init(position: SIMD3<Double>, orientation: simd_quatd, fovDeg: Double) {
        let e = eulerYXZ(orientation)
        self.position = position
        pitch = e.x
        yaw = e.y
        roll = e.z
        self.fovDeg = fovDeg
    }

    public var orientation: simd_quatd {
        simd_quatd(angle: yaw, axis: [0, 1, 0]) * simd_quatd(angle: pitch, axis: [1, 0, 0]) * simd_quatd(angle: roll, axis: [0, 0, 1])
    }

    /// Where the lens points (pitch included).
    public var forward: SIMD3<Double> {
        [-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)]
    }

    /// Level direction the camera faces, ignoring pitch and roll.
    public var levelForward: SIMD3<Double> { [-sin(yaw), 0, -cos(yaw)] }

    /// Level direction to the camera's right, ignoring pitch and roll.
    public var levelRight: SIMD3<Double> { [cos(yaw), 0, -sin(yaw)] }

    /// Mouse-drag look: dragging right turns right, dragging up (negative dy) looks up.
    public mutating func look(dx: Double, dy: Double, sensitivity: Double = 1, invertY: Bool = false) {
        let k = PhotoConfig.lookRadiansPerPoint * sensitivity * min(max(fovDeg / 60, 0.15), 1.25)
        yaw -= dx * k
        pitch -= dy * k * (invertY ? -1 : 1)
        pitch = min(max(pitch, -PhotoConfig.pitchLimit), PhotoConfig.pitchLimit)
    }

    /// Scroll wheel: scales the base move speed, within the limits.
    public mutating func scroll(_ delta: Double) {
        speed = min(max(speed * exp(delta * 0.02), PhotoConfig.minSpeed), PhotoConfig.maxSpeed)
    }

    /// One frame of movement. Forward and back follow the lens (so W dollies towards whatever is
    /// in the middle of the frame), left and right stay level, up and down are straight up and
    /// down. `ground` gives the terrain height at (x, z); the camera stays above it.
    public mutating func step(dt: Double, move: PhotoMove, ground: (Double, Double) -> Double) {
        var wish = forward * move.forward + levelRight * move.right + SIMD3(0, move.up, 0)
        let length = simd_length(wish)
        if length > 1 { wish /= length }
        let target = wish * (speed * (move.fast ? PhotoConfig.fastFactor : 1) * (move.slow ? PhotoConfig.slowFactor : 1))
        velocity += (target - velocity) * (1 - exp(-PhotoConfig.responsiveness * max(dt, 0)))
        // Come to a real stop, so a resting camera stays exactly where it is
        if length == 0 && simd_length(velocity) < 0.001 { velocity = .zero }
        guard dt > 0, velocity != .zero else { return }
        position += velocity * dt
        keepAboveGround(ground)
    }

    /// Moves the camera by fixed distances: right and forward along its level heading, up
    /// straight up (the headless --photo offsets).
    public mutating func displace(right: Double, up: Double, forward: Double, ground: (Double, Double) -> Double) {
        guard right != 0 || up != 0 || forward != 0 else { return }
        position += levelRight * right + SIMD3(0, up, 0) + levelForward * forward
        keepAboveGround(ground)
    }

    /// Turns the view: positive yaw is to the left, positive pitch is up (degrees).
    public mutating func turn(yawDeg: Double, pitchDeg: Double) {
        yaw += yawDeg * .pi / 180
        pitch = min(max(pitch + pitchDeg * .pi / 180, -PhotoConfig.pitchLimit), PhotoConfig.pitchLimit)
    }

    /// Points the lens at a place (roll is kept).
    public mutating func aim(at target: SIMD3<Double>) {
        let d = target - position
        let length = simd_length(d)
        guard length > 1e-9 else { return }
        let n = d / length
        yaw = atan2(-n.x, -n.z)
        pitch = min(max(asin(min(max(n.y, -1), 1)), -PhotoConfig.pitchLimit), PhotoConfig.pitchLimit)
    }

    /// True once the camera is further than `radius` from the seat it started in.
    public func hasLeft(seat: SIMD3<Double>, radius: Double) -> Bool {
        simd_distance(position, seat) > radius
    }

    private mutating func keepAboveGround(_ ground: (Double, Double) -> Double) {
        let floor = ground(position.x, position.z) + PhotoConfig.groundClearance
        if position.y < floor {
            position.y = floor
            if velocity.y < 0 { velocity.y = 0 }
        }
    }
}

/// The headless `--photo` timeline:
/// `T,dx,dy,dz,yawDeg,pitchDeg,sunDeg` followed by optional `key=value` items.
///
/// T is the run time (seconds) at which photo mode is entered. dx, dy, dz move the camera from
/// the view it started at, along that view's own axes kept level: x to the right, y up, z back
/// (so a negative dz moves forward). yawDeg and pitchDeg turn it (left and up positive), sunDeg
/// is the sun elevation. Trailing numbers may be left out. Keys: `fov`, `roll`, `az` (sun
/// direction), all in degrees; `aim=1` points the camera at the place it started before the turn
/// is applied; `save=T` saves a photo, `ui=T` writes a picture of the panel over the view, and
/// `exit=T` leaves photo mode, each at run time T.
public struct PhotoScript: Equatable, Sendable {
    public var enterAt: Double
    public var dx = 0.0, dy = 0.0, dz = 0.0
    public var yawDeg = 0.0, pitchDeg = 0.0
    public var sunElevationDeg: Double?
    public var sunAzimuthDeg: Double?
    public var fovDeg: Double?
    public var rollDeg: Double?
    public var aim = false
    public var saveAt: Double?
    public var panelShotAt: Double?
    public var exitAt: Double?

    /// Nil when the text is not a valid script (a bad number, an unknown key, an exit time
    /// that is not after the entry time).
    public init?(_ text: String) {
        let items = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        var numbers: [Double] = []
        var index = 0
        while index < items.count, !items[index].contains("=") {
            guard let value = Double(items[index]), value.isFinite else { return nil }
            numbers.append(value)
            index += 1
        }
        guard (1...7).contains(numbers.count) else { return nil }
        enterAt = numbers[0]
        guard enterAt >= 0 else { return nil }
        func number(_ i: Int) -> Double { i < numbers.count ? numbers[i] : 0 }
        dx = number(1)
        dy = number(2)
        dz = number(3)
        yawDeg = number(4)
        pitchDeg = number(5)
        if numbers.count > 6 { sunElevationDeg = numbers[6] }
        for item in items[index...] {
            let pair = item.split(separator: "=", omittingEmptySubsequences: false)
            guard pair.count == 2, let value = Double(pair[1].trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
            switch pair[0].trimmingCharacters(in: .whitespaces) {
            case "fov": fovDeg = value
            case "roll": rollDeg = value
            case "az": sunAzimuthDeg = value
            case "aim": aim = value != 0
            case "save": saveAt = value
            case "ui": panelShotAt = value
            case "exit": exitAt = value
            default: return nil
            }
        }
        if let exitAt, exitAt <= enterAt { return nil }
    }
}

public enum PhotoFileName {
    /// "Quiet Moon 2026-12-09 at 14.03.27.png" for the local time of `date`. When that name is
    /// taken (two photos in one second) it becomes "… 14.03.27 (2).png", then (3), and so on.
    public static func make(date: Date, timeZone: TimeZone = .current, isTaken: (String) -> Bool = { _ in false }) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stem = String(format: "Quiet Moon %04d-%02d-%02d at %02d.%02d.%02d",
                          c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        var name = stem + ".png"
        var copy = 2
        while isTaken(name) && copy < 10_000 {
            name = "\(stem) (\(copy)).png"
            copy += 1
        }
        return name
    }
}

/// What photo mode has to put back when it ends, and where it returns to. `Saved` is whatever
/// the host needs to restore (the sun, for one).
public struct PhotoSession<Saved> {
    /// Where photo mode was entered from, and so where leaving it goes back to.
    public enum Origin: Sendable { case playing, paused }

    public private(set) var origin: Origin?
    public private(set) var saved: Saved?

    public init() {}

    public var isActive: Bool { origin != nil }

    /// Starts a session. Returns false, keeping the first saved state, if one is already running:
    /// the state saved on entry is never overwritten by photo-mode values.
    public mutating func begin(from origin: Origin, saving: () -> Saved) -> Bool {
        guard self.origin == nil else { return false }
        self.origin = origin
        saved = saving()
        return true
    }

    /// Ends the session and hands back what to restore; nil when none is running.
    public mutating func end() -> (origin: Origin, saved: Saved)? {
        guard let origin, let saved else { return nil }
        self.origin = nil
        self.saved = nil
        return (origin, saved)
    }
}
