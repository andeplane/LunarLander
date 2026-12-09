// Where to put the rover down when only the ground height is known (the Vision
// Pro hosts, which have no boulder field): the flattest nearby patch under all
// four wheels, shared so every host parks the LRV the same way. The boulder-aware
// search the Mac rover uses (RoverParking.find/site) lives in RoverRocks.swift.

import simd

public extension RoverParking {
    /// Spawn height of the body origin above the highest wheel contact.
    static let spawnClearance = rideHeight

    /// The best spawn point near (x, z): low height spread under the wheels, with a small
    /// preference for staying close. The y is above the highest wheel contact.
    static func spot(nearX x: Double, z: Double, height: (Double, Double) -> Double) -> SIMD3<Double> {
        var best = SIMD3<Double>(x, height(x, z) + spawnClearance, z)
        var bestScore = Double.infinity
        for offset in offsets {
            let px = x + offset.x, pz = z + offset.y
            let heights = [height(px, pz)] + RoverConfig.wheels.map { height(px + $0.x, pz + $0.z) }
            guard let low = heights.min(), let high = heights.max() else { continue }
            let score = high - low + 0.025 * simd_length(offset)
            if score < bestScore {
                bestScore = score
                best = SIMD3(px, high + spawnClearance, pz)
            }
        }
        return best
    }
}
