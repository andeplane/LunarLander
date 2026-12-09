// Phase 1 of The Long Quiet (chapters 1-3): the numbers and places of the
// descent, kept free of the Mac host so they can be tested. The flight itself
// reuses the Orbital descent (above 300 m) and the lander game (the hand
// landing); this file maps their propellant onto the Plover's CLIMB gauge and
// finds the Porch: the landing ground, the mirror, the cairn and the trail.

import Foundation
import simd

public enum DescentPlan {
    /// Checkpoints, in order.
    public enum Checkpoint: String, CaseIterable {
        case undock, handLanding, porch
    }

    /// The landing lidar fails here (ground clearance, m) and the hand landing begins.
    public static let lidarFailureAltitude = 300.0
    /// The CLIMB reading at the lidar failure when the flight computer flew the braking burn.
    /// (The book has 109; a few points less keeps even a perfect hand landing short of 100.)
    public static let tanksAtHandoff = 106.0
    /// Orbital-descent LM fuel (kg) the guided descent has left at 300 m (measured on the Mac).
    public static let orbitFuelAtHandoff = 1_730.0
    /// The hand landing's tank: the lander game's propellant for the last 300 m, and the CLIMB
    /// reading it is worth when it runs dry.
    public static let landingTankKg = LanderConfig.fuelMass
    public static let tanksWhenDry = 70.0

    // MARK: Propellant mapping

    /// Plover propellant while the orbital descent flies, from the LM's fuel in that model:
    /// linear from full tanks at undocking to `tanksAtHandoff` at the expected handoff fuel.
    public static func ploverPropellant(orbitFuelKg fuel: Double) -> Double {
        let full = PloverSpec.fullPropellantKg
        let atHandoff = ClimbGauge.propellantKg(forTanks: tanksAtHandoff, dryKg: PloverSpec.dryKg)
        let span = OrbitConstants.fuelCapacity - orbitFuelAtHandoff
        let t = (fuel - orbitFuelAtHandoff) / span
        return max(0, atHandoff + t * (full - atHandoff))
    }

    /// Plover propellant during the hand landing, from the lander game's fuel: full tank = the
    /// propellant at the handoff, dry = `tanksWhenDry`.
    public static func ploverPropellant(landerFuelKg fuel: Double, atHandoffKg: Double) -> Double {
        let floor = ClimbGauge.propellantKg(forTanks: tanksWhenDry, dryKg: PloverSpec.dryKg)
        let perKg = max(0, atHandoffKg - floor) / landingTankKg
        return floor + max(0, fuel) * perKg
    }

    /// The lander game's propellant that stands for this much Plover propellant (the inverse of
    /// `ploverPropellant(landerFuelKg:atHandoffKg:)`; at the handoff the tank is full).
    public static func landerFuel(ploverPropellantKg p: Double, atHandoffKg handoff: Double) -> Double {
        let floor = ClimbGauge.propellantKg(forTanks: tanksWhenDry, dryKg: PloverSpec.dryKg)
        guard handoff > floor else { return 0 }
        return min(landingTankKg, max(0, (p - floor) / (handoff - floor) * landingTankKg))
    }

    /// Propellant at the handoff when the flight computer flew the descent as planned.
    public static var plannedHandoffKg: Double { ClimbGauge.propellantKg(forTanks: tanksAtHandoff, dryKg: PloverSpec.dryKg) }

    /// CLIMB points a hover costs per second at this load (the story's "a tenth of a point a
    /// second, near enough"; the game's is steeper so the hand landing is short).
    public static func hoverCostPerSecond(landerMassKg mass: Double, atHandoffKg: Double, ploverPropellantKg p: Double) -> Double {
        let hoverBurn = mass * LanderConfig.gravity / LanderConfig.maxThrust * LanderConfig.maxBurnRate
        let floor = ClimbGauge.propellantKg(forTanks: tanksWhenDry, dryKg: PloverSpec.dryKg)
        let perKg = max(0, atHandoffKg - floor) / landingTankKg
        return hoverBurn * perKg * ClimbGauge.tanksPerKg(propellantKg: p, dryKg: PloverSpec.dryKg)
    }

    // MARK: Words

    /// "seventy-eight": how Kaia reads the gauge on the radio.
    public static func words(_ n: Int) -> String {
        let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
                    "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        if n < 0 { return "minus " + words(-n) }
        if n < 20 { return ones[n] }
        if n < 100 { return tens[n / 10] + (n % 10 == 0 ? "" : "-" + ones[n % 10]) }
        if n < 1000 {
            let rest = n % 100
            return ones[n / 100] + " hundred" + (rest == 0 ? "" : " and " + words(rest))
        }
        return String(n)
    }

    /// "seven eight": the reading digit by digit, the way a pilot confirms it.
    public static func digits(_ n: Int) -> String {
        String(abs(n)).compactMap { Int(String($0)) }.map { words($0) }.joined(separator: " ")
    }
}

/// The Porch: where the hand landing ends and the walk begins. Built from the
/// terrain alone, so every host and every phase finds the same spots.
public struct PorchSite: Sendable {
    /// The flat ground the landing aims for (the pad designator points here).
    public var landing: PadSite
    /// Foot of the mirror frame (its centre, on the ground).
    public var mirror: SIMD3<Double>
    /// The cairn, about 3 m north of the frame and a little behind it.
    public var cairn: SIMD3<Double>
    /// The bootprints: where they start (in front of the mirror) and their heading on the ground.
    public var trailStart: SIMD3<Double>
    public var trailDirection: SIMD3<Double>
    /// Where the Plover starts the hand landing: 300 m up, east of the landing ground, falling west.
    public var spawn: SIMD3<Double>
    public var spawnVelocity: SIMD3<Double>

