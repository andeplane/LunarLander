// Port of src/terrain/craters.ts: seeded crater population per chunk cell in
// three size bands, crater height profile, point index and rasterizer.

import Foundation

public struct CraterParams: Sendable, Hashable {
    public var seed: Int = 42
    public var density: Double = 8400
    public var minRadius: Double = 1
    public var maxRadius: Double = 1000
    public var powerLawExponent: Double = -2
    public var depthRatio: Double = 0.2
    public var rimHeight: Double = 0.036
    public var rimWidth: Double = 1.5
    public var floorFlatness: Double = 0
    public var degradedDepthRatio: Double = 0.05
    public var freshnessExponent: Double = 3
    public var breakRadius: Double = 150   // .infinity = no break
    public var steepExponent: Double = -3.2
    public init() {}
}

public struct Crater: Sendable {
    public var centerX, centerZ, radius, freshness, depth, rimHeight, blend, floorMix, cutoff, influenceRadius: Double
    var h2c, h2s, h3c, h3s, h4c, h4s, h5c, h5s: Double
    var invRadius, influenceSq, invCutoffSpan: Double
}

private let blendDegraded = 0.6
private let blendFresh = 0.2
private let minEjectaExtent = 0.5
private let flatFloorStartRadius = 30.0
private let flatFloorFullRadius = 120.0

@inline(__always) private func clamp01(_ v: Double) -> Double { v <= 0 ? 0 : (v >= 1 ? 1 : v) }

func createCrater(centerX: Double, centerZ: Double, radius: Double, freshness rawFreshness: Double,
                  depthScale: Double, freshDepthRatio freshRatio: Double, harmonics h: [Double],
                  params: CraterParams) -> Crater {
    let freshness = clamp01(rawFreshness)
    let degraded = params.degradedDepthRatio
    let diameter = 2 * radius
    let depthOverDiameter = degraded + (freshRatio - degraded) * freshness
    let rimScale = params.depthRatio > 0 ? freshRatio / params.depthRatio : 1
    let rimHeight = diameter * params.rimHeight * rimScale * freshness * freshness.squareRoot()
    let depth = diameter * depthOverDiameter * depthScale - rimHeight
    let blend = depth * (blendDegraded + (blendFresh - blendDegraded) * freshness)
    let sizeFlatness = smoothstep01((radius - flatFloorStartRadius) / (flatFloorFullRadius - flatFloorStartRadius))
    let flatness = clamp01(params.floorFlatness + 0.6 * sizeFlatness)
    let floorMix = 1 - 0.75 * flatness
    let cutoff = 1 + max(params.rimWidth, minEjectaExtent)
    func hyp(_ a: Double, _ b: Double) -> Double { (a * a + b * b).squareRoot() }
    let maxScale = 1 + hyp(h[0], h[1]) + hyp(h[2], h[3]) + hyp(h[4], h[5]) + hyp(h[6], h[7])
    let influenceRadius = cutoff * radius * maxScale
    return Crater(centerX: centerX, centerZ: centerZ, radius: radius, freshness: freshness, depth: depth,
                  rimHeight: rimHeight, blend: blend, floorMix: floorMix, cutoff: cutoff,
                  influenceRadius: influenceRadius,
                  h2c: h[0], h2s: h[1], h3c: h[2], h3s: h[3], h4c: h[4], h4s: h[5], h5c: h[6], h5s: h[7],
                  invRadius: 1 / radius, influenceSq: influenceRadius * influenceRadius,
                  invCutoffSpan: 1 / (cutoff - 1))
}

