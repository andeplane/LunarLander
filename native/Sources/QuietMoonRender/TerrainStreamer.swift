// Chunk streaming (simplified port of src/terrain/ChunkManager.ts): picks a
// screen-space LOD per chunk around the camera, generates meshes on
// background threads and uploads them into shared-memory Metal buffers.
// Skirts hide cracks between neighbours at different LODs (edge stitching
// comes with milestone 2).

import Foundation
import Metal
import QuietMoonCore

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

    init(key: GridKey, lod: Int, positions: MTLBuffer, normals: MTLBuffer, indexBuffer: MTLBuffer,
         indexCount: Int, minHeight: Float, maxHeight: Float) {
        self.key = key; self.lod = lod; self.positions = positions; self.normals = normals
        self.indexBuffer = indexBuffer; self.indexCount = indexCount
        self.minHeight = minHeight; self.maxHeight = maxHeight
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
    private var finished: [(GridKey, Int, ChunkMeshData)] = []
    public private(set) var chunks: [GridKey: TerrainChunk] = [:]
    private var desired: [GridKey: Int] = [:]
    public private(set) var pendingCount = 0
    /// Increments whenever a chunk mesh is added or replaced (shadow maps re-render on change).
    public private(set) var revision = 0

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
        for (key, lod, mesh) in done {
            inFlight.remove(key)
            guard let wanted = desired[key] else { continue }
            // Take the mesh if the chunk has none yet, or if it is the LOD wanted now
            if chunks[key] == nil || lod == wanted {
                chunks[key] = upload(key: key, lod: lod, mesh: mesh)
                revision += 1
            }
        }

        // 2. Desired LOD for each chunk in range
        let cw = config.chunkWidth, cd = config.chunkDepth
        let cx = Int(jsRound(camera.position.x / cw)), cz = Int(jsRound(camera.position.z / cd))
        let r = config.renderDistance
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
            queue.async { [weak self] in
                let mesh = generateChunk(config: config, gridX: key.x, gridZ: key.z, resolution: resolution)
                guard let self else { return }
                self.lock.lock()
                self.finished.append((key, lod, mesh))
                self.lock.unlock()
            }
        }
    }

    private var indexCache: [Int: (MTLBuffer, Int)] = [:]

    private func upload(key: GridKey, lod: Int, mesh: ChunkMeshData) -> TerrainChunk {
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
                            indexCount: index.1, minHeight: mesh.minHeight, maxHeight: mesh.maxHeight)
    }
}
