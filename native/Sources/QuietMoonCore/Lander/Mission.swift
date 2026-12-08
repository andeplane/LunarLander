// Port of src/lander/mission.ts, scoring.ts and padSearch.ts.

import Foundation

public struct MissionParams: Sendable {
    public var index: Int
    public var seed: Double
    public var spawnDistance: Double
    public var spawnAltitudeAGL: Double
    public var spawnHorizontalSpeed: Double
    public var spawnDescentRate: Double
    public var spawnBearingError: Double
    public var padRadius: Double
    public var padMultiplier: Double
    public var fuelMarginFactor: Double
}

private func ramp(_ index: Int, _ start: Double, _ end: Double, _ k: Double) -> Double {
    end + (start - end) * exp(-Double(index) / k)
}

public func missionParams(index: Int) -> MissionParams {
    var rng = Alea(strings: ["lander-mission", String(index)])
    let seed = rng.uint32()
    func jitter(_ frac: Double) -> Double { 1 + frac * (2 * rng.next() - 1) }
    let spawnDistance = ramp(index, 500, 800, 10) * jitter(0.08)
    let spawnAltitudeAGL = ramp(index, 300, 400, 12) * jitter(0.06)
    let spawnHorizontalSpeed = ramp(index, 12, 20, 12) * jitter(0.1)
    let spawnDescentRate = index == 0 ? 15 * jitter(0.1) : 3 + (18 - 3) * rng.next()
    let bearingMax = ramp(index, 0, 1.0, 4)
    let a = 0.5 + 0.5 * rng.next()
    let sign: Double = rng.next() < 0.5 ? -1 : 1
    let spawnBearingError = bearingMax * a * sign + 0
    return MissionParams(index: index, seed: seed, spawnDistance: spawnDistance, spawnAltitudeAGL: spawnAltitudeAGL,
                         spawnHorizontalSpeed: spawnHorizontalSpeed, spawnDescentRate: spawnDescentRate,
                         spawnBearingError: spawnBearingError, padRadius: ramp(index, 10, 5, 10),
                         padMultiplier: ramp(index, 1, 3, 10), fuelMarginFactor: ramp(index, 2.2, 1.4, 8))
}

public func fuelCapacity(for m: MissionParams) -> Double {
    let fuelPerDeltaV = (LanderConfig.dryMass * LanderConfig.maxBurnRate) / LanderConfig.maxThrust
    let brakeDescent = max(0, m.spawnDescentRate - 4)
    let gravityLoss = LanderConfig.gravity * (m.spawnAltitudeAGL / 4)
    let deltaV = brakeDescent + gravityLoss + m.spawnHorizontalSpeed + 3
    return min(deltaV * fuelPerDeltaV * m.fuelMarginFactor, LanderConfig.fuelMass)
}

public enum LandingGrade: String, Sendable { case perfect, good, hard, crash }

public struct TouchdownStats: Sendable {
    public var maxVerticalSpeed = 0.0
    public var maxDriftSpeed = 0.0
    public var maxTiltDeg = 0.0
    public var slopeDeg = 0.0
    public var distanceToPadCenter = Double.infinity
    public var onPad = false
    public var siteQuality = 0.0
    public var fuelFraction = 0.0
    public var usedHoverHold = false
    public var usedBellyCam = false
    public var bodyContact = false
    public var tippedOver = false
    public init() {}
}

public struct ScoreBreakdown: Sendable {
    public var grade: LandingGrade
    public var touchdownPoints = 0.0, softness = 0.0, precision = 0.0, fuelBonus = 0.0, base = 0.0
    public var padMultiplier = 1.0, assistMultiplier = 1.0, instrumentsBonus = 0.0
    public var total = 0.0
    public var stars = 0
}

public func gradeLanding(_ s: TouchdownStats) -> LandingGrade {
    typealias T = LanderConfig.Touchdown
    if s.bodyContact || s.tippedOver { return .crash }
    func within(_ f: Double) -> Bool {
        s.maxVerticalSpeed <= T.goodVSpeed * f && s.maxDriftSpeed <= T.goodDrift * f && s.maxTiltDeg <= T.goodTiltDeg * f
    }
    if !within(T.hardFactor) { return .crash }
    if !within(1) || s.slopeDeg > T.goodSlopeDeg { return .hard }
    if s.maxVerticalSpeed <= T.perfectVSpeed && s.maxDriftSpeed <= T.perfectDrift && s.maxTiltDeg <= T.perfectTiltDeg {
        return .perfect
    }
    return .good
}

private func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }

