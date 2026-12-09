// Surface map: what the terrain shader needs per pixel that the meshes are too
// coarse to carry. Native only (the web game has no counterpart).
//
// Past about a kilometre a terrain triangle spans several metres, and the far
// grid 50 m, so vertex normals smear every crater smaller than that and the
// ground turns soft. The surface map is a clipmap: a stack of square textures
// centred on the camera, each twice as coarse and twice as wide as the one
// before. A texel holds
//   - the slope of the same height function the meshes sample (relief, fine
//     undulation and every crater large enough for the texel), so lighting
//     keeps its crater rims to the horizon, and
//   - albedo: broad darker patches, brighter highland on the massifs, darker
//     floors in large old craters, and the bright ejecta blankets and rays of
//     young craters, placed on the real crater population.
//
// Everything here is plain Swift so it can be tested without a GPU; the
// renderer uploads the levels (SurfaceClipmap.swift) and the terrain shader
// samples them.

import Foundation

public struct SurfaceMapConfig: Sendable, Equatable {
    /// Texels per side of every level (a multiple of 32).
    public var resolution: Int
    /// Metres per texel of each level, finest first. At most `maxLevels` entries.
    public var texelSizes: [Double] = [2, 4, 8, 16, 32]
    /// A level is regenerated once the camera is this fraction of its width from its centre.
    public var recenterFraction = 0.125
    /// Slopes are stored divided by this (a slope of 4 is 76 degrees; crater walls stay below 1).
    public var slopeRange = 4.0

    public static let maxLevels = 5

    public init(resolution: Int = 2048) { self.resolution = resolution }
    public static let `default` = SurfaceMapConfig()

    public func extent(level: Int) -> Double { texelSizes[level] * Double(resolution) }

    /// Centres snap to this grid so a regenerated level reproduces the texels it shares with the old one.
    public func snapStep(level: Int) -> Double { extent(level: level) / 16 }

    /// World position of the min corner of `level` when centred for a camera at (x, z).
    public func origin(level: Int, cameraX: Double, cameraZ: Double) -> (x: Double, z: Double) {
        let step = snapStep(level: level), half = extent(level: level) / 2
        return (jsRound(cameraX / step) * step - half, jsRound(cameraZ / step) * step - half)
    }
}

/// Art direction of the albedo layers. Tones are fractions of the soil albedo.
public struct SurfaceVariety: Sendable, Equatable {
    /// Crater freshness where bright ejecta starts to show, and where it is at full strength.
    /// About 4% of small craters show any, 2.5% more than half: more than that reads as a rash of pale dots.
    public var youngStart = 0.935
    public var youngFull = 0.975
    /// Large craters keep their ejecta longer: both thresholds drop by up to this much from
    /// 50 m radius to 800 m, so a wide view has a few rayed landmarks.
    public var largeBonus = 0.05
    /// Reach of the continuous ejecta blanket beyond the rim of the youngest craters, in crater radii.
    public var haloExtent = 1.7
    /// Brightness of a young crater's floor as a share of its walls' (the floor fills with darker debris).
    public var floorShare = 0.4
    /// Youth (0...1) above which a crater can throw rays, and the share of those craters that do.
    public var rayYouth = 0.35
    public var rayShare = 0.7
    /// Longest rays, in crater radii.
    public var rayLength = 14.0
    /// Darkening inside the broad dark patches.
    public var darkPatch = 0.2
    /// Brightening on the massifs (highland material).
    public var highland = 0.14
    /// Darkening of the floors of large old craters.
    public var oldFloor = 0.07
    public init() {}
    public static let `default` = SurfaceVariety()
}

/// One generated clipmap level.
public struct SurfaceMapLevel: Sendable {
    public let level: Int
    /// World position of the min corner (texel (0, 0) covers minX..<minX + texelSize).
    public let minX: Double
    public let minZ: Double
    public let texelSize: Double
    public let resolution: Int
    /// RGBA 16-bit signed normalised, row-major (row = Z): dH/dx and dH/dz divided by
    /// `slopeRange`, tone (fraction of albedo, negative = darker), young ejecta (0...1).
    public let texels: [Int16]

    public func texel(_ column: Int, _ row: Int) -> (slopeX: Double, slopeZ: Double, tone: Double, ejecta: Double) {
        let i = (row * resolution + column) * 4
        let k = 1.0 / 32767
        return (Double(texels[i]) * k, Double(texels[i + 1]) * k, Double(texels[i + 2]) * k, Double(texels[i + 3]) * k)
    }
}

