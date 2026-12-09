// Words for the end of The Long Quiet (chapters 13 to 16), keyed to what the
// simulation does. Most lines are the novel's own; numbers that the novel
// states (engine stop speed and height, minutes to impact, minutes to the
// catch) are filled in from the player's actual flight.

import Foundation

/// Names for voices the campaign's Speaker list does not have.
public extension Speaker {
    static let halla = Speaker("HALLA")
}

public enum GettingHomeScript {
    // MARK: Objectives

    /// Objective ids, in order.
    public enum Step: String, CaseIterable {
        case drive, choose, porch, pump, signal, walk, launch, hold
    }

    public static func objectives() -> [Objective] {
        [
            Objective(id: Step.drive.rawValue, title: "Drive 80 km west along the lit ridges, ahead of the dark", state: .active),
            Objective(id: Step.choose.rawValue, title: "Kilometre 30: keep every pack, or drop to three"),
            Objective(id: Step.porch.rawValue, title: "Reach the Porch before the window"),
            Objective(id: Step.pump.rawValue, title: "Pump the packs into the Plover"),
            Objective(id: Step.signal.rawValue, title: "Your transmitter is gone. Signal Heron with three mirror flashes"),
            Objective(id: Step.walk.rawValue, title: "Follow the prints west", detail: "Optional"),
            Objective(id: Step.launch.rawValue, title: "Light on Teo's mark. Fly the low road and burn it dry"),
            Objective(id: Step.hold.rawValue, title: "Hold on until Heron catches you"),
        ]
    }

    // MARK: The drive west (chapter 13)

    /// `loaded`: packs on the trailer when she left the Well (six in the story); `km`: where the
    /// buggy is when the line is said.
    public static func drive(_ event: DriveEvent, plan: HomeClock.DrivePlan?, loaded: Int = HomeClock.packsLoaded,
                             km: Double = 21) -> [StoryLine] {
        let where_ = "Kilometre " + spoken(Int(km.rounded())) + "."
        let packWord = { (n: Int) in n == 1 ? "pack" : "packs" }
        switch event {
        case .heronPass(let orbit) where orbit == 64:
            return [StoryLine(.teo, "Sixty-four. Kaia. Where are you?"),
                    StoryLine(.kaia, "Rolling. \(where_) \(spoken(loaded).capitalizedFirst) \(packWord(loaded))."),
                    StoryLine(.teo, "Kaia, listen. If you're late there's a thing I can do with—", duration: 4)]
        case .heronPass(let orbit) where orbit == 65:
            if let plan, plan.tanks >= 100 {
                return [StoryLine(.teo, "Sixty-five. Tell me something good."),
                        StoryLine(.kaia, "\(spokenSpeed(HomeClock.buggySpeed(packs: plan.packs)).capitalizedFirst). All \(spoken(plan.packs)) on the trailer."),
                        StoryLine(.teo, "Then I trim out of my reserve and the window moves one rev. Sixty-eight. L plus one-ten. Be late, Kaia.", duration: 7)]
            }
            return [StoryLine(.teo, "Sixty-five. Tell me something good."),
                    StoryLine(.kaia, "\(spokenSpeed(HomeClock.buggySpeed(packs: plan?.packs ?? 3)).capitalizedFirst). \(where_) I'll make the window."),
                    StoryLine(.teo, "Good. Good. Sixty-seven, then. I'll have the door open.")]
        case .heronPass(let orbit) where orbit == 66:
            if let plan, plan.tanks >= 100 {
                return [StoryLine(.teo, "Sixty-six. How's the road?"),
                        StoryLine(.kaia, "Dark in the valleys. \(spoken(plan.packs).capitalizedFirst) packs. \(spoken(Int(plan.tanks.rounded(.down))).capitalizedFirst) at the Porch."),
                        StoryLine(.teo, "The ordinary road, then. Sixty-seven I come over high and we set clocks.", duration: 6)]
            }
            return [StoryLine(.teo, "Sixty-six. How's the road?"),
                    StoryLine(.kaia, dropped(loaded: loaded, kept: plan?.packs ?? 3, tanks: plan?.tanks ?? 96)),
                    StoryLine(.teo, "Read me Jonah's numbers again."),
                    StoryLine(.kaia, "Ninety-five or better, sixteen kilometres at the top, forty-seven minutes from engine stop to the ground.", duration: 6),
                    StoryLine(.teo, "I ran those. I wanted to catch him out, and I couldn't. Not the window. Sixty-eight. L plus one-ten. You light on my mark, and I come and get you.", duration: 8)]
        case .heronPass:
            return []
        case .choice:
            return [StoryLine(.narration, "\(spoken(loaded).capitalizedFirst) packs: a real climb, ready after the window. Three packs: ready on the minute, one point over the pencil.", duration: 8)]
        case .dropped(let n):
            return [StoryLine(.narration, "\(spoken(n).capitalizedFirst) \(packWord(n)) \(n == 1 ? "stands" : "stand") on the crest, fittings up. FOR WHOEVER'S SHORT.", duration: 6)]
        case .recording:
            return [StoryLine(.narration, "The rest of the recording. A stool, footsteps, a hatch. The winch, nine minutes of it.", duration: 6),
                    StoryLine(.halla, "Heron, Survey. Teo. It's Halla. We're here. We're all here. Go home. Then come back.", duration: 8),
                    StoryLine(.narration, "19:47. Six minutes after he lit his engine.", duration: 5)]
        case .rollover:
            return [StoryLine(.narration, "The left front wheel climbs a block in the shadow and keeps climbing.", duration: 4),
                    StoryLine(.narration, "The mast is gone, and the long-range set with it. The suit can still hear. It can't talk to orbit.", duration: 7)]
        case .arrived:
            return [StoryLine(.narration, "The Porch. The Sun is resting on the horizon.", duration: 5)]
        }
    }

