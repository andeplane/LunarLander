// Words for the end of The Long Quiet (chapters 13 to 16), keyed to what the
// simulation does. Most lines are the novel's own; numbers that the novel
// states (engine stop speed and height, minutes to impact, minutes to the
// catch) are filled in from the player's actual flight.

import Foundation

public struct HomeLine: Equatable {
    public enum Speaker: String { case teo, kaia, flight, halla, caption }
    public var speaker: Speaker
    public var text: String
    /// Seconds on screen.
    public var seconds: Double

    public init(_ speaker: Speaker, _ text: String, seconds: Double = 5) {
        self.speaker = speaker
        self.text = text
        self.seconds = seconds
    }
}

public enum GettingHomeScript {
    // MARK: Objectives

    public enum Objective: String, CaseIterable {
        case driveWest = "Drive 80 km west along the lit ridges, ahead of the dark"
        case choosePacks = "Kilometre 30: keep six packs, or drop three"
        case reachPorch = "Reach the Porch before the window"
        case transferFuel = "Pump the packs into the Plover"
        case signalHeron = "Your transmitter is gone. Signal Heron: three mirror flashes"
        case walkWest = "Follow the prints west (optional)"
        case launch = "Light on Teo's mark. Fly the low road and burn it dry"
        case survive = "Hold on until Heron catches you"
    }

    // MARK: The drive west (chapter 13)

    public static func drive(_ event: DriveEvent, plan: HomeClock.DrivePlan?) -> [HomeLine] {
        switch event {
        case .heronPass(let orbit) where orbit == 64:
            return [HomeLine(.teo, "Sixty-four. Kaia. Where are you?"),
                    HomeLine(.kaia, "Rolling. Kilometre twenty-one. Six packs."),
                    HomeLine(.teo, "Kaia, listen. If you're late there's a thing I can do with—", seconds: 4)]
        case .heronPass(let orbit) where orbit == 65:
            if let plan, plan.packs >= 6 {
                return [HomeLine(.teo, "Sixty-five. Tell me something good."),
                        HomeLine(.kaia, "Eleven. All six on the trailer."),
                        HomeLine(.teo, "Then I trim out of my reserve and the window moves one rev. Sixty-eight. L plus one-ten. Be late, Kaia.", seconds: 7)]
            }
            return [HomeLine(.teo, "Sixty-five. Tell me something good."),
                    HomeLine(.kaia, "Twelve and a half. Kilometre forty-five. I'll make the window."),
                    HomeLine(.teo, "Good. Good. Sixty-seven, then. I'll have the door open.")]
        case .heronPass(let orbit) where orbit == 66:
            if let plan, plan.packs >= 6 {
                return [HomeLine(.teo, "Sixty-six. How's the road?"),
                        HomeLine(.kaia, "Dark in the valleys. Six packs. A hundred and eight at the Porch."),
                        HomeLine(.teo, "The ordinary road, then. Sixty-seven I come over high and we set clocks.", seconds: 6)]
            }
            return [HomeLine(.teo, "Sixty-six. How's the road?"),
                    HomeLine(.kaia, "Teo. I dropped three packs at kilometre thirty. I'll load ninety-six."),
                    HomeLine(.teo, "Read me Jonah's numbers again."),
                    HomeLine(.kaia, "Ninety-five or better, sixteen kilometres at the top, forty-seven minutes from engine stop to the ground.", seconds: 6),
                    HomeLine(.teo, "I ran those. I wanted to catch him out, and I couldn't. Not the window. Sixty-eight. L plus one-ten. You light on my mark, and I come and get you.", seconds: 8)]
        case .heronPass:
            return []
        case .choice:
            return [HomeLine(.caption, "Six packs: a hundred and eight, ready a hundred minutes after the window. Three packs: ready on the minute, with ninety-six.", seconds: 8)]
        case .dropped(let n):
            return [HomeLine(.caption, "\(n) packs stand on the crest, fittings up. FOR WHOEVER'S SHORT.", seconds: 6)]
        case .recording:
            return [HomeLine(.caption, "The rest of the recording. A stool, footsteps, a hatch. The winch, nine minutes of it.", seconds: 6),
                    HomeLine(.halla, "Heron, Survey. Teo. It's Halla. We're here. We're all here. Go home. Then come back.", seconds: 8),
                    HomeLine(.caption, "19:47. Six minutes after he lit his engine.", seconds: 5)]
        case .rollover:
            return [HomeLine(.caption, "The left front wheel climbs a block in the shadow and keeps climbing.", seconds: 4),
                    HomeLine(.caption, "The mast is gone, and the long-range set with it. The suit can still hear. It can't talk to orbit.", seconds: 7)]
        case .arrived:
            return [HomeLine(.caption, "The Porch. The Sun is resting on the horizon.", seconds: 5)]
        }
    }