// MARK: - Tone

/// The broad albedo field: darker patches (two noise scales) and brighter highland on the massifs.
public final class SurfaceToneField: @unchecked Sendable {
    private let patch1, patch2: SimplexNoise2D
    private let relief: ReliefSource
    private let variety: SurfaceVariety

    public init(terrain: TerrainConfig = .default, variety: SurfaceVariety = .default) {
        patch1 = SimplexNoise2D(alea: Alea(terrain.seed + 201))
        patch2 = SimplexNoise2D(alea: Alea(terrain.seed + 202))
        relief = ReliefSource(config: terrain)
        self.variety = variety
    }

    public func callAsFunction(_ x: Double, _ z: Double) -> Double {
        let v = 0.65 * patch1.noise(x / 2600, z / 2600) + 0.35 * patch2.noise(x / 850, z / 850)
        var tone = -variety.darkPatch * smoothstep01((v + 0.05) / 0.4)
        tone += 0.3 * variety.darkPatch * smoothstep01((-v - 0.3) / 0.4)
        tone += variety.highland * relief.massifAmount(x, z)
        return tone
    }
}

// MARK: - Young crater ejecta

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / 9_007_199_254_740_992.0
    }
}

struct EjectaRay {
    var ux, uz: Double          // unit direction
    var length: Double          // metres from the crater centre
    var halfWidth: Double       // metres at mid length
    var strength: Double
    var wiggle, wiggleFreq, wigglePhase: Double
    var beadFreq, beadPhase: Double
}

/// The bright material one young crater threw out: a lobed blanket around the rim and,
/// for the youngest, rays. Derived from the crater alone, so every level and every
/// regeneration draws the same pattern.
struct EjectaPattern {
    var centerX, centerZ, radius, invRadius: Double
    /// 0...1: how bright the ejecta still is.
    var youth: Double
    var h2c, h2s, h3c, h3s, h4c, h4s, h5c, h5s: Double
    var haloExtent: Double
    var l3c, l3s, l5c, l5s, l7c, l7s: Double
    /// Fine radial striation of the blanket: three angular frequencies with their phases.
    var striationCycles: (Double, Double, Double)
    var striationPhase: (Double, Double, Double)
    var floorShare: Double
    var rays: [EjectaRay]
    /// Distance from the centre beyond which the pattern is zero.
    var reach: Double
}

@inline(__always) private func clamp01(_ v: Double) -> Double { v <= 0 ? 0 : (v >= 1 ? 1 : v) }

/// 0...1 brightness of a crater's ejecta from its freshness (and size: see `largeBonus`).
public func ejectaYouth(freshness: Double, radius: Double = 0, variety: SurfaceVariety = .default) -> Double {
    let bonus = radius > 50 ? variety.largeBonus * smoothstep01(log2(radius / 50) / 4) : 0
    return smoothstep01((freshness - (variety.youngStart - bonus)) / max(variety.youngFull - variety.youngStart, 1e-6))
}

/// Largest EjectaPattern.reach over all craters, in crater radii.
func maxEjectaReachFactor(_ variety: SurfaceVariety) -> Double {
    // Rays run up to max(rayLength, 6) radii: the short ones are 3-6 radii whatever rayLength is
    max(max(variety.rayLength, 6) + 1, (1 + maxHarmonicReach) * (1 + 1.2 * haloReachFactor * variety.haloExtent))
}

private let maxHarmonicReach = 0.137
/// How far the blanket's lobes (up to 1.5x) and ragged edge (up to 1.3x) can push it past `haloExtent`.
private let haloReachFactor = 1.95
private let striationReach = 0.3
private let striationWeights = (0.45, 0.33, 0.22)