    private static func dropped(loaded: Int, kept: Int, tanks: Double) -> String {
        let load = spoken(Int(tanks.rounded(.down)))
        let gone = loaded - kept
        if gone <= 0 {
            return "Teo. \(spoken(loaded).capitalizedFirst) \(loaded == 1 ? "pack" : "packs") came out of the Well. I'll load \(load)."
        }
        return "Teo. I dropped \(spoken(gone)) \(gone == 1 ? "pack" : "packs") at kilometre thirty. I'll load \(load)."
    }

    /// "six", "a hundred and eight": numbers as the book writes speech.
    public static func spoken(_ n: Int) -> String {
        let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                    "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        guard n >= 0 else { return "minus " + spoken(-n) }
        if n < 20 { return ones[n] }
        if n < 100 { return tens[n / 10] + (n % 10 == 0 ? "" : "-" + ones[n % 10]) }
        if n < 1000 {
            let rest = n % 100
            let hundreds = n / 100 == 1 ? "a hundred" : ones[n / 100] + " hundred"
            return rest == 0 ? hundreds : hundreds + " and " + spoken(rest)
        }
        return "\(n)"
    }

    /// "eleven", "eleven and a half": the buggy's speed in km/h.
    public static func spokenSpeed(_ kmh: Double) -> String {
        let whole = Int(kmh.rounded(.down))
        return kmh - Double(whole) >= 0.25 ? spoken(whole) + " and a half" : spoken(whole)
    }

    // MARK: The Porch (chapter 14)

    public static let pumpStart = StoryLine(.narration, "A quarter turn and a click through the glove. Open the pack. Open the port. Wait.", duration: 6)
    public static func pumped(climb: Double) -> StoryLine { StoryLine(.narration, String(format: "CLIMB: %.0f", climb), duration: 3) }
    public static let windowPass: [StoryLine] = [
        StoryLine(.teo, "Sixty-seven. Kaia, Heron. Setting clocks, like we said. Go ahead."),
        StoryLine(.teo, "Kaia, Heron. How do you read?"),
        StoryLine(.flight, "Heron, Flight. Nothing heard from the surface. We recommend you hold at altitude. It's your call, Heron.", duration: 7),
        StoryLine(.teo, "Kaia. If you can't talk, key the mic. I'll take a click. I'll take anything."),
        StoryLine(.teo, "Kaia. I am not doing this twice."),
    ]
    public static func flash(_ n: Int) -> StoryLine {
        StoryLine(.narration, ["One.", "Two.", "Three."][max(0, min(2, n - 1))], duration: 2)
    }
    public static let signalled: [StoryLine] = [
        StoryLine(.teo, "Three. Hell of a way to say hello. Next rev. Low road. I'm not going anywhere.", duration: 7),
        StoryLine(.flight, "Plover, Flight. Heron reports three flashes from your position. We'll keep this channel clear for you. We're here.", duration: 7),
    ]
    public static let signalledOrdinary: [StoryLine] = [
        StoryLine(.teo, "Three. Hell of a way to say hello. Sixty-eight, then. The ordinary road. I'm not going anywhere.", duration: 7),
    ]
    public static let mother: [StoryLine] = [
        StoryLine(.narration, "Nine hundred metres down, sitting with her back against a boulder. She had walked until she found a chair.", duration: 8),
        StoryLine(.kaia, "Mum. I got your letter.", duration: 5),
        StoryLine(.narration, "Ninety-six against the ninety-five it takes. One point would lift two kilograms of cores and some paper. It would not lift her.", duration: 8),
    ]
    public static let noTimeForTheSlope = StoryLine(
        .narration, "The prints go on west, over the lip. With every pack kept she is at the pump almost until he comes.", duration: 8)

    // MARK: The low road (chapter 15)

