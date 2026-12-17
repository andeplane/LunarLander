// macOS host: a SwiftUI window with the Metal view and a SwiftUI HUD.
//
// Command-line options (handy for unattended runs). Without any, the app opens on the main
// menu. A run with --autoplay, --explore, --drive, --mission, --benchmark, --poses or
// --offscreen starts straight in play, skipping the menu and the mode start panels, unless
// --menu is given.
//   --autoplay          fly the mission with the built-in autopilot (with --drive: the rover slaloms)
//   --mission N         start at mission N (0-based)
//   --explore           start in Explore (free flight), beside the landing site
//   --drive             start driving the rover, parked beside the landing site
//   --camera MODE[@T]   with --autoplay: switch to the cockpit, belly or orbit view at run time T
//                       (seconds); with --drive: cab[@T] switches to the driver's seat
//   --menu [M@T,...]    stay on the menu, on its mode page (also offscreen), hovering mode M
//                       (explore, lander, rover, none) from run time T, to check the menu backdrop
//   --fullscreen        start in full screen
//   --benchmark S       run S seconds after a 3 s warm-up, print fps, quit
//   --sun-elevation D   sun height in degrees, instead of the Sun height setting
//   --no-rocks          no boulders
//   --no-pebbles        no pebbles
//   --no-audio          no sound (headless and benchmark runs are silent anyway)
//
// Headless runs. They never open a window, play no sound, and neither read nor write the
// player's saved settings, tips-seen counts, mute or scores: every run starts from the defaults:
//   --offscreen [WxH]   render into an offscreen texture (works with the screen locked);
//                       default 2880x1800
//   --snapshot T1,T2    with --offscreen: write qm_TTT.png (the 3D scene only, no HUD or menus)
//                       at these run times (seconds)
//   --snapshot-dir DIR  where snapshots and UI shots go (default /tmp)
//   --quit-after S      with --offscreen: quit after S seconds
//   --trail [CHECKPOINT] the campaign from phase 2, the trail by buggy (same as --campaign
//                       --campaign-phase 2 --campaign-at CHECKPOINT: start, stripped, depotTwo,
//                       depotOne, base, shelter); with --autoplay the trail autopilot plays it
//   --trail-shots       with --offscreen: snapshots as each clue card opens and once it closes
//   --prop-demo         story props beside the pad, from a fixed camera (renderer check)
//   --settle            with --snapshot: each snapshot also waits until the terrain and surface map
//                       have finished loading for its view (later snapshots and the quit wait with it)
//   --hud-snapshot      with --offscreen: draw the SwiftUI HUD, lander screens and menus into the
//                       snapshot PNGs (rendered in memory with ImageRenderer; still no window)
//   --snapshot-agl A,B  with --offscreen: also write qm_agl_AAA.png the first time the flying lander
//                       sinks below each height above ground (metres)
//   --missions          open the lander's mission picker at start (headless checks of the picker)
//   --controls          open the ? controls panel at start (headless checks of the key lists)
//   --demo-scores LIST  best results for this run only, as M:SCORE:STARS,... (M is 0-based); kept in
//                       memory, the saved scores are neither read nor written
//   --stage NAME        put the lander in a state worth a screenshot: drop (60 m over the pad, engine
//                       off: crash and debrief), final (30 m over the pad; with --autoplay it lands),
//                       hold (hover hold on after launch), turned (facing away from the pad, hover
//                       hold on), slope (hovering 9 m over steep ground). Without --autoplay the
//                       stage launches by itself and --camera applies
//   --no-surface-map    turn the surface map off (terrain as it was without it: mesh normals, even grey)
//   --surface-tune K=V,...  override surface map settings for a run: tone, ejecta, slope, cut (shader
//                       strengths) and young, full, large, bowl, halo, rayYouth, rayShare, rayLength,
//                       dark, highland, floor (SurfaceVariety)
//   --drive-at-rock [MIN-MAX][@OFFSET][,tall[=H]]
//                       drive the rover (implies --drive): once the ground has loaded, park it 9 m short of
//                       the nearest drawn boulder MIN to MAX metres across and drive straight at it, passing
//                       OFFSET metres to the side of its centre (0.915 = under the right wheels). ,tall takes
//                       only boulders at least H m high (default 1.1; the rover slides over lower ones on its
//                       belly). Default: 1.2-5,tall.
//                       Prints ROVER-ROCK lines with the distance to the rock and the speed
//   --rover-orbit AZ,EL[@T];...
//                       chase camera angles in degrees from run time T (azimuth 0 = behind the rover,
//                       90 = on its right); the camera then stays where it is put
//   --rover-bearing DEG with --drive: park the rover facing this compass bearing
//   --rover-panel PATH  with --drive: also write the instrument panel artwork to a PNG, and what its
//                       backlight lights to PATH-backlight.png
//   --rover-hud PATH    with --drive: also write the driving HUD (which headless runs do not draw) to a PNG
//   --orbit             start in Orbital descent (18 km parking orbit); with --autoplay the guided
//                       descent flies it down, --camera map[@T] opens the orbit map (map-lm also
//                       zooms in on the module), and offscreen snapshots include the instruments
//   --warp N            with --orbit: requested time warp (1-256; terrain clearance limits it)
//   --orbit-skip S[@R]  with --orbit --autoplay: fly the guided descent to mission time S (seconds)
//                       before the first frame, then run at R times real time (default 1), so
//                       screenshots of a moment late in the descent do not depend on the clock;
//                       --camera flight:yaw,pitch[,range] or map:yaw,pitch[,range] poses the camera
//   --hdr [PEAK]        with --offscreen: render the HDR (EDR) image for a display PEAK times
//                       brighter than SDR white (default 4). Snapshots then also write an HDR
//                       .heic next to the .png (the PNG clips at SDR white)
//   --no-hdr            keep the window in SDR even on an HDR display
//   --hdr-brightness B  HDR exposure boost (default 1.4, the settings slider)
//   --render-scale S    render the 3D scene at S (0.25...1) of the output size, then upscale
//   --upscaler U        metalfx (default) or bilinear, for --render-scale below 1
//   --no-effects        no dust, tyre tracks or exhaust plume (for before/after renders)
//   --bench-effects     headless: draw the effects on every other frame only and log the GPU
//                       time of the plain frames and what the effects add (BENCH lines)
//   --fixed-step HZ     with --offscreen: every frame advances the clock by 1/HZ however long it took
//                       to render, so snapshot times mean the same on a busy machine
//   --fast-until T      with --fixed-step: frames before run time T advance 0.1 s each (skips ahead
//                       to the part worth looking at; the physics step does not change)
//   --no-adaptation     no eye adaptation (exposure and stars ignore where the camera looks)
//   --no-contact        leave out contact shading (fine near shadow map and dust at the foot
//                       of stones), for before/after shots
//   --poses P1;P2;...   free camera for side-by-side checks with the web game. Each pose is
//                       x,z,heightAboveGround,yawDeg,pitchDeg[,fovDeg]; pose i is held from
//                       snapshot i-1 until snapshot i (lander and cockpit hidden)
//   --ui-shot T1,T2     with --offscreen: write ui_TTT.png at these run times: the HUD, panels
//                       and menus drawn over the scene, as the window would show them
//   --keys SCRIPT       input on a timeline, to drive the menus and panels: SCRIPT is
//                       T:key,T:key~S,T:blur,T:scroll=N,... where key is return, space, esc, tab,
//                       shift, up, down, left, right, slash (the ? key), 1-5 or a letter the game
//                       uses; key~S holds it for S seconds; blur is the window losing focus;
//                       scroll=N turns the wheel by N points. Prints a UI line whenever the screen,
//                       highlight, panels or tip change, and FOCUS and SCROLL lines
//   --photo SCRIPT      photo mode on a timeline (headless checks). SCRIPT is
//                       T,dx,dy,dz,yawDeg,pitchDeg,sunDeg[,key=value...]: enter photo mode at run
//                       time T, move the camera from the view it started at (x right, y up, z back,
//                       along that view kept level), turn it (left and up positive) and set the sun
//                       elevation. Trailing numbers may be left out. Keys: fov=DEG, roll=DEG,
//                       az=DEG (sun direction), aim=1 (point at the starting place, the ship, before
//                       the turn), save=T (Save photo at run time T), ui=T (write photo-ui.png: the
//                       panel over the view), exit=T (leave photo mode). Prints PHOTO lines with the
//                       lander and rover state on entry and exit and the view before and after
//   --photo-dir DIR     where Save photo writes (default ~/Pictures/Quiet Moon; with --offscreen
//                       the snapshot folder)

