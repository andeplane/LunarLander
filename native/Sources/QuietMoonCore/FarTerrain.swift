// Port of src/terrain/FarTerrain.ts: one coarse mesh that carries the surface
// from the edge of the chunk grid out to the horizon (and, from high up, to
// the visible limb of the Moon). Heights come from the same relief field as
// the chunks plus the craters large enough for the grid spacing.

import Foundation

public struct FarTerrainConfig: Sendable {
    /// Grid spacing in metres; a multiple of reliefLatticeSpacing.
    public var spacing: Double = 50  // web: 100; finer relief and craters toward the horizon
    /// Distance from the grid centre to its edge in metres.
    public var halfExtent: Double = 24_000  // web: 16_800; the Mac can afford a wider horizon
    /// The grid is recentred once the camera is this far (x0.75) from its centre.
    public var recenterStep: Double = 1600
    public init() {}
    public static let `default` = FarTerrainConfig()
}

/// Depth of the wall hung from the rim of the chunk hole, in grid spacings.
public let farSkirtDepthFactor = 1.5

/// A generated far grid: `size` x `size` vertices, row-major (row = Z).
/// Positions are relative to (centerX, centerZ); the second half of the
/// vertex arrays is the surface lowered by farSkirtDepthFactor spacings.
public struct FarTerrainGrid: Sendable {
    public let centerX: Double
    public let centerZ: Double
    public let originX: Double
    public let originZ: Double
    public let spacing: Double
    public let size: Int
    public let positions: [Float]
    public let normals: [Float]
    public let minHeight: Float
    public let maxHeight: Float
}

/// The chunks the streamer keeps loaded: a square of `radius` chunks around
/// (centerX, centerZ) in chunk grid units.
public struct ChunkCoverage: Equatable, Sendable {
    public var centerX: Int
    public var centerZ: Int
    public var radius: Int
    public init(centerX: Int, centerZ: Int, radius: Int) {
        self.centerX = centerX; self.centerZ = centerZ; self.radius = radius
    }
    public func covers(_ gridX: Int, _ gridZ: Int) -> Bool {
        abs(gridX - centerX) <= radius && abs(gridZ - centerZ) <= radius
    }
}

/// Large craters (radius >= minRadius) whose influence reaches the bounds
/// (generateLargeCratersInBounds).
func generateLargeCratersInBounds(minX: Double, maxX: Double, minZ: Double, maxZ: Double,
                                  chunkWidth: Double, chunkDepth: Double, params: CraterParams,
                                  minRadius: Double) -> [Crater] {
    var result: [Crater] = []
    if !(params.density > 0) { return result }
    let paramsKey = "\(params.hashValue):\(chunkWidth):\(chunkDepth)"
    for (bandName, bandMin, bandMax) in sizeBands(chunkWidth, chunkDepth, params).dropFirst() {
        if !(bandMax > bandMin) || bandMax <= minRadius { continue }
        let reach = bandMax * maxInfluenceFactor(params)
        let gx0 = Int(jsRound((minX - reach) / chunkWidth)), gx1 = Int(jsRound((maxX + reach) / chunkWidth))
        let gz0 = Int(jsRound((minZ - reach) / chunkDepth)), gz1 = Int(jsRound((maxZ + reach) / chunkDepth))
        for gx in gx0...gx1 {
            for gz in gz0...gz1 {
                let band = CraterCellCache.shared.band(key: "\(paramsKey)|\(bandName)|\(gx),\(gz)") {
                    generateBand(gridX: gx, gridZ: gz, chunkWidth: chunkWidth, chunkDepth: chunkDepth,
                                 params: params, bandName: bandName, bandMin: bandMin, bandMax: bandMax)
                }
                for c in band where c.radius >= minRadius {
                    let r = c.influenceRadius
                    if c.centerX + r >= minX && c.centerX - r <= maxX && c.centerZ + r >= minZ && c.centerZ - r <= maxZ {
                        result.append(c)
                    }
                }
            }
        }
    }
    result.sort(by: compareCraters)
    return result
}

