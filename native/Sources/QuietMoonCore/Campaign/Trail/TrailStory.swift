// The Long Quiet, phase 2: the words. Captions, Teo's passes and the clue cards, taken from
// chapters 4 to 7 of the novel (long-quiet/final in the project files), shortened for play.

import Foundation

/// Who speaks a caption: `kaia` is her thoughts (italic, no name), `voice` is Kaia aloud on the
/// radio, `system` a hint to the player. `speaker` maps them onto the campaign's voices.
public enum TrailSpeaker: String, Codable, Sendable {
    case kaia, voice, teo, flight, note, system

    public var speaker: Speaker {
        switch self {
        case .kaia: return .narration
        case .voice: return .kaia
        case .teo: return .teo
        case .flight: return .flight
        case .note: return .note
        case .system: return Speaker("HINT")
        }
    }
}

/// One caption.
public struct TrailLine: Codable, Sendable, Equatable {
    public let speaker: TrailSpeaker
    public let text: String
    public init(_ speaker: TrailSpeaker, _ text: String) {
        self.speaker = speaker
        self.text = text
    }

    /// The line for the campaign's caption queue.
    public var storyLine: StoryLine { StoryLine(speaker.speaker, text) }

    /// Seconds a caption takes in the campaign's queue (on screen plus the gap after it), so the
    /// phase's own copy of the queue, which holds the clock while Teo talks, runs in step with it.
    public var readingSeconds: Double { storyLine.displaySeconds + 0.35 + 1.0 / 60 }
}

/// A place investigated: what Kaia finds, the frame from the illustrated novel, and the line she
/// writes on the buggy's fender.
public struct TrailClue: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    /// Slug line of the scene (as in the illustrated novel).
    public let slug: String
    public let body: [String]
    /// Text found written on something (tags, cards), shown as a quote.
    public let found: String?
    /// Illustration resource name (QuietMoonAssets), if any.
    public let image: String?
    /// The fender line this clue adds.
    public let note: String?
}

public enum TrailStory {
    // MARK: Stripping the ship (chapter 4)

    /// The title card the phase opens on.
    public static let intro = TrailClue(
        id: "intro", title: "The trail", slug: "EXT. EAST FACE OF THE PORCH — THE BUGGY — L+20 H",
        body: ["Eighty kilometres east, past where Earth or Flight can ever reach me, the crew's lander still stands at their base.",
               "The Petrel landed with propellant to spare, the same pair my Plover burns, behind the same standard fitting.",
               "Strip the ship. Follow the ruts. Find the depots by their pingers. Teo can only talk when his orbit passes overhead, and after L+34 not at all."],
        found: nil, image: "LongQuiet/ch04_a.jpg", note: nil)

    public static let opening: [TrailLine] = [
        .init(.kaia, "Seventy-eight. A climb to Heron costs a hundred."),
        .init(.kaia, "The Petrel landed with propellant to spare, eighty kilometres east. The crew's ruts go there."),
        .init(.system, "Strip the Plover: everything it no longer has to lift comes off. Stop by the ship and press E."),
    ]

    public static let stripped: [TrailLine] = [
        .init(.note, "CLIMB: 84."),
        .init(.teo, "Twenty-two. Eighty-four. You're practically home."),
        .init(.voice, "I'm practically four packs short."),
        .init(.teo, "That's what I said."),
    ]

    public static let earthSets: [TrailLine] = [
        .init(.flight, "Plover, Flight. We'll be here at the window. Drive carefully."),
        .init(.voice, "Copy."),
        .init(.kaia, "The crest came up and covered it. That was Earth. It would not come back unless I did."),
    ]

    // MARK: Pingers

    public static func pingerHeard(_ depot: String) -> [TrailLine] {
        [.init(.note, "click … click … three a minute"),
         .init(.kaia, "\(depot)'s pinger. A click tells you a stake exists. It does not tell you where."),
         .init(.system, "Stop and take a bearing with the loop: press B.")]
    }

