// Hand-gesture controls for headset hosts, platform-free so the Mac can test them.
//
// The host turns each tracked hand into a HandSample (where the pinch point is,
// how the hand is turned, how far apart thumb and index finger are) once per
// frame. HandControls turns those into the same commands a game controller
// gives:
//
//   lander   pinch and hold the main hand (right) and tilt it: the lander tilts
//            the same way, twisting it yaws. Pinch and hold the other hand and
//            raise or lower it: the throttle lever. A short pinch of the other
//            hand toggles hover hold; any short pinch begins the descent.
//   explore  pinch the main hand and push it where you want to go; the further,
//            the faster. Pinch the other hand and move it sideways to turn.
//   rover    pinch both hands and hold them like a steering wheel: turn it to
//            steer, push it forward to drive, pull it back to brake and reverse.
//            One hand alone works as a small joystick.
//   all      two quick pinches of the same hand pause.
//
// A pinch only counts once the hand has been seen open, so the pinch that
// pressed a button in a menu never grabs a control.

import Foundation
import simd

/// One hand as the tracker saw it this frame, in the seat's tracking space:
/// x to the right, y up, -z ahead, in metres.
public struct HandSample: Sendable {
    /// The pinch point: midway between the tips of the thumb and the index finger.
    public var position: SIMD3<Double>
    /// How the hand is turned. Only changes since a grab began are used, so any fixed hand frame will do.
    public var orientation: simd_quatd
    /// Distance between the tips of the thumb and the index finger.
    public var pinchDistance: Double

    public init(position: SIMD3<Double>, orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]),
                pinchDistance: Double) {
        self.position = position
        self.orientation = orientation
        self.pinchDistance = pinchDistance
    }
}

/// Both hands for one frame; nil while a hand is not tracked.
public struct HandsFrame: Sendable {
    public var left: HandSample?
    public var right: HandSample?
    public init(left: HandSample? = nil, right: HandSample? = nil) {
        self.left = left
        self.right = right
    }
}

/// How the main hand steers the lander.
public enum HandSteering: String, Codable, Sendable, CaseIterable {
    /// Tilt the hand and the lander tilts the same way.
    case tilt
    /// Move the hand like the top of a joystick.
    case move
}

/// Distances in metres, angles in radians, times in seconds.
public struct HandControlConfig: Sendable {
    /// Thumb and index tips closer than this start a pinch...
    public var pinchOn = 0.018
    /// ...and further apart than this end it.
    public var pinchOff = 0.032
    /// A pinch this short that hardly moved is a tap.
    public var tapMaxDuration = 0.3
    public var tapMaxTravel = 0.03
    /// While the lander waits for a pinch (briefing, after touchdown) nothing else uses one, so a slow pinch counts too.
    public var confirmMaxDuration = 1.0
    /// Two taps of one hand this close together (release to release) are a double tap.
    public var doubleTapWindow = 0.5
    /// A hand that drops out of tracking keeps its grab this long.
    public var trackingGrace = 0.3
    /// Time constant of the smoothing on a grabbed hand (0 turns it off).
    public var smoothing = 0.05

    // Lander
    public var tiltFullAngle = 30 * Double.pi / 180
    public var tiltDeadAngle = 3 * Double.pi / 180
    public var yawFullAngle = 35 * Double.pi / 180
    public var yawDeadAngle = 9 * Double.pi / 180
    public var stickFullTravel = 0.08
    public var stickDeadTravel = 0.012
    /// Hand travel from an idle to a full throttle lever.
    public var throttleTravel = 0.25
    public var throttleDeadTravel = 0.01

    // Explore
    public var flyFullTravel = 0.12
    public var flyDeadTravel = 0.02
    /// Pushing this far boosts.
    public var flyBoostTravel = 0.22
    public var turnFullTravel = 0.10
    public var turnDeadTravel = 0.02

    // Rover
    public var wheelFullAngle = 35 * Double.pi / 180
    public var wheelDeadAngle = 3 * Double.pi / 180
    public var driveFullTravel = 0.10
    public var driveDeadTravel = 0.015

    public init() {}
}

/// A pinch that is being held.
public struct HandGrab: Sendable {
    /// The hand when the pinch began.
    public let start: HandSample
    /// The hand now, lightly smoothed.
    public internal(set) var current: HandSample
    public internal(set) var duration = 0.0

    /// How far the pinch point has moved since the grab began.
    public var travel: SIMD3<Double> { current.position - start.position }
    /// How the hand has turned since the grab began, as a rotation vector in the tracking space
    /// (x: pitch up, y: yaw left, z: roll left).
    public var rotation: SIMD3<Double> { rotationVector(current.orientation * start.orientation.inverse) }
}

