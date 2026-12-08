// Quiet Moon for Apple Vision Pro: a small launch window, then the lander in
// a fully immersive space rendered by the shared Metal engine.

import SwiftUI
import QuietMoonVision

@main
struct QuietMoonVisionApp: App {
    @State private var immersion: ImmersionStyle = .full

    var body: some Scene {
        WindowGroup {
            LaunchView()
        }
        .windowResizability(.contentSize)

        ImmersiveSpace(id: "moon") {
            QuietMoonImmersiveContent()
        }
        .immersionStyle(selection: $immersion, in: .full)
    }
}

struct LaunchView: View {
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @State private var open = false

    var body: some View {
        VStack(spacing: 20) {
            Text("Quiet Moon").font(.extraLargeTitle)
            Text("Connect a game controller. Left stick tilts, right stick yaws, triggers set the throttle, A launches, B toggles hover hold.")
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            Button(open ? "Leave the Moon" : "Fly") {
                Task {
                    if open {
                        await dismissImmersiveSpace()
                        open = false
                    } else if case .opened = await openImmersiveSpace(id: "moon") {
                        open = true
                    }
                }
            }
            .font(.title)
        }
        .padding(48)
        .task {
            // `-immerse` launch argument: open the Moon straight away (simulator checks)
            if ProcessInfo.processInfo.arguments.contains("-immerse"), !open,
               case .opened = await openImmersiveSpace(id: "moon") {
                open = true
            }
        }
    }
}