    public static func firstBearing(_ degrees: Int) -> [TrailLine] {
        [.init(.kaia, String(format: "Silence at %03d. One line is not a place.", degrees)),
         .init(.system, "Drive well across the line, at least 40 m, and take a second bearing.")]
    }

    public static func fix(_ degrees: Int) -> [TrailLine] {
        [.init(.kaia, String(format: "%03d. The lines cross. The stake should stand where they meet.", degrees)),
         .init(.system, "Drive to the cross on the map. Stop beside the stake and press E.")]
    }

    public static let bearingTooClose: [TrailLine] = [
        .init(.system, "Too close to the first bearing: the lines would cross at a shallow angle. Drive further across."),
    ]

    public static let bearingNoSignal: [TrailLine] = [
        .init(.system, "Nothing but hiss here. The stake is below the horizon: find higher ground."),
    ]

    public static let bearingMoving: [TrailLine] = [
        .init(.system, "Stop the buggy to use the loop."),
    ]

    // MARK: Depot Two (chapter 4)

    public static let depotTwo = TrailClue(
        id: "depotTwo", title: "Depot Two", slug: "EXT. DEPOT TWO — THE PIT",
        body: ["Under the foil, two oxygen bottles, survey issue. Both gauges on zero. At the neck, the seal ring split wide enough to take a thumbnail.",
               "Beside them, a third place: the soil had kept the shape of a bottle, with the marks of gloved fingers where it was lifted out.",
               "A pace away, a second trench: two more bottles with hand-cut washers. One breathed empty, one in the green. I left the good bottle where she had put it."],
        found: "NEW SEALS, SUN 4. CUT FROM GLOVE PALMS. TEST EVERY BOTTLE BEFORE YOU TRUST IT. HELD SO FAR: 6 OF 6. — A.N.",
        image: "LongQuiet/ch04_b.jpg", note: nil)

    public static let restPrompt: [TrailLine] = [
        .init(.kaia, "Seven hours in the suit. The bivvy, then."),
        .init(.system, "Rest in the bivvy until Teo's last pass: press Z. Resting saves the suit's air and lets the panels charge."),
    ]

    public static let bivvy: [TrailLine] = [
        .init(.kaia, "Helmet off for the first time in seven hours. The smell was there at once: spent gunpowder. It was the dust."),
    ]

    // MARK: Teo's passes

    /// What Teo says on each pass of the phase. Orbits 28 and 29 are chapter 4's last two.
    public static func pass(_ orbit: Int, foundDepotTwo: Bool) -> [TrailLine] {
        switch orbit {
        case 22: return []   // he speaks when the ship is stripped
        case 23: return [.init(.teo, "Twenty-three. I can see your dust from up here. Well, I can see a pixel I'm choosing to believe is your dust."),
                         .init(.voice, "Fourteen an hour. It floats.")]
        case 24: return [.init(.teo, "Twenty-four. Their plan has Depot Two at twenty-seven kilometres. Listen for three clicks a minute."),
                         .init(.teo, "Survey stakes don't talk much. They just won't shut up.")]
        case 25: return foundDepotTwo
            ? [.init(.teo, "Twenty-five. Two dead bottles and a card about seals. Huh. Write it down, Voss. Write everything down.")]
            : [.init(.teo, "Twenty-five. Nothing yet? Hollows eat line of sight. Get up on something.")]
        case 26: return [.init(.teo, "Twenty-six. Battery?"),
                         .init(.voice, "Enough, if I don't sightsee."),
                         .init(.teo, "Sightseeing is the whole job.")]
        case 27: return [.init(.teo, "Twenty-seven. You should be sleeping. That's an order from nobody.")]
        case 28: return [
            .init(.teo, "Twenty-eight. You're getting hard to reach, Voss. Four minutes, and I'm looking at you sideways."),
            .init(.voice, "Teo. Tell me day nine."),
            .init(.teo, "You've read day nine."),
            .init(.voice, "I've read the inquiry. I want it from you. Once."),
            .init(.teo, "Thirteen thirty-one, mission time, I broke the Quiet. Storm warning. Nobody acknowledged. Nobody was meant to."),
            .init(.teo, "Then the front came through. Protons. I had a ship and no cellar. Three more passes. I called on each one."),
            .init(.teo, "Then I was ordered home. I burned at nineteen forty-one."),
            .init(.voice, "A month later they called you back. For thirty-one hours."),
            .init(.teo, "A month later I was in a ward that ran off a generator. I know, Voss. I can subtract."),
            .init(.teo, "That's twenty-eight. One more pass. Then forty hours. Listen for fifty."),
        ]
        case 29: return [
            .init(.teo, "Twenty-nine. Two minutes if we're lucky. You packed?"),
            .init(.voice, "Not yet. Depot One next, then the base."),
            .init(.teo, "Drive it like it's borrowed."),
            .init(.voice, "It is borrowed. Two universities."),
            .init(.teo, "Then drive it like it's mine. Voss. Forty hours of nobody answering. I've had some practice at that. The trick is—"),
        ]
        default: return []
        }
    }