func makeEjectaPattern(_ c: Crater, _ variety: SurfaceVariety) -> EjectaPattern? {
    let youth = ejectaYouth(freshness: c.freshness, radius: c.radius, variety: variety)
    if youth <= 0 { return nil }
    var rng = SplitMix64(state: (c.centerX.bitPattern &* 0x9E37_79B9_7F4A_7C15)
        ^ (c.centerZ.bitPattern &* 0xC2B2_AE3D_27D4_EB4F) ^ c.radius.bitPattern)
    let haloExtent = variety.haloExtent * (0.45 + 0.55 * youth) * (0.8 + 0.4 * rng.next())
    func lobe(_ amplitude: Double) -> (Double, Double) {
        let a = amplitude * (0.4 + 0.6 * rng.next())
        let p = 2 * Double.pi * rng.next()
        return (a * cos(p), a * sin(p))
    }
    let l3 = lobe(0.42), l5 = lobe(0.34), l7 = lobe(0.24)

    let striationCycles = (jsRound(13 + 8 * rng.next()), jsRound(27 + 12 * rng.next()), jsRound(47 + 16 * rng.next()))
    let striationPhase = (2 * Double.pi * rng.next(), 2 * Double.pi * rng.next(), 2 * Double.pi * rng.next())

    // Rays: many thin streaks in uneven clusters, most a few radii long and a few far longer
    var rays: [EjectaRay] = []
    let rayYouth = clamp01((youth - variety.rayYouth) / (1 - variety.rayYouth))
    let lottery = rng.next()
    if rayYouth > 0 && lottery < variety.rayShare {
        func ray(_ angle: Double, _ length: Double, _ halfWidth: Double, _ strength: Double) -> EjectaRay {
            EjectaRay(ux: cos(angle), uz: sin(angle), length: length, halfWidth: halfWidth, strength: strength,
                      wiggle: c.radius * 0.1 * rng.next(), wiggleFreq: (0.5 + 0.9 * rng.next()) / c.radius,
                      wigglePhase: 2 * Double.pi * rng.next(),
                      beadFreq: (1.1 + 1.7 * rng.next()) / c.radius, beadPhase: 2 * Double.pi * rng.next())
        }
        let count = 10 + Int(rng.next() * 11)
        // Uneven gaps (squared rolls: many small, a few wide) bunch the rays and leave open sectors
        var gaps: [Double] = []
        var gapSum = 0.0
        for _ in 0..<count {
            let roll = rng.next()
            let gap = 0.25 + 2.2 * roll * roll
            gaps.append(gap)
            gapSum += gap
        }
        var angle = 2 * Double.pi * rng.next()
        // Only sizeable craters throw the longest rays: one 14-radius streak from a 15 m pit reads as a scratch
        let longest = 6 + (variety.rayLength - 6) * smoothstep01(log2(max(c.radius, 1) / 15) / 3)
        for i in 0..<count {
            angle += gaps[i] / gapSum * 2 * Double.pi
            let longRoll = rng.next(), lengthRoll = rng.next(), widthRoll = rng.next(), strengthRoll = rng.next()
            let radii = longRoll < 0.2 ? 6 + (longest - 6) * lengthRoll : 3 + 3 * lengthRoll
            let length = c.radius * (1.5 + rayYouth * (radii - 1.5))
            let halfWidth = c.radius * (0.04 + 0.08 * widthRoll)
            let strength = 0.75 + 0.25 * strengthRoll
            rays.append(ray(angle, length, halfWidth, strength))
            // Feathers: shorter, thinner streaks fanned off the main ray
            let feathers = Int(rng.next() * 3)
            for _ in 0..<feathers {
                let side = rng.next() < 0.5 ? -1.0 : 1.0
                // Fanned wide enough that a feather never runs alongside its ray like a second tyre track
                let offset = side * (0.09 + 0.16 * rng.next())
                rays.append(ray(angle + offset, length * (0.3 + 0.45 * rng.next()), halfWidth * 0.6, strength * 0.7))
            }
        }
    }
    var reach = c.radius * (1 + maxHarmonicReach) * (1 + haloExtent * haloReachFactor)
    for r in rays { reach = max(reach, r.length + r.wiggle + 2 * r.halfWidth) }
    return EjectaPattern(centerX: c.centerX, centerZ: c.centerZ, radius: c.radius, invRadius: 1 / c.radius, youth: youth,
                         h2c: c.h2c, h2s: c.h2s, h3c: c.h3c, h3s: c.h3s, h4c: c.h4c, h4s: c.h4s, h5c: c.h5c, h5s: c.h5s,
                         haloExtent: haloExtent, l3c: l3.0, l3s: l3.1, l5c: l5.0, l5s: l5.1, l7c: l7.0, l7s: l7.1,
                         striationCycles: striationCycles, striationPhase: striationPhase,
                         floorShare: variety.floorShare, rays: rays, reach: reach)
}

