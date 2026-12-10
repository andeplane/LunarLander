// The Well, phase 3 of The Long Quiet (chapters 8-12, L+66 to L+100 h): the rules.
//
// Kaia arrives at the rim with the buggy and a trailer. She wakes the crew's dead rover with
// jumper leads and reads its radio log, splices her 60 m line to the crew's to make 105 m, and
// ropes down past the knot into the dark. On the floor are the crew's camp, two graves, the
// listening post and ten fuel packs. Packs go up one at a time on her harness while she climbs,
// or five at a time on a hoist she rigs from the buggy's jacked wheel and the crew's spare line,
// worked from her cuff. Every trip costs bottle time; the hoist costs battery, which the low Sun
// recharges slowly while she sleeps, and sleep costs hours. Six packs fill the trailer; four
// make a climb to orbit. She must roll west by L+100.
//
// Time: one real second is thirty story seconds (an 8 h bottle lasts 16 minutes of play).
// Movement is in real time. Pure Swift: no rendering, no platform code; the host feeds input
// and draws what `WellPhase` says.

import Foundation
import simd

public enum WellLevel: Sendable, Equatable { case rim, floor }

public enum WellPackPlace: Sendable, Equatable {
    case cache(Int)
    case carried
    case ground(SIMD3<Double>)
    /// Hanging two metres below Kaia's boots on a strap while she climbs.
    case harness
    /// Clipped to the hoist line (see WellHoist.clips for its clip).
    case hoist
    case trailer(Int)
}

public struct WellPack: Sendable, Equatable {
    public var place: WellPackPlace
    public var strikes = 0
    public var cracked: Bool { strikes >= 2 }
}

public enum WellTask: String, Sendable, Equatable {
    case jumper, splice, clipIn, rigHoist, unhook, loadTrailer, changeBottle
    case grabPack, clipToHoist, hangOnHarness, setDown, takeLine, takeCores, listen, climb, roll

    /// Seconds the action takes (real time).
    public var seconds: Double {
        switch self {
        case .jumper: return 6
        case .splice: return 8
        case .rigHoist: return 9
        case .unhook: return 2.5
        case .loadTrailer: return 1.5
        case .changeBottle: return 3
        case .grabPack: return 1.2
        case .clipToHoist: return 1.5
        case .hangOnHarness: return 1.5
        case .setDown: return 0.8
        case .takeLine: return 1.5
        case .takeCores: return 3
        case .roll: return 2.5
        case .clipIn, .listen, .climb: return 0
        }
    }
}

public struct WellAction: Sendable, Equatable {
    public var task: WellTask
    public var prompt: String
    public var pack: Int?
}

public enum WellMode: Sendable, Equatable {
    case walk(WellLevel)
    /// On the descent line; see ropeDepth.
    case rope
    /// Passing the knot: four steps, each started with the interact key.
    case knot(step: Int, up: Bool, busy: Double)
    case task(WellAction, elapsed: Double, level: WellLevel)
    /// Playing the crew's recording at the listening post.
    case listening
    /// Sleeping in the bivvy at the buggy while the hours pass (no bottle used).
    case resting(hours: Double, elapsed: Double)
    case finished
    case failed(String)
}

public enum WellSpareLine: Sendable, Equatable { case peg, carried, rim, hoist }

public struct WellInput: Sendable, Equatable {
    /// x = strafe right, y = forward (on the line: up).
    public var move = SIMD2<Double>(0, 0)
    /// Look change this frame (rad): x = yaw left, y = pitch up.
    public var look = SIMD2<Double>(0, 0)
    public var run = false
    public var interact = false
    public var haul = false
    public var winchFaster = false
    public var winchSlower = false
    public var lampToggle = false
    public var rest = false
    /// Change to a fresh bottle (at the buggy).
    public var changeBottle = false
    public var skipCaption = false
    public init() {}
}

public enum WellEvent: Sendable, Equatable {
    case objective(WellObjectiveID)
    case strike(pack: Int, cracked: Bool)
    case checkpoint
    case teoPass
    case finished
    case failed(String)
}

public struct WellResult: Sendable, Equatable {
    /// Intact packs on the trailer: each is four points on the climb gauge.
    public var packs: Int
    public var crackedPacks: Int
    public var recordingPlayed: Bool
    public var teoHeardRecording: Bool
    public var coresRecovered: Bool
    public var clock: Double
    public var spareBottles: Int
    public var battery: Double
}

public struct WellPhase: Sendable, Equatable {
    // MARK: Tunables