    public static func lowRoad(_ event: LowRoadEvent) -> [StoryLine] {
        switch event {
        case .countdown(let n) where n == 30:
            return [StoryLine(.teo, "Kaia, Heron. Here's how it goes. You light on my mark. You fly it the way the sheet says, flat and ugly, and you burn it dry. Thirty.", duration: 8)]
        case .countdown(let n) where n == 10:
            return [StoryLine(.teo, "Ten. Nine.", duration: 2)]
        case .countdown:
            return []
        case .mark:
            return [StoryLine(.teo, "Mark.", duration: 2)]
        case .ignition:
            return []
        case .flame:
            return [StoryLine(.teo, "There you are. I have a flame. Keep going.", duration: 4)]
        case .pitchingOver:
            return [StoryLine(.teo, "You're pitching over. More. More than that, Kaia. He called it a road.", duration: 5)]
        case .height(let km):
            switch km {
            case 1: return [StoryLine(.teo, "One kilometre.", duration: 2)]
            case 9: return [StoryLine(.teo, "Nine kilometres.", duration: 2)]
            default: return []
            }
        case .speed(let v):
            switch v {
            case 1_000: return [StoryLine(.teo, "A thousand.", duration: 2)]
            case 1_100: return [StoryLine(.teo, "Eleven hundred. That's nice. That's ugly, I mean. He'd approve.", duration: 4)]
            case 1_600: return [StoryLine(.teo, "Sixteen hundred.", duration: 2)]
            default: return []
            }
        case .engineStop(let speed, let height):
            return [StoryLine(.teo, String(format: "That's engine stop. %.0f. You're at %.1f kilometres.", speed, height / 1000), duration: 5)]
        case .madeOrbit:
            return [StoryLine(.teo, "That's an orbit. A low one, and it's yours. I'll come to you.", duration: 5)]
        case .arc(let minutes):
            guard let minutes else { return [] }
            return [StoryLine(.teo, String(format: "He gave you forty-seven minutes. Radar makes it %.0f.", minutes), duration: 5)]
        case .catchPlanned(let deltaV, let behind, let minutes):
            return [StoryLine(.teo, String(format: "He also said I'd do it in forty. I'm %.0f kilometres behind you and a little above. I have to throw away %.0f metres a second. I'll be there in %.0f.", behind / 1000, deltaV, minutes), duration: 8),
                    StoryLine(.teo, "I'm going to stop talking. It doesn't mean anything. You leave the receiver up, and you don't ask it for anything. Watch for me.", duration: 8)]
        case .cannotCatch:
            return [StoryLine(.teo, "Kaia. I can't make that arc. Not in time. I'm sorry.", duration: 6)]
        case .transferBurn:
            return []
        case .heronInSight:
            return [StoryLine(.narration, "A point of light in the black that had not been there on the turn before.", duration: 6)]
        case .approach:
            return [StoryLine(.teo, "Kaia. I see you. You're rolling. Of course you're rolling. Don't try to fix it. Just sit.", duration: 6)]
        case .closing(let m):
            switch m {
            case 3: return [StoryLine(.teo, "Three metres.", duration: 2)]
            case 2: return [StoryLine(.teo, "Two. Don't breathe.", duration: 2)]
            default: return []
            }
        case .hardDock(let minutes):
            return [StoryLine(.teo, String(format: "Hard dock. %.0f minutes. Hold on to something.", minutes), duration: 5)]
        case .climbOut:
            return []
        case .lowestPass:
            return [StoryLine(.narration, "Something went under us that was close enough to have a shape.", duration: 5)]
        case .safe:
            return [StoryLine(.narration, "The ground slid down the window, and black sky came in above it where the mountains had been.", duration: 7)]
        case .impact:
            return [StoryLine(.narration, "The ground arrives.", duration: 4)]
        case .crashed:
            return [StoryLine(.narration, "The Plover hits the ridge.", duration: 4)]
        case .goneRound:
            return [StoryLine(.teo, "No flame. I go round again and we think of something worse.", duration: 5)]
        }
    }

    // MARK: First light (chapter 16)

    public static func ending(catchMinutes: Double?, walkedWest: Bool) -> [StoryLine] {
        var lines: [StoryLine] = []
        if let m = catchMinutes {
            lines.append(StoryLine(.teo, String(format: "%.0f. Jonah said forty.", m), duration: 4))
            lines.append(StoryLine(.kaia, "He also said you'd complain.", duration: 4))
            lines.append(StoryLine(.teo, "I'm getting to it.", duration: 4))
        }
        lines.append(StoryLine(.narration, "Three days out. Earth ahead.", duration: 5))
        if walkedWest {
            lines.append(StoryLine(.narration, "I told him where she was sitting, and which way she faced.", duration: 6))
        }
        lines.append(StoryLine(.halla, "Heron, Survey. Teo. It's Halla. We're here. We're all here. Go home. Then come back.", duration: 8))
        lines.append(StoryLine(.teo, "Six minutes after I lit. You call anyway. I told you that once.", duration: 6))
        lines.append(StoryLine(.narration, "Twenty-six days later. Earth.", duration: 5))
        lines.append(StoryLine(.narration, "Her row for tonight said 21:42, thirty-one minutes.", duration: 6))
        lines.append(StoryLine(.narration, "On the very rim of the Moon, a point of light. It sat where no star is.", duration: 7))
        lines.append(StoryLine(.teo, "On time.", duration: 3))
        lines.append(StoryLine(.narration, "Every long quiet ends in a first light.", duration: 8))
        return lines
    }
}

public extension String {
    /// "Six packs": the first letter upper-cased.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
