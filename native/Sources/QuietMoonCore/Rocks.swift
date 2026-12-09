// Port of src/terrain/rockPlacement.ts and src/environment/rockPrototypes.ts:
// seeded boulder fields with a power-law size distribution, LOD-dependent
// minimum size, slope-following orientation and burial. Bit-identical
// placement to the web build (mulberry32 + murmur-style mixing in 32-bit).

import Foundation

public struct RockGenerationConfig: Sendable {
    public var minDiameter = 0.33
    public var maxDiameter = 12.0
    public var densityConstant = 0.00048
    public var powerLawExponent = -2.1
    public var lodMinDiameterScale: [Double] = [1.0, 1.5, 2.5, 4.5, 9.0, 18.0, 40.0]
    public var fieldScale = 450.0
    public var fieldPeakDensity = 3.6
    public var plainsDensity = 0.15
    public var maxTrianglesPerChunk = 250_000.0
    public init() {}
    public static let `default` = RockGenerationConfig()
}

public struct RockTier: Sendable {
    public let detail: Int
    public let minDiameter: Double
    public let maxShapes: Int
    public let wholeLibrary: Bool
}

public let rockTiers: [RockTier] = [
    RockTier(detail: 15, minDiameter: 6, maxShapes: 9, wholeLibrary: true),
    RockTier(detail: 7, minDiameter: 3, maxShapes: 10, wholeLibrary: true),
    RockTier(detail: 3, minDiameter: 1.2, maxShapes: 10, wholeLibrary: false),
    RockTier(detail: 2, minDiameter: 0.6, maxShapes: 8, wholeLibrary: false),
    RockTier(detail: 1, minDiameter: 0, maxShapes: 8, wholeLibrary: false),
]

let rockLodShapeLimit: [Double] = [.infinity, .infinity, .infinity, 6, 3, 2, 1]

public func rockTriangleBudget(_ detail: Int) -> Double { 20 * Double((detail + 1) * (detail + 1)) }

public func sizeTierForDiameter(_ d: Double) -> Int {
    for tier in 0..<(rockTiers.count - 1) where d >= rockTiers[tier].minDiameter { return tier }
    return rockTiers.count - 1
}

public func meshTierForLod(_ sizeTier: Int, _ lod: Int) -> Int { min(rockTiers.count - 1, sizeTier + max(0, lod)) }

func shapeCountFor(_ sizeTier: Int, _ lod: Int, _ librarySize: Int) -> Int {
    let li = min(max(0, lod), rockLodShapeLimit.count - 1)
    let limit = min(Double(librarySize), Double(rockTiers[sizeTier].maxShapes), rockLodShapeLimit[li])
    return max(1, Int(floor(limit)))
}

func rockShapeFor(_ sizeTier: Int, _ lod: Int, _ librarySize: Int, _ chunkHash: UInt32, _ unit: Double) -> Int {
    let count = shapeCountFor(sizeTier, lod, librarySize)
    let pick = min(count - 1, Int(floor(unit * Double(count))))
    let li = min(max(0, lod), rockLodShapeLimit.count - 1)
    if !rockTiers[sizeTier].wholeLibrary || rockLodShapeLimit[li] < Double(rockTiers[sizeTier].maxShapes) {
        return pick
    }
    return (Int(chunkHash % UInt32(librarySize)) + pick) % librarySize
}

public enum RockArchetype: Sendable { case block, slab, wedge, round }
private let archetypeCycle: [RockArchetype] = [.block, .slab, .wedge, .block, .round, .slab, .block, .wedge]

public func hashToUnit(_ value: Int) -> Double {
    var h = UInt32(truncatingIfNeeded: value) &* 0x9e37_79b1 ^ 0x85eb_ca6b
    h = (h ^ (h >> 16)) &* 0x85eb_ca6b
    h = (h ^ (h >> 13)) &* 0xc2b2_ae35
    h ^= h >> 16
    return Double(h) / 4_294_967_296
}

public func rockArchetype(_ shapeId: Int) -> RockArchetype {
    archetypeCycle[((shapeId % archetypeCycle.count) + archetypeCycle.count) % archetypeCycle.count]
}

