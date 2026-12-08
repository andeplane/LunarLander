// Port of the screen-space LOD selection in src/terrain/LodUtils.ts.

import Foundation

public let defaultLodLevels: [Int] = [1024, 512, 256, 128, 64, 32, 16, 8, 4]

public enum LodDetailLevel: Double { case maximum = 1, high = 2, balanced = 4, performance = 8 }

private let defaultTerrainTilt = Double.pi / 12

public func triangleEdgeLength(resolution: Int, chunkWidth: Double) -> Double {
    resolution <= 1 ? chunkWidth : chunkWidth / Double(resolution - 1)
}

public func projectToScreenSpace(worldSize: Double, distance: Double, fovRadians: Double, screenHeight: Double,
                                 tilt: Double = defaultTerrainTilt) -> Double {
    if distance <= 0 { return screenHeight }
    return (worldSize * screenHeight * cos(tilt)) / (2 * distance * tan(fovRadians / 2))
}

public func lodLevelForScreenSize(distance: Double, lodLevels: [Int] = defaultLodLevels, chunkWidth: Double,
                                  fovRadians: Double, screenHeight: Double, targetPixels: Double) -> Int {
    if lodLevels.isEmpty { return 0 }
    for (i, res) in lodLevels.enumerated() {
        let edge = triangleEdgeLength(resolution: res, chunkWidth: chunkWidth)
        if projectToScreenSpace(worldSize: edge, distance: distance, fovRadians: fovRadians,
                                screenHeight: screenHeight) >= targetPixels {
            return i
        }
    }
    return lodLevels.count - 1
}

/// 3D distance from a point to the nearest point of a chunk's rectangle at `terrainY`.
public func distanceToChunk(_ p: SIMD3<Double>, gridX: Int, gridZ: Int, chunkWidth: Double, chunkDepth: Double,
                            terrainY: Double = 0) -> Double {
    let cx = Double(gridX) * chunkWidth, cz = Double(gridZ) * chunkDepth
    let nx = max(cx - chunkWidth / 2, min(cx + chunkWidth / 2, p.x))
    let nz = max(cz - chunkDepth / 2, min(cz + chunkDepth / 2, p.z))
    let d = SIMD3<Double>(p.x - nx, p.y - terrainY, p.z - nz)
    return (d * d).sum().squareRoot()
}
