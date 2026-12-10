// The rising dark (The Long Quiet, chapter 13): the 80 km drive west from the
// Well to the Porch, ahead of the sunset line, with six transfer packs on the
// trailer. The host drives the buggy along the trail route and reports story
// kilometres; this model keeps the story clock, the Sun, Heron's passes and the
// choice at kilometre 30.

import Foundation

public enum DriveEvent: Equatable {
    case heronPass(orbit: Int)
    case choice
    case dropped(packs: Int)
    case recording
    case rollover
    case arrived
}

public struct DriveWest {
    public private(set) var km = 0.0
    /// Packs on the trailer when she leaves the Well (six in the story; phase 3 may bring four or five).
    public let loaded: Int
    /// Packs on the trailer; all of them until the choice, then what she keeps.
    public private(set) var packs: Int
    public private(set) var choiceMade = false
    public private(set) var transmitterLost = false
    /// Story hours (L+) now.
    public private(set) var hours = HomeClock.leaveWell
    /// CLIMB on the Plover before the packs (84 in the story; whatever the campaign carried).
    public let tanksAtPorch: Double

    private var nextPass = 0
    private var recordingPlayed = false
    private var rolled = false
    private var arrivedFlag = false
    private var choiceAnnounced = false

    /// Story kilometre of the rollover: the shadowed saddle six kilometres short of the Porch.
    public static let rolloverKm = 74.0
    /// The rest of the recording starts playing here (ten minutes after the pass at kilometre 45).
    public static let recordingKm = 47.0

    public init(tanksAtPorch: Double = 84, loaded: Int = HomeClock.packsLoaded) {
        self.tanksAtPorch = tanksAtPorch
        self.loaded = max(0, loaded)
        packs = self.loaded
        // With three packs or fewer there is nothing to drop
        choiceMade = self.loaded <= 3
        // Passes before leaving the Well don't count.
        nextPass = HomeClock.heronPasses.firstIndex { $0 > HomeClock.leaveWell } ?? HomeClock.heronPasses.count
    }

    /// Clock at story kilometre `km` given the load before and after the choice.
    public static func hours(atKm km: Double, packsAfterChoice packs: Int, loaded: Int = HomeClock.packsLoaded) -> Double {
        let first = min(km, HomeClock.choiceKm) / HomeClock.buggySpeed(packs: loaded)
        let second = max(0, km - HomeClock.choiceKm) / HomeClock.buggySpeed(packs: packs)
        return HomeClock.leaveWell + first + second
    }

    public var sunHere: Double { HomeClock.driveSun(hours: hours, km: km) }
    public var climb: Double { tanksAtPorch + Double(packs) * HomeClock.tanksPerPack }

    /// Heron's orbit count on a given pass (64 at L+102.1 ... 68 at L+110).
    public static func orbit(onPass index: Int) -> Int {
        HomeClock.windowOrbit - (HomeClock.heronPasses.firstIndex(of: HomeClock.window)! - index)
    }

    /// The kilometre-30 decision is still open: the host stops the buggy here.
    public var awaitingChoice: Bool { km >= HomeClock.choiceKm && !choiceMade }

    public func plan(keeping n: Int) -> HomeClock.DrivePlan {
        HomeClock.plan(keeping: n, tanksNow: tanksAtPorch,
                       at: Self.hours(atKm: HomeClock.choiceKm, packsAfterChoice: loaded, loaded: loaded))
    }

    public mutating func choose(keeping n: Int) -> [DriveEvent] {
        guard !choiceMade else { return [] }
        let keep = max(0, min(loaded, n))
        choiceMade = true
        let dropped = packs - keep
        packs = keep
        return dropped > 0 ? [.dropped(packs: dropped)] : []
    }

    /// Advance to story kilometre `newKm` (never backwards). Stops at the choice until made.
    public mutating func update(storyKm newKm: Double) -> [DriveEvent] {
        var events: [DriveEvent] = []
        var target = max(km, min(HomeClock.driveKm, newKm))
        if !choiceMade && target >= HomeClock.choiceKm {
            target = HomeClock.choiceKm
        }
        km = target
        hours = Self.hours(atKm: km, packsAfterChoice: packs, loaded: loaded)
        while nextPass < HomeClock.heronPasses.count && hours >= HomeClock.heronPasses[nextPass]
                && HomeClock.heronPasses[nextPass] < HomeClock.window {
            events.append(.heronPass(orbit: Self.orbit(onPass: nextPass)))
            nextPass += 1
        }
        if awaitingChoice && !choiceAnnounced {
            choiceAnnounced = true
            events.append(.choice)
        }
        if !recordingPlayed && choiceMade && km >= Self.recordingKm {
            recordingPlayed = true
            events.append(.recording)
        }
        if !rolled && km >= Self.rolloverKm {
            rolled = true
            transmitterLost = true
            events.append(.rollover)
        }
        if !arrivedFlag && km >= HomeClock.driveKm {
            arrivedFlag = true
            events.append(.arrived)
        }
        return events
    }
}