    /// Story seconds per real second.
    public static let timeScale = 30.0
    public static let bottleHours = 8.0
    public static let deadline = 100.0
    /// The trailer is rated for 240 kg: six packs.
    public static let trailerSlots = 6
    public static let packPoints = 4.0
    public static let eyeHeight = 1.55
    /// Harness depth below the descent pulley where the splice knot sits (60 m of line from
    /// the anchor, part of it along the arm).
    public static let knotDepth = 56.4
    public static let walkSpeed = 1.6
    public static let runSpeed = 2.8
    public static let rappelSpeed = 2.4
    public static let climbSpeed = 1.25
    public static let climbSpeedLoaded = 0.9
    /// Battery the roll west needs (80 km).
    public static let rollBattery = 0.3
    public static let teoPasses: [Double] = stride(from: 74.5, through: 99.5, by: 2.0).map { $0 }
    public static let passHours = 0.25

    // MARK: State

    public let site: WellSite
    public private(set) var mode: WellMode
    /// Feet position (world).
    public private(set) var position: SIMD3<Double>
    public var yaw: Double
    public var pitch = -0.1
    /// Story clock, hours after landing.
    public private(set) var clock: Double
    public private(set) var bottle = WellPhase.bottleHours
    public private(set) var spareBottles: Int
    public private(set) var battery: Double
    public private(set) var packs: [WellPack]
    public private(set) var hoist: WellHoist
    public private(set) var spareLine = WellSpareLine.peg
    public private(set) var objectives = WellStory.objectives()
    public private(set) var captions: [WellCaption] = []
    public private(set) var captionAge = 0.0
    /// Goes up by one each time a new caption comes to the front (hosts mirror captions by it).
    public private(set) var captionSerial = 0
    public var lampOn = true

    // Rope
    public private(set) var ropeDepth = 0.0
    public private(set) var ropeSpeed = 0.0
    public private(set) var belowKnot = false

    // Buggy (x, z, yaw); it drives itself to `buggyTarget`
    public private(set) var buggy: SIMD3<Double>
    public private(set) var buggyTarget: SIMD3<Double>

    // Story flags
    public private(set) var roverWoken = false
    public private(set) var lineRigged = false
    public private(set) var reachedFloor = false
    public private(set) var recordingPlayed = false
    public private(set) var teoHeardRecording = false
    public private(set) var teoHeardFloor = false
    public private(set) var coresTaken = false
    private var seen: Set<String> = []
    private var listenLeft = 0
    private var lastPass = -1
    private var wasSunlit = true
    private var walkPhase = 0.0
    /// Bob of the eye from the bounding walk (m).
    public private(set) var eyeBob = 0.0

    public init(site: WellSite, clock: Double = 66, spareBottles: Int = 4, battery: Double = 0.35,
                terrain: (Double, Double) -> Double) {
        self.site = site
        self.clock = clock
        self.spareBottles = spareBottles
        self.battery = battery
        let lip = site.lipPoint
        buggy = SIMD3(lip.x + 16, lip.z + 7, .pi / 2)
        buggyTarget = buggy
        let start = SIMD2(lip.x + 12, lip.z + 2.5)
        position = [start.x, terrain(start.x, start.y), start.y]
        // Facing the pit
        yaw = .pi / 2
        mode = .walk(.rim)
        packs = (0..<10).map { WellPack(place: .cache($0)) }
        let pulley = site.hoistPulley
        hoist = WellHoist(lift: pulley.y - site.hoistFoot.y)
        captions = WellStory.arrive
    }

    // MARK: Derived

    public var level: WellLevel {
        switch mode {
        case .walk(let l): return l
        case .task(_, _, let l): return l
        case .rope, .knot: return position.y < site.rimY - 3 ? .floor : .rim
        case .listening: return .floor
        case .resting, .finished, .failed: return .rim
        }
    }

    public var onRope: Bool {
        switch mode { case .rope, .knot: return true; default: return false }
    }

    public var eye: SIMD3<Double> {
        onRope ? position + SIMD3(0, 1.55, 0) : position + SIMD3(0, Self.eyeHeight + eyeBob, 0)
    }