    /// The approach comes from the east (+X): the mirror faces west (−X), towards the Earth.
    public static let west = SIMD3<Double>(-1, 0, 0)
    /// Rough centre of the search (metres in the procedural terrain).
    public static let searchCentre = SIMD2<Double>(-2600, 1400)
    /// Landing ground to mirror, metres (the book has 400; the game keeps the walk short).
    public static let mirrorDistance = 140.0
    public static let spawnDistance = 520.0

    public static func find(sampler: TerrainHeightSampler) -> PorchSite {
        let c = searchCentre
        let rocks = RockPlacer(terrainSeed: sampler.config.seed).rocksInArea(
            chunkWidth: sampler.config.chunkWidth, chunkDepth: sampler.config.chunkDepth,
            minX: c.x - 400, maxX: c.x + 400, minZ: c.y - 400, maxZ: c.y + 400)
        var landing: PadSite?
        for relax in [1.0, 1.5, 2.5] {
            var rng = Alea(strings: ["long-quiet", "porch"])
            landing = findLandingPad(sampler: sampler, centerX: c.x, centerZ: c.y, searchRadius: 350, padRadius: 10,
                                     maxSlopeDeg: 6 * relax, maxHeightSpread: 2.5 * relax, rocks: rocks, rng: &rng)
            if landing != nil { break }
        }
        let pad = landing ?? PadSite(x: c.x, z: c.y, y: sampler.height(c.x, c.y), maxSlopeDeg: 0, heightSpread: 0, quality: 0)
        // The mirror stands west of the landing ground on the levelest spot of a short arc
        var best = (score: Double.infinity, x: pad.x - mirrorDistance, z: pad.z)
        for i in -4...4 {
            let angle = Double(i) * 0.06
            let x = pad.x - cos(angle) * mirrorDistance, z = pad.z + sin(angle) * mirrorDistance
            let d = evaluateDisc(sampler, x, z, 4)
            let blocked = rocks.contains { rock in
                let dx = rock.x - x, dz = rock.z - z
                return rock.diameter > 0.6 && dx * dx + dz * dz < pow(5 + rock.diameter / 2, 2)
            }
            let score = d.maxSlopeDeg + 2 * d.heightSpread + (blocked ? 100 : 0) + abs(Double(i)) * 0.2
            if score < best.score { best = (score, x, z) }
        }
        func ground(_ x: Double, _ z: Double) -> SIMD3<Double> { SIMD3(x, sampler.height(x, z), z) }
        let mirror = ground(best.x, best.z)
        // North (−Z) of the frame and a little in front of it, where the trodden ground is
        let cairn = ground(best.x - 1.2, best.z - 3.2)
        let trailStart = ground(best.x - 4, best.z + 0.5)
        let spawnGround = SIMD2(pad.x + spawnDistance, pad.z)
        let spawn = SIMD3(spawnGround.x, sampler.height(spawnGround.x, spawnGround.y) + DescentPlan.lidarFailureAltitude, spawnGround.y)
        return PorchSite(landing: pad, mirror: mirror, cairn: cairn, trailStart: trailStart, trailDirection: west,
                         spawn: spawn, spawnVelocity: SIMD3(-14, -12, 0))
    }

    /// The bootprints: one line walking west, a 0.8 m stride with the feet 0.26 m apart, slowly curving.
    /// `count` prints from the start; each has a position on the ground and a heading.
    public func bootprints(count: Int, sampler: TerrainHeightSampler) -> [(position: SIMD3<Double>, yaw: Double, left: Bool)] {
        var out: [(position: SIMD3<Double>, yaw: Double, left: Bool)] = []
        var p = SIMD2(trailStart.x, trailStart.z)
        var heading = atan2(trailDirection.z, trailDirection.x)
        for i in 0..<count {
            heading += sin(Double(i) * 0.07) * 0.004
            let dir = SIMD2(cos(heading), sin(heading))
            let side = SIMD2(-dir.y, dir.x) * (i % 2 == 0 ? 0.13 : -0.13)
            let q = p + side
            out.append((SIMD3(q.x, sampler.height(q.x, q.y), q.y), heading, i % 2 == 0))
            p += dir * 0.8
        }
        return out
    }

    /// Standing on the line of prints: within `width` metres of it, from its start to `length` down it.
    /// (A line, not a point, so walking in beside the prints finds them too.)
    public func isOnTrail(_ position: SIMD3<Double>, width: Double = 3, length: Double = 60) -> Bool {
        let along = distanceAlongTrail(position)
        guard along >= -1, along <= length else { return false }
        let d = SIMD2(position.x - trailStart.x, position.z - trailStart.z)
        let dir = SIMD2(trailDirection.x, trailDirection.z)
        return abs(d.x * dir.y - d.y * dir.x) <= width
    }

    /// Metres walked along the trail from its start (projected on its direction).
    public func distanceAlongTrail(_ position: SIMD3<Double>) -> Double {
        simd_dot(SIMD2(position.x - trailStart.x, position.z - trailStart.z), SIMD2(trailDirection.x, trailDirection.z))
    }
}
