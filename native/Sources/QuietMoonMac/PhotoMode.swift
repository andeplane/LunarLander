// Photo mode: the game freezes and a free camera takes over, with the sun, lens
// and roll on a small panel (PhotoPanel.swift) and "Save photo" writing a PNG.
//
// The state lives in PhotoMode; the GameController extension below does the
// work from a handful of one-line hooks in GameController.swift and App.swift.
// The camera maths, the --photo script and file names are in QuietMoonCore
// (PhotoCamera.swift), where they are unit tested.

import AppKit
import Combine
import Foundation
import ImageIO
import Metal
import QuietMoonCore
import QuietMoonRender
import SwiftUI
import simd

extension Key {
    /// Option arrives as a modifier change, like Shift (see GameMTKView.flagsChanged).
    static let option: UInt16 = 58
}

/// What the photo panel shows and edits.
final class PhotoPanelModel: ObservableObject {
    @Published var sunElevationDeg = 25.0
    @Published var sunAzimuthDeg = 54.0
    @Published var fovDeg = 60.0
    @Published var rollDeg = 0.0
    @Published var panelHidden = false
    @Published var toast: String?
    /// Base move speed (m/s), shown in the key hint.
    @Published var speed = PhotoConfig.defaultSpeed
}

final class PhotoMode {
    /// Put back when photo mode ends.
    struct Saved {
        var lighting: Lighting
    }

    let model = PhotoPanelModel()
    var session = PhotoSession<Saved>()
    /// Nil until the first photo frame, which starts it at the game's view.
    var camera: PhotoCamera?
    /// The game view photo mode started from (the seat, in the cockpit and cab views).
    var start: Camera?
    var startedAt = 0.0
    var saveRequested = false
    var panelShotRequested = false
    var toastDeadline = 0.0
    /// Where the game camera was in the last frame the game drew (the renderer's sky observer).
    var lastGameView: SIMD3<Double>?
    /// That place at the moment photo mode began: the saved sky belongs to it.
    var observerAtEntry: SIMD3<Double>?
    /// After leaving: where the photo camera was, to undo the sky's turn for the jump back.
    var returning: (from: SIMD3<Double>, start: SIMD3<Double>, duration: Double)?
    var logRestoredView = false
    /// The drawable's pixel size (set by the Metal view); nil in headless runs.
    var viewSize: () -> (width: Int, height: Int)? = { nil }
    /// Clock for photo file names.
    var now: () -> Date = { Date() }

    // Headless --photo timeline
    var script: PhotoScript?
    var scriptParsed = false
    var scriptEntered = false, scriptSaved = false, scriptShot = false, scriptExited = false

    func showToast(_ text: String, seconds: Double = 3) {
        model.toast = text
        toastDeadline = CACurrentMediaTime() + seconds
    }
}

extension GameController {
    var photoActive: Bool { photo.session.isActive }

    /// Photos go to ~/Pictures/Quiet Moon, or --photo-dir; headless runs use the snapshot folder.
    var photoDirectory: URL {
        if let dir = options.photoDir { return URL(fileURLWithPath: dir, isDirectory: true) }
        if options.offscreen { return URL(fileURLWithPath: options.snapshotDir, isDirectory: true) }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
        return pictures.appendingPathComponent("Quiet Moon", isDirectory: true)
    }

    // MARK: Entering and leaving

    /// P while playing, or the pause screen's button. The simulation stops because
    /// `front.blocksGame` is true on every screen but `.playing`.
    func enterPhotoMode() {
        // The orbital descent draws its own scene in orbit coordinates: no free surface camera there
        guard !orbiting else { return }
        let origin: PhotoSession<PhotoMode.Saved>.Origin
        switch front.screen {
        case .playing where !front.intro: origin = .playing
        case .paused: origin = .paused
        default: return
        }
        guard photo.session.begin(from: origin, saving: { PhotoMode.Saved(lighting: renderer.lighting) }) else { return }
        setMouseCapture(false)   // the sliders need the pointer
        audio.synth?.silence()
        keys.blockHeld()         // keys held for the game do not move the camera
        photo.camera = nil
        photo.start = nil
        photo.observerAtEntry = photo.lastGameView
        logPhotoState("enter")
        photo.saveRequested = false
        photo.panelShotRequested = false
        photo.model.panelHidden = false
        photo.model.toast = nil
        front.screen = .photo
        focusGame()
    }

