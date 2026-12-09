// Words for the Well phase: objectives, captions and the things Kaia reads down there.
// Taken from chapters 8-12 of The Long Quiet (long-quiet/final). Kept short: one or two
// lines a beat, in the crew's own hands where the book quotes them.
//
// These small types stand in for the shared campaign framework's Objective and caption
// queue until that lands; the phase maps onto it then.

public enum WellSpeaker: String, Sendable, Codable {
    case kaia, teo, halla, jonah, sami, amara, note, log
    /// Name shown before a line, or nil for Kaia's own thoughts.
    public var label: String? {
        switch self {
        case .kaia: return nil
        case .teo: return "TEO"
        case .halla: return "HALLA"
        case .jonah: return "JONAH"
        case .sami: return "SAMI"
        case .amara: return "AMARA"
        case .note: return "NOTE"
        case .log: return "RADIO LOG"
        }
    }
}

public struct WellCaption: Sendable, Equatable {
    public var speaker: WellSpeaker
    public var text: String
    /// Seconds on screen.
    public var seconds: Double
    public init(_ speaker: WellSpeaker, _ text: String, _ seconds: Double = 4.5) {
        self.speaker = speaker
        self.text = text
        self.seconds = seconds
    }
}

public enum WellObjectiveID: String, CaseIterable, Sendable, Codable {
    case wakeRover, rigLine, descend, findPacks, rigHoist, haul, listen, coldWall, roll
}

public struct WellObjective: Sendable, Equatable {
    public var id: WellObjectiveID
    public var title: String
    /// Optional objectives can be left undone; the phase result records them.
    public var optional: Bool
    public var done = false
    /// Short progress, e.g. "3 of 6 packs".
    public var progress: String?
}

public enum WellStory {
    public static func objectives() -> [WellObjective] {
        [
            WellObjective(id: .wakeRover, title: "Wake the crew rover and read its radio log", optional: false),
            WellObjective(id: .rigLine, title: "Splice the crew's line to yours at the winch", optional: false),
            WellObjective(id: .descend, title: "Rope down 105 m into the Well", optional: false),
            WellObjective(id: .findPacks, title: "Find what the crew left on the floor", optional: false),
            WellObjective(id: .rigHoist, title: "Bring up the spare line and rig a hoist on the buggy's wheel", optional: true),
            WellObjective(id: .haul, title: "Get fuel packs up to the trailer (4 make a climb, 6 fill it)", optional: false),
            WellObjective(id: .listen, title: "Play the crew's recording at the listening post", optional: false),
            WellObjective(id: .coldWall, title: "Recover what is behind the cold wall", optional: true),
            WellObjective(id: .roll, title: "Roll west before L+100", optional: false),
        ]
    }

    // MARK: Beats

    public static let arrive: [WellCaption] = [
        .init(.kaia, "A hundred metres across and a hundred and five deep. Nine years of figures, and now a hole.", 5),
        .init(.kaia, "Across the pit stands the crew's dead rover. The winch beside it is dead too.", 4.5),
    ]

    public static let radioLog: [WellCaption] = [
        .init(.log, "Q9  15:29  Carrier and voice received: Heron. Transmissions: none.", 4),
        .init(.log, "Q9  17:27  Carrier and voice received: Heron. Transmissions: none.", 4),
        .init(.log, "Q9  19:25  Carrier and voice received: Heron. Transmissions: none.", 4),
        .init(.log, "Q9  19:47  Transmission out, 22 seconds.", 3.5),
        .init(.kaia, "So they heard him. Three passes, and nobody keyed the mic.", 4.5),
        .init(.kaia, "She held the Quiet. Even then.", 4),
    ]

    public static let splice: [WellCaption] = [
        .init(.kaia, "Sixty metres of mine on top, seventy of theirs below. A double fisherman's, four tries in gloves.", 5),
    ]

    public static let overEdge: [WellCaption] = [
        .init(.kaia, "A hundred and twenty kilograms with the suit. On this line, what a six-year-old weighs at home.", 5),
    ]

    public static let intoShadow: [WellCaption] = [
        .init(.kaia, "The warmth on my back was there, and then it had never been.", 4.5),
    ]

    public static let knot: [WellCaption] = [
        .init(.kaia, "The knot. A brake cannot swallow a knot. Clamp above it, stand, move the brake, sit back.", 5),
    ]

    public static let floor: [WellCaption] = [
        .init(.kaia, "Seventeen degrees. A mild afternoon in spring, a hundred and five metres down.", 4.5),
    ]

    public static let camp: [WellCaption] = [
        .init(.kaia, "Three bunks under the overhang, bedding rolled square. Three. They built this after Sami.", 5),
    ]

    public static let tally: [WellCaption] = [
        .init(.kaia, "Fourteen rows of strokes in the basalt. The last two in one hand, and the fourteenth stops short.", 5),
    ]

    public static let graves: [WellCaption] = [
        .init(.note, "AMARA NWOSU. SUN 9.", 3.5),
        .init(.note, "Jonah Reyes. Sun 12.", 3.5),
        .init(.kaia, "Two slabs. Nobody was left to lay a third.", 4),
    ]