    public static let silence: [TrailLine] = [
        .init(.note, "LOSS OF SIGNAL"),
        .init(.kaia, "I never got the trick. Forty hours. Two thousand four hundred minutes."),
    ]

    // MARK: Depot One (chapter 5)

    public static let depotOne = TrailClue(
        id: "depotOne", title: "Depot One", slug: "EXT. DEPOT ONE — SAMI'S CAIRN",
        body: ["The pinger stood at the head of a pile of stones, two metres long, less than one wide, every stone fitted to its neighbours. Nobody stacks stones two metres by one over oxygen bottles.",
               "Two of the three bottles at Depot Two had leaked to nothing. One good bottle, two men, twenty-six kilometres to the next cache.",
               "Sami was the medic. He had the sum finished first. It came out at one. So he told Jonah his own gauge read high."],
        found: "SAMI OKSANEN. SUN 2.\n\nHE SAID HIS GAUGE READ HIGH. IT DIDN'T. HE DID THE SUMS BEFORE I DID. I LET HIM BE QUIET ABOUT IT. I WON'T DO THAT AGAIN.",
        image: "LongQuiet/ch05_a.jpg", note: "Sami. Cairn at Depot One, Sun 2. Gave Jonah the good bottle.")

    public static let spires: [TrailLine] = [
        .init(.kaia, "Two sparks on the horizon dead ahead. Sixty metres of rock clears this horizon at seventeen kilometres."),
        .init(.kaia, "The Gnomon. I did not need the odometer."),
    ]

    // MARK: The Gnomon (chapter 6)

    public static let arrival: [TrailLine] = [
        .init(.kaia, "Orange. The orange of a rusted tin, and the only colour in eighty kilometres of grey."),
        .init(.system, "Search the base: the stakes south of the taller spire, and the Petrel. Drive slowly near the lander: the crust there is hollow."),
    ]

    public static let stakes = TrailClue(
        id: "stakes", title: "The noon stakes", slug: "EXT. THE GNOMON — THE STAKES",
        body: ["Lengths of antenna mast, each with a foil tag. Each noon's stake stood a step from the last, and the steps bent the same way round: an analemma.",
               "Twelve close the loop. There were more than twelve. Thirteen stood a boot's length from one. Fourteen beside two.",
               "Fourteen noons. Four hundred and thirteen days. The last two tags were in a small, upright hand I had known since before I could read."],
        found: "SUN 13.   SUN 14.",
        image: nil, note: "Fourteen noon stakes. 413 days. Last two hers.")

    public static let crustWarning: [TrailLine] = [
        .init(.kaia, "The ground near the ship rings hollow under the wheels. Slowly."),
    ]