/// Axis × angle (radians) of a rotation, the short way round.
public func rotationVector(_ rotation: simd_quatd) -> SIMD3<Double> {
    var q = rotation
    if q.real < 0 { q = simd_quatd(real: -q.real, imag: -q.imag) }
    let sinHalf = simd_length(q.imag)
    guard sinHalf > 1e-9 else { return .zero }
    return q.imag * (2 * atan2(sinHalf, q.real) / sinHalf)
}

/// Follows one hand's pinch: open, held (a grab) or tapped.
struct PinchTracker {
    private(set) var grab: HandGrab?
    /// False until the hand has been seen open: a pinch carried over from a menu does not grab.
    private var armed = false
    private var maxTravel = 0.0
    private var lostFor = 0.0

    mutating func reset() {
        self = PinchTracker()
    }

    /// True while the held pinch could still end as a tap: short so far and hardly moved.
    func mayBecomeTap(config: HandControlConfig) -> Bool {
        guard let grab else { return false }
        return grab.duration <= config.tapMaxDuration && maxTravel <= config.tapMaxTravel
    }

    /// Feeds one frame. Returns true when a tap finished this frame.
    mutating func update(_ sample: HandSample?, dt: Double, config: HandControlConfig) -> Bool {
        guard let sample else {
            // A hand that was out of view may come back already pinched: it must be seen open again
            // before it grabs. A grab rides out a short dropout.
            lostFor += dt
            if grab != nil { grab?.duration += dt }
            if lostFor > config.trackingGrace {
                grab = nil
                armed = false
            }
            return false
        }
        lostFor = 0
        if let held = grab {
            if sample.pinchDistance > config.pinchOff {
                grab = nil
                return held.duration <= config.tapMaxDuration && maxTravel <= config.tapMaxTravel
            }
            let k = config.smoothing > 0 ? 1 - exp(-dt / config.smoothing) : 1
            var current = held.current
            current.position += (sample.position - current.position) * k
            current.orientation = simd_slerp(current.orientation, sample.orientation, k)
            current.pinchDistance = sample.pinchDistance
            grab?.current = current
            grab?.duration += dt
            maxTravel = max(maxTravel, simd_length(sample.position - held.start.position))
            return false
        }
        if !armed {
            if sample.pinchDistance > config.pinchOff { armed = true }
            return false
        }
        if sample.pinchDistance < config.pinchOn {
            grab = HandGrab(start: sample, current: sample)
            maxTravel = 0
        }
        return false
    }
}

public struct LanderHandCommand: Sendable {
    /// + rolls right, + pitches forward, + yaws left: the lander's AttitudeCommand axes, each -1...1.
    public var tiltX = 0.0, tiltY = 0.0, yaw = 0.0
    /// The throttle lever while the lever hand has moved it; nil leaves the lever alone.
    public var throttle: Double?
    public var confirm = false, hoverToggle = false, pause = false
    public init() {}
}

public struct ExploreHandCommand: Sendable {
    /// Wished direction in the rig's frame (x right, y up, -z ahead); its length is the speed, 0...1.
    public var move = SIMD3<Double>(repeating: 0)
    public var boost = false
    /// + turns right, like a stick's x axis, -1...1.
    public var turn = 0.0
    public var pause = false
    public init() {}
}

public struct RoverHandCommand: Sendable {
    /// + steers left and + drives forward, as RoverBody takes them, each -1...1.
    public var steer = 0.0, throttle = 0.0
    public var toggleView = false, pause = false
    public init() {}
}

public final class HandControls {
    public var config = HandControlConfig()
    /// Left-handed play: the left hand becomes the main hand.
    public var swapHands = false

    private var leftTracker = PinchTracker()
    private var rightTracker = PinchTracker()
    private enum Side { case left, right }
    private var pendingTap: (side: Side, age: Double)?

    // Lander throttle lever
    private var leverAtGrab: Double?
    private var leverMoved = false
    /// The hand moved while its pinch could still have been a tap: that drift is not applied.
    private var leverHeldBack = false
    /// The lever value the last lander command stood at (for the guide).
    private var leverNow = 0.0
    /// Whether the last lander frame was in flight: pinches do not carry over a touchdown.
    private var wasFlying = false

    // Rover
    private enum Drive {
        case none
        case wheel(centre: SIMD3<Double>, angle: Double)
        case stick(Side, origin: SIMD3<Double>)
    }
    private var drive = Drive.none

    public init() {}

