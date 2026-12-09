// Kaia on foot on the Mac: W/A/S/D walk, Shift lopes, Space hops, the mouse
// looks (click to capture it) and the arrow keys turn the head. Any campaign
// phase can put the player on foot with startOnFoot and draw the walker's
// camera from its update.

import Foundation
import QuietMoonCore
import QuietMoonRender
import simd

extension GameController {
    /// Puts the player on foot at `position` (feet), facing `yaw` (Explore convention).
    func startOnFoot(at position: SIMD3<Double>, yaw: Double) {
        var walker = OnFootWalker(position: position, yaw: yaw)
        walker.pitch = -0.08
        onFoot = walker
        exploring = false
        driving = false
        orbiting = false
    }

    func stopOnFoot() {
        onFoot = nil
        setMouseCapture(false)
    }

    /// Mouse look while the pointer is captured.
    func onFootLook(dx: Double, dy: Double) {
        let k = 0.002 * front.settings.mouseSensitivity
        onFoot?.look(dYaw: -dx * k, dPitch: -dy * k * (front.settings.invertY ? -1 : 1))
    }

    /// Steps the walker from the keys (or `script`, for unattended runs) and returns its camera.
    /// `blocked` keeps the feet out of props (the mirror frame, the lander's legs).
    func stepOnFoot(dt: Double, script: OnFootInput? = nil, blocked: ((Double, Double) -> Bool)? = nil) -> Camera {
        guard var walker = onFoot else { return Camera() }
        if dt > 0 {
            var input = OnFootInput()
            if let script {
                input = script
            } else {
                input.forward = (keys.isDown(Key.w) ? 1 : 0) - (keys.isDown(Key.s) ? 1 : 0)
                input.strafe = (keys.isDown(Key.d) ? 1 : 0) - (keys.isDown(Key.a) ? 1 : 0)
                input.lope = keys.isDown(Key.shift) || keys.isDown(Key.rightShift)
                input.jump = keys.isDown(Key.space)
                let turn = 1.6 * dt, tilt = 1.2 * dt
                walker.look(dYaw: (keys.isDown(Key.left) ? turn : 0) - (keys.isDown(Key.right) ? turn : 0),
                            dPitch: (keys.isDown(Key.up) ? tilt : 0) - (keys.isDown(Key.down) ? tilt : 0))
            }
            // Fixed 120 Hz sub-steps keep the hops the same at any frame rate
            var left = min(dt, 0.1)
            while left > 1e-6 {
                let h = min(left, 1.0 / 120)
                walker.step(input: input, dt: h, groundHeight: { [sampler] x, z in sampler.height(x, z) }, blocked: blocked)
                left -= h
            }
            onFoot = walker
        }
        var cam = Camera()
        cam.fovYRadians = 70 * .pi / 180
        cam.near = 0.05
        cam.position = walker.eye
        cam.orientation = simd_quatd(angle: walker.yaw, axis: [0, 1, 0]) * simd_quatd(angle: walker.pitch, axis: [1, 0, 0])
        return cam
    }
}