import AppKit
import MetalKit
import QuietMoonRender
import SwiftUI

struct LaunchOptions {
    var autoplay = false
    var mission = 0
    var benchmarkSeconds = 0.0
    var fullscreen = false
    var offscreen = false
    var offscreenWidth = 2880
    var offscreenHeight = 1800
    var snapshotTimes: [Double] = []
    var snapshotDir = "/tmp"
    var quitAfter = 0.0
    var settle = false
    var sunElevationDeg: Double?
    var noRocks = false
    var noAudio = false
    var noPebbles = false
    var noSurfaceMap = false
    var surfaceTune: [String: Double] = [:]
    /// Lander staging and HUD snapshots for headless checks (see the header and LanderHost.swift).
    var hudSnapshot = false
    var snapshotAGL: [Double] = []
    var missions = false
    var showControls = false
    var demoScores: [(Int, Double, Int)] = []
    var stage: String?
    /// --no-effects: no dust, tyre tracks or exhaust plume (for before/after renders).
    var noEffects = false
    /// --bench-effects: headless runs leave the effects out of every other frame and log the GPU
    /// time of the plain frames and what the effects add, so the two share the same machine load.
    var benchEffects = false
    /// --fixed-step HZ: headless frames advance the clock by 1/HZ (0 = real time).
    var fixedStepHz = 0.0
    /// --fast-until T: with --fixed-step, frames before run time T advance 0.1 s each.
    var fastUntil = 0.0
    /// --no-contact: the frame without contact shading (before/after comparisons).
    var noContact = false
    /// --no-adaptation: exposure and stars ignore where the camera looks (before/after comparisons).
    var noAdaptation = false
    /// --camera MODE[@T]: switch to cockpit/belly/orbit once the run time passes T (default 0).
    var camera: String?
    var cameraAt = 0.0
    var poses: [CameraPose] = []
    /// --prop-demo: story props beside the pad, seen from a fixed camera (PropDemo.swift).
    var propDemo = false
    /// --trail-shots: headless snapshots when each clue card opens and after it closes.
    var trailShots = false
    var explore = false
    var drive = false
    var driveAtRock: RockAim?
    var roverOrbits: [(angles: SIMD2<Double>, from: Double)] = []
    var roverPanelPath: String?
    var roverBearingDeg: Double?
    var roverHUDPath: String?
    /// --orbit: start in Orbital descent; --warp N requests a time warp there.
    var orbit = false
    var warp = 1.0
    /// --orbit-skip S[@R]: start the guided descent at mission time S, then run at R times real time.
    var orbitSkip = 0.0
    var orbitRate = 1.0
    /// --hdr [PEAK]: headless HDR output for a display this many times brighter than SDR white.
    var hdrPeak: Double?
    var noHDR = false
    var hdrBrightness: Double?
    var renderScale: Double?
    var upscaler: Renderer.Upscaler?
    /// --menu [MODE@T,...]: stay on the mode menu, hovering these modes from time T (headless checks).
    var menuScript: [(String, Double)]?
    /// --photo SCRIPT (parsed by PhotoMode) and --photo-dir DIR.
    var photoScript: String?
    var photoDir: String?
    /// --campaign: start a new story campaign. The run never reads or writes the player's saved campaign.
    var campaign: String?
    /// --campaign-phase N and --campaign-at CHECKPOINT: start there instead.
    var campaignPhase: Int?
    var campaignCheckpoint: String?
    /// --keys SCRIPT and --ui-shot T1,T2 (HeadlessInput.swift).
    var keysScript: String?
    var uiShotTimes: [Double] = []

