// macOS host: a SwiftUI window with the Metal view and a SwiftUI HUD.
//
// Command-line options (handy for unattended runs):
//   --autoplay          fly mission with the built-in autopilot
//   --mission N         start at mission N (0-based)
//   --benchmark S       run S seconds after a 3 s warm-up, print fps, quit
//   --fullscreen        start in full screen

import AppKit
import MetalKit
import SwiftUI

struct LaunchOptions {
    var autoplay = false
    var mission = 0
    var benchmarkSeconds = 0.0
    var fullscreen = false

    static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--autoplay": o.autoplay = true
            case "--fullscreen": o.fullscreen = true
            case "--mission": i += 1; o.mission = Int(args[safe: i] ?? "") ?? 0
            case "--benchmark": i += 1; o.benchmarkSeconds = Double(args[safe: i] ?? "") ?? 10
            default: break
            }
            i += 1
        }
        return o
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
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

@main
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
        do {
            controller = try GameController(device: device, options: LaunchOptions.parse(CommandLine.arguments))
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
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        controller?.keys.keyDown(event.keyCode, isRepeat: event.isARepeat)
    }
    override func keyUp(with event: NSEvent) { controller?.keys.keyUp(event.keyCode) }
    override func resignFirstResponder() -> Bool { controller?.keys.releaseAll(); return true }
    override func mouseDown(with event: NSEvent) { lastDrag = event.locationInWindow; window?.makeFirstResponder(self) }
    override func mouseDragged(with event: NSEvent) {
        guard let controller, let last = lastDrag else { return }
        let p = event.locationInWindow
        controller.orbitYawOffset -= Double(p.x - last.x) * 0.005
        controller.orbitPitch = min(max(controller.orbitPitch - Double(p.y - last.y) * 0.005, -0.2), 1.4)
        lastDrag = p
    }
    override func scrollWheel(with event: NSEvent) {
        guard let controller else { return }
        controller.orbitDistance = min(max(controller.orbitDistance * (1 - Double(event.scrollingDeltaY) * 0.01), 6), 200)
    }
}

struct MetalGameView: NSViewRepresentable {
    let controller: GameController

    func makeNSView(context: Context) -> GameMTKView {
        let view = GameMTKView(frame: .zero, device: controller.renderer.device)
        view.controller = controller
        view.delegate = controller
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .invalid
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 120
        view.autoResizeDrawable = true
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }

    func updateNSView(_ nsView: GameMTKView, context: Context) {}
}