public func scoreLanding(_ s: TouchdownStats, mission: MissionParams) -> ScoreBreakdown {
    typealias S = LanderConfig.Scoring
    typealias T = LanderConfig.Touchdown
    let grade = gradeLanding(s)
    if grade == .crash { return ScoreBreakdown(grade: .crash) }
    var r = ScoreBreakdown(grade: grade)
    r.touchdownPoints = grade == .hard ? S.touchdownHard : S.touchdownGood
    r.softness = clamp01((T.goodVSpeed - s.maxVerticalSpeed) / (T.goodVSpeed - S.softnessBestVSpeed)) * S.softnessMax
    r.precision = s.onPad
        ? clamp01(1 - s.distanceToPadCenter / mission.padRadius) * S.precisionMaxOnPad
        : clamp01(s.siteQuality) * S.precisionMaxOffPad
    r.fuelBonus = clamp01(s.fuelFraction) * S.fuelBonusMax
    r.base = r.touchdownPoints + r.softness + r.precision + r.fuelBonus
    r.padMultiplier = s.onPad ? mission.padMultiplier : 1
    r.assistMultiplier = s.usedHoverHold ? S.hoverHoldMultiplier : 1
    r.instrumentsBonus = !s.usedBellyCam && (grade == .good || grade == .perfect) ? S.instrumentsBonus : 0
    r.total = jsRound(r.base * r.padMultiplier * r.assistMultiplier) + r.instrumentsBonus
    let th = S.starThresholds
    r.stars = r.base >= th[2] ? 3 : r.base >= th[1] ? 2 : r.base >= th[0] ? 1 : 0
    return r
}

public struct PadSite: Sendable {
    public var x, z, y, maxSlopeDeg, heightSpread, quality: Double
}

public func evaluateDisc(_ sampler: TerrainHeightSampler, _ x: Double, _ z: Double, _ radius: Double)
    -> (maxSlopeDeg: Double, heightSpread: Double) {
    var maxSlope = 0.0, minH = Double.infinity, maxH = -Double.infinity
    let r2 = radius * radius
    var dx = -radius
    while dx <= radius {
        var dz = -radius
        while dz <= radius {
            if dx * dx + dz * dz <= r2 {
                let h = sampler.height(x + dx, z + dz)
                minH = min(minH, h); maxH = max(maxH, h)
                maxSlope = max(maxSlope, sampler.slope(x + dx, z + dz, baseline: 1.5))
            }
            dz += 2
        }
        dx += 2
    }
    return (maxSlope, maxH - minH)
}

public func siteQuality(_ sampler: TerrainHeightSampler, _ x: Double, _ z: Double, radius: Double = 4) -> Double {
    let d = evaluateDisc(sampler, x, z, radius)
    return max(0, 1 - 0.6 * min(d.maxSlopeDeg / 12, 1) - 0.4 * min(d.heightSpread / (radius * 0.5), 1))
}

/// findLandingPad without rock blocking (rocks arrive in milestone 2).
public func findLandingPad(sampler: TerrainHeightSampler, centerX: Double, centerZ: Double, searchRadius: Double,
                           padRadius: Double, maxSlopeDeg: Double, maxHeightSpread: Double,
                           rocks: [RockNearby] = [], blockingRockDiameter: Double = 1.0,
                           rng: inout Alea) -> PadSite? {
    let ringStep = max(padRadius, 12)
    var best: PadSite?
    func discContainsRock(_ x: Double, _ z: Double) -> Bool {
        for rock in rocks where rock.diameter >= blockingRockDiameter {
            let dx = rock.x - x, dz = rock.z - z
            let clearance = padRadius + rock.diameter / 2
            if dx * dx + dz * dz < clearance * clearance { return true }
        }
        return false
    }
    func tryCandidate(_ x: Double, _ z: Double) {
        if discContainsRock(x, z) { return }
        let d = evaluateDisc(sampler, x, z, padRadius)
        if d.maxSlopeDeg > maxSlopeDeg || d.heightSpread > maxHeightSpread { return }
        let q = 1 - 0.6 * (d.maxSlopeDeg / maxSlopeDeg) - 0.4 * (d.heightSpread / maxHeightSpread)
        if best == nil || q > best!.quality {
            best = PadSite(x: x, z: z, y: sampler.height(x, z), maxSlopeDeg: d.maxSlopeDeg,
                           heightSpread: d.heightSpread, quality: q)
        }
    }
    tryCandidate(centerX, centerZ)
    var r = ringStep
    while r <= searchRadius {
        let count = max(6, Int(ceil((2 * Double.pi * r) / ringStep)))
        let phase = rng.next() * 2 * Double.pi
        for i in 0..<count {
            let angle = phase + (Double(i) / Double(count)) * 2 * Double.pi
            let jitter = (rng.next() - 0.5) * ringStep * 0.5
            let radius = r + jitter
            tryCandidate(centerX + cos(angle) * radius, centerZ + sin(angle) * radius)
        }
        if let b = best, b.quality > 0.7 { break }
        r += ringStep
    }
    return best
}
