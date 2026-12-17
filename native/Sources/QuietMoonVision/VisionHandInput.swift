// Hand tracking for the immersive engine: ARKit's hand skeletons, boiled down
// once per frame to the two HandSamples the shared gesture code
// (QuietMoonCore/Hands) works from.
//
// Hand tracking needs the player's permission (NSHandsTrackingUsageDescription)
// and is not available in the simulator. It runs in its own ARKitSession, so a
// refusal leaves head tracking alone, and without it the app plays as before
// with a game controller. `-fake-hands` plays scripted hands instead, which is
// how the simulator and the screenshots exercise the gestures.

#if os(visionOS)
import ARKit
import Foundation
import simd
import QuietMoonCore

/// Whether this device (or run) can fly by hand at all, for menus and tips.
public enum MoonHands {
    /// `-fake-hands`: scripted hands instead of tracked ones.
    public static let scripted = ProcessInfo.processInfo.arguments.contains("-fake-hands")
    public static var isSupported: Bool { scripted || HandTrackingProvider.isSupported }

    /// Whether the hands can play: supported, and the player has not refused hand tracking.
    /// Not asked yet counts as yes, since the app asks the first time the Moon opens.
    public static func available() async -> Bool {
        if scripted { return true }
        guard HandTrackingProvider.isSupported else { return false }
        let status = await ARKitSession().queryAuthorization(for: [.handTracking])
        return status[.handTracking] != .denied
    }
}

final class VisionHandInput {
    private let session = ARKitSession()
    private let provider = HandTrackingProvider()
    private var script = ScriptedHands()
    /// Last measured thumb-to-index distance per hand (left, right), for frames where a fingertip hides the other.
    private var lastPinch = (left: ScriptedHands.openPinch, right: ScriptedHands.openPinch)

    init() {
        guard !MoonHands.scripted, HandTrackingProvider.isSupported else { return }
        Task { [session, provider] in
            // Asks the player the first time; a refusal just leaves the gestures off
            let answer = await session.requestAuthorization(for: [.handTracking])
            guard answer[.handTracking] == .allowed else {
                NSLog("QuietMoon: hand tracking was not allowed; hand controls are off")
                return
            }
            do {
                try await session.run([provider])
            } catch {
                NSLog("%@", "QuietMoon: hand tracking did not start: \(error)")
            }
        }
    }

    /// True once hands are being tracked (or scripted).
    var isRunning: Bool { MoonHands.scripted || provider.state == .running }

    func stop() {
        session.stop()
    }

    /// The hands now. `head` (tracking space) and `flying` only steer the scripted hands.
    func read(mode: GameMode, dt: Double, head: SIMD3<Double>, flying: Bool) -> HandsFrame {
        if MoonHands.scripted { return script.frame(mode: mode, dt: dt, head: head, flying: flying) }
        guard provider.state == .running else { return HandsFrame() }
        let anchors = provider.latestAnchors
        let left = Self.sample(anchors.leftHand, lastPinch: lastPinch.left)
        let right = Self.sample(anchors.rightHand, lastPinch: lastPinch.right)
        if let left { lastPinch.left = left.pinchDistance }
        if let right { lastPinch.right = right.pinchDistance }
        return HandsFrame(left: left, right: right)
    }

    /// Starts the scripted hands over (a new mode).
    func restartScript() {
        script = ScriptedHands()
    }

    /// The hand as a HandSample. While thumb and index touch, one often hides the other and ARKit
    /// marks it untracked: the hand still counts, with its estimated joints and the last measured
    /// pinch distance, so a held grab does not drop.
    private static func sample(_ anchor: HandAnchor?, lastPinch: Double) -> HandSample? {
        guard let anchor, anchor.isTracked, let skeleton = anchor.handSkeleton else { return nil }
        let thumb = skeleton.joint(.thumbTip), index = skeleton.joint(.indexFingerTip)
        let tipsSeen = thumb.isTracked && index.isTracked
        let origin = anchor.originFromAnchorTransform
        let thumbTip = (origin * thumb.anchorFromJointTransform).columns.3
        let indexTip = (origin * index.anchorFromJointTransform).columns.3
        let a = SIMD3<Double>(Double(thumbTip.x), Double(thumbTip.y), Double(thumbTip.z))
        let b = SIMD3<Double>(Double(indexTip.x), Double(indexTip.y), Double(indexTip.z))
        // The wrist's frame: tilting or twisting the hand turns it
        let turn = simd_quatf(simd_float3x3(
            simd_normalize(SIMD3(origin.columns.0.x, origin.columns.0.y, origin.columns.0.z)),
            simd_normalize(SIMD3(origin.columns.1.x, origin.columns.1.y, origin.columns.1.z)),
            simd_normalize(SIMD3(origin.columns.2.x, origin.columns.2.y, origin.columns.2.z))))
        return HandSample(position: (a + b) / 2, orientation: simd_quatd(vector: SIMD4<Double>(turn.vector)),
                          pinchDistance: tipsSeen ? simd_distance(a, b) : lastPinch)
    }
}

extension ControllerFrame {
    /// Something on the controller is being pushed or pressed.
    var isActive: Bool {
        connected && (leftStick != .zero || rightStick != .zero || leftTrigger > 0.05 || rightTrigger > 0.05
                      || leftShoulder || rightShoulder || !held.isEmpty || !pressed.isEmpty)
    }
}
#endif