    // MARK: The Porch (chapter 14)

    public static let pumpStart = HomeLine(.caption, "A quarter turn and a click through the glove. Open the pack. Open the port. Wait.", seconds: 6)
    public static func pumped(climb: Double) -> HomeLine { HomeLine(.caption, String(format: "CLIMB: %.0f", climb), seconds: 3) }
    public static let windowPass: [HomeLine] = [
        HomeLine(.teo, "Sixty-seven. Kaia, Heron. Setting clocks, like we said. Go ahead."),
        HomeLine(.teo, "Kaia, Heron. How do you read?"),
        HomeLine(.flight, "Heron, Flight. Nothing heard from the surface. We recommend you hold at altitude. It's your call, Heron.", seconds: 7),
        HomeLine(.teo, "Kaia. If you can't talk, key the mic. I'll take a click. I'll take anything."),
        HomeLine(.teo, "Kaia. I am not doing this twice."),
    ]
    public static func flash(_ n: Int) -> HomeLine {
        HomeLine(.caption, ["One.", "Two.", "Three."][max(0, min(2, n - 1))], seconds: 2)
    }
    public static let signalled: [HomeLine] = [
        HomeLine(.teo, "Three. Hell of a way to say hello. Next rev. Low road. I'm not going anywhere.", seconds: 7),
        HomeLine(.flight, "Plover, Flight. Heron reports three flashes from your position. We'll keep this channel clear for you. We're here.", seconds: 7),
    ]
    public static let signalledOrdinary: [HomeLine] = [
        HomeLine(.teo, "Three. Hell of a way to say hello. Sixty-eight, then. The ordinary road. I'm not going anywhere.", seconds: 7),
    ]
    public static let mother: [HomeLine] = [
        HomeLine(.caption, "Nine hundred metres down, sitting with her back against a boulder. She had walked until she found a chair.", seconds: 8),
        HomeLine(.kaia, "Mum. I got your letter.", seconds: 5),
        HomeLine(.caption, "Ninety-six against the ninety-five it takes. One point would lift two kilograms of cores and some paper. It would not lift her.", seconds: 8),
    ]
    public static let noTimeForTheSlope = HomeLine(
        .caption, "The prints go on west, over the lip. With six packs she is at the pump until twenty minutes before he comes.", seconds: 8)

    // MARK: The low road (chapter 15)