    static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--autoplay": o.autoplay = true
            case "--explore": o.explore = true
            case "--drive": o.drive = true
            case "--prop-demo": o.propDemo = true
            case "--trail":
                // The campaign from phase 2 (optionally at a checkpoint)
                o.campaign = "new"
                o.campaignPhase = 2
                if let next = args[safe: i + 1], !next.hasPrefix("--") {
                    o.campaignCheckpoint = next
                    i += 1
                }
            case "--trail-shots": o.trailShots = true
            case "--drive-at-rock":
                o.drive = true
                let next = args[safe: i + 1].flatMap { $0.hasPrefix("--") ? nil : $0 }
                if next != nil { i += 1 }
                o.driveAtRock = RockAim(next)
            case "--rover-orbit":
                i += 1
                o.roverOrbits = (args[safe: i] ?? "").split(separator: ";").compactMap { item in
                    let parts = item.split(separator: "@")
                    let v = (parts.first ?? "").split(separator: ",").compactMap { Double($0) }
                    guard v.count == 2 else { return nil }
                    return (SIMD2(v[0], v[1]) * .pi / 180, parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
                }
            case "--rover-panel": i += 1; o.roverPanelPath = args[safe: i]
            case "--rover-bearing": i += 1; o.roverBearingDeg = args[safe: i].flatMap { Double($0) }
            case "--rover-hud": i += 1; o.roverHUDPath = args[safe: i]
            case "--orbit": o.orbit = true
            case "--warp": i += 1; o.warp = Double(args[safe: i] ?? "") ?? 1
            case "--orbit-skip":
                i += 1
                let parts = (args[safe: i] ?? "").split(separator: "@")
                o.orbitSkip = parts.first.flatMap { Double($0) } ?? 0
                if parts.count > 1 { o.orbitRate = Double(parts[1]) ?? 1 }
            case "--menu":
                o.menuScript = []
                if let next = args[safe: i + 1], !next.hasPrefix("--") {
                    i += 1
                    o.menuScript = next.split(separator: ",").compactMap { item in
                        let parts = item.split(separator: "@")
                        guard parts.count == 2, let t = Double(parts[1]) else { return nil }
                        return (String(parts[0]), t)
                    }
                }
            case "--fullscreen": o.fullscreen = true
            case "--mission": i += 1; o.mission = Int(args[safe: i] ?? "") ?? 0
            case "--benchmark": i += 1; o.benchmarkSeconds = Double(args[safe: i] ?? "") ?? 10
            case "--offscreen":
                o.offscreen = true
                if let next = args[safe: i + 1], !next.hasPrefix("--") {
                    let parts = next.split(separator: "x").compactMap { Int($0) }
                    if parts.count == 2 { o.offscreenWidth = parts[0]; o.offscreenHeight = parts[1]; i += 1 }
                }
            case "--snapshot": i += 1; o.snapshotTimes = (args[safe: i] ?? "").split(separator: ",").compactMap { Double($0) }
            case "--snapshot-dir": i += 1; o.snapshotDir = args[safe: i] ?? "/tmp"
            case "--sun-elevation": i += 1; o.sunElevationDeg = Double(args[safe: i] ?? "")
            case "--settle": o.settle = true
            case "--no-rocks": o.noRocks = true
            case "--no-audio": o.noAudio = true
            case "--no-pebbles": o.noPebbles = true
            case "--no-surface-map": o.noSurfaceMap = true
            case "--surface-tune":
                i += 1
                for item in (args[safe: i] ?? "").split(separator: ",") {
                    let parts = item.split(separator: "=")
                    if parts.count == 2, let value = Double(parts[1]) { o.surfaceTune[String(parts[0])] = value }
                }
            case "--hud-snapshot": o.hudSnapshot = true
            case "--snapshot-agl": i += 1; o.snapshotAGL = (args[safe: i] ?? "").split(separator: ",").compactMap { Double($0) }
            case "--missions": o.missions = true
            case "--controls": o.showControls = true
            case "--demo-scores":
                i += 1
                o.demoScores = (args[safe: i] ?? "").split(separator: ",").compactMap { item in
                    let parts = item.split(separator: ":")
                    guard parts.count == 3, let m = Int(parts[0]), let score = Double(parts[1]), let stars = Int(parts[2]) else { return nil }
                    return (m, score, stars)
                }
            case "--stage": i += 1; o.stage = args[safe: i]
            case "--hdr":
                o.hdrPeak = 4
                if let next = args[safe: i + 1], let peak = Double(next) { o.hdrPeak = max(peak, 1); i += 1 }
            case "--no-hdr": o.noHDR = true
            case "--hdr-brightness": i += 1; o.hdrBrightness = Double(args[safe: i] ?? "")
            case "--render-scale": i += 1; o.renderScale = Double(args[safe: i] ?? "")
            case "--upscaler": i += 1; o.upscaler = Renderer.Upscaler(rawValue: (args[safe: i] ?? "").lowercased())
            case "--no-effects": o.noEffects = true
            case "--bench-effects": o.benchEffects = true
            case "--fixed-step": i += 1; o.fixedStepHz = Double(args[safe: i] ?? "") ?? 0
            case "--fast-until": i += 1; o.fastUntil = Double(args[safe: i] ?? "") ?? 0
            case "--no-contact": o.noContact = true
            case "--no-adaptation": o.noAdaptation = true
            case "--camera":
                i += 1
                let parts = (args[safe: i] ?? "").split(separator: "@")
                o.camera = parts.first.map(String.init)
                if parts.count > 1 { o.cameraAt = Double(parts[1]) ?? 0 }
            case "--poses":
                i += 1
                o.poses = (args[safe: i] ?? "").split(separator: ";").compactMap { CameraPose(String($0)) }
            case "--photo": i += 1; o.photoScript = args[safe: i]
            case "--photo-dir": i += 1; o.photoDir = args[safe: i]
            case "--keys": i += 1; o.keysScript = args[safe: i]
            case "--ui-shot": i += 1; o.uiShotTimes = (args[safe: i] ?? "").split(separator: ",").compactMap { Double($0) }
            case "--quit-after": i += 1; o.quitAfter = Double(args[safe: i] ?? "") ?? 0
            case "--campaign": o.campaign = "new"
            case "--campaign-phase": i += 1; o.campaignPhase = Int(args[safe: i] ?? "")
            case "--campaign-at": i += 1; o.campaignCheckpoint = args[safe: i]
            default: break
            }
            i += 1
        }
        return o
    }
}

