// Chunk streaming (simplified port of src/terrain/ChunkManager.ts): picks a
// screen-space LOD per chunk around the camera, generates meshes on
// background threads and uploads them into shared-memory Metal buffers.
// Skirts hide cracks between neighbours at different LODs (edge stitching
// comes with milestone 2).

import Foundation
import Metal
import QuietMoonCore
import simd

public struct GridKey: Hashable, Sendable {
    public let x: Int
    public let z: Int
}

public final class TerrainChunk {
    public let key: GridKey
    public let lod: Int
    public let positions: MTLBuffer
    public let normals: MTLBuffer
    public let indexBuffer: MTLBuffer
    public let indexCount: Int
    public let minHeight: Float
    public let maxHeight: Float
    /// Rock instances (RockInstanceGPU), grouped by prototype.
    let rocks: MTLBuffer?
    public let rockGroups: [RockGroup]
    public let rockCount: Int

    init(key: GridKey, lod: Int, positions: MTLBuffer, normals: MTLBuffer, indexBuffer: MTLBuffer,
         indexCount: Int, minHeight: Float, maxHeight: Float, rocks: MTLBuffer?, rockGroups: [RockGroup]) {
        self.key = key; self.lod = lod; self.positions = positions; self.normals = normals
        self.indexBuffer = indexBuffer; self.indexCount = indexCount
        self.minHeight = minHeight; self.maxHeight = maxHeight
        self.rocks = rocks; self.rockGroups = rockGroups
        rockCount = rockGroups.reduce(0) { $0 + $1.count }
    }
}

/// The uploaded far-terrain mesh (see FarTerrain.swift).
public final class FarTerrainMesh {
    public let centerX, centerZ: Double
    public let positions: MTLBuffer
    public let normals: MTLBuffer
    public var indexBuffer: MTLBuffer?
    public var indexCount = 0
    public let minHeight, maxHeight: Float
    let grid: FarTerrainGrid
    init(grid: FarTerrainGrid, device: MTLDevice) {
        self.grid = grid
        centerX = grid.centerX; centerZ = grid.centerZ
        positions = grid.positions.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
        normals = grid.normals.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
        minHeight = grid.minHeight; maxHeight = grid.maxHeight
    }
}

public final class TerrainStreamer {
    public let config: TerrainConfig
    public let lodLevels: [Int]
    public var targetPixels: Double = LodDetailLevel.balanced.rawValue
    private let device: MTLDevice
    private let queue = DispatchQueue(label: "terrain.gen", qos: .userInitiated, attributes: .concurrent)
    private let maxInFlight: Int
    private var inFlight: Set<GridKey> = []
    private let lock = NSLock()
    private var finished: [(GridKey, Int, ChunkMeshData, [RockInstance])] = []
    /// Places rocks on every generated chunk when set.
    public var rockPlacer: RockPlacer?
    public private(set) var chunks: [GridKey: TerrainChunk] = [:]
    private var desired: [GridKey: Int] = [:]
    public private(set) var pendingCount = 0
    /// Increments whenever a chunk mesh is added or replaced (shadow maps re-render on change).
    public private(set) var revision = 0

    // Far terrain beyond the chunk grid
    public var farConfig = FarTerrainConfig.default
    public private(set) var far: FarTerrainMesh?
    private var farTarget: (x: Double, z: Double)?
    /// The far mesh is being rebuilt, or has never been built (not part of pendingCount).
    public private(set) var farPending = false
    private var finishedFar: FarTerrainGrid?
    private var farCoverage: ChunkCoverage?

    public init(device: MTLDevice, config: TerrainConfig = .default, lodLevels: [Int] = defaultLodLevels) {
        self.device = device
        self.config = config
        self.lodLevels = lodLevels
        maxInFlight = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
    }

    /// True when the chunk under `point` has a mesh at its desired LOD.
    public func isReady(at x: Double, _ z: Double) -> Bool {
        let key = GridKey(x: Int(jsRound(x / config.chunkWidth)), z: Int(jsRound(z / config.chunkDepth)))
        guard let chunk = chunks[key] else { return false }
        return chunk.lod <= (desired[key] ?? chunk.lod)
    }