    /// Esc, P or Done: the sun, the camera and the simulation go back to where they were.
    /// Entered from the pause screen, it returns to the pause screen.
    func exitPhotoMode() {
        guard let ended = photo.session.end() else { return }
        renderer.lighting = ended.saved.lighting
        if let cam = photo.camera, let start = photo.start {
            photo.returning = (cam.position, photo.observerAtEntry ?? start.position, CACurrentMediaTime() - photo.startedAt)
        }
        logPhotoState("exit")
        photo.camera = nil
        photo.saveRequested = false
        photo.panelShotRequested = false
        photo.model.toast = nil
        keys.blockHeld()         // keys held for the camera do not fly the lander
        switch ended.origin {
        case .paused:
            front.screen = .paused
            focusGame()
        case .playing:
            front.resume()
        }
    }

    /// Keys while photo mode is up (Esc goes through handleEscape).
    func photoKeys(_ pressed: Set<UInt16>) {
        if pressed.contains(Key.p) { exitPhotoMode(); return }
        if pressed.contains(Key.h) { togglePhotoPanel() }
        if pressed.contains(Key.returnKey) { photo.saveRequested = true }
    }

    func togglePhotoPanel() {
        photo.model.panelHidden.toggle()
        if photo.model.panelHidden { photo.showToast("Panel hidden · H shows it again", seconds: 2) }
        else { photo.model.toast = nil }
    }

    /// Mouse drag: look around (the pointer stays free for the sliders).
    func photoLook(dx: Double, dy: Double) {
        photo.camera?.look(dx: dx, dy: dy, sensitivity: front.settings.mouseSensitivity, invertY: front.settings.invertY)
    }

    /// Scroll wheel: move speed.
    func photoScroll(_ delta: Double) {
        guard var cam = photo.camera else { return }
        cam.scroll(delta)
        photo.camera = cam
        if photo.model.speed != cam.speed { photo.model.speed = cam.speed }
    }

    // MARK: Per frame

    /// Called by `tick` with the finished game scene, just before it is rendered. In photo mode
    /// it swaps in the free camera and the panel's sun; otherwise it only finishes a restore.
    func photoFrame(_ scene: inout SceneState, dt: Double, time: Double) {
        runPhotoScript(time: time)
        if !photoActive, photo.logRestoredView {
            photo.logRestoredView = false
            logPhotoView("restored", camera: scene.camera, time: time)
        }
        // Also when photo mode was left and entered again before a frame was drawn
        finishPhotoExit(gameCamera: scene.camera)
        guard photoActive else {
            photo.lastGameView = scene.camera.position
            return
        }
        let model = photo.model
        var cam: PhotoCamera
        if let current = photo.camera {
            cam = current
        } else {
            // First frame: exactly the view the game has just computed
            cam = PhotoCamera(position: scene.camera.position, orientation: scene.camera.orientation,
                              fovDeg: scene.camera.fovYRadians * 180 / .pi)
            photo.start = scene.camera
            photo.startedAt = CACurrentMediaTime()
            model.fovDeg = cam.fovDeg
            model.rollDeg = cam.roll * 180 / .pi
            model.sunElevationDeg = renderer.lighting.sunElevation * 180 / .pi
            model.sunAzimuthDeg = PhotoConfig.wrapDegrees(renderer.lighting.sunAzimuth * 180 / .pi)
            model.speed = cam.speed
            logPhotoView("start", camera: scene.camera, time: time)
            if let script = photo.script, photo.scriptEntered, !photo.scriptExited { apply(script, to: &cam) }
        }
        cam.fovDeg = model.fovDeg
        cam.roll = model.rollDeg * .pi / 180
        let move = PhotoMove(forward: keys.isDown(Key.w), back: keys.isDown(Key.s), left: keys.isDown(Key.a), right: keys.isDown(Key.d),
                             up: keys.isDown(Key.e), down: keys.isDown(Key.q),
                             fast: keys.isDown(Key.shift) || keys.isDown(Key.rightShift), slow: keys.isDown(Key.option))
        cam.step(dt: dt, move: move) { [sampler] x, z in sampler.height(x, z) }
        photo.camera = cam

        // The game camera's near plane is kept; position, direction and lens are the photographer's
        scene.camera.position = cam.position
        scene.camera.orientation = cam.orientation
        scene.camera.fovYRadians = cam.fovDeg * .pi / 180

        // Photo-only sun (applySettings has already set the game's sun this frame)
        renderer.lighting.sunElevation = model.sunElevationDeg * .pi / 180
        renderer.lighting.sunAzimuth = model.sunAzimuthDeg * .pi / 180

        // Your own ship: once the camera leaves the seat the cockpit shell gives way to the
        // lander seen from outside, and the rover gets its crew back.
        if let seat = photo.start?.position {
            if scene.drawCockpit, cam.hasLeft(seat: seat, radius: PhotoConfig.landerSeatRadius) {
                scene.drawCockpit = false
                scene.drawLander = true
            }
            if var rover = scene.rover, !rover.drawCrew, cam.hasLeft(seat: seat, radius: PhotoConfig.roverSeatRadius) {
                rover.drawCrew = true
                scene.rover = rover
            }
        }

        // The pad ring, its pulsing beacon and the impact reticle are game guidance, like the HUD: not in photos
        scene.padCenter = nil
        scene.impactPoint = nil

        if model.toast != nil, CACurrentMediaTime() > photo.toastDeadline { model.toast = nil }
        if photo.saveRequested {
            photo.saveRequested = false
            savePhoto(scene)
        }
        if photo.panelShotRequested {
            photo.panelShotRequested = false
            writePanelShot(scene)
        }
    }

