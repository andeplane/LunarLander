// Headless checks of the menus, panels and HUD: `--keys` plays key presses (and
// focus loss and scroll) on a timeline, and `--ui-shot` writes a picture of the
// SwiftUI layers over the rendered scene, as the window would show them. Nothing
// here opens a window: the picture is drawn by ImageRenderer into a bitmap.

import AppKit
import ImageIO
import Metal
import QuietMoonCore
import SwiftUI

extension Key {
    /// Key names of the --keys script.
    static func named(_ name: String) -> UInt16? {
        switch name {
        case "return", "enter": return returnKey
        case "space": return space
        case "esc", "escape": return escape
        case "tab": return tab
        case "shift": return shift
        case "up": return up
        case "down": return down
        case "left": return left
        case "right": return right
        case "slash", "?": return slash
        case "1": return one
        case "2": return two
        case "3": return three
        case "4": return four
        case "5": return five
        case "f": return f
        case "t": return t
        case "z": return z
        case "a": return a
        case "c": return c
        case "d": return d
        case "e": return e
        case "h": return h
        case "m": return m
        case "p": return p
        case "q": return q
        case "r": return r
        case "s": return s
        case "v": return v
        case "w": return w
        case "x": return x
        default: return nil
        }
    }
}

/// State of a --keys / --ui-shot run.
final class ScriptedInput {
    var started = false
    var script: InputScript?
    /// Run time and file name of each --ui-shot still to write, earliest first.
    var pendingShots: [(time: Double, name: String)] = []
    var lastState = ""
}

extension GameController {
    /// Called at the top of every frame. Does nothing unless --keys or --ui-shot was given.
    func runInputScript(time: Double) {
        let run = scripted
        if !run.started {
            run.started = true
            let times = options.uiShotTimes.sorted()
            run.pendingShots = Array(zip(times, ShotNames.names(times: times))).map { (time: $0.0, name: $0.1) }
            if let text = options.keysScript {
                run.script = InputScript(text)
                if run.script == nil {
                    print("KEYS error: could not read --keys \"\(text)\"")
                    fflush(stdout)
                }
            }
        }
        guard options.keysScript != nil || !options.uiShotTimes.isEmpty else { return }
        logUIState(time: time)
        guard var script = run.script else { return }
        for event in script.due(at: time) {
            switch event.action {
            case let .press(name):
                if let code = Key.named(name) { keys.keyDown(code, isRepeat: false) }
                else { print("KEYS error: no key named \"\(name)\"") }
            case let .release(name):
                if let code = Key.named(name) { keys.keyUp(code) }
            case .focusLoss:
                windowLostFocus(scripted: true)
            case let .scroll(delta):
                scroll(deltaY: delta)
            }
        }
        run.script = script
    }

    /// One line whenever what is on screen changes: the proof log of a --keys run.
    private func logUIState(time: Double) {
        var text = "screen=\(front.screen)"
        if front.screen == .menu { text += " page=\(front.menuPage)" }
        text += " mode=\(front.mode.rawValue) intro=\(front.intro ? 1 : 0)"
        text += " highlight=\(front.menu.highlighted.map { "\($0)" } ?? "-")"
        text += " controls=\(front.showControls ? 1 : 0) gameHUD=\(hud.data.hideGameHUD ? "hidden" : "shown")"
        text += " tip=\(front.tip.map { "\"\($0.prefix(24))…\"" } ?? "-")"
        if exploring { text += String(format: " exploreSpeed=%.0f", exploreSpeed) }
        // Where things stand, while nothing moves (behind a panel or a menu)
        if front.blocksGame, front.screen != .photo {
            if exploring {
                let p = explorePosition
                text += String(format: " explorePos=%.1f,%.1f,%.1f yaw=%.3f pitch=%.3f", p.x, p.y, p.z, exploreYaw, explorePitch)
            }
            if driving, let rover {
                text += String(format: " roverPos=%.1f,%.1f trip=%.1f", rover.position.x, rover.position.z, rover.distance)
            }
        }
        guard text != scripted.lastState else { return }
        scripted.lastState = text
        print(String(format: "UI t=%.2f ", time) + text)
        fflush(stdout)
    }

    /// Called by `headlessFrame` after the scene is rendered into `target`.
    func writeUIShots(_ target: MTLTexture, time: Double) {
        guard let next = scripted.pendingShots.first, time >= next.time else { return }
        scripted.pendingShots.removeFirst()
        let name = next.name
        let url = URL(fileURLWithPath: options.snapshotDir).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let backdrop = image(of: target) else {
            print("UISHOT failed (could not read the frame)")
            fflush(stdout)
            return
        }
        // Half the pixel size in points at 2x, like a Retina window
        let size = CGSize(width: target.width / 2, height: target.height / 2)
        let written: Bool = MainActor.assumeIsolated {
            // The same layers as QuietMoonApp's window, over the frame instead of the Metal view
            let view = ZStack {
                Image(decorative: backdrop, scale: 1).resizable()
                HUDView(model: hud)
                LanderScreensView(hud: hud, model: landerScreens)
                HelpOverlay(model: front)
                TrailHUDView(model: trailHUD)
                OrbitHUDView(model: orbitHUD, front: front)
                LowRoadHUDView(model: lowRoadHUD)
                CampaignHUDView(model: campaign.hud)
                FrontEndView(model: front)
                PhotoOverlay(controller: self)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.landerStillFrame, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dest, image, nil)
            return CGImageDestinationFinalize(dest)
        }
        print("UISHOT \(written ? url.path : "failed") \(scripted.lastState)")
        fflush(stdout)
    }

    /// The frame as an sRGB image. An --hdr target (rgba16Float, 1 = SDR white) is clipped at
    /// SDR white, as the PNG of an HDR snapshot is.
    private func image(of texture: MTLTexture) -> CGImage? {
        let w = texture.width, h = texture.height, rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        switch texture.pixelFormat {
        case .bgra8Unorm_srgb, .bgra8Unorm:
            texture.getBytes(&bytes, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        case .rgba16Float:
            var halfs = [UInt16](repeating: 0, count: w * h * 4)
            texture.getBytes(&halfs, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            func encode(_ linear: Float) -> UInt8 {
                let c = min(max(linear, 0), 1)
                let e = c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
                return UInt8((e * 255).rounded())
            }
            for i in 0..<(w * h) {
                // RGBA halfs in, BGRX bytes out
                bytes[i * 4] = encode(halfToFloat(halfs[i * 4 + 2]))
                bytes[i * 4 + 1] = encode(halfToFloat(halfs[i * 4 + 1]))
                bytes[i * 4 + 2] = encode(halfToFloat(halfs[i * 4]))
            }
        default:
            print("UISHOT cannot read a \(texture.pixelFormat.rawValue) frame (pixel format)")
            return nil
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                       bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