    public static let packs: [WellCaption] = [
        .init(.note, "PETREL RESIDUALS. 10 PACKS. STD FITTING. FOR WHOEVER'S SHORT. — J.R.", 5),
        .init(.kaia, "All ten in the green. Four points a pack. Four make a hundred, a climb to Heron. There are ten.", 5),
        .init(.note, "THE LOW ROAD. IF THE PACKS GET YOU TO 100, STOP READING AND GO HOME.", 4.5),
        .init(.note, "NEEDS A CATCHER. TEO WOULD DO IT IN FORTY AND COMPLAIN FOR THE OTHER SEVEN.", 5),
    ]

    public static let sparePeg: [WellCaption] = [
        .init(.kaia, "Their spare line, coiled on a peg out of the sun, clean as the day it was reeled.", 4.5),
    ]

    public static let recorderTag: [WellCaption] = [
        .init(.note, "Cores and H.V. papers: alcove behind the cold wall.", 4.5),
    ]

    public static let recording: [WellCaption] = [
        .init(.teo, "Survey, Heron. If you can't talk, key the mic. I'll take a click. I'll take anything.", 5),
        .init(.halla, "For the record, this is my decision. Jonah Reyes has asked to ride the winch up and answer Heron from the rover. I have said no.", 6),
        .init(.jonah, "He's sick as a dog and he's calling us, and we're sitting in a hole listening to him do it.", 5),
        .init(.jonah, "He'll think he left us, Halla. He'll go home and he'll think that for the rest of his life.", 5),
        .init(.sami, "Nine minutes up. Then the call. Then nine down. At the rates Teo read us, I wouldn't sign for it.", 5.5),
        .init(.halla, "You heard him. He has one dose already. If he hears us he stays, and every orbit he stays is a piece of his life.", 6),
        .init(.halla, "He goes home if there is no one to stay for. In six days Lantern wakes and I tell him myself, and he can hate me.", 6),
        .init(.amara, "He would stay, Jonah. So would you.", 4),
        .init(.kaia, "She never said the measurement. Nobody in that room mentioned the array at all.", 5),
    ]

    public static let colder: [WellCaption] = [
        .init(.kaia, "The cuff went to fifteen, then twelve. Sunlight has never touched the north wall.", 4.5),
    ]

    public static let alcove: [WellCaption] = [
        .init(.kaia, "A slab leaning on the wall like a book on a shelf, and behind it a slot the width of my shoulders. Nine degrees.", 5.5),
        .init(.kaia, "Two grey blocks in a foam cradle, a notebook, and an envelope: To whoever comes.", 5),
        .init(.halla, "I am Halla Voss, commander of Farside Survey Four, and I am the last of us. You are on a clock, so I will put things in the order you need them.", 6.5),
        .init(.halla, "The cores hold fourteen days of the sky as it was before there were any stars in it. Take them home.", 5.5),
        .init(.halla, "If he is alive, tell him that we heard him, that Jonah argued, and that the order was mine alone.", 5.5),
    ]

    public static let hoistRigged: [WellCaption] = [
        .init(.kaia, "Buggy strapped to the winch's foot, left rear wheel jacked clear. A wheel that turns in the air with a line on it is a winch.", 6),
    ]

    public static let packStrike: [WellCaption] = [
        .init(.kaia, "A pack swung into the rock. Easy on the wheel.", 3),
    ]

    public static let packCracked: [WellCaption] = [
        .init(.kaia, "That one hit hard. The fitting is cracked and it is venting. It's worth nothing now.", 4.5),
    ]

    public static let teoPassOne: [WellCaption] = [
        .init(.teo, "Voss, Heron. Fifty. I've got you sideways, call it five minutes. Go.", 4.5),
        .init(.kaia, "Amara and Jonah are under slabs on the floor of the Well. There's no third.", 4.5),
        .init(.kaia, "He drained the Petrel, Teo. Ten packs, with his initials on them. I need four.", 4.5),
        .init(.teo, "Ten. That's Jonah. Never threw away a thing in his life. You're coming home, Voss.", 4.5),
        .init(.kaia, "They heard you on all three passes. Nobody keyed a microphone.", 4),
        .init(.teo, "It wasn't an order. The tape says recommended. Then they said, your call, Heron. It was my call. I made it.", 6),
    ]

    public static let teoPassRecording: [WellCaption] = [
        .init(.kaia, "Don't talk. I have a recording from the listening post. It's Q9, from inside the Well.", 4.5),
        .init(.teo, "Copy. Play it.", 3),
        .init(.kaia, "I put the file on the channel. A hundred kilometres up, a man in a seat listened to my mother say it was her decision.", 6),
        .init(.kaia, "He kept the channel open. Three minutes of his breathing, and then the point of light went down into the west.", 5.5),
    ]

    public static let lowBottle: [WellCaption] = [
        .init(.kaia, "One hour left in the bottle.", 3),
    ]

    public static let lateWarning: [WellCaption] = [
        .init(.kaia, "Two hours to L+100. Eighty kilometres at eleven an hour, and the window does not wait.", 5),
    ]
}