/// Brightness (0...1) of a pattern at offset (dx, dz) from the crater centre.
/// `haloWeight` and `rayWeight` fade the two parts out as the crater shrinks below what the
/// sampling grid resolves. `texel` is the grid spacing (0 = full detail): rays thinner than it
/// are widened and dimmed, and striation finer than it is left out.
@inline(__always)
func ejectaBrightness(_ p: EjectaPattern, _ dx: Double, _ dz: Double, haloWeight: Double, rayWeight: Double,
                      texel: Double) -> Double {
    let minHalfWidth = 0.75 * texel
    let d2 = dx * dx + dz * dz
    if d2 >= p.reach * p.reach { return 0 }
    let d = d2.squareRoot()
    var c1 = 1.0, s1 = 0.0
    if d > 1e-9 { c1 = dx / d; s1 = dz / d }
    let c2 = c1 * c1 - s1 * s1, s2 = 2 * c1 * s1
    let c3 = c2 * c1 - s2 * s1, s3 = s2 * c1 + c2 * s1
    let c4 = c2 * c2 - s2 * s2, s4 = 2 * c2 * s2
    let c5 = c4 * c1 - s4 * s1, s5 = s4 * c1 + c4 * s1
    // The rim follows the crater's own outline (as in craterHeight)
    var scale = 1 + p.h2c * c2 + p.h2s * s2
    scale += p.h3c * c3 + p.h3s * s3
    scale += p.h4c * c4 + p.h4s * s4
    scale += p.h5c * c5 + p.h5s * s5
    let s = d * p.invRadius / scale

    var halo = 0.0
    if s <= 1 {
        // Fresh upper walls are brightest; the floor is close to ordinary soil, so shading still shapes the bowl
        halo = p.floorShare + (1 - p.floorShare) * smoothstep01((s - 0.3) / 0.6)
    } else {
        let c7 = c5 * c2 - s5 * s2, s7 = s5 * c2 + c5 * s2
        var lobes = p.l3c * c3 + p.l3s * s3
        lobes += p.l5c * c5 + p.l5s * s5
        lobes += p.l7c * c7 + p.l7s * s7
        let broad = p.haloExtent * (1 + 0.5 * lobes)
        if s - 1 < broad * (1 + striationReach) {
            // Fine radial striation: a ragged outer edge and streaks that grow outward
            let angle = atan2(dz, dx)
            let around = 2 * Double.pi * d
            func band(_ cycles: Double, _ phase: Double, _ weight: Double) -> Double {
                // Left out where the grid cannot hold it (under 2 texels per cycle, fading in to 4)
                let resolved = texel > 0 ? smoothstep01((around / (cycles * texel) - 2) / 2) : 1
                return resolved > 0 ? resolved * weight * cos(cycles * angle + phase) : 0
            }
            let striation = band(p.striationCycles.0, p.striationPhase.0, striationWeights.0)
                + band(p.striationCycles.1, p.striationPhase.1, striationWeights.1)
                + band(p.striationCycles.2, p.striationPhase.2, striationWeights.2)
            let u = (s - 1) / (broad * (1 + striationReach * striation))
            if u < 1 {
                let k = 1 - u
                // Brightest at the rim, falling off quickly; troughs of the striation thin it further out
                halo = k * (0.3 + 0.7 * k) * (1 - 0.55 * smoothstep01(u / 0.6) * (0.5 - 0.5 * striation))
            }
        }
    }

    var keep = 1.0
    if rayWeight > 0 && s > 0.9 {
        let start = 0.9 * p.radius
        for ray in p.rays {
            let along = dx * ray.ux + dz * ray.uz
            if along <= start || along >= ray.length { continue }
            let f = along / ray.length
            let natural = ray.halfWidth * (0.7 + 0.6 * f)
            let half = max(natural, minHalfWidth)
            let perp = dx * ray.uz - dz * ray.ux
            let bend = ray.wiggle * f
            if abs(perp) >= half + bend { continue }
            let g = (perp + bend * sin(along * ray.wiggleFreq + ray.wigglePhase)) / half
            if g <= -1 || g >= 1 { continue }
            let bell = 1 - g * g
            let fade = 1 - f
            let taper = smoothstep01((along * p.invRadius - 0.9) / 0.8) * fade
            // Past the collar a ray is a broken string of streaks, not a ruled line: it thins out
            // or stops for stretches a few radii long, with finer clumps on top
            let beadA = sin(along * ray.beadFreq + ray.beadPhase)
            let beadB = sin(along * ray.beadFreq * 0.37 + ray.wigglePhase)
            let broken = 0.12 + 0.88 * smoothstep01((beadA + 0.8 * beadB + 0.9) / 0.9)
            let outside = smoothstep01((along * p.invRadius - 1.5) / 2)
            let clumps = 0.85 + 0.15 * sin(along * ray.beadFreq * 3.1 + ray.wigglePhase)
            let beads = (1 + outside * (broken - 1)) * clumps
            let amount = ray.strength * (natural / half) * bell * bell.squareRoot()
            keep *= 1 - amount * taper * beads
        }
    }
    let withoutHalo = 1 - halo * haloWeight
    let withoutRays = 1 - (1 - keep) * rayWeight
    return p.youth * (1 - withoutHalo * withoutRays)
}