/// craterHeight: height offset of one crater at offset (dx, dz) from its center.
@inline(__always)
public func craterHeight(_ crater: Crater, _ dx: Double, _ dz: Double) -> Double {
    let distanceSq = dx * dx + dz * dz
    if distanceSq >= crater.influenceSq { return 0 }
    var s = 0.0
    if distanceSq > 1e-18 {
        let distance = distanceSq.squareRoot()
        let inv = 1 / distance
        let c1 = dx * inv, s1 = dz * inv
        let c2 = c1 * c1 - s1 * s1, s2 = 2 * c1 * s1
        let c3 = c2 * c1 - s2 * s1, s3 = s2 * c1 + c2 * s1
        let c4 = c2 * c2 - s2 * s2, s4 = 2 * c2 * s2
        let c5 = c4 * c1 - s4 * s1, s5 = s4 * c1 + c4 * s1
        var scale = 1 + crater.h2c * c2
        scale += crater.h2s * s2
        scale += crater.h3c * c3
        scale += crater.h3s * s3
        scale += crater.h4c * c4
        scale += crater.h4s * s4
        scale += crater.h5c * c5
        scale += crater.h5s * s5
        s = (distance * crater.invRadius) / scale
        if s >= crater.cutoff { return 0 }
    }
    let ss = s * s
    let mix = crater.floorMix
    let bowl = (crater.depth + crater.rimHeight) * ss * (mix + (1 - mix) * ss) - crater.depth
    if ss < 0.25 { return bowl }
    var ejecta = crater.rimHeight / (s * ss)
    if s > 1 {
        let u = (s - 1) * crater.invCutoffSpan
        let window = 1 - u * u
        ejecta *= window * window
    }
    let blend = crater.blend
    let diff = bowl - ejecta
    if diff >= blend { return ejecta }
    if diff <= -blend { return bowl }
    let t = 1 - abs(diff) / blend
    return (diff < 0 ? bowl : ejecta) - (t * t * t * blend) / 6
}

/// JS string hash `(hash << 5) - hash + charCode`, 32-bit.
func hashString(_ str: String) -> Int32 {
    var hash: Int32 = 0
    for unit in str.utf16 {
        hash = (hash &<< 5) &- hash &+ Int32(unit)
    }
    return hash
}

@inline(__always) private func jsPow(_ a: Double, _ b: Double) -> Double { Foundation.pow(a, b) }

func cumulativeCraterDensity(_ radius: Double, _ p: CraterParams) -> Double {
    let breakRadius = p.breakRadius
    if radius <= breakRadius { return p.density * jsPow(radius, p.powerLawExponent) }
    return p.density * jsPow(breakRadius, p.powerLawExponent) * jsPow(radius / breakRadius, p.steepExponent)
}

func radiusForCumulativeDensity(_ count: Double, _ p: CraterParams) -> Double {
    let breakRadius = p.breakRadius
    let atBreak = breakRadius == .infinity ? 0 : p.density * jsPow(breakRadius, p.powerLawExponent)
    if count >= atBreak { return jsPow(count / p.density, 1 / p.powerLawExponent) }
    return breakRadius * jsPow(count / atBreak, 1 / p.steepExponent)
}

private let shallowFreshRadius = 25.0
private let deepFreshRadius = 200.0
private let shallowFreshShare = 0.6

func freshDepthRatio(_ radius: Double, _ p: CraterParams) -> Double {
    let t = smoothstep01(log(radius / shallowFreshRadius) / log(deepFreshRadius / shallowFreshRadius))
    return p.depthRatio * (shallowFreshShare + (1 - shallowFreshShare) * t)
}

private let diffusionScale = 0.07

func freshnessForAge(_ age: Double, _ freshRatio: Double, _ degradedRatio: Double) -> Double {
    if !(freshRatio > degradedRatio) { return 0 }
    let start = diffusionScale / freshRatio.squareRoot()
    let end = diffusionScale / degradedRatio.squareRoot()
    let ratio = jsPow(diffusionScale / (start + (end - start) * clamp01(age)), 2)
    return clamp01((ratio - degradedRatio) / (freshRatio - degradedRatio))
}

/// JS Math.round (half toward +infinity).
@inline(__always) public func jsRound(_ x: Double) -> Double { floor(x + 0.5) }

func samplePoissonCount(_ mean: Double, _ random: () -> Double) -> Int {
    if !(mean > 0) { return 0 }
    if mean < 30 {
        let limit = exp(-mean)
        var count = 0
        var product = random()
        while product > limit {
            count += 1
            product *= random()
        }
        return count
    }
    let gaussian = (-2 * log(1 - random())).squareRoot() * cos(2 * Double.pi * random())
    return max(0, Int(jsRound(mean + mean.squareRoot() * gaussian)))
}

