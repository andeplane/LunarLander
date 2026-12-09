// Port of src/terrain/terrain.ts and noise.ts: fine FBM undulation plus the
// large-scale relief field (rolling ground and massifs).

import Foundation

/// Terrain parameters that do not depend on a chunk (TerrainFieldArgs in TS).
public struct TerrainConfig: Sendable {
    // Fine noise
    public var seed: Int = 0
    public var gain: Double = 0.4
    public var lacunarity: Double = 2
    public var frequency: Double = 0.015
    public var amplitude: Double = 0.4
    public var altitude: Double = 0.1
    public var octaves: Int = 4
    public var smoothLowerPlanes: Double = 0

    // Chunk grid
    public var chunkWidth: Double = 400
    public var chunkDepth: Double = 400
    public var renderDistance: Int = 10

    // Craters (main.ts craterGeneration)
    public var crater = CraterParams()

    // Relief (RELIEF_DEFAULTS)
    public var rollingAmplitude: Double = 3.0
    public var massifHeight: Double = 50
    public var spawnFlatRadius: Double = 300

    public init() {}

    /// The configuration the web build ships with.
    public static let `default` = TerrainConfig()

    /// Vertical displacement multiplier (terrainDisplacementStrength).
    public var displacementStrength: Double { 2.8 * (1 - smoothLowerPlanes * 0.5) }
}

public let reliefLatticeSpacing = 25.0

@inline(__always)
func smoothstep01(_ t: Double) -> Double {
    let c = t <= 0 ? 0 : (t >= 1 ? 1 : t)
    return c * c * (3 - 2 * c)
}

/// createFbmNoise: `octaves` simplex layers seeded alea(i + seed).
public final class FbmNoise {
    private let noises: [SimplexNoise2D]
    private let amplitude, frequency, lacunarity, gain, offset: Double

    public init(octaves: Int, seed: Int, gain: Double, frequency: Double, amplitude: Double,
                lacunarity: Double, offset: Double = 0) {
        noises = (0..<octaves).map { SimplexNoise2D(alea: Alea(Double($0 + seed))) }
        self.amplitude = amplitude
        self.frequency = frequency
        self.lacunarity = lacunarity
        self.gain = gain
        self.offset = offset
    }

    @inline(__always)
    public func callAsFunction(_ x: Double, _ y: Double) -> Double {
        var value = 0.0
        var amp = amplitude
        var xc = x, yc = y
        for noise in noises {
            value += amp * noise.noise(frequency * xc, frequency * yc)
            xc *= lacunarity
            yc *= lacunarity
            amp *= gain
        }
        return value + offset
    }

    /// Wavelength in metres of octave `index`.
    public func wavelength(octave index: Int) -> Double {
        1 / (frequency * Foundation.pow(lacunarity, Double(index)))
    }

    public var octaveCount: Int { noises.count }

    /// The same sum with each octave scaled by `weights` (band-limited sampling for coarse grids).
    @inline(__always)
    public func callAsFunction(_ x: Double, _ y: Double, octaveWeights weights: [Double]) -> Double {
        var value = 0.0
        var amp = amplitude
        var xc = x, yc = y
        for (i, noise) in noises.enumerated() {
            let w = weights[i]
            if w > 0 { value += w * amp * noise.noise(frequency * xc, frequency * yc) }
            xc *= lacunarity
            yc *= lacunarity
            amp *= gain
        }
        return value + offset
    }
}

private let rollingWavelength1 = 400.0
private let rollingWavelength2 = 190.0
private let rollingWeight1 = 0.7
private let rollingWeight2 = 0.3
private let massifWavelength1 = 2400.0
private let massifWavelength2 = 1000.0
private let massifWeight1 = 0.88
private let massifWeight2 = 0.12
private let massifThreshold = 0.3
private let massifFull = 0.9

/// createReliefSource: large-scale relief evaluated directly from noise.
public final class ReliefSource {
    let rollingAmplitude, massifHeight, spawnFlatRadius: Double
    let rolling1, rolling2, massif1, massif2: SimplexNoise2D
    let massifFadeSpan, rollingFadeStart, rollingFadeSpan: Double

    public init(config: TerrainConfig) {
        rollingAmplitude = config.rollingAmplitude
        massifHeight = config.massifHeight
        spawnFlatRadius = config.spawnFlatRadius
        rolling1 = SimplexNoise2D(alea: Alea(config.seed + 101))
        rolling2 = SimplexNoise2D(alea: Alea(config.seed + 102))
        massif1 = SimplexNoise2D(alea: Alea(config.seed + 103))
        massif2 = SimplexNoise2D(alea: Alea(config.seed + 104))
        massifFadeSpan = max(2 * spawnFlatRadius, 1)
        rollingFadeStart = 0.5 * spawnFlatRadius
        rollingFadeSpan = max(1.5 * spawnFlatRadius, 1)
    }

    public var isFlat: Bool { rollingAmplitude == 0 && massifHeight == 0 }

    public func callAsFunction(_ worldX: Double, _ worldZ: Double) -> Double {
        let distance = (worldX * worldX + worldZ * worldZ).squareRoot()
        var relief = 0.0
        if rollingAmplitude != 0 {
            let mask = 0.35 + 0.65 * smoothstep01((distance - rollingFadeStart) / rollingFadeSpan)
            relief += rollingAmplitude * mask * (
                rollingWeight1 * rolling1.noise(worldX / rollingWavelength1, worldZ / rollingWavelength1)
                + rollingWeight2 * rolling2.noise(worldX / rollingWavelength2, worldZ / rollingWavelength2))
        }
        if massifHeight != 0 {
            let mask = smoothstep01((distance - spawnFlatRadius) / massifFadeSpan)
            if mask > 0 {
                let m = massifWeight1 * massif1.noise(worldX / massifWavelength1, worldZ / massifWavelength1)
                    + massifWeight2 * massif2.noise(worldX / massifWavelength2, worldZ / massifWavelength2)
                relief += massifHeight * mask * smoothstep01((m - massifThreshold) / (massifFull - massifThreshold))
            }
        }
        return relief
    }