public func rockHeightRatio(_ shapeId: Int) -> Double {
    let range: (Double, Double)
    switch rockArchetype(shapeId) {
    case .block: range = (0.55, 0.8)
    case .slab: range = (0.26, 0.4)
    case .wedge: range = (0.6, 0.85)
    case .round: range = (0.6, 0.78)
    }
    return range.0 + (range.1 - range.0) * hashToUnit(shapeId + 7919)
}

// MARK: Placement

private let densityCell = 25.0
private let fieldMaskMean = 0.233
private let maskLow = 0.46, maskHigh = 0.8
private let slopeAlignment = 0.85, maxTiltSlope = 0.7, maxSink = 0.5, randomTilt = 0.08

/// mulberry32 state, per call site (the TS module-level `rngState`).
struct Mulberry {
    var state: UInt32 = 0
    mutating func next() -> Double {
        state = state &+ 0x6d2b_79f5
        var t = (state ^ (state >> 15)) &* (1 | state)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

@inline(__always) func mixInt(_ v: UInt32) -> UInt32 {
    var h = v
    h = (h ^ (h >> 16)) &* 0x85eb_ca6b
    h = (h ^ (h >> 13)) &* 0xc2b2_ae35
    return h ^ (h >> 16)
}

func rockChunkSeed(seed: Int, gridX: Int, gridZ: Int) -> UInt32 {
    let a = mixInt(UInt32(truncatingIfNeeded: seed + 0x51ed27))
    let b = mixInt(a ^ (UInt32(truncatingIfNeeded: gridX) &* 0x9e37_79b1))
    return mixInt(b ^ (UInt32(truncatingIfNeeded: gridZ) &* 0x632b_e5ab))
}

/// A rock near a landing site (world position + diameter).
public struct RockNearby: Sendable {
    public var x: Double
    public var z: Double
    public var diameter: Double
}

/// One placed rock: chunk-local transform (column-major, unit-footprint mesh standing on y = 0).
public struct RockInstance: Sendable {
    public var matrix: [Float]      // 16
    public var color: SIMD3<Float>
    public var meshTier: Int
    public var shape: Int
    public var diameter: Double
    /// How deep the rock sits in the soil, in prototype y units (the mesh stands on y = 0).
    public var sink: Float = 0
}

public final class RockPlacer: @unchecked Sendable {
    public let config: RockGenerationConfig
    public let terrainSeed: Int
    public let librarySize: Int
    private let fieldNoise: SimplexNoise2D
    private let tierTriangles = rockTiers.map { rockTriangleBudget($0.detail) }

    public init(terrainSeed: Int, config: RockGenerationConfig = .default, librarySize: Int = 30) {
        self.config = config
        self.terrainSeed = terrainSeed
        self.librarySize = librarySize
        fieldNoise = SimplexNoise2D(alea: Alea(strings: ["rock-fields", String(terrainSeed)]))
    }

    func fieldMask(_ worldX: Double, _ worldZ: Double) -> Double {
        let u = worldX / config.fieldScale, v = worldZ / config.fieldScale
        let n = 0.6 * fieldNoise.noise(u, v)
            + 0.27 * fieldNoise.noise(u * 2.7 + 17.3, v * 2.7 - 4.1)
            + 0.13 * fieldNoise.noise(u * 5.3 - 9.2, v * 5.3 + 23.7)
        let t = min(1, max(0, (0.5 + 0.5 * n - maskLow) / (maskHigh - maskLow)))
        return t * t * (3 - 2 * t)
    }

    /// forEachRock: candidate (x, z, diameter) in chunk-local coordinates, with the rng
    /// positioned for the per-rock draws that follow.
    func forEachRock(gridX: Int, gridZ: Int, width: Double, depth: Double,
                     _ visit: (Double, Double, Double, inout Mulberry) -> Void) {
        let peak = max(1e-6, config.fieldPeakDensity)
        let plains = min(peak, max(0, config.plainsDensity))
        let mean = plains + (peak - plains) * fieldMaskMean
        let e = config.powerLawExponent
        let minPow = pow(config.minDiameter, e), maxPow = pow(config.maxDiameter, e)
        if !(config.maxDiameter > config.minDiameter) || !(mean > 0) { return }
        let candidates = Int(jsRound((config.densityConstant * width * depth * (minPow - maxPow) * peak) / mean))
        if candidates <= 0 { return }
        let chunkSeed = rockChunkSeed(seed: terrainSeed, gridX: gridX, gridZ: gridZ)
        let posX = Double(gridX) * width, posZ = Double(gridZ) * depth
        let cellsX = max(1, Int(jsRound(width / densityCell))), cellsZ = max(1, Int(jsRound(depth / densityCell)))
        var grid = [Double](repeating: .nan, count: (cellsX + 1) * (cellsZ + 1))
        func node(_ ix: Int, _ iz: Int) -> Double {
            let slot = iz * (cellsX + 1) + ix
            if grid[slot].isNaN {
                grid[slot] = Double(Float(fieldMask(posX - width / 2 + (Double(ix) / Double(cellsX)) * width,
                                                    posZ - depth / 2 + (Double(iz) / Double(cellsZ)) * depth)))
            }
            return grid[slot]
        }
        func sampleMask(_ x: Double, _ z: Double) -> Double {
            let fx = min(Double(cellsX), max(0, (x / width + 0.5) * Double(cellsX)))
            let fz = min(Double(cellsZ), max(0, (z / depth + 0.5) * Double(cellsZ)))
            let ix = min(cellsX - 1, Int(floor(fx))), iz = min(cellsZ - 1, Int(floor(fz)))
            let tx = fx - Double(ix), tz = fz - Double(iz)
            let top = node(ix, iz) * (1 - tx) + node(ix + 1, iz) * tx
            let bottom = node(ix, iz + 1) * (1 - tx) + node(ix + 1, iz + 1) * tx
            return top * (1 - tz) + bottom * tz
        }
        let span = peak - plains
        let inverseExponent = 1 / e
        var triangles = 0.0
        var rng = Mulberry()
        for i in 0..<candidates {
            rng.state = mixInt(chunkSeed ^ (UInt32(truncatingIfNeeded: i + 1) &* 0x9e37_79b1))
            let sizeUnit = rng.next()
            let x = (rng.next() - 0.5) * width
            let z = (rng.next() - 0.5) * depth
            if rng.next() * peak >= plains + span * sampleMask(x, z) { continue }
            let diameter = pow(minPow + sizeUnit * (maxPow - minPow), inverseExponent)
            triangles += tierTriangles[sizeTierForDiameter(diameter)]
            if triangles > config.maxTrianglesPerChunk { return }
            visit(x, z, diameter, &rng)
        }
    }

    /// rocksInArea (src/lander/rockQuery.ts): the LOD 0 rock population of every chunk
    /// overlapping the bounds, in world coordinates, without sampling heights.
    public func rocksInArea(chunkWidth width: Double, chunkDepth depth: Double,
                            minX: Double, maxX: Double, minZ: Double, maxZ: Double) -> [RockNearby] {
        var rocks: [RockNearby] = []
        let minGX = Int(jsRound(minX / width - 0.5)), maxGX = Int(jsRound(maxX / width + 0.5))
        let minGZ = Int(jsRound(minZ / depth - 0.5)), maxGZ = Int(jsRound(maxZ / depth + 0.5))
        for gx in minGX...maxGX {
            for gz in minGZ...maxGZ {
                let posX = Double(gx) * width, posZ = Double(gz) * depth
                forEachRock(gridX: gx, gridZ: gz, width: width, depth: depth) { x, z, d, _ in
                    rocks.append(RockNearby(x: x + posX, z: z + posZ, diameter: d))
                }
            }
        }
        return rocks
    }

    public func minDiameter(forLod lod: Int) -> Double {
        let s = config.lodMinDiameterScale
        if s.isEmpty { return config.minDiameter }
        return config.minDiameter * s[min(max(0, lod), s.count - 1)]
    }

    /// placeRocks for a terrain chunk at `lod`. `height` takes chunk-local (x, z).
    public func place(gridX: Int, gridZ: Int, width: Double, depth: Double, lod: Int,
                      height: (Double, Double) -> Double) -> [RockInstance] {
        let shapes = max(1, librarySize)
        let minD = minDiameter(forLod: lod)
        let chunkHash = rockChunkSeed(seed: terrainSeed, gridX: gridX, gridZ: gridZ)
        let bigRock = rockTiers[1].minDiameter, centralDiff = rockTiers[2].minDiameter
        var out: [RockInstance] = []
        forEachRock(gridX: gridX, gridZ: gridZ, width: width, depth: depth) { x, z, diameter, rng in
            if diameter < minD { return }
            let sizeTier = sizeTierForDiameter(diameter)
            let shape = rockShapeFor(sizeTier, lod, shapes, chunkHash, rng.next())
            let yaw = rng.next() * Double.pi * 2
            let tiltX = (rng.next() - 0.5) * 2 * randomTilt
            let tiltZ = (rng.next() - 0.5) * 2 * randomTilt
            let scaleX = diameter * (0.88 + 0.24 * rng.next())
            let scaleZ = diameter * (0.88 + 0.24 * rng.next())
            let scaleY = diameter * (0.82 + 0.36 * rng.next())
            let burialUnit = rng.next()
            let brightness = 0.85 + 0.3 * rng.next()
            let warmth = (rng.next() - 0.5) * 0.06

            let reach = min(1.5, max(0.25, diameter * 0.5))
            let ground = height(x, z)
            let slopeX: Double, slopeZ: Double
            if diameter >= centralDiff {
                slopeX = (height(x + reach, z) - height(x - reach, z)) / (2 * reach)
                slopeZ = (height(x, z + reach) - height(x, z - reach)) / (2 * reach)
            } else {
                slopeX = (height(x + reach, z) - ground) / reach
                slopeZ = (height(x, z + reach) - ground) / reach
            }
            let slope = (slopeX * slopeX + slopeZ * slopeZ).squareRoot()
            let follow = (slope > maxTiltSlope ? maxTiltSlope / slope : 1) * slopeAlignment
            var up = SIMD3<Double>(-(slopeX * follow + tiltX), 1, -(slopeZ * follow + tiltZ))
            up /= (up * up).sum().squareRoot()
            let cy = cos(yaw), sy = sin(yaw)
            let along = cy * up.x + sy * up.z
            var xa = SIMD3<Double>(cy - up.x * along, -up.y * along, sy - up.z * along)
            xa /= (xa * xa).sum().squareRoot()
            let za = SIMD3<Double>(xa.y * up.z - xa.z * up.y, xa.z * up.x - xa.x * up.z, xa.x * up.y - xa.y * up.x)
            let h = rockHeightRatio(shape) * scaleY
            let fraction = diameter >= bigRock ? 0.08 + 0.08 * burialUnit : 0.14 + 0.16 * burialUnit
            let sink = min(maxSink * h, fraction * h + 0.5 * diameter * slope * (1 - follow))
            let m: [Double] = [
                xa.x * scaleX, xa.y * scaleX, xa.z * scaleX, 0,
                up.x * scaleY, up.y * scaleY, up.z * scaleY, 0,
                za.x * scaleZ, za.y * scaleZ, za.z * scaleZ, 0,
                x - up.x * sink, ground - up.y * sink, z - up.z * sink, 1,
            ]
            out.append(RockInstance(matrix: m.map { Float($0) },
                                    color: SIMD3(Float(brightness * (1 + warmth)), Float(brightness), Float(brightness * (1 - warmth))),
                                    meshTier: meshTierForLod(sizeTier, lod), shape: shape, diameter: diameter,
                                    sink: Float(sink / scaleY)))
        }
        return out
    }
}

// MARK: Contact shading

/// Which level of the contact shadow map suits an eye this high above the ground: level 0 up
/// to half a metre, one more for every doubling after that, nil above 4 m (from there the near
/// sun cascade is as sharp as the stones are on screen). The map's reach doubles with the level,
/// so its texels stay about a pixel wide on the nearest ground in view. The level in use is
/// kept until the eye is 15 % outside its band, so a camera bobbing at a boundary does not
/// flip between two maps.
public func contactMapLevel(altitude: Double, current: Int?) -> Int? {
    let base = 0.5, top = 3
    let a = max(altitude, 0)
    if let level = current, level >= 0, level <= top {
        let upper = base * pow(2, Double(level))
        let lower = level == 0 ? 0 : upper / 2
        if a >= lower * 0.85 && a <= upper * 1.15 { return level }
    }
    let level = a <= base ? 0 : Int(ceil(log2(a / base)))
    return level <= top ? level : nil
}