private let maxHarmonicSum = 0.08 + 0.025 + 0.02 + 0.012

func maxInfluenceFactor(_ p: CraterParams) -> Double {
    (1 + max(p.rimWidth, minEjectaExtent)) * (1 + maxHarmonicSum)
}

/// `minRadius` drops smaller craters without changing the ones that are kept (the random
/// sequence is consumed all the same), for callers that only need the large end of a band.
func generateBand(gridX: Int, gridZ: Int, chunkWidth: Double, chunkDepth: Double, params: CraterParams,
                  bandName: String, bandMin: Double, bandMax: Double, minRadius: Double = 0) -> [Crater] {
    var craters: [Crater] = []
    if !(bandMax > bandMin) || !(params.density > 0) { return craters }
    var rng = Alea(Int(hashString("crater:\(params.seed):\(bandName):\(gridX),\(gridZ)")))
    let random = { rng.next() }
    let chunkAreaKm2 = (chunkWidth * chunkDepth) / 1_000_000
    let densityAtMin = cumulativeCraterDensity(bandMin, params)
    let densityAtMax = cumulativeCraterDensity(bandMax, params)
    let count = samplePoissonCount((densityAtMin - densityAtMax) * chunkAreaKm2, random)
    let ageExponent = 3 / params.freshnessExponent
    let degradedRatio = params.degradedDepthRatio
    let breakRadius = params.breakRadius
    if minRadius <= 0 { craters.reserveCapacity(count) }
    for _ in 0..<count {
        let centerX = (Double(gridX) + random() - 0.5) * chunkWidth
        let centerZ = (Double(gridZ) + random() - 0.5) * chunkDepth
        let radius = radiusForCumulativeDensity(densityAtMin + random() * (densityAtMax - densityAtMin), params)
        if radius < minRadius {
            for _ in 0..<10 { _ = random() }
            continue
        }
        let oldest = radius > breakRadius ? jsPow(breakRadius / radius, 1.2) : 1
        let freshRatio = freshDepthRatio(radius, params)
        let freshness = freshnessForAge(oldest * jsPow(random(), ageExponent), freshRatio, degradedRatio)
        let depthScale = 0.85 + 0.3 * random()
        let ellipticity = 0.08 * jsPow(random(), 2)
        let phase2 = 2 * Double.pi * random()
        let amp3 = 0.025 * random()
        let phase3 = 2 * Double.pi * random()
        let amp4 = 0.02 * random()
        let phase4 = 2 * Double.pi * random()
        let amp5 = 0.012 * random()
        let phase5 = 2 * Double.pi * random()
        craters.append(createCrater(
            centerX: centerX, centerZ: centerZ, radius: radius, freshness: freshness,
            depthScale: depthScale, freshDepthRatio: freshRatio,
            harmonics: [ellipticity * cos(phase2), ellipticity * sin(phase2),
                        amp3 * cos(phase3), amp3 * sin(phase3),
                        amp4 * cos(phase4), amp4 * sin(phase4),
                        amp5 * cos(phase5), amp5 * sin(phase5)],
            params: params))
    }
    return craters
}

/// Thread-safe LRU-ish cache of generated bands (the TS module-level cellCache).
final class CraterCellCache: @unchecked Sendable {
    static let shared = CraterCellCache()
    private let lock = NSLock()
    private var cache: [String: [Crater]] = [:]
    private var order: [String] = []
    private let limit = 4096

    func band(key: String, make: () -> [Crater]) -> [Crater] {
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let value = make()
        lock.lock()
        if cache[key] == nil {
            if cache.count >= limit, !order.isEmpty {
                cache.removeValue(forKey: order.removeFirst())
            }
            cache[key] = value
            order.append(key)
        }
        lock.unlock()
        return value
    }
}

@inline(__always)
func compareCraters(_ a: Crater, _ b: Crater) -> Bool {
    if a.radius != b.radius { return a.radius > b.radius }
    if a.centerX != b.centerX { return a.centerX < b.centerX }
    return a.centerZ < b.centerZ
}

private func populationSplitRadius(_ w: Double, _ d: Double, _ cutoff: Double) -> Double {
    min(w, d) / (10 * cutoff)
}