    public static func lowRoad(_ event: LowRoadEvent) -> [HomeLine] {
        switch event {
        case .countdown(let n) where n == 30:
            return [HomeLine(.teo, "Kaia, Heron. Here's how it goes. You light on my mark. You fly it the way the sheet says, flat and ugly, and you burn it dry. Thirty.", seconds: 8)]
        case .countdown(let n) where n == 10:
            return [HomeLine(.teo, "Ten. Nine.", seconds: 2)]
        case .countdown:
            return []
        case .mark:
            return [HomeLine(.teo, "Mark.", seconds: 2)]
        case .ignition:
            return []
        case .flame:
            return [HomeLine(.teo, "There you are. I have a flame. Keep going.", seconds: 4)]
        case .pitchingOver:
            return [HomeLine(.teo, "You're pitching over. More. More than that, Kaia. He called it a road.", seconds: 5)]
        case .height(let km):
            switch km {
            case 1: return [HomeLine(.teo, "One kilometre.", seconds: 2)]
            case 9: return [HomeLine(.teo, "Nine kilometres.", seconds: 2)]
            default: return []
            }
        case .speed(let v):
            switch v {
            case 1_000: return [HomeLine(.teo, "A thousand.", seconds: 2)]
            case 1_100: return [HomeLine(.teo, "Eleven hundred. That's nice. That's ugly, I mean. He'd approve.", seconds: 4)]
            case 1_600: return [HomeLine(.teo, "Sixteen hundred.", seconds: 2)]
            default: return []
            }
        case .engineStop(let speed, let height):
            return [HomeLine(.teo, String(format: "That's engine stop. %.0f. You're at %.1f kilometres.", speed, height / 1000), seconds: 5)]
        case .madeOrbit:
            return [HomeLine(.teo, "That's an orbit. A low one, and it's yours. I'll come to you.", seconds: 5)]
        case .arc(let minutes):
            guard let minutes else { return [] }
            return [HomeLine(.teo, String(format: "He gave you forty-seven minutes. Radar makes it %.0f.", minutes), seconds: 5)]
        case .catchPlanned(let deltaV, let behind, let minutes):
            return [HomeLine(.teo, String(format: "He also said I'd do it in forty. I'm %.0f kilometres behind you and a little above. I have to throw away %.0f metres a second. I'll be there in %.0f.", behind / 1000, deltaV, minutes), seconds: 8),
                    HomeLine(.teo, "I'm going to stop talking. It doesn't mean anything. You leave the receiver up, and you don't ask it for anything. Watch for me.", seconds: 8)]
        case .cannotCatch:
            return [HomeLine(.teo, "Kaia. I can't make that arc. Not in time. I'm sorry.", seconds: 6)]
        case .transferBurn:
            return []
        case .heronInSight:
            return [HomeLine(.caption, "A point of light in the black that had not been there on the turn before.", seconds: 6)]
        case .approach:
            return [HomeLine(.teo, "Kaia. I see you. You're rolling. Of course you're rolling. Don't try to fix it. Just sit.", seconds: 6)]
        case .closing(let m):
            switch m {
            case 3: return [HomeLine(.teo, "Three metres.", seconds: 2)]
            case 2: return [HomeLine(.teo, "Two. Don't breathe.", seconds: 2)]
            default: return []
            }
        case .hardDock(let minutes):
            return [HomeLine(.teo, String(format: "Hard dock. %.0f minutes. Hold on to something.", minutes), seconds: 5)]
        case .climbOut:
            return []
        case .lowestPass:
            return [HomeLine(.caption, "Something went under us that was close enough to have a shape.", seconds: 5)]
        case .safe:
            return [HomeLine(.caption, "The ground slid down the window, and black sky came in above it where the mountains had been.", seconds: 7)]
        case .impact:
            return [HomeLine(.caption, "The ground arrives.", seconds: 4)]
        case .crashed:
            return [HomeLine(.caption, "The Plover hits the ridge.", seconds: 4)]
        case .goneRound:
            return [HomeLine(.teo, "No flame. I go round again and we think of something worse.", seconds: 5)]
        }
    }

    // MARK: First light (chapter 16)

    public static func ending(catchMinutes: Double?, walkedWest: Bool) -> [HomeLine] {
        var lines: [HomeLine] = []
        if let m = catchMinutes {
            lines.append(HomeLine(.teo, String(format: "%.0f. Jonah said forty.", m), seconds: 4))
            lines.append(HomeLine(.kaia, "He also said you'd complain.", seconds: 4))
            lines.append(HomeLine(.teo, "I'm getting to it.", seconds: 4))
        }
        lines.append(HomeLine(.caption, "Three days out. Earth ahead.", seconds: 5))
        if walkedWest {
            lines.append(HomeLine(.caption, "I told him where she was sitting, and which way she faced.", seconds: 6))
        }
        lines.append(HomeLine(.halla, "Heron, Survey. Teo. It's Halla. We're here. We're all here. Go home. Then come back.", seconds: 8))
        lines.append(HomeLine(.teo, "Six minutes after I lit. You call anyway. I told you that once.", seconds: 6))
        lines.append(HomeLine(.caption, "Twenty-six days later. Earth.", seconds: 5))
        lines.append(HomeLine(.caption, "Her row for tonight said 21:42, thirty-one minutes.", seconds: 6))
        lines.append(HomeLine(.caption, "On the very rim of the Moon, a point of light. It sat where no star is.", seconds: 7))
        lines.append(HomeLine(.teo, "On time.", seconds: 3))
        lines.append(HomeLine(.caption, "Every long quiet ends in a first light.", seconds: 8))
        return lines
    }
}
