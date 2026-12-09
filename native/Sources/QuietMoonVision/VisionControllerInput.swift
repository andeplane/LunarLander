// Game controller polling for the immersive engine: one snapshot per frame
// with dead-zoned sticks, analog triggers, and the buttons that went down
// since the last frame. The per-mode mappings live with the engine.

#if os(visionOS)
import GameController
import QuietMoonCore

struct ControllerFrame {
    var connected = false
    var leftStick = SIMD2<Double>(0, 0)
    var rightStick = SIMD2<Double>(0, 0)
    var leftTrigger = 0.0
    var rightTrigger = 0.0
    var leftShoulder = false
    var rightShoulder = false
    /// Held buttons this frame.
    var held: Set<ControllerInput> = []
    /// Buttons that went down this frame (d-pad directions come through as dpadUp / dpadDown etc.).
    var pressed: Set<ControllerButton> = []
}

/// Digital buttons we look for edges on.
enum ControllerButton: Hashable {
    case a, b, x, y, menu, dpadUp, dpadDown, dpadLeft, dpadRight
}

final class VisionControllerInput {
    private var previous: Set<ControllerButton> = []
    static let deadZone = 0.15

    static func deadZoned(_ x: Float, _ y: Float) -> SIMD2<Double> {
        let v = SIMD2(Double(x), Double(y))
        let length = (v.x * v.x + v.y * v.y).squareRoot()
        guard length > deadZone else { return .zero }
        // Rescale so the stick still reaches full deflection
        return v / length * min(1, (length - deadZone) / (1 - deadZone))
    }

    func poll() -> ControllerFrame {
        var frame = ControllerFrame()
        guard let pad = GCController.current?.extendedGamepad else {
            previous = []
            return frame
        }
        frame.connected = true
        frame.leftStick = Self.deadZoned(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
        frame.rightStick = Self.deadZoned(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value)
        frame.leftTrigger = Double(pad.leftTrigger.value)
        frame.rightTrigger = Double(pad.rightTrigger.value)
        frame.leftShoulder = pad.leftShoulder.isPressed
        frame.rightShoulder = pad.rightShoulder.isPressed
        var down: Set<ControllerButton> = []
        if pad.buttonA.isPressed { down.insert(.a); frame.held.insert(.buttonA) }
        if pad.buttonB.isPressed { down.insert(.b); frame.held.insert(.buttonB) }
        if pad.buttonX.isPressed { down.insert(.x); frame.held.insert(.buttonX) }
        if pad.buttonY.isPressed { down.insert(.y); frame.held.insert(.buttonY) }
        if pad.buttonMenu.isPressed || pad.buttonOptions?.isPressed == true { down.insert(.menu) }
        if pad.dpad.up.isPressed { down.insert(.dpadUp) }
        if pad.dpad.down.isPressed { down.insert(.dpadDown) }
        if pad.dpad.left.isPressed { down.insert(.dpadLeft) }
        if pad.dpad.right.isPressed { down.insert(.dpadRight) }
        frame.pressed = down.subtracting(previous)
        previous = down
        return frame
    }

    /// Lander mapping: sticks tilt and yaw, triggers throttle, A confirm, B hover hold, X cut, Y restart.
    static func landerInput(_ c: ControllerFrame, phase: LanderPhase, invertTilt: Bool) -> LanderInput {
        var input = LanderInput()
        guard c.connected else { return input }
        input.tiltXAxis = c.leftStick.x
        input.tiltYAxis = c.leftStick.y * (invertTilt ? -1 : 1)
        input.yawAxis = -c.rightStick.x
        input.throttleUp = c.rightTrigger > 0.2
        input.throttleDown = c.leftTrigger > 0.2
        input.fullThrust = c.rightShoulder && phase == .flying
        input.confirm = c.pressed.contains(.a)
        input.hoverToggle = c.pressed.contains(.b)
        input.cut = c.pressed.contains(.x)
        input.restart = c.pressed.contains(.y)
        return input
    }
}
#endif