/// A free camera pose (see --poses).
struct CameraPose {
    var x, z, height, yawDeg, pitchDeg: Double
    var fovDeg = 70.0
    init?(_ text: String) {
        let v = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard v.count >= 5 else { return nil }
        (x, z, height, yawDeg, pitchDeg) = (v[0], v[1], v[2], v[3], v[4])
        if v.count > 5 { fovDeg = v[5] }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Headless runs own their controller here: SwiftUI does not build the window
    /// (and so never creates ControllerHolder) while the display is asleep.
    private var headlessController: GameController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let options = LaunchOptions.parse(CommandLine.arguments)
        if options.offscreen {
            guard let device = MTLCreateSystemDefaultDevice() else { print("Metal is not available on this Mac."); exit(1) }
            do {
                let c = try GameController(device: device, options: options)
                headlessController = c
                c.startHeadless()
            } catch {
                print("Failed to start renderer: \(error)")
                fflush(stdout)
                exit(1)
            }
            return
        }
        // Running from `swift run` there is no app bundle: become a regular, focused app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if LaunchOptions.parse(CommandLine.arguments).fullscreen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApp.windows.first?.toggleFullScreen(nil)
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Entry point. Headless runs (--offscreen) must never put a window on screen, so they skip
/// SwiftUI altogether (its WindowGroup opens a placeholder window whenever the display is
/// awake) and run a bare NSApplication that cannot activate.
@main
enum Main {
    private static let headlessDelegate = AppDelegate()

    static func main() {
        guard CommandLine.arguments.contains("--offscreen") else {
            QuietMoonApp.main()
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.delegate = headlessDelegate
        app.run()
    }
}

struct QuietMoonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var holder = ControllerHolder()

    var body: some Scene {
        WindowGroup("Quiet Moon") {
            Group {
                if let controller = holder.controller {
                    ZStack {
                        MetalGameView(controller: controller)
                        HUDView(model: controller.hud)
                            .allowsHitTesting(false)
                        LanderScreensView(hud: controller.hud, model: controller.landerScreens)
                        HelpOverlay(model: controller.front)
                            .allowsHitTesting(false)
                        TrailHUDView(model: controller.trailHUD)
                            .allowsHitTesting(false)
                        OrbitHUDView(model: controller.orbitHUD, front: controller.front)
                        LowRoadHUDView(model: controller.lowRoadHUD)
                        CampaignHUDView(model: controller.campaign.hud)
                        FrontEndView(model: controller.front)
                        PhotoOverlay(controller: controller)
                    }
                } else {
                    Text(holder.error ?? "Starting…").foregroundColor(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black)
                }
            }
            .frame(minWidth: 960, minHeight: 600)
        }
        .defaultSize(width: 1440, height: 900)
    }
}

final class ControllerHolder: ObservableObject {
    @Published var controller: GameController?
    @Published var error: String?

    init() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            error = "Metal is not available on this Mac."
            return
        }
        let options = LaunchOptions.parse(CommandLine.arguments)
        if options.offscreen {
            error = "Rendering offscreen (headless run)."
            return
        }
        do {
            controller = try GameController(device: device, options: options)
        } catch {
            self.error = "Failed to start renderer: \(error)"
            print(self.error!)
        }
    }
}

