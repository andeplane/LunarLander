// The Fly the Lander glue between GameController and the lander screens and
// instruments: the mission picker flow, button clicks, the per-frame pad
// designator, and the headless helpers (--hud-snapshot, --missions, --controls,
// --demo-scores, --stage, --snapshot-agl). GameController calls in through
// one-line hooks; the rules themselves live in QuietMoonCore and are tested there.

import AppKit
import ImageIO
import QuietMoonCore
import QuietMoonRender
import SwiftUI
import simd

/// Projected markers, refreshed every frame (the rest of the HUD is published at 10 Hz).
struct LanderOverlayData: Equatable {
    var pad: PadDesignator?
    /// Distance label under the pad marker or arrow.
    var padDistance = ""
}

final class LanderOverlayModel: ObservableObject {
    @Published var data = LanderOverlayData()
}

extension GameController {
    // MARK: Mission picker and screen buttons

    /// The picker owns the keyboard: only in the lander, and not under a menu.
    var missionPickerActive: Bool {
        landerScreens.pickerOpen && front.screen == .playing && !exploring && !driving
    }

    func setUpLanderScreens() {
        let screens = landerScreens
        screens.pickerChanged = { [weak self] open in self?.front.missionPickerOpen = open }
        screens.selectMission = { [weak self] index in
            guard let self, let card = screens.cards[safe: index], !card.locked else { return }
            // The picker already holds a fresh briefing of the current mission: skip the second pad search
            if index != game.missionIndex || game.phase != .briefing {
                game.startMission(index)
                renderer.effects.reset()
            }
            screens.pickerOpen = false
            focusGame()
        }
        screens.backToMenu = { [weak self] in
            screens.pickerOpen = false
            self?.front.mainMenu()
        }
        screens.showMissions = { [weak self] in
            guard let self else { return }
            openMissionPicker(preferred: game.missionIndex)
        }
        screens.confirm = { [weak self] in
            screens.clickedConfirm = true
            self?.focusGame()
        }
        screens.retry = { [weak self] in
            screens.clickedRestart = true
            self?.focusGame()
        }
        setUpLanderHeadless()
    }

    /// Opens the mission picker (web LanderMode.showMissionSelect). No craft is in play behind
    /// it: the game goes back to a fresh, silent briefing state in the cockpit (`reset` is off
    /// only when the caller has just started the mission itself).
    func openMissionPicker(preferred: Int? = nil, reset: Bool = true) {
        if reset {
            game.startMission(game.missionIndex)
            renderer.effects.reset()
        }
        let cards = MissionSelect.cards(scores: game.highScores)
        landerScreens.cards = cards
        landerScreens.highlight = MissionSelect.initialHighlight(cards: cards, preferred: preferred)
        landerScreens.clickedConfirm = false
        landerScreens.clickedRestart = false
        landerScreens.pickerOpen = true
        focusGame()
    }

    /// Arrow keys move the highlight, Return or Space opens that mission's briefing.
    func handleMissionPickerKeys(_ pressed: Set<UInt16>) {
        let screens = landerScreens
        let dx = (pressed.contains(Key.right) ? 1 : 0) - (pressed.contains(Key.left) ? 1 : 0)
        let dy = (pressed.contains(Key.down) ? 1 : 0) - (pressed.contains(Key.up) ? 1 : 0)
        if dx != 0 || dy != 0 {
            let next = MissionSelect.move(from: screens.highlight, dx: dx, dy: dy, cards: screens.cards)
            if next != screens.highlight { screens.highlight = next }
        }
        if pressed.contains(Key.returnKey) || pressed.contains(Key.space) { screens.selectMission(screens.highlight) }
    }

    /// Esc on the picker goes back to the main menu. Returns true when it handled the key.
    func closeMissionPickerToMenu() -> Bool {
        guard missionPickerActive else { return false }
        landerScreens.backToMenu()
        return true
    }

