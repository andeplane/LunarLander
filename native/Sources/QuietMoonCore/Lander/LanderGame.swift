// The Fly the Lander game loop (subset of src/modes/LanderMode.ts):
// mission setup with pad search, briefing → flying → landed / crashed →
// debrief, touchdown grading window and scoring.

import Foundation
import simd

public enum LanderPhase: String, Sendable { case briefing, flying, landed, crashed, debrief }

/// One-off moments the host turns into sound and camera jolts.
public enum LanderGameEvent: Sendable, Equatable {
    /// First leg contact; impact speed in m/s, positive down.
    case touchdown(impactSpeed: Double)
    case crash
}
public enum LanderCameraMode: Int, Sendable, CaseIterable { case cockpit, belly, orbit }

/// Keyboard state for one frame (host fills it).
public struct LanderInput: Sendable {
    public var tiltForward = false, tiltBack = false, tiltLeft = false, tiltRight = false
    public var yawLeft = false, yawRight = false
    public var throttleUp = false, throttleDown = false
    public var fullThrust = false
    // Analog axes (game controller / autopilot), added to the keys
    public var tiltXAxis = 0.0, tiltYAxis = 0.0, yawAxis = 0.0
    /// Sets the throttle lever directly this frame (game controller trigger / autopilot)
    public var throttleAbsolute: Double? = nil
    // Edge-triggered (pressed this frame)
    public var cut = false, hoverToggle = false, cameraCycle = false, restart = false, confirm = false
    public init() {}
}

public final class LanderGame {
    public let sampler: TerrainHeightSampler
    public let body: LanderPhysics
    public private(set) var phase: LanderPhase = .briefing
    public private(set) var missionIndex = 0
    public private(set) var mission: MissionParams
    public private(set) var pad = PadSite(x: 0, z: 0, y: 0, maxSlopeDeg: 0, heightSpread: 0, quality: 0)
    public private(set) var cameraMode: LanderCameraMode = .cockpit
    public private(set) var score: ScoreBreakdown?
    public private(set) var stats = TouchdownStats()
    public private(set) var crashReason: String?
    public private(set) var fuelCapacityKg = 0.0

    private var usedExternalCam = false
    /// An outside view (belly or chase) was used in flight this mission: no "Instruments only" bonus.
    public var usedExternalCamera: Bool { usedExternalCam }
    /// The debrief offers the next mission only after a landing (a crash unlocks nothing).
    public var canAdvance: Bool { score.map { $0.grade != .crash } ?? false }
    private var legsWereDown = false
    private var events: [LanderGameEvent] = []
    /// Attitude command magnitude 0...1 of the last step (drives the RCS hiss).
    public private(set) var attitudeCommandMagnitude = 0.0
    /// Where best scores are kept (nil: not remembered).
    public var highScores: HighScoreStore?
    /// Best result before the current debrief, and whether the debrief set a new one.
    public private(set) var previousBest: MissionBest?
    public private(set) var isNewBest = false

    /// Events since the last call, oldest first.
    public func drainEvents() -> [LanderGameEvent] {
        defer { events.removeAll() }
        return events
    }
    private var windowOpen = false
    private var worstVSpeed = 0.0, worstDrift = 0.0, worstTilt = 0.0
    private var restTime = 0.0
    private var aftermathTime = 0.0
    private var accumulator = 0.0
    public let fixedDt = 1.0 / 60.0

    // Pending edge inputs consumed by the next physics step
    private var pendingCut = false
    private var pendingHover = false

    /// Chooses the landing pad for a mission around its landing area (nil: nothing landable found).
    public typealias PadFinder = (_ mission: MissionParams, _ centerX: Double, _ centerZ: Double) -> PadSite?
    private let padFinder: PadFinder

    /// `padFinder` defaults to the real pad search; tests pass a fixed site to skip it.
    public init(sampler: TerrainHeightSampler, padFinder: PadFinder? = nil) {
        self.sampler = sampler
        self.padFinder = padFinder ?? { [sampler] mission, cx, cz in
            LanderGame.searchPad(sampler: sampler, mission: mission, centerX: cx, centerZ: cz)
        }
        body = LanderPhysics(sampler: sampler)
        mission = missionParams(index: 0)
        startMission(0)
    }

    /// Where the landing area for a mission is (before pad search).
    public static func landingArea(for mission: MissionParams) -> (Double, Double, Alea) {
        var rng = Alea(strings: ["lander-area", jsNumberString(mission.seed)])
        let angle = rng.next() * Double.pi * 2
        let dist = 3000 + Double(mission.index) * 900
        return (cos(angle) * dist, sin(angle) * dist, rng)
    }