    public func update(camera: Camera, groundHeight: Double, screenHeight: Double) {
        // 1. Adopt finished meshes
        lock.lock()
        let done = finished
        finished.removeAll()
        lock.unlock()
        for (key, lod, mesh, rocks) in done {
            inFlight.remove(key)
            guard let wanted = desired[key] else { continue }
            // Take the mesh if the chunk has none yet, or if it is the LOD wanted now
            if chunks[key] == nil || lod == wanted {
                chunks[key] = upload(key: key, lod: lod, mesh: mesh, rocks: rocks)
                revision += 1
            }
        }

        // 2. Desired LOD for each chunk in range
        let cw = config.chunkWidth, cd = config.chunkDepth
        let cx = Int(jsRound(camera.position.x / cw)), cz = Int(jsRound(camera.position.z / cd))
        let r = config.renderDistance
        updateFar(camera: camera, coverage: ChunkCoverage(centerX: cx, centerZ: cz, radius: r))
        var newDesired: [GridKey: Int] = [:]
        var requests: [(GridKey, Int, Double)] = []
        for dz in -r...r {
            for dx in -r...r {
                let key = GridKey(x: cx + dx, z: cz + dz)
                let distance = distanceToChunk(camera.position, gridX: key.x, gridZ: key.z, chunkWidth: cw,
                                               chunkDepth: cd, terrainY: groundHeight)
                let lod = lodLevelForScreenSize(distance: distance, lodLevels: lodLevels, chunkWidth: cw,
                                                fovRadians: camera.fovYRadians, screenHeight: screenHeight,
                                                targetPixels: targetPixels)
                newDesired[key] = lod
                if chunks[key]?.lod != lod { requests.append((key, lod, distance)) }
            }
        }
        desired = newDesired

        // 3. Evict chunks out of range
        for key in chunks.keys where newDesired[key] == nil { chunks.removeValue(forKey: key) }

        // 4. Launch generation, nearest first; missing chunks before refinements.
        requests.sort { a, b in
            let aMissing = chunks[a.0] == nil, bMissing = chunks[b.0] == nil
            if aMissing != bMissing { return aMissing }
            return a.2 < b.2
        }
        pendingCount = requests.count
        for (key, lod, _) in requests {
            if inFlight.count >= maxInFlight { break }
            if inFlight.contains(key) { continue }
            inFlight.insert(key)
            let config = self.config
            let resolution = lodLevels[lod]
            let placer = rockPlacer
            queue.async { [weak self] in
                let mesh = generateChunk(config: config, gridX: key.x, gridZ: key.z, resolution: resolution)
                var rocks: [RockInstance] = []
                if let placer {
                    // Rocks rest on the exact cratered height function (as in ChunkWorker.ts)
                    let sampler = TerrainHeightSampler(config: config)
                    let posX = Double(key.x) * config.chunkWidth, posZ = Double(key.z) * config.chunkDepth
                    rocks = placer.place(gridX: key.x, gridZ: key.z, width: config.chunkWidth, depth: config.chunkDepth,
                                         lod: lod) { x, z in sampler.height(posX + x, posZ + z) }
                }
                guard let self else { return }
                self.lock.lock()
                self.finished.append((key, lod, mesh, rocks))
                self.lock.unlock()
            }
        }
    }

    private func updateFar(camera: Camera, coverage: ChunkCoverage) {
        lock.lock()
        let done = finishedFar
        finishedFar = nil
        lock.unlock()
        if let done {
            far = FarTerrainMesh(grid: done, device: device)
            farCoverage = nil
            farPending = false
        }
        let step = farConfig.recenterStep
        let x = camera.position.x, z = camera.position.z
        let drifted = farTarget.map { abs(x - $0.x) >= step * 0.75 || abs(z - $0.z) >= step * 0.75 } ?? true
        if drifted && !farPending {
            let target = (x: jsRound(x / step) * step, z: jsRound(z / step) * step)
            farTarget = target
            farPending = true
            let config = self.config, farConfig = self.farConfig
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let grid = generateFarTerrainGrid(config: config, centerX: target.x, centerZ: target.z, far: farConfig)
                guard let self else { return }
                self.lock.lock()
                self.finishedFar = grid
                self.lock.unlock()
            }
        }
        if let far, farCoverage != coverage {
            farCoverage = coverage
            let indices = farTerrainIndices(grid: far.grid, chunkWidth: config.chunkWidth,
                                            chunkDepth: config.chunkDepth, coverage: coverage)
            far.indexCount = indices.count
            far.indexBuffer = indices.isEmpty ? nil : indices.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
            revision += 1
        }
    }

    private var indexCache: [Int: (MTLBuffer, Int)] = [:]

    private func upload(key: GridKey, lod: Int, mesh: ChunkMeshData, rocks: [RockInstance]) -> TerrainChunk {
        // Group rocks by (tier, shape), placement order kept within a group: one instanced draw each.
        var groups: [RockGroup] = []
        var instances: [RockInstanceGPU] = []
        if !rocks.isEmpty {
            instances.reserveCapacity(rocks.count)
            let sorted = rocks.enumerated().sorted {
                ($0.element.meshTier, $0.element.shape, $0.offset) < ($1.element.meshTier, $1.element.shape, $1.offset)
            }
            for (_, r) in sorted {
                if let last = groups.last, last.tier == r.meshTier, last.shape == r.shape {
                    groups[groups.count - 1] = RockGroup(tier: last.tier, shape: last.shape, start: last.start, count: last.count + 1)
                } else {
                    groups.append(RockGroup(tier: r.meshTier, shape: r.shape, start: instances.count, count: 1))
                }
                let m = r.matrix
                instances.append(RockInstanceGPU(
                    model: simd_float4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                                   SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15]))),
                    color: SIMD4(r.color, r.sink)))
            }
        }
        let rockBuffer = instances.isEmpty ? nil : instances.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        let pos = mesh.positions.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)!
        }
        let nrm = mesh.normals.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)!
        }
        // Index topology depends only on resolution: share one buffer per LOD.
        let index: (MTLBuffer, Int)
        if let cached = indexCache[mesh.resolution] {
            index = cached
        } else {
            let buf = mesh.indices.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)!
            }
            index = (buf, mesh.indices.count)
            indexCache[mesh.resolution] = index
        }
        return TerrainChunk(key: key, lod: lod, positions: pos, normals: nrm, indexBuffer: index.0,
                            indexCount: index.1, minHeight: mesh.minHeight, maxHeight: mesh.maxHeight,
                            rocks: rockBuffer, rockGroups: rockBuffer == nil ? [] : groups)
    }
}
