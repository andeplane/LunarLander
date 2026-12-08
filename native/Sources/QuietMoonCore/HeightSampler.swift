// Port of src/terrain/heightSampler.ts: exact terrain height and slope at any
// world position (the same arithmetic the chunk meshes use).

import Foundation

public final class TerrainHeightSampler: @unchecked Sendable {
    private struct ChunkCache {
        let evaluator: TerrainEvaluator
        let craters: CraterIndex
        let originX, originZ: Double
    }

    public let config: TerrainConfig
    private let strength: Double
    private var cache: [Int64: ChunkCache] = [:]
    private var lastKey: Int64 = .min
    private var last: ChunkCache?
    private let lock = NSLock()

    public init(config: TerrainConfig = .default) {
        self.config = config
        strength = config.displacementStrength
    }

    private func chunk(at worldX: Double, _ worldZ: Double) -> ChunkCache {
        let gx = Int(jsRound(worldX / config.chunkWidth))
        let gz = Int(jsRound(worldZ / config.chunkDepth))
        let key = Int64(gx) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: gz)))
        if key == lastKey, let last { return last }
        if let hit = cache[key] {
            lastKey = key; last = hit
            return hit
        }
        let posX = Double(gx) * config.chunkWidth
        let posZ = Double(gz) * config.chunkDepth
        let entry = ChunkCache(
            evaluator: TerrainEvaluator(config: config, posX: posX, posZ: posZ),
            craters: CraterIndex(
                craters: generateCratersForRegion(gridX: gx, gridZ: gz, chunkWidth: config.chunkWidth,
                                                  chunkDepth: config.chunkDepth, params: config.crater),
                minX: posX - config.chunkWidth / 2, minZ: posZ - config.chunkDepth / 2,
                maxX: posX + config.chunkWidth / 2, maxZ: posZ + config.chunkDepth / 2),
            originX: posX, originZ: posZ)
        if cache.count > 64 { cache.removeAll(keepingCapacity: true) }
        cache[key] = entry
        lastKey = key; last = entry
        return entry
    }

    /// Terrain height (m) at a world position.
    public func height(_ worldX: Double, _ worldZ: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        let c = chunk(at: worldX, worldZ)
        return c.evaluator(worldX - c.originX, worldZ - c.originZ) * strength + c.craters.sample(worldX, worldZ)
    }

    /// Slope (degrees) from central differences over `baseline` metres.
    public func slope(_ worldX: Double, _ worldZ: Double, baseline: Double = 1.5) -> Double {
        let half = baseline / 2
        let gx = (height(worldX + half, worldZ) - height(worldX - half, worldZ)) / baseline
        let gz = (height(worldX, worldZ + half) - height(worldX, worldZ - half)) / baseline
        return atan((gx * gx + gz * gz).squareRoot()) * 180 / .pi
    }

    /// Unit surface normal from central differences.
    public func normal(_ worldX: Double, _ worldZ: Double, baseline: Double = 0.5) -> SIMD3<Double> {
        let half = baseline / 2
        let gx = (height(worldX + half, worldZ) - height(worldX - half, worldZ)) / baseline
        let gz = (height(worldX, worldZ + half) - height(worldX, worldZ - half)) / baseline
        let n = SIMD3<Double>(-gx, 1, -gz)
        return n / (n * n).sum().squareRoot()
    }
}