    /// The hands' grabs after the last update.
    public var leftGrab: HandGrab? { leftTracker.grab }
    public var rightGrab: HandGrab? { rightTracker.grab }
    /// The steering hand (right unless swapped).
    public var mainGrab: HandGrab? { swapHands ? leftTracker.grab : rightTracker.grab }
    /// The other hand: throttle lever, turning.
    public var offGrab: HandGrab? { swapHands ? rightTracker.grab : leftTracker.grab }

    /// Forgets every grab and tap (pause, a new mode). Hands must open before they grab again.
    public func reset() {
        leftTracker.reset()
        rightTracker.reset()
        pendingTap = nil
        leverAtGrab = nil
        leverMoved = false
        leverHeldBack = false
        wasFlying = false
        drive = .none
    }

    // MARK: Pinches and taps

    private struct Taps {
        var main = false, off = false, twice = false
    }

    private func step(_ frame: HandsFrame, dt: Double, slowTaps: Bool = false) -> Taps {
        var config = config
        if slowTaps { config.tapMaxDuration = max(config.tapMaxDuration, config.confirmMaxDuration) }
        let leftTapped = leftTracker.update(frame.left, dt: dt, config: config)
        let rightTapped = rightTracker.update(frame.right, dt: dt, config: config)
        var singles: [Side] = []
        var taps = Taps()
        if pendingTap != nil { pendingTap?.age += dt }
        for (side, tapped) in [(Side.left, leftTapped), (Side.right, rightTapped)] where tapped {
            if let pending = pendingTap, pending.side == side, pending.age <= config.doubleTapWindow {
                taps.twice = true
                pendingTap = nil
            } else {
                if let pending = pendingTap { singles.append(pending.side) }
                pendingTap = (side, 0)
            }
        }
        if let pending = pendingTap, pending.age > config.doubleTapWindow {
            singles.append(pending.side)
            pendingTap = nil
        }
        let mainSide: Side = swapHands ? .left : .right
        for side in singles {
            if side == mainSide { taps.main = true } else { taps.off = true }
        }
        return taps
    }

    /// Dead zone, then linear up to ±1 at `full`.
    static func axis(_ value: Double, dead: Double, full: Double) -> Double {
        let magnitude = abs(value)
        guard magnitude > dead, full > dead else { return 0 }
        return (value < 0 ? -1 : 1) * min(1, (magnitude - dead) / (full - dead))
    }

    // MARK: Lander

    /// `flying` is false in the briefing and after touchdown, when a tap confirms instead.
    /// `throttle` is where the lever (or the hover hold) stands now, so a grab picks it up without a jump.
    public func lander(_ frame: HandsFrame, dt: Double, flying: Bool, throttle: Double,
                       steering: HandSteering = .tilt) -> LanderHandCommand {
        if wasFlying && !flying {
            // A pinch held through the touchdown must not read as "next mission" when it lets go
            leftTracker.reset()
            rightTracker.reset()
            pendingTap = nil
        }
        wasFlying = flying
        let taps = step(frame, dt: dt, slowTaps: !flying)
        var command = LanderHandCommand()
        command.pause = taps.twice
        guard flying else {
            command.confirm = taps.main || taps.off
            if command.confirm {
                // One confirm per pinch: a tap of the other hand still waiting to count must not
                // also skip the next briefing, and the hands open before the next one
                leftTracker.reset()
                rightTracker.reset()
                pendingTap = nil
            }
            leverAtGrab = nil
            leverMoved = false
            leverHeldBack = false
            return command
        }
        command.hoverToggle = taps.off
        if let grab = mainGrab {
            let turned = grab.rotation
            command.yaw = Self.axis(turned.y, dead: config.yawDeadAngle, full: config.yawFullAngle)
            switch steering {
            case .tilt:
                command.tiltY = Self.axis(-turned.x, dead: config.tiltDeadAngle, full: config.tiltFullAngle)
                command.tiltX = Self.axis(-turned.z, dead: config.tiltDeadAngle, full: config.tiltFullAngle)
            case .move:
                let moved = grab.travel
                command.tiltX = Self.axis(moved.x, dead: config.stickDeadTravel, full: config.stickFullTravel)
                command.tiltY = Self.axis(-moved.z, dead: config.stickDeadTravel, full: config.stickFullTravel)
            }
        }
        if let grab = offGrab {
            var base = leverAtGrab ?? min(max(throttle, 0), 1)
            let rise = grab.travel.y
            // While the pinch could still end as a tap (hover hold) the lever stays put, so a tap's wobble
            // cannot nudge the throttle and switch the hover hold off just before the tap switches it
            let tapping = (swapHands ? rightTracker : leftTracker).mayBecomeTap(config: config)
            let past = abs(rise) > config.throttleDeadTravel
            let live = past ? (rise - (rise < 0 ? -1 : 1) * config.throttleDeadTravel) / config.throttleTravel : 0
            if past && tapping { leverHeldBack = true }
            if past && !tapping && !leverMoved {
                leverMoved = true
                // The lever is taken from where it stands: what the hand drifted while the pinch could
                // still have been a tap does not land on the throttle in one frame
                if leverHeldBack { base -= live }
            }
            var lever = base + live
            // Past either end the lever slides along with the hand, so coming back responds at once
            if lever > 1 { base -= lever - 1; lever = 1 }
            if lever < 0 { base -= lever; lever = 0 }
            leverAtGrab = base
            leverNow = lever
            if leverMoved { command.throttle = lever }
        } else {
            leverAtGrab = nil
            leverMoved = false
            leverHeldBack = false
        }
        return command
    }

