// The campaign HUD shared by every phase: objectives on the left, gauges
// (CLIMB, oxygen, battery) on the right, radio captions at the bottom and
// full-screen story cards (titles, notes found in the world, results).

import AppKit
import QuietMoonAssets
import QuietMoonCore
import SwiftUI

private let accent = Color(red: 0.55, green: 0.78, blue: 1.0)
private let amber = Color(red: 1.0, green: 0.72, blue: 0.28)
private let red = Color(red: 1.0, green: 0.36, blue: 0.30)

private func levelColor(_ level: CampaignReadout.Level) -> Color {
    switch level {
    case .normal: return .white
    case .caution: return amber
    case .warning: return red
    }
}

private func speakerColor(_ speaker: Speaker) -> Color {
    switch speaker {
    case .teo: return Color(red: 0.62, green: 0.86, blue: 0.62)
    case .flight: return Color(red: 0.70, green: 0.76, blue: 1.0)
    case .kaia: return accent
    case .plover: return amber
    default: return .white.opacity(0.8)
    }
}

/// Everything the campaign draws over the game. Only the card takes clicks.
struct CampaignHUDView: View {
    @ObservedObject var model: CampaignHUDModel

    var body: some View {
        let d = model.data
        ZStack {
            if d.visible {
                if d.card == nil {
                    ObjectivesPanel(title: d.phaseTitle, clock: d.clock, objectives: d.objectives)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.top, 150).padding(.leading, 20)
                        .allowsHitTesting(false)
                    if !d.readouts.isEmpty {
                        VStack(alignment: .trailing, spacing: 10) {
                            ForEach(d.readouts) { ReadoutView(readout: $0) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 150).padding(.trailing, 20)
                        .allowsHitTesting(false)
                    }
                    if let prompt = d.prompt {
                        Text(prompt)
                            .font(.system(size: 15, weight: .semibold)).tracking(1)
                            .foregroundColor(.white)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Color.black.opacity(0.55)).cornerRadius(6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .offset(y: 70)
                            .allowsHitTesting(false)
                    }
                    CaptionView(line: d.caption)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 64 + d.captionLift)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.25), value: d.caption)
                }
                if let card = d.card {
                    StoryCardView(card: card, press: model.press)
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: d.card)
        .foregroundColor(.white)
    }
}

struct ObjectivesPanel: View {
    let title: String
    let clock: String
    let objectives: [Objective]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 11, weight: .semibold)).tracking(2).foregroundColor(accent)
                Text(clock).font(.system(size: 11, weight: .medium, design: .monospaced)).opacity(0.6)
            }
            ForEach(objectives.filter { $0.state != .pending }) { objective in
                ObjectiveRow(objective: objective)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(Color.black.opacity(0.5))
        .cornerRadius(10)
        .animation(.easeInOut(duration: 0.3), value: objectives)
    }
}

private struct ObjectiveRow: View {
    let objective: Objective

    var body: some View {
        let active = objective.state == .active
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(symbol).font(.system(size: 12, weight: .bold)).foregroundColor(symbolColor).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(objective.title)
                        .font(.system(size: active ? 14 : 12, weight: active ? .semibold : .regular))
                        .strikethrough(objective.state == .failed)
                        .opacity(active ? 1 : 0.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    if let progress = objective.progress, active {
                        Text(progress).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundColor(accent)
                    }
                }
                if active, let detail = objective.detail {
                    Text(detail).font(.system(size: 11)).opacity(0.65).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var symbol: String {
        switch objective.state {
        case .done: return "✓"
        case .active: return "›"
        case .failed: return "✕"
        case .pending: return "·"
        }
    }

    private var symbolColor: Color {
        switch objective.state {
        case .done: return .white.opacity(0.5)
        case .active: return accent
        case .failed: return red
        case .pending: return .white.opacity(0.4)
        }
    }
}

/// One gauge: label, big value and an optional bar with a mark (CLIMB 100).
struct ReadoutView: View {
    let readout: CampaignReadout
    @State private var blink = false

    var body: some View {
        let color = levelColor(readout.level)
        VStack(alignment: .trailing, spacing: 4) {
            Text(readout.label).font(.system(size: 11, weight: .semibold)).tracking(2).opacity(0.7)
            Text(readout.value).font(.system(size: 30, weight: .medium, design: .monospaced)).foregroundColor(color)
                .opacity(readout.level == .warning && blink ? 0.55 : 1)
            if let fraction = readout.fraction {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.15))
                    Rectangle().fill(color).frame(width: 150 * min(max(fraction, 0), 1))
                    if let mark = readout.mark {
                        Rectangle().fill(Color.white).frame(width: 2, height: 12).offset(x: 150 * mark - 1)
                    }
                }
                .frame(width: 150, height: 6)
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.5))
        .cornerRadius(10)
        .onAppear { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { blink = true } }
    }
}

