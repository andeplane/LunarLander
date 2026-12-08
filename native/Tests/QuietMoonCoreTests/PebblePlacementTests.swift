import XCTest
@testable import QuietMoonCore

final class PebblePlacementTests: XCTestCase {
    /// The shader's moonPatchWeights (regolithTiling.ts / Shaders.swift): three patch vertices and their cubed weights.
    private func shaderWeights(_ u: Double, _ v: Double) -> [(x: Int, z: Int, w: Double)] {
        let sx = (u - 0.57735027 * v) * 3.464, sz = 1.15470054 * v * 3.464
        let bx = floor(sx), bz = floor(sz)
        let fx = sx - bx, fz = sz - bz, top = 1 - fx - fz
        let lower = top > 0
        var w = lower ? [top, fz, fx] : [-top, 1 - fz, 1 - fx]
        let base = (Int(bx), Int(bz))
        let v1 = lower ? base : (base.0 + 1, base.1 + 1)
        let v2 = lower ? (base.0, base.1 + 1) : (base.0 + 1, base.1)
        let v3 = lower ? (base.0 + 1, base.1) : (base.0, base.1 + 1)
        w = w.map { $0 * $0 * $0 }
        let sum = w.reduce(0, +)
        return [(v1.0, v1.1, w[0] / sum), (v2.0, v2.1, w[1] / sum), (v3.0, v3.1, w[2] / sum)]
    }

    /// Stones are kept, sized and raised by the weight their texture copy has on screen,
    /// so the CPU weight must match the shader's in both triangles of every cell.
    func testPatchWeightMatchesShader() {
        var state: UInt64 = 0x9e37_79b9_7f4a_7c15
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        var upper = 0
        for _ in 0..<5000 {
            let u = next() * 40 - 20, v = next() * 40 - 20
            for p in shaderWeights(u, v) {
                XCTAssertEqual(patchWeight(u, v, p.x, p.z), p.w, accuracy: 1e-9, "u \(u) v \(v) patch \(p.x),\(p.z)")
            }
            let sx = (u - 0.57735027 * v) * 3.464, sz = 1.15470054 * v * 3.464
            if sx - floor(sx) + sz - floor(sz) > 1 { upper += 1 }
        }
        XCTAssertGreaterThan(upper, 1000)
    }
}