/// Ejecta brightness of a single crater at a world offset from its centre, at full detail.
public func craterEjecta(_ crater: Crater, _ dx: Double, _ dz: Double, variety: SurfaceVariety = .default) -> Double {
    guard let pattern = makeEjectaPattern(crater, variety) else { return 0 }
    return ejectaBrightness(pattern, dx, dz, haloWeight: 1, rayWeight: 1, texel: 0)
}

// MARK: - Crater selection

private struct OldFloor {
    var centerX, centerZ, radius, amount: Double
}

private struct SurfaceCraters {
    var craters: [Crater] = []      // shape the heights
    var patterns: [EjectaPattern] = []
    var floors: [OldFloor] = []
}

private let oldFloorMinRadius = 40.0

private func gatherSurfaceCraters(terrain: TerrainConfig, variety: SurfaceVariety, texelSize t: Double,
                                  minX: Double, maxX: Double, minZ: Double, maxZ: Double) -> SurfaceCraters {
    var out = SurfaceCraters()
    let params = terrain.crater
    if !(params.density > 0) { return out }
    let cw = terrain.chunkWidth, cd = terrain.chunkDepth
    let bands = sizeBands(cw, cd, params)
    // Ejecta is only drawn on craters the level also shapes: a bright patch with no crater
    // under it reads as a flat pale disc
    let minRadius = lodFadeStart * t
    let floorMin = max(oldFloorMinRadius, lodFadeEnd * t)
    let reachFactor = max(maxInfluenceFactor(params), maxEjectaReachFactor(variety))
    let lock = NSLock()

    for (bandName, bandMin, bandMax) in bands {
        if !(bandMax > bandMin) || bandMax <= minRadius { continue }
        let reach = bandMax * reachFactor
        let gx0 = Int(jsRound((minX - reach) / cw)), gx1 = Int(jsRound((maxX + reach) / cw))
        let gz0 = Int(jsRound((minZ - reach) / cd)), gz1 = Int(jsRound((maxZ + reach) / cd))
        DispatchQueue.concurrentPerform(iterations: gz1 - gz0 + 1) { rowIndex in
            let gz = gz0 + rowIndex
            var local = SurfaceCraters()
            for gx in gx0...gx1 {
                let band = generateBand(gridX: gx, gridZ: gz, chunkWidth: cw, chunkDepth: cd, params: params,
                                        bandName: bandName, bandMin: bandMin, bandMax: bandMax, minRadius: minRadius)
                for c in band {
                    func touches(_ r: Double) -> Bool {
                        c.centerX + r >= minX && c.centerX - r <= maxX && c.centerZ + r >= minZ && c.centerZ - r <= maxZ
                    }
                    if touches(c.influenceRadius) { local.craters.append(c) }
                    var youth = 0.0
                    if let pattern = makeEjectaPattern(c, variety) {
                        youth = pattern.youth
                        if touches(pattern.reach) { local.patterns.append(pattern) }
                    }
                    if c.radius >= floorMin && youth < 1 && touches(c.radius) {
                        let size = smoothstep01((c.radius - oldFloorMinRadius) / oldFloorMinRadius)
                        local.floors.append(OldFloor(centerX: c.centerX, centerZ: c.centerZ, radius: c.radius,
                                                     amount: variety.oldFloor * (0.4 + 0.6 * size) * (1 - youth)))
                    }
                }
            }
            if local.craters.isEmpty && local.patterns.isEmpty && local.floors.isEmpty { return }
            lock.lock()
            out.craters += local.craters
            out.patterns += local.patterns
            out.floors += local.floors
            lock.unlock()
        }
    }
    // Rows finish in any order: sort so a level is reproducible to the last bit
    out.craters.sort(by: compareCraters)
    out.patterns.sort {
        if $0.radius != $1.radius { return $0.radius > $1.radius }
        if $0.centerX != $1.centerX { return $0.centerX < $1.centerX }
        return $0.centerZ < $1.centerZ
    }
    out.floors.sort {
        if $0.radius != $1.radius { return $0.radius > $1.radius }
        if $0.centerX != $1.centerX { return $0.centerX < $1.centerX }
        return $0.centerZ < $1.centerZ
    }
    return out
}

