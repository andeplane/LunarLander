// Where to put the rover down: the flattest nearby patch under all four
// wheels (RoverMode.findParking in the web game, without the boulder check),
// shared so every host parks the LRV the same way.

import simd

public enum RoverParking {
    /// Candidate offsets around the asked-for spot, nearest first.
    static let offsets: [(Double, Double)] = [(0, 0), (3, 0), (-3, 0), (0, 3), (0, -3), (4, 4), (-4, -4), (-4, 4), (4, -4),
                                              (12, 0), (-12, 0), (0, 12), (0, -12)]
    /// Spawn height of the body origin above the highest wheel contact.
    public static let spawnClearance = 0.67

    /// The best spawn point near (x, z): low height spread under the wheels, with a small
    /// preference for staying close. The y is above the highest wheel contact.
    public static func spot(nearX x: Double, z: Double, height: (Double, Double) -> Double) -> SIMD3<Double> {
        var best = SIMD3<Double>(x, height(x, z) + spawnClearance, z)
        var bestScore = Double.infinity
        for (ox, oz) in offsets {
            let px = x + ox, pz = z + oz
            let heights = [height(px, pz)] + RoverConfig.wheels.map { height(px + $0.x, pz + $0.z) }
            guard let low = heights.min(), let high = heights.max() else { continue }
            let score = high - low + 0.025 * (ox * ox + oz * oz).squareRoot()
            if score < bestScore {
                bestScore = score
                best = SIMD3(px, high + spawnClearance, pz)
            }
        }
        return best
    }
}
