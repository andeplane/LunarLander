// The ground as it is drawn: height and slope of the displayed terrain triangle
// (ChunkManager.sampleVisibleGround). Things that must sit exactly on the mesh,
// like pebbles and tyre tracks, use this instead of the exact height field.

import Foundation
import QuietMoonCore

extension TerrainStreamer {
    /// Nil where no chunk is loaded.
    func visibleGround(_ x: Double, _ z: Double) -> (height: Double, slopeX: Double, slopeZ: Double)? {
        let cw = config.chunkWidth, cd = config.chunkDepth
        let gridX = Int(jsRound(x / cw)), gridZ = Int(jsRound(z / cd))
        guard let chunk = chunks[GridKey(x: gridX, z: gridZ)] else { return nil }
        let res = lodLevels[chunk.lod]
        let u = max(0, min(Double(res), (x / cw - Double(gridX) + 0.5) * Double(res)))
        let v = max(0, min(Double(res), (z / cd - Double(gridZ) + 0.5) * Double(res)))
        let ix = min(res - 1, Int(floor(u))), iz = min(res - 1, Int(floor(v)))
        let fx = u - Double(ix), fz = v - Double(iz)
        let a = iz * (res + 1) + ix
        let p = chunk.positions.contents().assumingMemoryBound(to: Float.self)
        func y(_ i: Int) -> Double { Double(p[i * 3 + 1]) }
        let right = y(a + 1), below = y(a + res + 1)
        let riseX: Double, riseZ: Double, height: Double
        if fx + fz <= 1 {
            let corner = y(a)
            riseX = right - corner; riseZ = below - corner
            height = corner + fx * riseX + fz * riseZ
        } else {
            let corner = y(a + res + 2)
            riseX = corner - below; riseZ = corner - right
            height = corner - (1 - fx) * riseX - (1 - fz) * riseZ
        }
        // Slope of the ground plane: -n.x / n.y with n = (-riseX·res/w, 1, -riseZ·res/d)
        return (height, riseX * Double(res) / cw, riseZ * Double(res) / cd)
    }
}