// MARK: - Level generation

/// Octave weights that remove undulation the texel grid cannot hold (wavelength under 2 texels),
/// fading in up to 4 texels.
func surfaceOctaveWeights(fbm: FbmNoise, texelSize: Double) -> [Double] {
    (0..<fbm.octaveCount).map { smoothstep01((fbm.wavelength(octave: $0) / texelSize - 2) / 2) }
}

@inline(__always) private func snorm16(_ v: Double) -> Int16 {
    Int16(max(-32767, min(32767, (v * 32767).rounded())))
}

/// Generates one level with its min corner at (minX, minZ). Takes 3 to 16 core-seconds
/// at the default size (most for the coarse levels): call it off the main thread.
public func generateSurfaceMapLevel(terrain: TerrainConfig = .default, map: SurfaceMapConfig = .default,
                                    variety: SurfaceVariety = .default, level: Int,
                                    minX: Double, minZ: Double) -> SurfaceMapLevel {
    let n = map.resolution
    let t = map.texelSizes[level]
    let side = n + 1
    let maxX = minX + Double(n) * t, maxZ = minZ + Double(n) * t
    let found = gatherSurfaceCraters(terrain: terrain, variety: variety, texelSize: t,
                                     minX: minX, maxX: maxX, minZ: minZ, maxZ: maxZ)
    let sliceRows = 32
    let invT = 1 / t

    // Every item goes to the slices (bands of rows) its footprint crosses
    func bucket<T>(_ items: [T], rows: Int, sample: Double, reach: (T) -> Double, centerZ: (T) -> Double) -> [[Int32]] {
        var slices = [[Int32]](repeating: [], count: (rows + sliceRows - 1) / sliceRows)
        for (i, item) in items.enumerated() {
            let r = reach(item)
            if !(r > 0) { continue }
            let z = centerZ(item) - minZ - sample
            let r0 = max(0, Int(floor((z - r) * invT)) - 1), r1 = min(rows - 1, Int(ceil((z + r) * invT)) + 1)
            if r0 > r1 { continue }
            for s in (r0 / sliceRows)...(r1 / sliceRows) { slices[s].append(Int32(i)) }
        }
        return slices
    }

    // 1. Heights at texel corners: the mesh height function, band-limited to the texel size
    let fbm = FbmNoise(octaves: terrain.octaves, seed: terrain.seed, gain: terrain.gain,
                       frequency: terrain.frequency, amplitude: terrain.amplitude, lacunarity: terrain.lacunarity)
    let octaveWeights = surfaceOctaveWeights(fbm: fbm, texelSize: t)
    let source = ReliefSource(config: terrain)
    // Fine levels interpolate the relief lattice exactly as the chunk meshes do
    let field: ReliefField? = source.isFlat || t > reliefLatticeSpacing / 2 ? nil
        : ReliefField(source: source, minX: minX, maxX: maxX, minZ: minZ, maxZ: maxZ)
    let strength = terrain.displacementStrength
    let altitude = terrain.altitude
    let craters = found.craters
    let craterWeights = craters.map { craterLodWeight($0.radius, t) }
    let craterSlices = bucket(craters, rows: side, sample: 0,
                              reach: { craterLodWeight($0.radius, t) > 0 ? $0.influenceRadius : 0 }, centerZ: { $0.centerZ })

    var heights = [Double](repeating: 0, count: side * side)
    heights.withUnsafeMutableBufferPointer { buffer in
        let h = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: craterSlices.count) { slice in
            let rowA = slice * sliceRows, rowB = min(side, rowA + sliceRows)
            for row in rowA..<rowB {
                let z = minZ + Double(row) * t
                let off = row * side
                for col in 0..<side {
                    let x = minX + Double(col) * t
                    var v = fbm(x, z, octaveWeights: octaveWeights) + altitude
                    if let field { v += field(x, z) } else if !source.isFlat { v += source(x, z) }
                    h[off + col] = v * strength
                }
            }
            for index in craterSlices[slice] {
                let crater = craters[Int(index)]
                let weight = craterWeights[Int(index)]
                let cx = crater.centerX - minX, cz = crater.centerZ - minZ
                let reach = crater.influenceRadius
                let r0 = max(rowA, Int(floor((cz - reach) * invT)) - 1), r1 = min(rowB - 1, Int(ceil((cz + reach) * invT)) + 1)
                if r0 > r1 { continue }
                for row in r0...r1 {
                    let dz = Double(row) * t - cz
                    let spanSq = reach * reach - dz * dz
                    if spanSq <= 0 { continue }
                    let span = spanSq.squareRoot()
                    let c0 = max(0, Int(floor((cx - span) * invT)) - 1), c1 = min(side - 1, Int(ceil((cx + span) * invT)) + 1)
                    if c0 > c1 { continue }
                    let off = row * side
                    for col in c0...c1 {
                        h[off + col] += weight * craterHeight(crater, Double(col) * t - cx, dz)
                    }
                }
            }
        }
    }

    // 2. Broad tone on a coarse lattice (its finest feature is hundreds of metres wide)
    let toneStep = max(1, Int(32 / t))
    let toneSide = n / toneStep + 2
    let toneField = SurfaceToneField(terrain: terrain, variety: variety)
    var toneNodes = [Double](repeating: 0, count: toneSide * toneSide)
    toneNodes.withUnsafeMutableBufferPointer { buffer in
        let nodes = buffer.baseAddress!
        let spacing = Double(toneStep) * t
        DispatchQueue.concurrentPerform(iterations: (toneSide + sliceRows - 1) / sliceRows) { slice in
            for j in (slice * sliceRows)..<min(toneSide, (slice + 1) * sliceRows) {
                for i in 0..<toneSide {
                    nodes[j * toneSide + i] = toneField(minX + Double(i) * spacing, minZ + Double(j) * spacing)
                }
            }
        }
    }

    // 3. Texels: slope from the corners, tone, ejecta
    let patterns = found.patterns
    let floors = found.floors
    let half = 0.5 * t
    // The blanket fades with the crater's own relief; rays need a little more resolution
    let haloWeights = patterns.map { craterLodWeight($0.radius, t) }
    let rayWeights = patterns.map { $0.rays.isEmpty ? 0 : smoothstep01(($0.radius / t - 1.5) / 1.5) }
    let patternReach: (Int) -> Double = { i in
        let p = patterns[i]
        if rayWeights[i] > 0 { return p.reach }
        return haloWeights[i] > 0 ? p.radius * (1 + maxHarmonicReach) * (1 + p.haloExtent * haloReachFactor) : 0
    }
    let patternSlices = bucket(Array(patterns.indices), rows: n, sample: half, reach: patternReach,
                               centerZ: { patterns[$0].centerZ })
    let floorSlices = bucket(floors, rows: n, sample: half, reach: { $0.radius }, centerZ: { $0.centerZ })
    let slopeScale = 1 / (2 * t * map.slopeRange)
    let invToneStep = 1 / Double(toneStep)

    var texels = [Int16](repeating: 0, count: n * n * 4)
    texels.withUnsafeMutableBufferPointer { outBuffer in
        let out = outBuffer.baseAddress!
        heights.withUnsafeBufferPointer { heightBuffer in
            let h = heightBuffer.baseAddress!
            toneNodes.withUnsafeBufferPointer { toneBuffer in
                let nodes = toneBuffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: patternSlices.count) { slice in
                    let rowA = slice * sliceRows, rowB = min(n, rowA + sliceRows)
                    let rows = rowB - rowA
                    // Share of the surface not covered by ejecta, and tone offsets, for this slice
                    var keep = [Double](repeating: 1, count: rows * n)
                    var toneOffset = [Double](repeating: 0, count: rows * n)

                    for index in patternSlices[slice] {
                        let i = Int(index)
                        let p = patterns[i]
                        let reach = patternReach(i)
                        let cx = p.centerX - minX - half, cz = p.centerZ - minZ - half
                        let r0 = max(rowA, Int(floor((cz - reach) * invT))), r1 = min(rowB - 1, Int(ceil((cz + reach) * invT)))
                        if r0 > r1 { continue }
                        for row in r0...r1 {
                            let dz = Double(row) * t - cz
                            let spanSq = reach * reach - dz * dz
                            if spanSq <= 0 { continue }
                            let span = spanSq.squareRoot()
                            let c0 = max(0, Int(floor((cx - span) * invT))), c1 = min(n - 1, Int(ceil((cx + span) * invT)))
                            if c0 > c1 { continue }
                            let off = (row - rowA) * n
                            for col in c0...c1 {
                                let e = ejectaBrightness(p, Double(col) * t - cx, dz, haloWeight: haloWeights[i],
                                                         rayWeight: rayWeights[i], texel: t)
                                if e > 0 { keep[off + col] *= 1 - e }
                            }
                        }
                    }
                    for index in floorSlices[slice] {
                        let f = floors[Int(index)]
                        let cx = f.centerX - minX - half, cz = f.centerZ - minZ - half
                        let r0 = max(rowA, Int(floor((cz - f.radius) * invT))), r1 = min(rowB - 1, Int(ceil((cz + f.radius) * invT)))
                        if r0 > r1 { continue }
                        let invRadius = 1 / f.radius
                        for row in r0...r1 {
                            let dz = Double(row) * t - cz
                            let spanSq = f.radius * f.radius - dz * dz
                            if spanSq <= 0 { continue }
                            let span = spanSq.squareRoot()
                            let c0 = max(0, Int(floor((cx - span) * invT))), c1 = min(n - 1, Int(ceil((cx + span) * invT)))
                            if c0 > c1 { continue }
                            let off = (row - rowA) * n
                            for col in c0...c1 {
                                let dx = Double(col) * t - cx
                                let s = (dx * dx + dz * dz).squareRoot() * invRadius
                                toneOffset[off + col] -= f.amount * (1 - smoothstep01((s - 0.45) / 0.4))
                            }
                        }
                    }

                    for row in rowA..<rowB {
                        let top = row * side, bottom = top + side
                        let fj = (Double(row) + 0.5) * invToneStep
                        let j = Int(fj), tj = fj - Double(j)
                        for col in 0..<n {
                            let h00 = h[top + col], h10 = h[top + col + 1], h01 = h[bottom + col], h11 = h[bottom + col + 1]
                            let fi = (Double(col) + 0.5) * invToneStep
                            let i = Int(fi), ti = fi - Double(i)
                            let a = nodes[j * toneSide + i], b = nodes[j * toneSide + i + 1]
                            let c = nodes[(j + 1) * toneSide + i], d = nodes[(j + 1) * toneSide + i + 1]
                            let north = a + (b - a) * ti, south = c + (d - c) * ti
                            let broad = north + (south - north) * tj
                            let local = (row - rowA) * n + col
                            let o = (row * n + col) * 4
                            let rise = (h10 - h00) + (h11 - h01), run = (h01 - h00) + (h11 - h10)
                            out[o] = snorm16(rise * slopeScale)
                            out[o + 1] = snorm16(run * slopeScale)
                            out[o + 2] = snorm16(broad + toneOffset[local])
                            out[o + 3] = snorm16(1 - keep[local])
                        }
                    }
                }
            }
        }
    }
    return SurfaceMapLevel(level: level, minX: minX, minZ: minZ, texelSize: t, resolution: n, texels: texels)
}

/// The next mip of an RGBA16 square image: each texel the mean of four.
public func surfaceMapMip(_ texels: [Int16], size: Int) -> [Int16] {
    let half = max(1, size / 2)
    var out = [Int16](repeating: 0, count: half * half * 4)
    texels.withUnsafeBufferPointer { src in
        out.withUnsafeMutableBufferPointer { dst in
            for row in 0..<half {
                let top = row * 2 * size * 4, bottom = top + size * 4
                for col in 0..<half {
                    let a = top + col * 8, b = bottom + col * 8
                    for ch in 0..<4 {
                        let sum = Int32(src[a + ch]) + Int32(src[a + 4 + ch]) + Int32(src[b + ch]) + Int32(src[b + 4 + ch])
                        dst[(row * half + col) * 4 + ch] = Int16((sum + 2) >> 2)
                    }
                }
            }
        }
    }
    return out
}