    /// Pad search with rock exclusion (ADR-0004 §1), relaxing the limits until something fits.
    public static func searchPad(sampler: TerrainHeightSampler, mission: MissionParams, centerX cx: Double, centerZ cz: Double) -> PadSite? {
        let rocks = RockPlacer(terrainSeed: sampler.config.seed).rocksInArea(
            chunkWidth: sampler.config.chunkWidth, chunkDepth: sampler.config.chunkDepth,
            minX: cx - 400, maxX: cx + 400, minZ: cz - 400, maxZ: cz + 400)
        var found: PadSite?
        for relax in [1.0, 1.5, 2.5] {
            var padRng = Alea(strings: ["lander-pad", jsNumberString(mission.seed)])
            found = findLandingPad(sampler: sampler, centerX: cx, centerZ: cz, searchRadius: 350,
                                   padRadius: mission.padRadius, maxSlopeDeg: 6 * relax,
                                   maxHeightSpread: 2.5 * relax, rocks: rocks, rng: &padRng)
            if found != nil { break }
        }
        return found
    }

    public func startMission(_ index: Int) {
        freeFlight = false
        missionIndex = index
        mission = missionParams(index: index)
        var (cx, cz, rng) = Self.landingArea(for: mission)
        let found = padFinder(mission, cx, cz)
        pad = found ?? PadSite(x: cx, z: cz, y: sampler.height(cx, cz), maxSlopeDeg: 0, heightSpread: 0, quality: 0)
        cx = pad.x; cz = pad.z

        let approach = rng.next() * Double.pi * 2
        let spawn = SIMD3<Double>(pad.x + cos(approach) * mission.spawnDistance,
                                  pad.y + mission.spawnAltitudeAGL,
                                  pad.z + sin(approach) * mission.spawnDistance)
        let toPad = approach + Double.pi + mission.spawnBearingError
        let velocity = SIMD3<Double>(cos(toPad) * mission.spawnHorizontalSpeed, -mission.spawnDescentRate,
                                     sin(toPad) * mission.spawnHorizontalSpeed)
        let yaw = atan2(-velocity.x, -velocity.z)
        fuelCapacityKg = fuelCapacity(for: mission)
        body.spawn(position: spawn, yawHeading: yaw, velocity: velocity, fuelCapacityKg: fuelCapacityKg)
        resetRound()
    }

    /// Clears everything one flight leaves behind (score, grading window, camera).
    private func resetRound() {
        phase = .briefing
        score = nil
        previousBest = nil
        isNewBest = false
        crashReason = nil
        // Every mission starts in the cockpit with a clean "Instruments only" record (LanderMode.startMission)
        cameraMode = .cockpit
        usedExternalCam = false
        windowOpen = false
        legsWereDown = false
        attitudeCommandMagnitude = 0
        worstVSpeed = 0; worstDrift = 0; worstTilt = 0
        restTime = 0
        accumulator = 0
        aftermathTime = 0
    }

    /// A flight that is not one of the missions (the story campaign): already in the air (or
    /// parked on the ground with `landed`), no briefing, and no high score is recorded.
    /// The touchdown is graded as usual; `pad` is where the pad designator points.
    public func startFlight(pad site: PadSite, padRadius: Double, position: SIMD3<Double>, velocity: SIMD3<Double>,
                            yaw: Double, fuelKg: Double, capacityKg: Double, landed: Bool = false) {
        missionIndex = 0
        mission = missionParams(index: 0)
        resetRound()
        freeFlight = true
        mission.padRadius = padRadius
        mission.padMultiplier = 1
        pad = site
        fuelCapacityKg = capacityKg
        body.spawn(position: position, yawHeading: yaw, velocity: velocity, fuelCapacityKg: capacityKg, fuelKg: fuelKg)
        if landed {
            // Parked: the body stays frozen where it was put
            phase = .landed
        } else {
            phase = .flying
            body.launch()
        }
    }

    /// The current flight was started with startFlight (no mission, no high scores).
    public private(set) var freeFlight = false

    /// Advance the game by one rendered frame. Returns the interpolation alpha.
    @discardableResult
    public func update(frameDt: Double, input: LanderInput) -> Double {
        // C changes the view only in flight (and around the wreck); the briefing and debrief stay put
        if input.cameraCycle && (phase == .flying || phase == .crashed) {
            let all = LanderCameraMode.allCases
            cameraMode = all[(cameraMode.rawValue + 1) % all.count]
            if cameraMode != .cockpit && phase == .flying { usedExternalCam = true }
        }
        if input.restart { startMission(missionIndex); return 0 }

        switch phase {
        case .briefing:
            if input.confirm {
                phase = .flying
                usedExternalCam = false
                body.launch()
            }
        case .debrief:
            if input.confirm {
                let next = score.map { $0.grade != .crash } ?? false
                startMission(next ? missionIndex + 1 : missionIndex)
            }
        case .crashed:
            aftermathTime += frameDt
            if aftermathTime >= LanderConfig.aftermathSeconds { finishCrash() }
        default: break
        }

        if input.cut { pendingCut = true }
        if input.hoverToggle { pendingHover = true }

        accumulator += min(frameDt, 0.1)
        while accumulator >= fixedDt {
            let cmd = AttitudeCommand(
                tiltX: (input.tiltRight ? 1 : 0) - (input.tiltLeft ? 1 : 0) + input.tiltXAxis,
                tiltY: (input.tiltForward ? 1 : 0) - (input.tiltBack ? 1 : 0) + input.tiltYAxis,
                yaw: (input.yawLeft ? 1 : 0) - (input.yawRight ? 1 : 0) + input.yawAxis)
            let engineInput = EngineInput(throttleHeld: (input.throttleUp ? 1 : 0) - (input.throttleDown ? 1 : 0),
                                          throttleAbsolute: input.throttleAbsolute,
                                          fullThrust: input.fullThrust, cut: pendingCut)
            attitudeCommandMagnitude = phase == .flying
                ? min(1, (cmd.tiltX * cmd.tiltX + cmd.tiltY * cmd.tiltY).squareRoot() + abs(cmd.yaw)) : 0
            let flying = phase == .flying || phase == .crashed || phase == .landed
            let sample = body.step(dt: fixedDt, command: phase == .flying ? cmd : AttitudeCommand(),
                                   engineInput: phase == .flying ? engineInput : EngineInput(cut: true),
                                   toggleHoverHold: phase == .flying && pendingHover)
            pendingCut = false
            pendingHover = false
            if flying { onStep(sample) }
            accumulator -= fixedDt
        }
        return accumulator / fixedDt
    }

