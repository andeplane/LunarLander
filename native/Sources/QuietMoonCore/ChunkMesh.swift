// Port of src/terrain/chunkMesh.ts + chunkSkirt.ts + the index build in
// ChunkWorker.ts: one terrain chunk as positions, normals and indices.

import Foundation

public struct ChunkMeshData: Sendable {
    public var gridX: Int
    public var gridZ: Int
    public var resolution: Int
    /// Chunk-local xyz (relative to the chunk center), interleaved.
    public var positions: [Float]
    public var normals: [Float]
    public var indices: [UInt32]
    public var minHeight: Float
    public var maxHeight: Float
}

public func chunkSkirtDepth(vertexSpacing: Double) -> Double { 1.5 * vertexSpacing + 1 }

func skirtRingVertex(_ k: Int, _ resolution: Int) -> Int {
    let side = resolution + 1
    if k < resolution { return k }
    if k < 2 * resolution { return (k - resolution) * side + resolution }
    if k < 3 * resolution { return resolution * side + (3 * resolution - k) }
    return (4 * resolution - k) * side
}

private func skirtedAxis(_ size: Double, _ segments: Int) -> [Float] {
    let step = size / Double(segments)
    return (0..<(segments + 3)).map { Float(Double($0 - 1) * step - size / 2) }
}

/// buildChunkMesh + indices. `craters` must cover the chunk plus one vertex spacing.
public func buildChunkMesh(config: TerrainConfig, gridX: Int, gridZ: Int, resolution: Int,
                           craters: [Crater], skirt: Bool = true) -> ChunkMeshData {
    let width = config.chunkWidth, depth = config.chunkDepth
    let posX = Double(gridX) * width, posZ = Double(gridZ) * depth
    let columns = resolution + 3, rows = resolution + 3
    let localX = skirtedAxis(width, resolution)
    let localZ = skirtedAxis(depth, resolution)
    let worldX = localX.map { Double($0) + posX }
    let worldZ = localZ.map { Double($0) + posZ }
    let vertexSpacing = max(width, depth) / Double(resolution)

    var craterHeights = [Double](repeating: 0, count: columns * rows)
    rasterizeCraters(heights: &craterHeights, xs: worldX, zs: worldZ, craters: craters, vertexSpacing: vertexSpacing)

    let evaluate = TerrainEvaluator(config: config, posX: posX, posZ: posZ)
    let strength = config.displacementStrength
    var heights = [Float](repeating: 0, count: columns * rows)
    for j in 0..<rows {
        let z = Double(localZ[j])
        let off = j * columns
        for i in 0..<columns {
            heights[off + i] = Float(evaluate(Double(localX[i]), z) * strength + craterHeights[off + i])
        }
    }

    var acc = [Float](repeating: 0, count: columns * rows * 3)
    heights.withUnsafeBufferPointer { h in
        acc.withUnsafeMutableBufferPointer { a in
            for j in 0..<(rows - 1) {
                let dz = localZ[j + 1] - localZ[j]
                for i in 0..<(columns - 1) {
                    let dx = localX[i + 1] - localX[i]
                    let ia = j * columns + i, ib = ia + columns, ic = ib + 1, id = ia + 1
                    let ha = h[ia], hb = h[ib], hc = h[ic], hd = h[id]
                    let ny = dx * dz
                    let n1x = dz * (ha - hd), n1z = dx * (ha - hb)
                    let n2x = dz * (hb - hc), n2z = dx * (hd - hc)
                    a[ia * 3] += n1x; a[ia * 3 + 1] += ny; a[ia * 3 + 2] += n1z
                    a[ib * 3] += n1x + n2x; a[ib * 3 + 1] += ny + ny; a[ib * 3 + 2] += n1z + n2z
                    a[ic * 3] += n2x; a[ic * 3 + 1] += ny; a[ic * 3 + 2] += n2z
                    a[id * 3] += n1x + n2x; a[id * 3 + 1] += ny + ny; a[id * 3 + 2] += n1z + n2z
                }
            }
        }
    }

    let side = resolution + 1
    let ring = 4 * resolution
    let vertexCount = side * side + (skirt ? ring : 0)
    var positions = [Float](repeating: 0, count: vertexCount * 3)
    var normals = [Float](repeating: 0, count: vertexCount * 3)
    var low = Float.infinity, high = -Float.infinity
    var out = 0
    for j in 1...side {
        let z = localZ[j]
        for i in 1...side {
            let src = j * columns + i
            let y = heights[src]
            positions[out] = localX[i]; positions[out + 1] = y; positions[out + 2] = z
            low = min(low, y); high = max(high, y)
            let nx = acc[src * 3], ny = acc[src * 3 + 1], nz = acc[src * 3 + 2]
            var len = (nx * nx + ny * ny + nz * nz).squareRoot()
            if len == 0 { len = 1 }
            normals[out] = nx / len; normals[out + 1] = ny / len; normals[out + 2] = nz / len
            out += 3
        }
    }
    if skirt {
        let skirtDepth = Float(chunkSkirtDepth(vertexSpacing: vertexSpacing))
        for k in 0..<ring {
            let s = skirtRingVertex(k, resolution) * 3
            positions[out] = positions[s]; positions[out + 1] = positions[s + 1] - skirtDepth; positions[out + 2] = positions[s + 2]
            normals[out] = normals[s]; normals[out + 1] = normals[s + 1]; normals[out + 2] = normals[s + 2]
            out += 3
        }
    }

    var indices = [UInt32]()
    indices.reserveCapacity(resolution * resolution * 6 + (skirt ? ring * 6 : 0))
    for z in 0..<resolution {
        for x in 0..<resolution {
            let a = UInt32(z * side + x), b = UInt32(z * side + x + 1)
            let c = UInt32((z + 1) * side + x), d = UInt32((z + 1) * side + x + 1)
            indices.append(contentsOf: [a, c, b, b, c, d])
        }
    }
    if skirt {
        let base = side * side
        for k in 0..<ring {
            let next = (k + 1) % ring
            let top0 = UInt32(skirtRingVertex(k, resolution)), top1 = UInt32(skirtRingVertex(next, resolution))
            let b0 = UInt32(base + k), b1 = UInt32(base + next)
            indices.append(contentsOf: [top0, top1, b0, top1, b1, b0])
        }
    }
    return ChunkMeshData(gridX: gridX, gridZ: gridZ, resolution: resolution, positions: positions,
                         normals: normals, indices: indices, minHeight: low, maxHeight: high)
}

/// Generates the chunk exactly as the web ChunkWorker does (craters with a
/// one-vertex + rock-probe margin, hanging skirt).
public func generateChunk(config: TerrainConfig, gridX: Int, gridZ: Int, resolution: Int) -> ChunkMeshData {
    let margin = max(config.chunkWidth, config.chunkDepth) / Double(max(resolution, 1)) + 4
    let craters = generateCratersForRegion(gridX: gridX, gridZ: gridZ, chunkWidth: config.chunkWidth,
                                           chunkDepth: config.chunkDepth, params: config.crater, margin: margin)
    return buildChunkMesh(config: config, gridX: gridX, gridZ: gridZ, resolution: resolution, craters: craters)
}