    /// Unit vector the player looks along.
    public var lookDirection: SIMD3<Double> {
        [-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)]
    }

    /// Story sun elevation (degrees) from the chapter headers: 14° at L+66 down to sunset near L+101.
    public static func sunElevationDeg(clock: Double) -> Double {
        let table: [(Double, Double)] = [(66, 14), (70, 12), (82, 8), (90, 5), (96, 2), (101, 0), (110, -3)]
        if clock <= table[0].0 { return table[0].1 }
        for i in 1..<table.count where clock <= table[i].0 {
            let (t0, e0) = table[i - 1], (t1, e1) = table[i]
            return e0 + (e1 - e0) * (clock - t0) / (t1 - t0)
        }
        return table.last!.1
    }

    /// Unit vector to the Sun: west-north-west at 38° south ("the Sun lives in the northern half
    /// of the sky"), so the east wall takes the light and the north wall never does.
    public static func sunDirection(clock: Double) -> SIMD3<Double> {
        let el = sunElevationDeg(clock: clock) * .pi / 180
        let az = 0.3   // north of west
        return simd_normalize([-cos(el) * cos(az), sin(el), -cos(el) * sin(az)])
    }

    public var sunDirection: SIMD3<Double> { Self.sunDirection(clock: clock) }
    public var sunElevationDeg: Double { Self.sunElevationDeg(clock: clock) }

    public var caption: WellCaption? { captions.first }

    /// What the next press of the interact key does while passing the knot.
    public static func knotStep(_ step: Int, up: Bool) -> String {
        let down = ["Clamp on above the knot", "Stand in the foot loop, weight off the brake",
                    "Move the brake below the knot and lock it", "Sit back and take the clamp off"]
        let climbing = ["Move the top clamp past the knot", "Stand in the foot loop",
                        "Move the lower clamp past the knot", "Sit back on the clamps"]
        return (up ? climbing : down)[min(max(step, 0), 3)]
    }

    public var trailerPacks: Int { packs.filter { if case .trailer = $0.place { return true }; return false }.count }
    public var intactTrailerPacks: Int {
        packs.filter { p in if case .trailer = p.place { return !p.cracked }; return false }.count
    }
    public var carriedPack: Int? { packs.firstIndex { $0.place == .carried } }
    public var harnessPack: Int? { packs.firstIndex { $0.place == .harness } }
    /// Climb gauge after the phase: 84 at the start (the stripped lander), four a pack.
    public var tanks: Double { 84 + Self.packPoints * Double(intactTrailerPacks) }

    public var result: WellResult {
        WellResult(packs: intactTrailerPacks, crackedPacks: packs.filter(\.cracked).count,
                   recordingPlayed: recordingPlayed, teoHeardRecording: teoHeardRecording, coresRecovered: coresTaken,
                   clock: clock, spareBottles: spareBottles, battery: battery)
    }

    /// Next Heron pass at or after the clock (start time), if any.
    public var nextPass: Double? { Self.teoPasses.first { $0 + Self.passHours > clock } }

    public var heronOverhead: Bool {
        Self.teoPasses.contains { clock >= $0 && clock < $0 + Self.passHours }
    }

    // MARK: Places at the rim

    public var crewRover: SIMD3<Double> { site.lipPoint + SIMD3(6.0, 0, -0.2) }
    /// Heading of the crew rover (yaw, three.js convention: 0 faces -z).
    public static let crewRoverYaw = Double.pi
    public var winch: SIMD3<Double> { site.lipPoint + SIMD3(0.7, 0, 0) }
    public var jumperPose: SIMD3<Double> { let p = crewRover; return [p.x, p.z + 4.9, 0] }
    /// Beside the winch, side-on to the lip (the trailer behind it stays on the rim).
    public var hoistPose: SIMD3<Double> { let p = site.lipPoint; return [p.x + 3.2, p.z + 3.2, .pi] }
    public var buggyPosition: SIMD2<Double> { [buggy.x, buggy.y] }
    /// Forward unit vector of the buggy (xz).
    public var buggyForward: SIMD2<Double> { [-sin(buggy.z), -cos(buggy.z)] }
    /// Centre of the trailer, behind the buggy.
    public var trailerCenter: SIMD2<Double> { buggyPosition - buggyForward * 3.5 }
    /// World xz of trailer slot i (two rows of three).
    public func trailerSlot(_ i: Int) -> SIMD2<Double> {
        let f = buggyForward, right = SIMD2(-f.y, f.x)
        let row = Double(i / 3) - 0.5, col = Double(i % 3) - 1
        return trailerCenter + right * (row * 0.62) + f * (col * 0.5)
    }
    /// Where a pack brought up on the harness is stood: in the crew rover's shadow.
    public var rimPackSpot: SIMD3<Double> { site.lipPoint + SIMD3(7.6, 0, 0.4) }

    // MARK: Step

    public mutating func step(dt: Double, input: WellInput, terrain: (Double, Double) -> Double) -> [WellEvent] {
        var events: [WellEvent] = []
        switch mode {
        case .finished, .failed: return events
        default: break
        }
        advanceCaptions(dt: dt, skip: input.skipCaption, events: &events)
        yaw += input.look.x
        pitch = min(max(pitch + input.look.y, -1.45), 1.45)
        if input.lampToggle { lampOn.toggle() }
        if input.winchFaster { hoist.speedSetting = min(hoist.speedSetting + 1, WellHoist.speeds.count - 1) }
        if input.winchSlower { hoist.speedSetting = max(hoist.speedSetting - 1, 0) }

        var rate = 1.0
        switch mode {
        case .walk(let level):
            rate = walk(dt: dt, input: input, level: level, terrain: terrain)
            if input.interact, let action = availableAction(terrain: terrain) { begin(action, terrain: terrain, events: &events) }
            if input.rest, level == .rim, canRest { mode = .resting(hours: 3, elapsed: 0) }
            if input.changeBottle, canChangeBottle {
                begin(WellAction(task: .changeBottle, prompt: "Changing bottles"), terrain: terrain, events: &events)
            }
        case .rope:
            rate = rope(dt: dt, input: input, terrain: terrain, events: &events)
        case .knot(let step, let up, var busy):
            rate = 1.3
            busy = max(0, busy - dt)
            if busy == 0, input.interact {
                if step == 3 {
                    belowKnot = !up
                    ropeDepth = Self.knotDepth + (up ? -0.8 : 0.8)
                    placeOnRope()
                    mode = .rope
                } else {
                    mode = .knot(step: step + 1, up: up, busy: 0.9)
                }
            } else {
                mode = .knot(step: step, up: up, busy: busy)
            }
        case .task(let action, var elapsed, let level):
            rate = 1.1
            elapsed += dt
            if elapsed >= action.task.seconds {
                mode = .walk(level)
                finish(action, terrain: terrain, events: &events)
            } else {
                mode = .task(action, elapsed: elapsed, level: level)
            }
        case .listening:
            rate = 0.9
        case .resting(let hours, var elapsed):
            rate = 0
            let realSeconds = 2.0
            let step = min(dt, realSeconds - elapsed)
            let h = hours * step / realSeconds
            clock += h
            battery = min(1, battery + h * chargeRate)
            elapsed += step
            if elapsed >= realSeconds - 1e-9 {
                mode = .walk(.rim)
                events.append(.checkpoint)
            } else {
                mode = .resting(hours: hours, elapsed: elapsed)
            }
        case .finished, .failed:
            break
        }

        // Clock and bottle
        if case .resting = mode {} else {
            let hours = dt * Self.timeScale / 3600
            clock += hours
            let before = bottle
            bottle -= hours * rate
            if before > 1, bottle <= 1 { say(WellStory.lowBottle) }
        }

        // The hoist, worked from the cuff: from the floor near its foot (the buggy's tail
        // against the sky) or from the rim
        let nearHoist = level == .floor ? simd_distance(position, site.hoistFoot) < 9
            : simd_length(SIMD2(position.x, position.z) - SIMD2(site.lipPoint.x, site.lipPoint.z)) < 16
        var walking = false
        if case .walk = mode { walking = true }
        let run = input.haul && nearHoist && walking
        var packStrikes: [(Int, Bool)] = []
        // Locals: the strike callback changes packs while the hoist itself is being stepped
        var stepped = hoist, struck = packs, charge = battery
        let hoistEvents = stepped.step(dt: dt, run: run, battery: &charge, pulleyAboveRim: WellSite.armHeight) { pack in
            struck[pack].strikes += 1
            packStrikes.append((pack, struck[pack].cracked))
            return struck[pack].cracked
        }
        hoist = stepped
        packs = struck
        battery = charge
        for e in hoistEvents {
            switch e {
            case .strike(_, let cracked): say(cracked ? WellStory.packCracked : WellStory.packStrike)
            case .arrived: say([WellCaption(.kaia, "\(hoist.clips.count) packs hang under the arm, small and bright in the band of sunlight.", 4.5)])
            case .batteryFlat: say([WellCaption(.kaia, "The buggy's cells are flat. The wheel stops. They charge while I sleep, slowly, in this light.", 5)])
            case .liftOff: break
            }
        }
        for (pack, cracked) in packStrikes { events.append(.strike(pack: pack, cracked: cracked)) }

        updateBuggy(dt: dt)
        reveals(events: &events)
        teoPasses(events: &events)
        updateObjectives(events: &events)

        if mode == .finished {
            // Rolled west: nothing after this frame counts
        } else if bottle <= 0 {
            mode = .failed("The bottle ran dry.")
            events.append(.failed("The bottle ran dry."))
        } else if clock >= Self.deadline {
            let why = "Too late. Eighty kilometres to the Porch at eleven an hour, and the window will not wait."
            mode = .failed(why)
            events.append(.failed(why))
        }
        return events
    }

    // MARK: Walking

    private var carrying: Bool { carriedPack != nil }

    private mutating func walk(dt: Double, input: WellInput, level: WellLevel, terrain: (Double, Double) -> Double) -> Double {
        var move = input.move
        let length = simd_length(move)
        if length > 1 { move /= length }
        var speed = input.run ? Self.runSpeed : Self.walkSpeed
        if carrying { speed *= 0.75 }
        let forward = SIMD2(-sin(yaw), -cos(yaw)), right = SIMD2(cos(yaw), -sin(yaw))
        let step = (forward * move.y + right * move.x) * speed * dt
        let here = SIMD2(position.x, position.z)
        var next = here + step
        if blocked(next, level: level) {
            // Slide along whatever stopped us
            let alongX = here + SIMD2(step.x, 0), alongZ = here + SIMD2(0, step.y)
            next = !blocked(alongX, level: level) ? alongX : (!blocked(alongZ, level: level) ? alongZ : here)
        }
        let ground = level == .rim ? terrain(next.x, next.y) : site.floorY(next.x, next.y)
        position = [next.x, ground, next.y]
        let moved = simd_length(next - here) / max(dt, 1e-6)
        walkPhase += moved * dt * 1.1
        // A bounding lope in a sixth of a g: the eye rises and settles with each stride
        eyeBob = moved > 0.2 ? abs(sin(walkPhase * .pi)) * min(moved, 3) * 0.035 : eyeBob * max(0, 1 - dt * 6)
        var rate = input.run && moved > 0.5 ? 1.4 : 1.0
        if carrying { rate *= 1.25 }
        return rate
    }

    private func blocked(_ p: SIMD2<Double>, level: WellLevel) -> Bool {
        switch level {
        case .rim:
            // Not over the edge, and not far from the Well
            return site.distanceFromLip(p.x, p.y) < 1.0 || site.radius(p.x, p.y) > 150
        case .floor:
            return site.radius(p.x, p.y) > site.floorReach(bearing: site.bearing(p.x, p.y), clearance: 0.8)
        }
    }

    // MARK: The line

    /// Harness depth below the pulley where Kaia's boots reach the floor.
    public var ropeBottom: Double { site.descentPulley.y - site.lineFoot.y - 0.95 }

    private mutating func placeOnRope() {
        let p = site.descentPulley
        // Beside the line, on the side away from the wall and a little to its right, so the line
        // runs down at the edge of her view rather than through the middle of it
        position = [p.x - 0.3, p.y - ropeDepth - 0.95, p.z + 0.4]
    }

    /// On the line she faces the wall it hangs against, the way anyone rappels.
    private mutating func faceTheWall() {
        let lip = site.lipPoint
        let d = SIMD2(lip.x - site.center.x, lip.z - site.center.y)
        yaw = atan2(-d.x, -d.y)
        pitch = -0.15
    }

    private mutating func rope(dt: Double, input: WellInput, terrain: (Double, Double) -> Double,
                               events: inout [WellEvent]) -> Double {
        var rate = 0.9
        if input.move.y < -0.2 {
            ropeSpeed = min(ropeSpeed + 1.5 * dt, Self.rappelSpeed)
        } else if input.move.y > 0.2 {
            ropeSpeed = -(harnessPack != nil ? Self.climbSpeedLoaded : Self.climbSpeed)
            rate = harnessPack != nil ? 1.9 : 1.6
        } else {
            ropeSpeed = ropeSpeed > 0 ? max(0, ropeSpeed - 3 * dt) : 0
        }
        var next = ropeDepth + ropeSpeed * dt
        if !belowKnot, ropeSpeed > 0, next >= Self.knotDepth {
            next = Self.knotDepth - 0.01
            ropeSpeed = 0
            mode = .knot(step: 0, up: false, busy: 0)
            sayOnce("knot", WellStory.knot)
        } else if belowKnot, ropeSpeed < 0, next <= Self.knotDepth {
            next = Self.knotDepth + 0.01
            ropeSpeed = 0
            mode = .knot(step: 0, up: true, busy: 0)
        }
        ropeDepth = max(next, 0)
        placeOnRope()
        let lit = site.sunlit(eye, sun: sunDirection)
        if wasSunlit, !lit, ropeSpeed > 0 { sayOnce("shadow", WellStory.intoShadow) }
        wasSunlit = lit
        if ropeDepth >= ropeBottom {
            // Boots on the rubble
            ropeSpeed = 0
            let foot = site.lineFoot
            let spot = SIMD2(foot.x - 0.7, foot.z)
            position = [spot.x, site.floorY(spot.x, spot.y), spot.y]
            mode = .walk(.floor)
            if !reachedFloor {
                reachedFloor = true
                say(WellStory.floor)
            }
        } else if ropeDepth <= 0.25, ropeSpeed < 0 {
            // Over the lip and onto the rim
            ropeSpeed = 0
            ropeDepth = 0
            let lip = site.lipPoint
            let spot = SIMD2(lip.x + 2.2, lip.z - 0.6)
            position = [spot.x, terrain(spot.x, spot.y), spot.y]
            mode = .walk(.rim)
            if let p = harnessPack {
                let s = rimPackSpot
                packs[p].place = .ground([s.x, terrain(s.x, s.z), s.z])
            }
            if spareLine == .carried {
                spareLine = .rim
                say([WellCaption(.kaia, "The crew's spare line came up the shaft on my harness. Now it can bring the packs up.", 4.5)])
            }
            events.append(.checkpoint)
        }
        return rate
    }

    // MARK: Actions

    public var canRest: Bool {
        guard case .walk(.rim) = mode else { return false }
        return simd_length(SIMD2(position.x, position.z) - buggyPosition) < 6 && !(hoist.speed > 0)
    }

    /// A fresh bottle from the buggy's rack (its own key, so it never hides behind another action).
    public var canChangeBottle: Bool {
        guard case .walk(.rim) = mode, carriedPack == nil else { return false }
        return near(buggyPosition, 4.5) && bottle < Self.bottleHours - 1 && spareBottles > 0
    }

    /// Battery charge per story hour in the low Sun (panels square to it).
    public var chargeRate: Double {
        0.04 * max(sin(sunElevationDeg * .pi / 180), 0) / sin(14 * .pi / 180)
    }

    /// Whether Kaia is close enough to the hoist's line to work its wheel from the cuff.
    public var haulAvailable: Bool {
        guard hoist.canRun, !onRope else { return false }
        if level == .floor { return simd_distance(position, site.hoistFoot) < 9 }
        return simd_length(SIMD2(position.x, position.z) - SIMD2(site.lipPoint.x, site.lipPoint.z)) < 16
    }

    private func near(_ p: SIMD3<Double>, _ d: Double) -> Bool {
        simd_length(SIMD2(position.x - p.x, position.z - p.z)) < d
    }
    private func near(_ p: SIMD2<Double>, _ d: Double) -> Bool {
        simd_length(SIMD2(position.x, position.z) - p) < d
    }

    /// The action the interact key would start now, if any.
    public func availableAction(terrain: (Double, Double) -> Double) -> WellAction? {
        guard case .walk(let level) = mode else { return nil }
        if level == .rim {
            if !roverWoken, near(crewRover, 4) || near(buggyPosition, 4) {
                return WellAction(task: .jumper, prompt: "Bring the buggy round and run the jumper leads to the crew rover")
            }
            // A pack at her feet comes before the winch's jobs (it was set down there, or unhooked)
            let packAtFeet = nearestGroundPack(level: .rim).map { !packs[$0].cracked && near(groundSpot($0), 1.2) } ?? false
            if near(winch, 3.4), !carrying, !packAtFeet {
                if !lineRigged { return WellAction(task: .splice, prompt: "Splice the crew's line to yours and rig the descent") }
                if hoist.arrived, !hoist.clips.isEmpty {
                    return WellAction(task: .unhook, prompt: "Hook in a hanging pack and walk it in over the lip")
                }
                if spareLine == .rim, !hoist.rigged {
                    return WellAction(task: .rigHoist, prompt: "Rig a hoist: back the buggy to the lip, jack a wheel, line over the arm")
                }
                return WellAction(task: .clipIn, prompt: "Clip in and go over the edge")
            }
            if let p = carriedPack {
                if near(trailerCenter, 3.2), trailerPacks < Self.trailerSlots, !packs[p].cracked {
                    return WellAction(task: .loadTrailer, prompt: "Load the pack on the trailer", pack: p)
                }
                return WellAction(task: .setDown, prompt: "Set the pack down", pack: p)
            }
            if let p = nearestGroundPack(level: .rim) {
                return WellAction(task: .grabPack, prompt: "Pick up the pack", pack: p)
            }
            if near(buggyPosition, 4.5) {
                if intactTrailerPacks >= 4, battery >= Self.rollBattery {
                    return WellAction(task: .roll, prompt: "Roll west with \(intactTrailerPacks) packs")
                }
            }
            return nil
        }
        // The floor
        if near(site.listeningPost, 2.6), !recordingPlayed, carriedPack == nil {
            return WellAction(task: .listen, prompt: "Power the recorder from your suit and play Q9")
        }
        if near(site.alcove, 2.4), !coresTaken {
            return WellAction(task: .takeCores, prompt: "Take the sample case from the top shelf")
        }
        if near(site.sparePeg, 2.2), spareLine == .peg {
            return WellAction(task: .takeLine, prompt: "Take the crew's spare line")
        }
        if let p = carriedPack {
            if near(site.hoistFoot, 2.6), hoist.rigged, hoist.clips.count < WellHoist.maxClips, hoist.reeled == 0, !hoist.arrived {
                return WellAction(task: .clipToHoist, prompt: "Clip the pack to the hoist line (\(hoist.clips.count + 1) of \(WellHoist.maxClips))", pack: p)
            }
            if near(site.lineFoot, 2.6), harnessPack == nil {
                return WellAction(task: .hangOnHarness, prompt: "Hang the pack from your harness for the climb", pack: p)
            }
            return WellAction(task: .setDown, prompt: "Set the pack down", pack: p)
        }
        if let p = nearestGroundPack(level: .floor) {
            return WellAction(task: .grabPack, prompt: packs[p].cracked ? "Pick up the cracked pack" : "Pick up a fuel pack", pack: p)
        }
        if near(site.lineFoot, 2.4) {
            return WellAction(task: .climb, prompt: spareLine == .carried ? "Clamp on and climb, paying out the spare line"
                : (harnessPack != nil ? "Clamp on and climb with the pack" : "Clamp on and climb"))
        }
        return nil
    }

    private func groundSpot(_ i: Int) -> SIMD3<Double> {
        if case .ground(let g) = packs[i].place { return g }
        return position
    }

    private func nearestGroundPack(level: WellLevel) -> Int? {
        var best: (Int, Double)?
        for (i, p) in packs.enumerated() {
            var spot: SIMD3<Double>?
            switch p.place {
            case .cache(let slot) where level == .floor: spot = site.cacheSlot(slot)
            case .ground(let g) where site.isFloor(y: g.y) == (level == .floor): spot = g
            default: break
            }
            guard let s = spot else { continue }
            let d = simd_length(SIMD2(position.x - s.x, position.z - s.z))
            if d < 1.8, best == nil || d < best!.1 { best = (i, d) }
        }
        return best?.0
    }

    private mutating func begin(_ action: WellAction, terrain: (Double, Double) -> Double, events: inout [WellEvent]) {
        switch action.task {
        case .clipIn:
            ropeDepth = 0.3
            ropeSpeed = 0
            belowKnot = false
            wasSunlit = true
            placeOnRope()
            faceTheWall()
            mode = .rope
            sayOnce("over", WellStory.overEdge)
        case .climb:
            ropeDepth = ropeBottom - 0.05
            ropeSpeed = 0
            belowKnot = true
            placeOnRope()
            faceTheWall()
            mode = .rope
            if spareLine == .peg { /* stays on its peg */ }
        case .listen:
            mode = .listening
            // After whatever is still being said (the packs' note, the recorder's tag)
            say(WellStory.recording)
            listenLeft = captions.count
        default:
            if case .walk(let level) = mode {
                mode = .task(action, elapsed: 0, level: level)
            }
        }
    }

    private mutating func finish(_ action: WellAction, terrain: (Double, Double) -> Double, events: inout [WellEvent]) {
        switch action.task {
        case .jumper:
            roverWoken = true
            buggyTarget = jumperPose
            battery = max(0, battery - 0.05)
            say(WellStory.radioLog)
        case .splice:
            lineRigged = true
            say(WellStory.splice)
        case .rigHoist:
            hoist.rigged = true
            hoist.lowerLine()
            spareLine = .hoist
            buggyTarget = hoistPose
            say(WellStory.hoistRigged)
        case .unhook:
            guard let p = hoist.unclipTop() else { break }
            if !packs[p].cracked, let slot = freeTrailerSlot() {
                packs[p].place = .trailer(slot)
            } else {
                let w = winch + SIMD3(2.0 + Double(p % 3) * 0.6, 0, Double(p % 2) * 3.2 - 1.6)
                packs[p].place = .ground([w.x, terrain(w.x, w.z), w.z])
            }
            if packs[p].cracked { say([WellCaption(.kaia, "This one is venting. It stays on the rim; it's worth nothing now.", 3.5)]) }
        case .loadTrailer:
            if let p = action.pack, !packs[p].cracked, let slot = freeTrailerSlot() { packs[p].place = .trailer(slot) }
        case .changeBottle:
            spareBottles -= 1
            bottle = Self.bottleHours
            events.append(.checkpoint)
        case .grabPack:
            if let p = action.pack { packs[p].place = .carried }
        case .clipToHoist:
            if let p = action.pack, hoist.clip(pack: p) { packs[p].place = .hoist }
        case .hangOnHarness:
            if let p = action.pack { packs[p].place = .harness }
        case .setDown:
            if let p = action.pack {
                let f = SIMD2(-sin(yaw), -cos(yaw)) * 0.8 + SIMD2(position.x, position.z)
                let y = level == .rim ? terrain(f.x, f.y) : site.floorY(f.x, f.y)
                packs[p].place = .ground([f.x, y, f.y])
            }
        case .takeLine:
            spareLine = .carried
            say([WellCaption(.kaia, "I tie its end to my harness. The coil pays out from the floor as I climb.", 4)])
        case .takeCores:
            coresTaken = true
            say(WellStory.alcove)
        case .roll:
            mode = .finished
            events.append(.finished)
        case .clipIn, .climb, .listen:
            break
        }
    }

    private func freeTrailerSlot() -> Int? {
        let used = Set(packs.compactMap { p -> Int? in if case .trailer(let s) = p.place { return s }; return nil })
        return (0..<Self.trailerSlots).first { !used.contains($0) }
    }

    // MARK: Buggy

    private mutating func updateBuggy(dt: Double) {
        let d = SIMD2(buggyTarget.x - buggy.x, buggyTarget.y - buggy.y)
        let dist = simd_length(d)
        let step = 2.5 * dt
        if dist > step {
            let p = SIMD2(buggy.x, buggy.y) + d / dist * step
            buggy = [p.x, p.y, buggy.z + angleDelta(buggy.z, buggyTarget.z) * min(1, step / dist)]
        } else {
            buggy = buggyTarget
        }
    }

    private func angleDelta(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        return d
    }

    // MARK: Captions

    private mutating func say(_ lines: [WellCaption]) {
        guard !lines.isEmpty else { return }
        if captions.isEmpty {
            captionAge = 0
            captionSerial += 1
        }
        captions += lines
    }

    /// Drops the captions waiting (after a fast-forward to a checkpoint).
    public mutating func clearCaptions() {
        guard listenLeft == 0 else { return }
        captions = []
        captionAge = 0
        captionSerial += 1
    }

    private mutating func sayOnce(_ key: String, _ lines: [WellCaption]) {
        guard !seen.contains(key) else { return }
        seen.insert(key)
        say(lines)
    }

    private mutating func advanceCaptions(dt: Double, skip: Bool, events: inout [WellEvent]) {
        guard let current = captions.first else { return }
        captionAge += dt
        if captionAge >= current.seconds || skip {
            captions.removeFirst()
            captionAge = 0
            if !captions.isEmpty { captionSerial += 1 }
            if listenLeft > 0 {
                listenLeft -= 1
                if listenLeft == 0, mode == .listening {
                    recordingPlayed = true
                    mode = .walk(.floor)
                }
            }
        }
    }

    // MARK: Story

    private mutating func reveals(events: inout [WellEvent]) {
        guard level == .floor, !onRope else { return }
        if near(site.camp, 11) { sayOnce("camp", WellStory.camp) }
        if near(site.tallyWall, 6) { sayOnce("tally", WellStory.tally) }
        if near(site.graves, 5) { sayOnce("graves", WellStory.graves) }
        if near(site.cache, 4.5) { sayOnce("packs", WellStory.packs) }
        if near(site.sparePeg, 4) { sayOnce("peg", WellStory.sparePeg) }
        if near(site.listeningPost, 3.5) { sayOnce("tag", WellStory.recorderTag) }
        if !coresTaken, site.floorTemperature(position.x, position.z) < 13 { sayOnce("cold", WellStory.colder) }
    }

    private mutating func teoPasses(events: inout [WellEvent]) {
        guard let index = Self.teoPasses.firstIndex(where: { clock >= $0 && clock < $0 + Self.passHours }),
              index != lastPass else { return }
        // Only the buggy's long-range set reaches Heron; underground the pass is missed
        // At the buggy's radio: on the rim, or asleep in the bivvy beside it
        var atRadio = false
        switch mode {
        case .walk(.rim), .resting: atRadio = near(buggyPosition, 30)
        default: break
        }
        guard atRadio else { return }
        lastPass = index
        if seen.contains("packs"), !teoHeardFloor {
            teoHeardFloor = true
            say(WellStory.teoPassOne)
            events.append(.teoPass)
        } else if recordingPlayed, teoHeardFloor, !teoHeardRecording {
            teoHeardRecording = true
            say(WellStory.teoPassRecording)
            events.append(.teoPass)
        }
    }

    private mutating func updateObjectives(events: inout [WellEvent]) {
        if clock >= Self.deadline - 2 { sayOnce("late", WellStory.lateWarning) }
        for i in objectives.indices {
            var o = objectives[i]
            let done: Bool
            switch o.id {
            case .wakeRover: done = roverWoken
            case .rigLine: done = lineRigged
            case .descend: done = reachedFloor
            case .findPacks: done = seen.contains("packs")
            case .rigHoist: done = hoist.rigged
            case .haul:
                done = intactTrailerPacks >= 4
                o.progress = "\(intactTrailerPacks) of \(Self.trailerSlots) on the trailer"
            case .listen: done = recordingPlayed
            case .coldWall: done = coresTaken
            case .roll:
                done = mode == .finished
                o.progress = battery < Self.rollBattery && intactTrailerPacks >= 4
                    ? "Battery \(Int(battery * 100))%: needs \(Int(Self.rollBattery * 100))%. Sleep at the buggy to charge" : nil
            }
            if done, !o.done { events.append(.objective(o.id)) }
            o.done = done
            objectives[i] = o
        }
    }
}
