// Symbols and small shared views for the Vision Pro front end.

import SwiftUI
import QuietMoonCore

extension GameMode {
    /// SF Symbol for the mode.
    var symbol: String {
        switch self {
        case .lander: return "arrow.down.to.line"
        case .explore: return "binoculars.fill"
        case .rover: return "car.side.fill"
        }
    }

    /// Short name for compact controls.
    var shortTitle: String {
        switch self {
        case .lander: return "Lander"
        case .explore: return "Explore"
        case .rover: return "Rover"
        }
    }
}

extension ControllerInput {
    /// SF Symbol for the control (Xbox-style glyphs).
    var symbol: String {
        switch self {
        case .leftStick: return "l.joystick.fill"
        case .rightStick: return "r.joystick.fill"
        case .leftTrigger: return "lt.rectangle.roundedtop.fill"
        case .rightTrigger: return "rt.rectangle.roundedtop.fill"
        case .leftShoulder: return "lb.rectangle.roundedbottom.fill"
        case .rightShoulder: return "rb.rectangle.roundedbottom.fill"
        case .buttonA: return "a.circle.fill"
        case .buttonB: return "b.circle.fill"
        case .buttonX: return "x.circle.fill"
        case .buttonY: return "y.circle.fill"
        case .dpadUpDown: return "dpad.up.filled"
        case .dpadLeftRight: return "dpad.left.filled"
        case .menu: return "line.3.horizontal.circle.fill"
        }
    }
}

/// A mode's menu picture, or a quiet night-sky placeholder while it renders.
struct MoonPicture: View {
    @Environment(AppModel.self) private var model
    let mode: GameMode

    var body: some View {
        Group {
            if let image = model.preview(mode) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Color(white: 0.02), Color(white: 0.09), Color(white: 0.16)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }
}