/// Generate a far grid centred on (centerX, centerZ). Runs for tens of
/// milliseconds: call it off the main thread.
public func generateFarTerrainGrid(config terrain: TerrainConfig, centerX: Double, centerZ: Double,
                                   far: FarTerrainConfig = .default) -> FarTerrainGrid {
    let spacing = far.spacing
    let size = Int(jsRound(2 * far.halfExtent / spacing)) + 1
    let originX = centerX - far.halfExtent, originZ = centerZ - far.halfExtent
    let xs = (0..<size).map { originX + Double($0) * spacing }
    let zs = (0..<size).map { originZ + Double($0) * spacing }

    let fbm = FbmNoise(octaves: terrain.octaves, seed: terrain.seed, gain: terrain.gain,
                       frequency: terrain.frequency, amplitude: terrain.amplitude, lacunarity: terrain.lacunarity)
    let relief = ReliefSource(config: terrain)
    let strength = terrain.displacementStrength
    var heights = [Double](repeating: 0, count: size * size)

    // Rows in parallel slices: noise is the bulk of the cost
    let sliceRows = 32
    let slices = (size + sliceRows - 1) / sliceRows
    heights.withUnsafeMutableBufferPointer { h in
        let base = h.baseAddress!
        DispatchQueue.concurrentPerform(iterations: slices) { slice in
            let r0 = slice * sliceRows, r1 = min(size, r0 + sliceRows)
            for row in r0..<r1 {
                let z = zs[row]
                for col in 0..<size {
                    let x = xs[col]
                    var v = fbm(x, z) + terrain.altitude
                    if !relief.isFlat { v += relief(x, z) }
                    base[row * size + col] = v * strength
                }
            }
        }
    }

    let craters = generateLargeCratersInBounds(minX: xs[0], maxX: xs[size - 1], minZ: zs[0], maxZ: zs[size - 1],
                                               chunkWidth: terrain.chunkWidth, chunkDepth: terrain.chunkDepth,
                                               params: terrain.crater, minRadius: lodFadeStart * spacing)
    rasterizeCraters(heights: &heights, xs: xs, zs: zs, craters: craters, vertexSpacing: spacing)

    var positions = [Float](repeating: 0, count: size * size * 6)
    var normals = [Float](repeating: 0, count: size * size * 6)
    let skirtOffset = size * size * 3
    let skirtDepth = farSkirtDepthFactor * spacing
    var minH = Float.greatestFiniteMagnitude, maxH = -Float.greatestFiniteMagnitude
    for row in 0..<size {
        let up = max(row - 1, 0), down = min(row + 1, size - 1)
        for col in 0..<size {
            let left = max(col - 1, 0), right = min(col + 1, size - 1)
            let i = row * size + col
            let sx = (heights[row * size + right] - heights[row * size + left]) / (Double(right - left) * spacing)
            let sz = (heights[down * size + col] - heights[up * size + col]) / (Double(down - up) * spacing)
            let inv = 1 / (sx * sx + sz * sz + 1).squareRoot()
            let px = Float(xs[col] - centerX), pz = Float(zs[row] - centerZ), py = Float(heights[i])
            minH = min(minH, py); maxH = max(maxH, py)
            positions[i * 3] = px; positions[i * 3 + 1] = py; positions[i * 3 + 2] = pz
            normals[i * 3] = Float(-sx * inv); normals[i * 3 + 1] = Float(inv); normals[i * 3 + 2] = Float(-sz * inv)
            let s = skirtOffset + i * 3
            positions[s] = px; positions[s + 1] = py - Float(skirtDepth); positions[s + 2] = pz
            normals[s] = normals[i * 3]; normals[s + 1] = normals[i * 3 + 1]; normals[s + 2] = normals[i * 3 + 2]
        }
    }
    return FarTerrainGrid(centerX: centerX, centerZ: centerZ, originX: originX, originZ: originZ, spacing: spacing,
                          size: size, positions: positions, normals: normals,
                          minHeight: minH - Float(skirtDepth), maxHeight: maxH)
}

/// Number of indices a far grid's index buffer must hold.
public func farTerrainIndexCapacity(size: Int) -> Int {
    ((size - 1) * (size - 1) + 8 * (size - 1)) * 6
}

/// Triangles of every grid cell not under the chunk coverage, plus a wall
/// hanging from the rim of the hole (writeFarTerrainIndices).
public func farTerrainIndices(grid: FarTerrainGrid, chunkWidth: Double, chunkDepth: Double,
                              coverage: ChunkCoverage) -> [UInt32] {
    let size = grid.size, cells = size - 1
    var covered = [Bool](repeating: false, count: cells * cells)
    var indices: [UInt32] = []
    indices.reserveCapacity(cells * cells * 6)
    for row in 0..<cells {
        let gz = Int(jsRound((grid.originZ + (Double(row) + 0.5) * grid.spacing) / chunkDepth))
        for col in 0..<cells {
            let gx = Int(jsRound((grid.originX + (Double(col) + 0.5) * grid.spacing) / chunkWidth))
            if coverage.covers(gx, gz) { covered[row * cells + col] = true; continue }
            let v00 = UInt32(row * size + col), v01 = v00 + UInt32(size)
            indices += [v00, v01, v00 + 1, v00 + 1, v01, v01 + 1]
        }
    }
    let lowered = UInt32(size * size)
    func wall(_ a: UInt32, _ b: UInt32) { indices += [a, b, a + lowered, b, b + lowered, a + lowered] }
    for row in 0..<cells {
        for col in 0..<cells {
            let cell = row * cells + col
            if covered[cell] { continue }
            let v00 = UInt32(row * size + col), v01 = v00 + UInt32(size)
            if row > 0 && covered[cell - cells] { wall(v00, v00 + 1) }
            if row < cells - 1 && covered[cell + cells] { wall(v01 + 1, v01) }
            if col > 0 && covered[cell - 1] { wall(v01, v00) }
            if col < cells - 1 && covered[cell + 1] { wall(v00 + 1, v01 + 1) }
        }
    }
    return indices
}