/// The radio line or thought on screen.
struct CaptionView: View {
    let line: StoryLine?

    var body: some View {
        if let line {
            VStack(spacing: 4) {
                if !line.speaker.rawValue.isEmpty {
                    Text(line.speaker.rawValue).font(.system(size: 11, weight: .bold)).tracking(3)
                        .foregroundColor(speakerColor(line.speaker))
                }
                Text(line.text)
                    .font(line.speaker == .narration ? .system(size: 18, design: .serif).italic() : .system(size: 18, weight: .medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .background(Color.black.opacity(0.6))
            .cornerRadius(12)
            .id(line.text)
            .transition(.opacity)
        }
    }
}

/// Title, note and result cards.
struct StoryCardView: View {
    let card: CampaignCard
    let press: (Bool) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(card.style == .title ? 0.82 : 0.6).ignoresSafeArea()
            VStack(spacing: 16) {
                if !card.kicker.isEmpty {
                    Text(card.kicker).font(.system(size: 12, weight: .semibold)).tracking(4).foregroundColor(kickerColor)
                }
                if !card.title.isEmpty {
                    Text(card.title)
                        .font(card.style == .title ? .system(size: 52, weight: .thin) : .system(size: 30, weight: .semibold))
                        .tracking(card.style == .title ? 12 : 3)
                        .multilineTextAlignment(.center)
                }
                if !card.slug.isEmpty {
                    Text(card.slug).font(.system(size: 13, weight: .medium, design: .monospaced)).opacity(0.65)
                }
                if let figure = card.figure {
                    VStack(spacing: 2) {
                        Text(figure).font(.system(size: 96, weight: .thin, design: .monospaced)).foregroundColor(figureColor)
                        if let caption = card.figureCaption {
                            Text(caption).font(.system(size: 12, weight: .semibold)).tracking(3).opacity(0.7)
                        }
                    }
                }
                if card.style == .note {
                    note
                } else if let image = card.image.flatMap(CardImages.load) {
                    // A place found: its picture beside what Kaia sees there
                    HStack(alignment: .top, spacing: 26) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 560, maxHeight: 420)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        prose.frame(maxWidth: 440, alignment: .leading)
                    }
                } else {
                    prose.frame(maxWidth: 600)
                }
                HStack(spacing: 12) {
                    CardButton(title: card.button, primary: true) { press(true) }
                    if let secondary = card.secondaryButton { CardButton(title: secondary, primary: false) { press(false) } }
                }
                .padding(.top, 8)
                Text("Return to continue").font(.system(size: 11)).opacity(0.45)
            }
            .padding(40)
        }
        .foregroundColor(.white)
    }

    private var prose: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(card.paragraphs.enumerated()), id: \.offset) { _, text in
                Text(text).font(.system(size: 17, design: .serif)).lineSpacing(4).opacity(0.9)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let quote = card.quote {
                Text(quote).font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundColor(amber)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Writing scratched into foil: block capitals on a pale metal panel.
    private var note: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(card.paragraphs.enumerated()), id: \.offset) { _, text in
                Text(text).font(.system(size: 22, weight: .regular, design: .monospaced)).tracking(2)
                    .foregroundColor(Color(white: 0.12))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(28)
        .frame(maxWidth: 560, alignment: .leading)
        .background(LinearGradient(colors: [Color(white: 0.86), Color(white: 0.66), Color(white: 0.8)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .cornerRadius(4)
        .shadow(color: .black.opacity(0.6), radius: 20)
        .rotationEffect(.degrees(-1.2))
    }

    private var kickerColor: Color {
        switch card.style {
        case .warning: return red
        case .result: return amber
        default: return accent
        }
    }

    private var figureColor: Color { card.style == .warning ? red : (card.style == .result ? amber : .white) }
}

/// Card pictures, loaded once.
enum CardImages {
    private static var cache: [String: NSImage] = [:]
    static func load(_ name: String) -> NSImage? {
        if let image = cache[name] { return image }
        guard let url = QuietMoonAssets.url(name), let image = NSImage(contentsOf: url) else { return nil }
        cache[name] = image
        return image
    }
}

private struct CardButton: View {
    let title: String
    let primary: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: .semibold)).tracking(2)
                .frame(width: 240).padding(.vertical, 11)
                .background(primary ? accent.opacity(hovered ? 1 : 0.85) : Color.white.opacity(hovered ? 0.24 : 0.1))
                .foregroundColor(primary ? .black : .white)
                .cornerRadius(7)
                .scaleEffect(hovered ? 1.03 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}