func sizeBands(_ w: Double, _ d: Double, _ p: CraterParams) -> [(String, Double, Double)] {
    let cutoff = 1 + max(p.rimWidth, minEjectaExtent)
    let split = min(max(populationSplitRadius(w, d, cutoff), p.minRadius), p.maxRadius)
    let giant = min(max(min(w, d) / maxInfluenceFactor(p), split), p.maxRadius)
    return [("S", p.minRadius, split), ("L", split, giant), ("XL", giant, p.maxRadius)]
}

/// generateCratersForRegion: every crater whose influence reaches the chunk
/// (plus margin), sorted largest first.
public func generateCratersForRegion(gridX: Int, gridZ: Int, chunkWidth: Double, chunkDepth: Double,
                                     params: CraterParams, margin: Double = 0) -> [Crater] {
    var result: [Crater] = []
    if !(params.density > 0) { return result }
    let minX = (Double(gridX) - 0.5) * chunkWidth - margin
    let maxX = (Double(gridX) + 0.5) * chunkWidth + margin
    let minZ = (Double(gridZ) - 0.5) * chunkDepth - margin
    let maxZ = (Double(gridZ) + 0.5) * chunkDepth + margin
    let influenceFactor = maxInfluenceFactor(params)
    let paramsKey = "\(params.hashValue):\(chunkWidth):\(chunkDepth)"
    for (bandName, bandMin, bandMax) in sizeBands(chunkWidth, chunkDepth, params) {
        if !(bandMax > bandMin) { continue }
        let reach = bandMax * influenceFactor + margin
        let ringsX = max(1, Int(ceil(reach / chunkWidth)))
        let ringsZ = max(1, Int(ceil(reach / chunkDepth)))
        for dx in -ringsX...ringsX {
            for dz in -ringsZ...ringsZ {
                let gx = gridX + dx, gz = gridZ + dz
                let band = CraterCellCache.shared.band(key: "\(paramsKey)|\(bandName)|\(gx),\(gz)") {
                    generateBand(gridX: gx, gridZ: gz, chunkWidth: chunkWidth, chunkDepth: chunkDepth,
                                 params: params, bandName: bandName, bandMin: bandMin, bandMax: bandMax)
                }
                for crater in band {
                    let r = crater.influenceRadius
                    if crater.centerX + r >= minX && crater.centerX - r <= maxX
                        && crater.centerZ + r >= minZ && crater.centerZ - r <= maxZ {
                        result.append(crater)
                    }
                }
            }
        }
    }
    result.sort(by: compareCraters)
    return result
}

/// Bucketed point index over a crater list (buildCraterIndex / sampleCraterIndex).
public struct CraterIndex: Sendable {
    let craters: [Crater]
    let largeCount: Int
    let minX, minZ, maxX, maxZ, invBucketSize: Double
    let bucketsX, bucketsZ: Int
    let bucketStarts: [UInt32]
    let bucketItems: [UInt32]

    public init(craters input: [Crater], minX: Double, minZ: Double, maxX: Double, maxZ: Double,
                bucketSize: Double = 8) {
        var sorted = input
        for i in 1..<max(1, input.count) where compareCraters(input[i], input[i - 1]) {
            sorted = input.sorted(by: compareCraters)
            break
        }
        var large = 0
        while large < sorted.count && sorted[large].radius >= bucketSize { large += 1 }
        let inv = 1 / bucketSize
        let bx = max(1, Int(ceil((maxX - minX) * inv)))
        let bz = max(1, Int(ceil((maxZ - minZ) * inv)))
        var starts = [UInt32](repeating: 0, count: bx * bz + 1)

        func range(_ c: Crater) -> (Int, Int, Int, Int)? {
            let reach = c.influenceRadius
            let x0 = Int(floor((c.centerX - reach - minX) * inv))
            let x1 = Int(floor((c.centerX + reach - minX) * inv))
            let z0 = Int(floor((c.centerZ - reach - minZ) * inv))
            let z1 = Int(floor((c.centerZ + reach - minZ) * inv))
            if x1 < 0 || z1 < 0 || x0 >= bx || z0 >= bz { return nil }
            return (max(0, x0), min(bx - 1, x1), max(0, z0), min(bz - 1, z1))
        }
        for i in large..<sorted.count {
            guard let (x0, x1, z0, z1) = range(sorted[i]) else { continue }
            for z in z0...z1 { for x in x0...x1 { starts[z * bx + x + 1] += 1 } }
        }
        for b in 0..<(bx * bz) { starts[b + 1] += starts[b] }
        var items = [UInt32](repeating: 0, count: Int(starts[bx * bz]))
        var cursor = Array(starts[0..<(bx * bz)])
        for i in large..<sorted.count {
            guard let (x0, x1, z0, z1) = range(sorted[i]) else { continue }
            for z in z0...z1 {
                for x in x0...x1 {
                    let b = z * bx + x
                    items[Int(cursor[b])] = UInt32(i)
                    cursor[b] += 1
                }
            }
        }
        craters = sorted
        largeCount = large
        self.minX = minX; self.minZ = minZ; self.maxX = maxX; self.maxZ = maxZ
        invBucketSize = inv
        bucketsX = bx; bucketsZ = bz
        bucketStarts = starts
        bucketItems = items
    }