    private func onStep(_ s: LanderStepSample) {
        guard phase == .flying else { return }
        if s.bodyContact || s.tiltDeg > LanderConfig.tipOverDeg {
            beginCrash(s.bodyContact
                ? String(format: "Hull struck the surface at %.1f m/s", s.impactVerticalSpeed)
                : String(format: "Tipped over, %.0f° from upright", s.tiltDeg))
            return
        }
        let legsDown = s.legContactCount > 0
        if legsDown && !legsWereDown { events.append(.touchdown(impactSpeed: s.impactVerticalSpeed)) }
        legsWereDown = legsDown
        if legsDown {
            windowOpen = true
            worstVSpeed = max(worstVSpeed, s.impactVerticalSpeed)
            worstDrift = max(worstDrift, s.impactDriftSpeed)
        }
        if windowOpen {
            worstTilt = max(worstTilt, s.tiltDeg)
            if s.legContactCount >= 1 && s.speed < LanderConfig.Touchdown.restSpeed {
                restTime += s.dt
                if restTime >= LanderConfig.Touchdown.stabilityTimeS { evaluateLanding() }
            } else {
                restTime = 0
            }
        }
    }

    private func buildStats(bodyContact: Bool, tippedOver: Bool) -> TouchdownStats {
        let x = body.position.x, z = body.position.z
        let padDist = ((x - pad.x) * (x - pad.x) + (z - pad.z) * (z - pad.z)).squareRoot()
        var s = TouchdownStats()
        s.maxVerticalSpeed = worstVSpeed
        s.maxDriftSpeed = worstDrift
        s.maxTiltDeg = worstTilt
        s.slopeDeg = sampler.slope(x, z)
        s.distanceToPadCenter = padDist
        s.onPad = padDist <= mission.padRadius
        s.siteQuality = siteQuality(sampler, x, z)
        s.fuelFraction = body.engine.fuelFraction
        s.usedHoverHold = body.engine.hoverHoldUsed
        s.usedBellyCam = usedExternalCam
        s.bodyContact = bodyContact
        s.tippedOver = tippedOver
        return s
    }

    private func evaluateLanding() {
        let s = buildStats(bodyContact: false, tippedOver: false)
        if gradeLanding(s) == .crash {
            typealias T = LanderConfig.Touchdown
            var causes: [String] = []
            if s.maxVerticalSpeed > T.hardFactor * T.goodVSpeed { causes.append(String(format: "came down at %.1f m/s", s.maxVerticalSpeed)) }
            if s.maxDriftSpeed > T.hardFactor * T.goodDrift { causes.append(String(format: "drifting %.1f m/s sideways", s.maxDriftSpeed)) }
            if s.maxTiltDeg > T.hardFactor * T.goodTiltDeg { causes.append(String(format: "tilted %.0f°", s.maxTiltDeg)) }
            beginCrash("Landing gear collapsed: " + (causes.isEmpty ? "impact beyond limits" : causes.joined(separator: ", ")))
            return
        }
        phase = .landed
        showDebrief(s)
    }

    private func beginCrash(_ reason: String) {
        crashReason = reason
        phase = .crashed
        events.append(.crash)
        aftermathTime = 0
        if cameraMode == .cockpit { cameraMode = .orbit }
    }

    private func finishCrash() {
        guard phase == .crashed else { return }
        showDebrief(buildStats(bodyContact: true, tippedOver: worstTilt > LanderConfig.tipOverDeg))
    }

    private func showDebrief(_ s: TouchdownStats) {
        stats = s
        let result = scoreLanding(s, mission: mission)
        score = result
        if result.grade == .crash, crashReason == nil { crashReason = "Crashed" }
        let scores = freeFlight ? nil : highScores
        previousBest = scores?.best(mission: missionIndex)
        isNewBest = result.grade != .crash
            && (scores?.record(mission: missionIndex, score: result.total, stars: result.stars) ?? false)
        phase = .debrief
    }
}
