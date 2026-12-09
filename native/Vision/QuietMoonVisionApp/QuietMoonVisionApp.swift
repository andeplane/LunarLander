// Quiet Moon for Apple Vision Pro: a glass main menu window, then the Moon in
// a fully immersive space rendered by the shared Metal engine, with a small
// pause panel that floats in the space.

import SwiftUI
import QuietMoonVision

@main
struct QuietMoonVisionApp: App {
    @State private var model = AppModel()
    @State private var immersion: ImmersionStyle = .full

    var body: some Scene {
        WindowGroup(id: SceneID.menu) {
            MainMenuView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        WindowGroup(id: SceneID.panel) {
            PanelView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .defaultWindowPlacement { _, _ in WindowPlacement(.utilityPanel) }

        ImmersiveSpace(id: SceneID.moon) {
            QuietMoonImmersiveContent(session: model.session)
        }
        .immersionStyle(selection: $immersion, in: .full)
        // The player's own hands stay visible over the Moon: they hold the controls
        .upperLimbVisibility(.visible)
    }
}