    public static let crustBroke: [TrailLine] = [
        .init(.note, "THE CRUST GIVES WAY"),
        .init(.kaia, "A plate of crust no thicker than my hand broke, and a wheel went in to the hub. I dug it out a centimetre at a time."),
    ]

    public static let petrel = TrailClue(
        id: "petrel", title: "The Petrel", slug: "EXT. THE PETREL — THE DRAIN VALVES",
        body: ["The rack of transfer packs on the flank of the descent stage: ten cradles, ten straps hanging open, and no packs.",
               "Every drain valve stood open. On the end of every line a cap, screwed home, and lock wire cut short and folded flat so it would not snag a glove.",
               "I rapped each tank. They hummed against my palm like struck bells. A leaking tank does not open its own valves. Somebody had taken it."],
        found: nil, image: "LongQuiet/ch06_b.jpg", note: "Petrel tanks drained and capped. Rack empty.")

    public static let toShelter: [TrailLine] = [
        .init(.kaia, "Sixty hours of air and a choice of where to breathe it. I had left the shelter until last, and I had been calling that priorities."),
        .init(.system, "Open the shelter, north of the spires."),
    ]

    // MARK: The shelter (chapter 7)

    public static let shelter = TrailClue(
        id: "shelter", title: "The shelter", slug: "INT. THE SHELTER — BY LAMPLIGHT",
        body: ["A photograph of five people in training whites. Teo in the middle. On his other side, a little apart, my mother.",
               "Mended suits, the patches patched. A chess set: TEO TO MOVE. The log, every entry from the Quiet in her hand.",
               "Q9: Heron relayed storm warning 13:31. All to the Well. The rest of the book was blank.",
               "Through the port: the spires dead centre, the kettle framed in the notch, and a line in the dust that was too straight."],
        found: "Q2. … We hold the Quiet.",
        image: "LongQuiet/ch07_a.jpg", note: "Log, Q2: \"We hold the Quiet.\"")

    public static let kettle = TrailClue(
        id: "kettle", title: "The kettle", slug: "EXT. THE KETTLE — THE ORANGE DIG",
        body: ["A frame my own height, a dish of mirror segments, a pot at its focus. Shovel orange glass in, the Sun cooks it, out comes oxygen.",
               "Beside it a trench thirty metres long, cut with hand shovels. Four hundred days of air, out of the ground, a shovelful at a time.",
               "There were no stacked stones anywhere. She had died here, at her machine. She was not buried here."],
        found: "A.N. SUN 9.", image: "LongQuiet/ch07_b.jpg", note: "Amara. Kettle, Sun 9.")

    public static let cablePlate = TrailClue(
        id: "cablePlate", title: "The cable", slug: "EXT. THE CABLE LINE — THE JUNCTION PLATE",
        body: ["A metal plate flush in the ground, four bolts. Under it the cable ran through a junction with a test socket. My suit lead fitted it.",
               "Hiss, deeper and cleaner than my own receiver's. And in it, every twenty seconds, a click: the stake at Sami's cairn, twenty-seven kilometres off.",
               "It was theirs, and it still worked. The trough ran on without a bend. They had gone this way at every sunset for more than a year."],
        found: nil, image: nil, note: nil)

    public static let followCable: [TrailLine] = [
        .init(.system, "Follow the cable trough to where it goes."),
    ]

    public static let rim: [TrailLine] = [
        .init(.kaia, "The ground ahead ended, all at once, along an edge. A cable as thick as my thumb came up out of the soil at the lip and went over."),
        .init(.kaia, "My lamp was still on from the shelter. It showed me nothing at all."),
    ]

    // MARK: Failure

    public static let outOfAir: [TrailLine] = [
        .init(.note, "SUIT: O2 LOW"),
        .init(.kaia, "The last bottle ran dry before the arithmetic did."),
    ]
}