    /// First frame after leaving: the renderer is about to turn the sky for the jump from the
    /// photo camera back to the game camera (it parallel-transports the sky with every move of
    /// the observer). Pre-turn the restored sky the other way, so that it ends up exactly as it
    /// would have been had the camera never left.
    private func finishPhotoExit(gameCamera: Camera) {
        guard let back = photo.returning else { return }
        photo.returning = nil
        func step(from a: SIMD3<Double>, to b: SIMD3<Double>) -> simd_quatd {
            var l = Lighting()
            l.planetRadius = renderer.lighting.planetRadius
            l.applyCurvatureStep(dx: b.x - a.x, dz: b.z - a.z)
            return l.skyRotation
        }
        let jump = step(from: back.from, to: gameCamera.position)
        let travelled = step(from: back.start, to: gameCamera.position)
        renderer.lighting.skyRotation = simd_normalize(jump.inverse * travelled * renderer.lighting.skyRotation)
        // Tips wait out the time spent taking pictures
        front.delayTips(by: back.duration)
        photo.logRestoredView = true
    }

    private var photoLogs: Bool { options.offscreen || options.photoScript != nil }

    /// The simulation at the moment photo mode begins and ends: a headless run shows with
    /// these two lines that nothing moved in between.
    private func logPhotoState(_ event: String) {
        guard photoLogs else { return }
        func text(_ v: SIMD3<Double>) -> String { String(format: "%.6f,%.6f,%.6f", v.x, v.y, v.z) }
        let b = game.body
        print("PHOTO \(event) lander=\(text(b.position)) landerVel=\(text(b.velocity))"
            + " fuel=\(String(format: "%.6f", b.engine.fuelKg)) phase=\(game.phase.rawValue)"
            + " rover=\(rover.map { text($0.position) } ?? "-")"
            + " roverClock=\(rover.map { String(format: "%.6f", $0.elapsed) } ?? "-")")
        fflush(stdout)
    }

    /// The view and the sky: "start" is the game view photo mode began from, "restored" the
    /// first game frame drawn after it ended.
    private func logPhotoView(_ event: String, camera: Camera, time: Double) {
        guard photoLogs else { return }
        let l = renderer.lighting
        let q = l.skyRotation
        let p = camera.position
        let o = camera.orientation
        print("PHOTO \(event) t=\(String(format: "%.2f", time)) cam=\(String(format: "%.6f,%.6f,%.6f", p.x, p.y, p.z))"
            + " camRot=\(String(format: "%.9f,%.9f,%.9f,%.9f", o.imag.x, o.imag.y, o.imag.z, o.real))"
            + " fov=\(String(format: "%.4f", camera.fovYRadians * 180 / .pi))"
            + " sunEl=\(String(format: "%.6f", l.sunElevation * 180 / .pi)) sunAz=\(String(format: "%.6f", l.sunAzimuth * 180 / .pi))"
            + " sky=\(String(format: "%.12f,%.12f,%.12f,%.12f", q.imag.x, q.imag.y, q.imag.z, q.real))")
        fflush(stdout)
    }

    // MARK: Save photo

