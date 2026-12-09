// GameController's side of the trail phase (TrailMode): starting it on the rover, the per-frame
// hook that steps the phase and dresses the scene, and the HUD laid over headless snapshots.

import CoreGraphics
import Foundation
import QuietMoonCore
import QuietMoonRender
import SwiftUI

extension GameController {
    /// Starts phase 2 from `checkpoint` with the buggy on the line east of the Plover (which
    /// stands where the lander game's pad is, until the campaign gives the real landing site).
    func startTrail(_ checkpoint: TrailPhase.Checkpoint) {
        let plover = SIMD2(game.pad.x, game.pad.z)
        let mode = TrailMode(plover: plover, sampler: sampler, autoplay: options.autoplay, checkpoint: checkpoint, hud: trailHUD)
        trail = mode
        if !driving { setDriving(true) }
        let spot = trailSpawn(mode)
        placeRover(at: spot, yaw: -mode.spawnBearing * .pi / 180)
    }

    private func trailSpawn(_ mode: TrailMode) -> SIMD3<Double> {
        let s = mode.spawn
        return RoverParking.spot(nearX: s.x, z: s.y) { [sampler] in sampler.height($0, $1) }
    }

    /// Per frame while the trail runs: steps the phase, puts the props in the scene, lights the sky
    /// from the story clock and hides the lander game's own LM (the Plover is a prop).
    func trailFrame(_ scene: inout SceneState, dt: Double, time: Double, frozen: Bool) {
        guard let trail else { return }
        if !frozen { _ = trail.update(rover: rover, dt: dt, time: time) }
        scene.props += trail.props(rover: rover)
        scene.landerPosition = nil
        scene.drawLander = false
        trail.light(&renderer.lighting, at: rover?.position ?? scene.camera.position, sunOverride: options.sunElevationDeg)
        trail.publishHUD(rover: rover, dt: frozen ? 0 : dt)
        if options.offscreen, !frozen { trailHeadlessShots(trail, time: time) }
    }

    /// --trail-shots: a snapshot a moment after each clue card opens (the HUD is composited in).
    private func trailHeadlessShots(_ trail: TrailMode, time: Double) {
        guard options.trailShots, let last = trail.clueLog.last, last.time > trailShotLogged else { return }
        trailShotLogged = last.time
        queueSnapshot(at: time + 0.6)
        // And one of the scene itself once the card is closed again
        queueSnapshot(at: time + trail.cardSeconds + 1.5)
    }

    /// The trail HUD (and the rover HUD under it) as an image, for headless snapshots.
    func trailHUDImage(width: Int, height: Int) -> CGImage? {
        guard trail != nil, width > 0, height > 0 else { return nil }
        let points = 1440.0
        let scale = Double(width) / points
        let model = trailHUD
        let rover = hud
        return MainActor.assumeIsolated {
            let size = CGSize(width: points, height: Double(height) / scale)
            let content = ZStack {
                HUDView(model: rover)
                TrailHUDView(model: model)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = scale
            renderer.isOpaque = false
            return renderer.cgImage
        }
    }
}