    /// Folds button clicks into the frame's input, and keeps Return from advancing after a crash
    /// (Next Mission is off then; R or the Retry button restarts).
    func applyLanderScreenClicks(to input: inout LanderInput) {
        if landerScreens.clickedConfirm { input.confirm = true }
        if landerScreens.clickedRestart { input.restart = true }
        landerScreens.clickedConfirm = false
        landerScreens.clickedRestart = false
        if game.phase == .debrief && !game.canAdvance { input.confirm = false }
    }

    // MARK: Projected markers

    /// Where the amber impact reticle goes this frame; nil outside a lander flight and
    /// whenever the craft is not sinking fast enough to need it.
    func landerImpactPoint() -> SIMD3<Double>? {
        guard front.screen == .playing, !exploring, !driving, !landerScreens.pickerOpen else { return nil }
        return game.impactPoint
    }

    /// Pad designator for this frame's camera: ◇ over the pad while it is in view, otherwise an
    /// arrow on the screen edge toward it. Published only when it changes.
    func updateLanderOverlay(camera: Camera, aspect: Double) {
        var data = LanderOverlayData()
        let inLander = front.screen == .playing && !exploring && !driving && !landerScreens.pickerOpen
        if inLander && (game.phase == .flying || game.phase == .landed) {
            let view = ProjectionCamera(position: camera.position, orientation: camera.orientation,
                                        fovYRadians: camera.fovYRadians, aspect: aspect)
            let pad = SIMD3<Double>(game.pad.x, game.pad.y, game.pad.z)
            let screen = view.project(pad, planetRadius: renderer.lighting.planetRadius)
            let dx = pad.x - camera.position.x, dz = pad.z - camera.position.z
            data.pad = PadDesignator.make(screen: screen, bearing: bearingRelativeToHeading(x: dx, z: dz, heading: view.heading))
            // The label is the lander's distance (the PAD readout), not the camera's
            let lx = pad.x - game.body.position.x, lz = pad.z - game.body.position.z
            data.padDistance = LanderInstrumentMath.distanceLabel((lx * lx + lz * lz).squareRoot())
        }
        if data != hud.landerOverlay.data { hud.landerOverlay.data = data }
    }
}

// MARK: Headless helpers

extension GameController {
    /// --demo-scores, --missions, --controls and --stage (see the App.swift header).
    func setUpLanderHeadless() {
        if !options.demoScores.isEmpty {
            // Kept in memory for this run: the player's saved scores are neither read nor written
            let store = HighScoreStore(storage: InMemoryScoreStorage())
            for (mission, score, stars) in options.demoScores { store.record(mission: mission, score: score, stars: stars) }
            game.highScores = store
        }
        landerScreens.pendingAGLSnapshots = options.snapshotAGL.sorted(by: >)
        if let stage = options.stage { stageLander(stage) }
        if options.missions { openMissionPicker() }
        if options.showControls { front.showControls = true }
    }