    /// Renders `scene` with no UI into a new texture of the drawable's size.
    private func renderPhoto(_ scene: SceneState) -> MTLTexture? {
        let size = photo.viewSize() ?? (options.offscreenWidth, options.offscreenHeight)
        guard size.width > 0, size.height > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: size.width, height: size.height,
                                                         mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .shared
        guard let target = renderer.device.makeTexture(descriptor: d) else { return nil }
        let ground = sampler.height(scene.camera.position.x, scene.camera.position.z)
        // Photos render every pixel themselves, whatever the window's render scale
        let scale = renderer.renderScale
        renderer.renderScale = 1
        defer { renderer.renderScale = scale }
        guard let cmd = renderer.render(scene: scene, target: target, groundHeight: ground) else { return nil }
        cmd.waitUntilCompleted()
        return target
    }

    /// Return or the Save photo button: a PNG of the current view, without any UI.
    private func savePhoto(_ scene: SceneState) {
        let folder = photoDirectory
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            photo.showToast("Could not create \(folder.path)")
            return
        }
        guard let target = renderPhoto(scene) else {
            photo.showToast("Could not render the photo")
            return
        }
        let name = PhotoFileName.make(date: photo.now()) { files.fileExists(atPath: folder.appendingPathComponent($0).path) }
        let url = folder.appendingPathComponent(name)
        writePNG(target, to: url)
        if files.fileExists(atPath: url.path) {
            photo.showToast("Saved \(name)")
            if options.offscreen || options.photoScript != nil {
                print("PHOTO saved \(url.path) \(target.width)x\(target.height)")
                fflush(stdout)
            }
        } else {
            photo.showToast("Could not save the photo to \(folder.path)")
        }
    }

    // MARK: Headless checks

    private func runPhotoScript(time: Double) {
        if !photo.scriptParsed {
            photo.scriptParsed = true
            if let text = options.photoScript {
                photo.script = PhotoScript(text)
                if photo.script == nil {
                    print("PHOTO error: could not read --photo \"\(text)\"")
                    fflush(stdout)
                }
            }
        }
        guard let script = photo.script else { return }
        if !photo.scriptEntered, time >= script.enterAt {
            photo.scriptEntered = true
            enterPhotoMode()
        }
        // Nothing else until the photo camera has drawn a frame (a stalled, heavily loaded run
        // can otherwise reach the exit time in the very frame it enters)
        guard photoActive, photo.scriptEntered, photo.camera != nil else { return }
        if let t = script.saveAt, !photo.scriptSaved, time >= t {
            photo.scriptSaved = true
            photo.saveRequested = true
        }
        if let t = script.panelShotAt, !photo.scriptShot, time >= t {
            photo.scriptShot = true
            photo.panelShotRequested = true
        }
        if let t = script.exitAt, !photo.scriptExited, time >= t {
            photo.scriptExited = true
            exitPhotoMode()
        }
    }

    private func apply(_ script: PhotoScript, to cam: inout PhotoCamera) {
        let model = photo.model
        let seat = cam.position
        cam.displace(right: script.dx, up: script.dy, forward: -script.dz) { [sampler] x, z in sampler.height(x, z) }
        if script.aim { cam.aim(at: seat) }
        cam.turn(yawDeg: script.yawDeg, pitchDeg: script.pitchDeg)
        if let v = script.sunElevationDeg { model.sunElevationDeg = v }
        if let v = script.sunAzimuthDeg { model.sunAzimuthDeg = PhotoConfig.wrapDegrees(v) }
        if let v = script.fovDeg { model.fovDeg = min(max(v, PhotoConfig.fovRange.lowerBound), PhotoConfig.fovRange.upperBound) }
        if let v = script.rollDeg { model.rollDeg = v }
    }

    /// `ui=T` in the --photo script: the panel drawn over the current view, as the window would
    /// show it. Uses ImageRenderer, which draws into a bitmap and never makes a window.
    private func writePanelShot(_ scene: SceneState) {
        let folder = photoDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let target = renderPhoto(scene) else { return }
        let backdropURL = folder.appendingPathComponent("photo-ui-backdrop.png")
        writePNG(target, to: backdropURL)
        guard let backdrop = NSImage(contentsOf: backdropURL) else { return }
        try? FileManager.default.removeItem(at: backdropURL)
        // Half the pixel size in points at 2x, like a Retina window
        let size = CGSize(width: target.width / 2, height: target.height / 2)
        let url = folder.appendingPathComponent("photo-ui.png")
        let written: Bool = MainActor.assumeIsolated {
            let view = ZStack {
                Image(nsImage: backdrop).resizable()
                PhotoOverlay(controller: self)
            }
            .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dest, image, nil)
            return CGImageDestinationFinalize(dest)
        }
        print("PHOTO ui \(written ? url.path : "failed")")
        fflush(stdout)
    }
}