    public func sample(_ worldX: Double, _ worldZ: Double) -> Double {
        var total = 0.0
        if worldX < minX || worldX > maxX || worldZ < minZ || worldZ > maxZ {
            for c in craters { total += craterHeight(c, worldX - c.centerX, worldZ - c.centerZ) }
            return total
        }
        for i in 0..<largeCount {
            let c = craters[i]
            total += craterHeight(c, worldX - c.centerX, worldZ - c.centerZ)
        }
        let bx = min(bucketsX - 1, Int(floor((worldX - minX) * invBucketSize)))
        let bz = min(bucketsZ - 1, Int(floor((worldZ - minZ) * invBucketSize)))
        let bucket = bz * bucketsX + bx
        let end = Int(bucketStarts[bucket + 1])
        var k = Int(bucketStarts[bucket])
        while k < end {
            let c = craters[Int(bucketItems[k])]
            total += craterHeight(c, worldX - c.centerX, worldZ - c.centerZ)
            k += 1
        }
        return total
    }
}

let lodFadeStart = 1.25
let lodFadeEnd = 2.5

func craterLodWeight(_ radius: Double, _ vertexSpacing: Double) -> Double {
    if !(vertexSpacing > 0) { return 1 }
    return smoothstep01((radius / vertexSpacing - lodFadeStart) / (lodFadeEnd - lodFadeStart))
}

/// rasterizeCraters: adds every crater (LOD-weighted) into a height grid.
func rasterizeCraters(heights: inout [Double], xs: [Double], zs: [Double], craters: [Crater],
                      vertexSpacing: Double) {
    let columns = xs.count, rows = zs.count
    if columns < 2 || rows < 2 { return }
    let x0 = xs[0], z0 = zs[0]
    let invStepX = Double(columns - 1) / (xs[columns - 1] - x0)
    let invStepZ = Double(rows - 1) / (zs[rows - 1] - z0)
    heights.withUnsafeMutableBufferPointer { h in
        for crater in craters {
            let weight = craterLodWeight(crater.radius, vertexSpacing)
            if weight == 0 { continue }
            let cx = crater.centerX, cz = crater.centerZ, ir = crater.influenceRadius, isq = crater.influenceSq
            let rowStart = max(0, Int(floor((cz - ir - z0) * invStepZ)) - 1)
            let rowEnd = min(rows - 1, Int(ceil((cz + ir - z0) * invStepZ)) + 1)
            if rowStart > rowEnd { continue }
            for row in rowStart...rowEnd {
                let dz = zs[row] - cz
                let spanSq = isq - dz * dz
                if spanSq <= 0 { continue }
                let span = spanSq.squareRoot()
                let colStart = max(0, Int(floor((cx - span - x0) * invStepX)) - 1)
                let colEnd = min(columns - 1, Int(ceil((cx + span - x0) * invStepX)) + 1)
                if colStart > colEnd { continue }
                let off = row * columns
                for col in colStart...colEnd {
                    h[off + col] += weight * craterHeight(crater, xs[col] - cx, dz)
                }
            }
        }
    }
}
