// Swift port of 2D simplex noise from the `simplex-noise` npm package (v4),
// including its permutation-table construction from a random source, so a
// given Alea seed yields identical noise.

import Foundation

private let F2 = 0.5 * (3.0.squareRoot() - 1.0)
private let G2 = (3.0 - 3.0.squareRoot()) / 6.0

private let grad2: [Double] = [
    1, 1, -1, 1, 1, -1, -1, -1,
    1, 0, -1, 0, 1, 0, -1, 0,
    0, 1, 0, -1, 0, 1, 0, -1,
]

/// `buildPermutationTable(random)` from simplex-noise.
func buildPermutationTable(_ random: () -> Double) -> [UInt8] {
    let tableSize = 512
    var p = [UInt8](repeating: 0, count: tableSize)
    for i in 0..<(tableSize / 2) { p[i] = UInt8(i) }
    for i in 0..<(tableSize / 2 - 1) {
        // ~~(random() * (256 - i)): truncation toward zero of a non-negative value
        let r = i + Int(random() * Double(256 - i))
        p.swapAt(i, r)
    }
    for i in 256..<tableSize { p[i] = p[i - 256] }
    return p
}

/// 2D simplex noise function with its own permutation table.
public final class SimplexNoise2D {
    private let perm: [Int32]
    private let gradX: [Double]
    private let gradY: [Double]

    public init(random: () -> Double) {
        let p = buildPermutationTable(random)
        perm = p.map { Int32($0) }
        gradX = p.map { grad2[Int($0 % 12) * 2] }
        gradY = p.map { grad2[Int($0 % 12) * 2 + 1] }
    }

    /// Convenience: seeds the permutation table from an Alea generator.
    public convenience init(alea: Alea) {
        var rng = alea
        self.init(random: { rng.next() })
    }

    @inline(__always)
    public func callAsFunction(_ x: Double, _ y: Double) -> Double {
        noise(x, y)
    }

    public func noise(_ x: Double, _ y: Double) -> Double {
        var n0 = 0.0, n1 = 0.0, n2 = 0.0
        let s = (x + y) * F2
        let i = Int(floor(x + s))
        let j = Int(floor(y + s))
        let t = Double(i + j) * G2
        let x0 = x - (Double(i) - t)
        let y0 = y - (Double(j) - t)
        let i1: Int, j1: Int
        if x0 > y0 { i1 = 1; j1 = 0 } else { i1 = 0; j1 = 1 }
        let x1 = x0 - Double(i1) + G2
        let y1 = y0 - Double(j1) + G2
        let x2 = x0 - 1.0 + 2.0 * G2
        let y2 = y0 - 1.0 + 2.0 * G2
        let ii = i & 255
        let jj = j & 255
        return perm.withUnsafeBufferPointer { perm in
            gradX.withUnsafeBufferPointer { gx in
                gradY.withUnsafeBufferPointer { gy in
                    var t0 = 0.5 - x0 * x0 - y0 * y0
                    if t0 >= 0 {
                        let gi0 = ii + Int(perm[jj])
                        t0 *= t0
                        n0 = t0 * t0 * (gx[gi0] * x0 + gy[gi0] * y0)
                    }
                    var t1 = 0.5 - x1 * x1 - y1 * y1
                    if t1 >= 0 {
                        let gi1 = ii + i1 + Int(perm[jj + j1])
                        t1 *= t1
                        n1 = t1 * t1 * (gx[gi1] * x1 + gy[gi1] * y1)
                    }
                    var t2 = 0.5 - x2 * x2 - y2 * y2
                    if t2 >= 0 {
                        let gi2 = ii + 1 + Int(perm[jj + 1])
                        t2 *= t2
                        n2 = t2 * t2 * (gx[gi2] * x2 + gy[gi2] * y2)
                    }
                    return 70.0 * (n0 + n1 + n2)
                }
            }
        }
    }
}