    /// Puts the lander somewhere worth a screenshot before launch:
    ///   drop    60 m above the pad, engine off: a crash and its debrief within seconds
    ///   final   30 m above the pad, sinking: with --autoplay a landing within seconds
    ///   hold    the mission spawn, hover hold engaged after launch
    ///   turned  the mission spawn facing away from the pad (edge arrow), hover hold engaged
    ///   slope   9 m above steep ground near the pad, hover hold engaged
    private func stageLander(_ stage: String) {
        let body = game.body
        let pad = SIMD3<Double>(game.pad.x, game.pad.y, game.pad.z)
        let heading = body.heading
        let cruise = SIMD3<Double>(-sin(heading) * game.mission.spawnHorizontalSpeed, -game.mission.spawnDescentRate,
                                   -cos(heading) * game.mission.spawnHorizontalSpeed)
        switch stage {
        case "drop":
            body.spawn(position: pad + SIMD3(0, LanderConfig.gearHeight + 60, 0), yawHeading: heading, velocity: .zero,
                       fuelCapacityKg: game.fuelCapacityKg)
        case "final":
            body.spawn(position: pad + SIMD3(6, LanderConfig.gearHeight + 30, 4), yawHeading: heading, velocity: [0, -3, 0],
                       fuelCapacityKg: game.fuelCapacityKg)
        case "turned":
            body.spawn(position: body.position, yawHeading: heading + 115 * .pi / 180, velocity: cruise,
                       fuelCapacityKg: game.fuelCapacityKg)
        case "slope":
            // Steepest spot on rings around the pad, up to a slope the hover can sit over
            var best = (slope: 0.0, x: pad.x, z: pad.z)
            for ring in stride(from: 30.0, through: 400, by: 10) {
                for step in 0..<24 {
                    let a = Double(step) / 24 * 2 * Double.pi
                    let x = pad.x + cos(a) * ring, z = pad.z + sin(a) * ring
                    let s = sampler.slope(x, z)
                    if s > best.slope && s < 28 { best = (s, x, z) }
                }
            }
            body.spawn(position: [best.x, sampler.height(best.x, best.z) + LanderConfig.gearHeight + 9, best.z],
                       yawHeading: heading, velocity: .zero, fuelCapacityKg: game.fuelCapacityKg)
            print(String(format: "STAGE slope=%.1f at %.0f,%.0f", best.slope, best.x, best.z))
        default: break
        }
    }

    /// Per-frame part of --stage: launches without the autopilot and engages hover hold where the stage wants it.
    func applyLanderStage(_ input: inout LanderInput, time: Double) {
        guard let stage = options.stage, !exploring, !driving, !landerScreens.pickerOpen else { return }
        if !options.autoplay {
            // The frame loop drops this until the ground under the lander has streamed in
            if game.phase == .briefing && time > 2 { input.confirm = true }
            if let name = options.camera, time >= options.cameraAt,
               let wanted = LanderCameraMode.allCases.first(where: { "\($0)" == name }), game.cameraMode != wanted {
                input.cameraCycle = true
            }
        }
        if ["hold", "turned", "slope"].contains(stage) && game.phase == .flying && !game.body.engine.hoverHoldUsed {
            input.hoverToggle = true
        }
    }

    /// --snapshot-agl: file names for the heights the flying lander has just sunk below.
    func dueLanderSnapshots() -> [URL] {
        guard game.phase == .flying else { return [] }
        var urls: [URL] = []
        while let next = landerScreens.pendingAGLSnapshots.first, game.body.altitudeAGL < next {
            landerScreens.pendingAGLSnapshots.removeFirst()
            urls.append(URL(fileURLWithPath: options.snapshotDir).appendingPathComponent(String(format: "qm_agl_%03.0f.png", next)))
        }
        return urls
    }

    /// --hud-snapshot: draws the SwiftUI HUD, lander screens and menus over a snapshot PNG.
    /// ImageRenderer rasterises the views in memory; no window is created.
    func finishSnapshot(_ url: URL) {
        guard options.hudSnapshot else { return }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let frame = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let width = frame.width, height = frame.height
        // Lay the HUD out as the default 1440-point-wide window would
        let scale = CGFloat(width) / 1440
        let size = CGSize(width: 1440, height: CGFloat(height) / scale)
        let overlay: CGImage? = MainActor.assumeIsolated {
            let views = ZStack {
                HUDView(model: hud)
                LanderScreensView(hud: hud, model: landerScreens)
                HelpOverlay(model: front)
                TrailHUDView(model: trailHUD)
                LowRoadHUDView(model: lowRoadHUD)
                CampaignHUDView(model: campaign.hud)
                FrontEndView(model: front)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.landerStillFrame, true)
            let renderer = ImageRenderer(content: views)
            renderer.scale = scale
            renderer.isOpaque = false
            return renderer.cgImage
        }
        guard let overlay, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            print("HUD snapshot failed for \(url.path)")
            return
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(frame, in: rect)
        context.draw(overlay, in: rect)
        guard let combined = context.makeImage() else { return }
        CGImageDestinationAddImage(dest, combined, nil)
        CGImageDestinationFinalize(dest)
    }
}