/// MTKView that takes keyboard focus and forwards keys and mouse to the game.
final class GameMTKView: MTKView {
    weak var controller: GameController?
    private var lastDrag: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        window?.acceptsMouseMovedEvents = true
        // Give the mouse back when the window stops being key (Cmd-Tab, another window), and
        // pause whatever was running
        if let window {
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.setCapture(false)
                self?.controller?.windowLostFocus()
            }
        }
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        controller?.keys.keyDown(event.keyCode, isRepeat: event.isARepeat)
    }
    override func keyUp(with event: NSEvent) { controller?.keys.keyUp(event.keyCode) }
    override func flagsChanged(with event: NSEvent) {
        // Shift arrives as a modifier change, not a key press
        if event.modifierFlags.contains(.shift) { controller?.keys.keyDown(Key.shift, isRepeat: true) }
        else { controller?.keys.keyUp(Key.shift); controller?.keys.keyUp(Key.rightShift) }
        // Option slows the photo camera
        if event.modifierFlags.contains(.option) { controller?.keys.keyDown(Key.option, isRepeat: true) }
        else { controller?.keys.keyUp(Key.option) }
    }
    override func resignFirstResponder() -> Bool { controller?.keys.releaseAll(); setCapture(false); return true }
    override func mouseDown(with event: NSEvent) {
        lastDrag = event.locationInWindow
        window?.makeFirstResponder(self)
        // Explore: a click captures the mouse for FPS look (web pointer lock)
        if let controller, controller.exploring || controller.onFootLookEnabled, !controller.front.blocksGame { setCapture(true) }
    }

    // MARK: Mouse capture (pointer lock)

    private(set) var captured = false
    func setCapture(_ on: Bool) {
        guard on != captured else { return }
        captured = on
        CGAssociateMouseAndMouseCursorPosition(on ? 0 : 1)
        if on { NSCursor.hide() } else { NSCursor.unhide() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard let controller else { return }
        if captured {
            if controller.onFootLookEnabled {
                controller.onFootLook(dx: Double(event.deltaX), dy: Double(event.deltaY))
            } else if controller.exploring && !controller.front.blocksGame {
                controller.exploreLook(dx: Double(event.deltaX), dy: Double(event.deltaY))
            }
            return
        }
        // Rover driver's seat: the cursor position looks up to 15° each way
        if controller.driving && controller.roverCab && controller.front.settings.cockpitLook && bounds.width > 0 {
            let p = convert(event.locationInWindow, from: nil)
            let limit = 15 * Double.pi / 180
            controller.cabLookTarget = SIMD2(min(max(2 * p.x / bounds.width - 1, -1), 1) * limit,
                                             min(max(2 * p.y / bounds.height - 1, -1), 1) * limit)
        }
    }

    override func mouseExited(with event: NSEvent) {
        controller?.cabLookTarget = .zero
    }
    override func mouseDragged(with event: NSEvent) {
        if let controller, controller.photoActive { controller.photoLook(dx: Double(event.deltaX), dy: Double(event.deltaY)); return }
        guard let controller, !controller.front.blocksGame else { return }
        if captured { mouseMoved(with: event); return }
        guard let last = lastDrag else { return }
        let raw = event.locationInWindow
        // Mouse sensitivity and invert-Y settings scale the drag from the last point
        let settings = controller.front.settings
        let k = CGFloat(settings.mouseSensitivity)
        let p = NSPoint(x: last.x + (raw.x - last.x) * k, y: last.y + (raw.y - last.y) * k * (settings.invertY ? -1 : 1))
        defer { lastDrag = raw }
        if let lowRoad = controller.lowRoad {
            lowRoad.drag(dx: Double(p.x - last.x), dy: -Double(p.y - last.y))
            return
        }
        if controller.onFoot != nil {
            // onFootLook applies the sensitivity and invert settings itself: pass the raw drag
            controller.onFootLook(dx: Double(raw.x - last.x) * 2, dy: -Double(raw.y - last.y) * 2)
            return
        }
        if controller.orbiting {
            // Web pointer deltas: y grows downwards
            controller.orbit?.drag(dx: Double(p.x - last.x), dy: -Double(p.y - last.y))
            return
        }
        // Explore never gets here: its click captures the mouse, and a captured drag is mouse look
        if controller.exploring { return }
        if controller.driving && !controller.roverCab {
            controller.roverAzimuth -= Double(p.x - last.x) * 0.008
            controller.roverElevation = min(max(controller.roverElevation - Double(p.y - last.y) * 0.005, 0.03), 0.98)
            controller.roverTouchedOrbit = true
            return
        }
        controller.orbitYawOffset -= Double(p.x - last.x) * 0.005
        controller.orbitPitch = min(max(controller.orbitPitch - Double(p.y - last.y) * 0.005, -0.2), 1.4)
    }
    override func scrollWheel(with event: NSEvent) {
        if let controller, controller.photoActive { controller.photoScroll(Double(event.scrollingDeltaY)); return }
        guard let controller, !controller.front.blocksGame else { return }
        if let lowRoad = controller.lowRoad {
            let delta = Double(event.scrollingDeltaY)
            lowRoad.scroll(pixels: event.hasPreciseScrollingDeltas ? -delta : -delta * 16)
            return
        }
        if controller.orbiting {
            // Web wheel deltaY: scrolling up is negative and zooms in; a notched wheel reports lines
            let delta = Double(event.scrollingDeltaY)
            controller.orbit?.scroll(pixels: event.hasPreciseScrollingDeltas ? -delta : -delta * 16)
            return
        }
        // Explore speed or the lander's chase distance; nothing in the rover (PlayHooks.swift)
        controller.scroll(deltaY: Double(event.scrollingDeltaY))
    }
}

struct MetalGameView: NSViewRepresentable {
    let controller: GameController

    func makeNSView(context: Context) -> GameMTKView {
        let view = GameMTKView(frame: .zero, device: controller.renderer.device)
        view.controller = controller
        view.delegate = controller
        // GameController.configureOutput switches this to an EDR float format on HDR displays
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .invalid
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 120
        // GameController sizes the drawable itself (it follows the window's backing size)
        view.autoResizeDrawable = false
        controller.focusGame = { [weak view] in view?.window?.makeFirstResponder(view) }
        controller.setMouseCapture = { [weak view] on in view?.setCapture(on) }
        controller.photo.viewSize = { [weak view] in view.map { (Int($0.drawableSize.width), Int($0.drawableSize.height)) } }
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }

    func updateNSView(_ nsView: GameMTKView, context: Context) {}
}