    // MARK: Explore

    public func explore(_ frame: HandsFrame, dt: Double) -> ExploreHandCommand {
        let taps = step(frame, dt: dt)
        var command = ExploreHandCommand()
        command.pause = taps.twice
        if let grab = mainGrab {
            let pushed = grab.travel
            let distance = simd_length(pushed)
            if distance > config.flyDeadTravel {
                let speed = min(1, (distance - config.flyDeadTravel) / (config.flyFullTravel - config.flyDeadTravel))
                command.move = pushed / distance * speed
                command.boost = distance > config.flyBoostTravel
            }
        }
        if let grab = offGrab {
            command.turn = Self.axis(grab.travel.x, dead: config.turnDeadTravel, full: config.turnFullTravel)
        }
        return command
    }

    // MARK: Rover

    public func rover(_ frame: HandsFrame, dt: Double) -> RoverHandCommand {
        let taps = step(frame, dt: dt)
        var command = RoverHandCommand()
        command.pause = taps.twice
        command.toggleView = taps.off
        switch (leftTracker.grab, rightTracker.grab) {
        case let (left?, right?):
            // Both hands on the wheel: its turn steers, pushing it away drives
            let across = right.current.position - left.current.position
            let middle = (left.current.position + right.current.position) / 2
            let angle = atan2(across.y, (across.x * across.x + across.z * across.z).squareRoot())
            // Steering and driving are measured from how the wheel was taken, so uneven hands do not steer
            var centre = middle, start = angle
            if case .wheel(let heldCentre, let heldAngle) = drive { centre = heldCentre; start = heldAngle }
            drive = .wheel(centre: centre, angle: start)
            command.steer = Self.axis(angle - start, dead: config.wheelDeadAngle, full: config.wheelFullAngle)
            command.throttle = Self.axis(centre.z - middle.z, dead: config.driveDeadTravel, full: config.driveFullTravel)
        case let (left?, nil):
            command = stick(.left, left, command)
        case let (nil, right?):
            command = stick(.right, right, command)
        case (nil, nil):
            drive = .none
        }
        return command
    }

    /// One hand as a joystick, measured from where it was when it took over alone.
    private func stick(_ side: Side, _ grab: HandGrab, _ base: RoverHandCommand) -> RoverHandCommand {
        var origin = grab.current.position
        if case .stick(let held, let from) = drive, held == side { origin = from }
        drive = .stick(side, origin: origin)
        var command = base
        let moved = grab.current.position - origin
        command.steer = Self.axis(-moved.x, dead: config.driveDeadTravel, full: config.driveFullTravel)
        command.throttle = Self.axis(-moved.z, dead: config.driveDeadTravel, full: config.driveFullTravel)
        return command
    }

    // MARK: Guides

    /// What to draw by the hands so the player sees what they hold (see HandGuides.swift).
    var guideState: GuideState {
        var state = GuideState(main: mainGrab, off: offGrab, left: leftTracker.grab, right: rightTracker.grab,
                               offIsLeft: !swapHands)
        if let base = leverAtGrab { state.lever = (base, leverNow) }
        switch drive {
        case .none: break
        case .wheel(let centre, _): state.wheelCentre = centre
        case .stick(_, let origin): state.stickOrigin = origin
        }
        return state
    }

    struct GuideState {
        var main: HandGrab?, off: HandGrab?, left: HandGrab?, right: HandGrab?
        var offIsLeft: Bool
        /// Lever value at the grab point and now.
        var lever: (base: Double, now: Double)?
        var wheelCentre: SIMD3<Double>?
        var stickOrigin: SIMD3<Double>?
    }
}