    /// How much of the full massif height stands at a point, 0...1 (highland mask for surface tone).
    public func massifAmount(_ worldX: Double, _ worldZ: Double) -> Double {
        if massifHeight == 0 { return 0 }
        let distance = (worldX * worldX + worldZ * worldZ).squareRoot()
        let mask = smoothstep01((distance - spawnFlatRadius) / massifFadeSpan)
        if mask <= 0 { return 0 }
        let m = massifWeight1 * massif1.noise(worldX / massifWavelength1, worldZ / massifWavelength1)
            + massifWeight2 * massif2.noise(worldX / massifWavelength2, worldZ / massifWavelength2)
        return mask * smoothstep01((m - massifThreshold) / (massifFull - massifThreshold))
    }
}

@inline(__always)
private func catmullRom(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ t: Double) -> Double {
    p1 + 0.5 * t * (p2 - p0 + t * (2 * p0 - 5 * p1 + 4 * p2 - p3 + t * (3 * (p1 - p2) + p3 - p0)))
}

/// createReliefField: bicubic Catmull-Rom interpolation of the relief source
/// on a world-aligned lattice; nodes over `bounds` are precomputed.
public final class ReliefField {
    let source: ReliefSource
    let spacing: Double
    let i0, j0, ni, nj: Int
    var nodes: [Double]

    public init(source: ReliefSource, minX: Double, maxX: Double, minZ: Double, maxZ: Double,
                spacing: Double = reliefLatticeSpacing) {
        self.source = source
        self.spacing = spacing
        i0 = Int(floor(minX / spacing)) - 1
        j0 = Int(floor(minZ / spacing)) - 1
        ni = Int(floor(maxX / spacing)) + 2 - i0 + 1
        nj = Int(floor(maxZ / spacing)) + 2 - j0 + 1
        nodes = [Double](repeating: 0, count: ni * nj)
        for j in 0..<nj {
            for i in 0..<ni {
                nodes[j * ni + i] = source(Double(i0 + i) * spacing, Double(j0 + j) * spacing)
            }
        }
    }

    public func callAsFunction(_ worldX: Double, _ worldZ: Double) -> Double {
        let fx = worldX / spacing
        let fz = worldZ / spacing
        let cellXf = floor(fx), cellZf = floor(fz)
        let tx = fx - cellXf, tz = fz - cellZf
        let cellX = Int(cellXf), cellZ = Int(cellZf)
        let li = cellX - 1 - i0
        let lj = cellZ - 1 - j0
        if li >= 0 && lj >= 0 && li + 3 < ni && lj + 3 < nj {
            return nodes.withUnsafeBufferPointer { n in
                let r0 = lj * ni + li, r1 = r0 + ni, r2 = r1 + ni, r3 = r2 + ni
                return catmullRom(
                    catmullRom(n[r0], n[r0 + 1], n[r0 + 2], n[r0 + 3], tx),
                    catmullRom(n[r1], n[r1 + 1], n[r1 + 2], n[r1 + 3], tx),
                    catmullRom(n[r2], n[r2 + 1], n[r2 + 2], n[r2 + 3], tx),
                    catmullRom(n[r3], n[r3 + 1], n[r3 + 2], n[r3 + 3], tx),
                    tz)
            }
        }
        var s = [Double](repeating: 0, count: 16)
        for j in 0..<4 {
            for i in 0..<4 {
                s[j * 4 + i] = source(Double(cellX - 1 + i) * spacing, Double(cellZ - 1 + j) * spacing)
            }
        }
        return catmullRom(
            catmullRom(s[0], s[1], s[2], s[3], tx),
            catmullRom(s[4], s[5], s[6], s[7], tx),
            catmullRom(s[8], s[9], s[10], s[11], tx),
            catmullRom(s[12], s[13], s[14], s[15], tx),
            tz)
    }
}

/// createTerrainEvaluator for one chunk: height (evaluator units, before
/// craters and the displacement multiplier) at chunk-local (x, z).
public final class TerrainEvaluator {
    let fbm: FbmNoise
    let relief: ReliefField?
    let posX, posZ, altitude: Double

    public init(config: TerrainConfig, posX: Double, posZ: Double) {
        fbm = FbmNoise(octaves: config.octaves, seed: config.seed, gain: config.gain,
                       frequency: config.frequency, amplitude: config.amplitude,
                       lacunarity: config.lacunarity)
        self.posX = posX
        self.posZ = posZ
        altitude = config.altitude
        let source = ReliefSource(config: config)
        if source.isFlat {
            relief = nil
        } else {
            relief = ReliefField(source: source,
                                 minX: posX - config.chunkWidth / 2, maxX: posX + config.chunkWidth / 2,
                                 minZ: posZ - config.chunkDepth / 2, maxZ: posZ + config.chunkDepth / 2)
        }
    }

    @inline(__always)
    public func callAsFunction(_ x: Double, _ z: Double) -> Double {
        let wx = x + posX, wz = z + posZ
        guard let relief else { return fbm(wx, wz) + altitude }
        return fbm(wx, wz) + altitude + relief(wx, wz)
    }
}
