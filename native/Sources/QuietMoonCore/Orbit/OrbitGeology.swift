// Orbital terrain: port of the CPU side of src/orbit/geology.ts.
//
// Inertial Moon-centred XYZ. Directions must have unit length; elevations are
// radial metres relative to the mean radius. No latitude/longitude singularity.
// The packed atlas (geology-atlas.bin, 256x256 RGBA half floats: height,
// two slopes, ejecta tint) is baked by scripts/bake_orbital_geology.mjs.

import Foundation
import simd

public final class OrbitGeology {
    public static let minHeight = -9000.0, maxHeight = 6000.0, maxSlope = 3.0
    public static let size = 256
    /// Cells cross-fade over this many tile widths either side of a seam.
    public static let blend = 0.2

    public struct Layer {
        public let span, gain, twist, u, v, tint, frequency, amplitude, c, s: Double

        init(span: Double, gain: Double, twist: Double, u: Double, v: Double, tint: Double) {
            self.span = span
            self.gain = gain
            self.twist = twist
            self.u = u
            self.v = v
            self.tint = tint
            frequency = OrbitConstants.moonRadius / span
            amplitude = span * gain
            c = cos(twist)
            s = sin(twist)
        }
    }

    // Different rotation and registration at each physical scale, so smaller
    // impacts cross the floors and rims of larger ones at unrelated angles.
    public static let layers: [Layer] = [
        Layer(span: 680_000, gain: 0.5, twist: 0.17, u: 0.085, v: 0.5, tint: 0.36),
        Layer(span: 82_000, gain: 0.88, twist: -0.56, u: 0.249, v: 0.606, tint: 0.36),
        Layer(span: 4_800, gain: 0.72, twist: 0.82, u: 0.651, v: 0.307, tint: 0.2),
        Layer(span: 90, gain: 0.55, twist: -1.12, u: 0.776, v: 0.843, tint: 0.08),
    ]

    /// 256*256*4 RGBA half floats, for GPU upload (rgba16Float).
    public let texels: [UInt16]
    /// Atlas means (GLSL GEO_MEAN .r and .a).
    public let meanHeight: Double, meanTint: Double
    private let elevations: [Float]

    /// `atlas` is geology-atlas.bin: little-endian uint16 half floats.
    public init?(atlas: Data) {
        let size = Self.size
        let count = size * size * 4
        guard atlas.count >= count * 2 else { return nil }
        var texels = [UInt16](repeating: 0, count: count)
        var elevations = [Float](repeating: 0, count: size * size)
        atlas.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let value = UInt16(raw[2 * i]) | (UInt16(raw[2 * i + 1]) << 8)
                texels[i] = value
                if i & 3 == 0 { elevations[i >> 2] = Self.halfToFloat(value) }
            }
        }
        var heightSum = 0.0, tintSum = 0.0
        for i in 0..<elevations.count {
            heightSum += Double(elevations[i])
            tintSum += Double(Self.halfToFloat(texels[4 * i + 3]))
        }
        self.texels = texels
        self.elevations = elevations
        meanHeight = heightSum / Double(elevations.count)
        meanTint = tintSum / Double(elevations.count)
    }

    /// IEEE 754 binary16 -> binary32 (exact), like three's DataUtils.fromHalfFloat.
    static func halfToFloat(_ h: UInt16) -> Float {
        let negative = (h >> 15) & 1 == 1
        let exponent = Int((h >> 10) & 0x1f)
        let mantissa = Float(h & 0x3ff)
        let magnitude: Float
        if exponent == 0 {
            magnitude = Float(sign: .plus, exponent: -24, significand: mantissa)   // zero and subnormals
        } else if exponent == 31 {
            magnitude = mantissa == 0 ? .infinity : .nan
        } else {
            magnitude = Float(sign: .plus, exponent: exponent - 15, significand: 1 + mantissa / 1024)
        }
        return negative ? -magnitude : magnitude
    }

    /// GL_LINEAR with repeat at both texture edges, including the half-texel offset.
    private func sample(_ u: Double, _ v: Double) -> Double {
        let size = Self.size, mask = Self.size - 1
        let x = u * Double(size) - 0.5, y = v * Double(size) - 0.5
        let fi = x.rounded(.down), fj = y.rounded(.down)
        let tx = x - fi, ty = y - fj
        let i = Int(fi), j = Int(fj)
        let left = i & mask, right = (i + 1) & mask
        let top = (j & mask) * size, bottom = ((j + 1) & mask) * size
        let a = Double(elevations[top + left]), b = Double(elevations[bottom + left])
        let first = a + (Double(elevations[top + right]) - a) * tx
        return first + (b + (Double(elevations[bottom + right]) - b) * tx - first) * ty
    }

    /// Identical to geoHash in the shader: 32-bit integer avalanche of a cell and seed.
    static func cellHash(_ cx: Int, _ cy: Int, _ seed: Int) -> UInt32 {
        var h = (UInt32(truncatingIfNeeded: seed) &* 0x9e37_79b9)
            ^ (UInt32(truncatingIfNeeded: cx + 65536) &* 0x85eb_ca6b)
            ^ (UInt32(truncatingIfNeeded: cy + 65536) &* 0xc2b2_ae35)
        h ^= h >> 16
        h = h &* 0x7feb_352d
        h ^= h >> 15
        h = h &* 0x846c_a68b
        h ^= h >> 16
        return h
    }

    static func twistOf(_ h: UInt32) -> Double {
        Double((h &* 0x2c1b_3c6d) >> 8) * ((2 * Double.pi) / 16_777_216)
    }

    private static func blendWeights(_ f: Double) -> (Double, Double) {
        let t = min(1, max(0, (f - 0.5 + blend) / (2 * blend)))
        let s = t * t * (3 - 2 * t)
        let norm = jsHypot(1 - s, s)
        return ((1 - s) / norm, s / norm)
    }

    // Stochastic tiling. Every tile-sized cell of a layer shows the atlas under its
    // own hashed rotation and registration, so no crater recurs on a lattice.
    // Anomalies about the atlas mean are divided by the weights' L2 norm so seams
    // keep full contrast.
    private func stochastic(_ qx: Double, _ qy: Double, _ seed: Int) -> Double {
        let gx = qx - 0.5, gy = qy - 0.5
        let cx = gx.rounded(.down), cy = gy.rounded(.down)
        let fx = gx - cx, fy = gy - cy
        let wx = Self.blendWeights(fx), wy = Self.blendWeights(fy)
        var anomaly = 0.0
        for dy in 0..<2 {
            for dx in 0..<2 {
                let weight = (dx == 0 ? wx.0 : wx.1) * (dy == 0 ? wy.0 : wy.1)
                if weight == 0 { continue }
                let h = Self.cellHash(Int(cx) + dx, Int(cy) + dy, seed)
                let angle = Self.twistOf(h)
                let c = cos(angle), s = sin(angle)
                let lx = fx - Double(dx), ly = fy - Double(dy)
                let u = c * lx + s * ly + Double(h & 0xffff) / 65536
                let v = c * ly - s * lx + Double(h >> 16) / 65536
                anomaly += weight * (sample(u, v) - meanHeight)
            }
        }
        return meanHeight + anomaly
    }

    /// Elevation in metres relative to the mean radius, for a unit direction.
    public func height(_ direction: SIMD3<Double>) -> Double {
        let x = direction.x, y = direction.y, z = direction.z
        let wx = x * x * x * x, wy = y * y * y * y, wz = z * z * z * z
        var height = 0.0
        for (index, layer) in Self.layers.enumerated() {
            let seed = 3 * index
            let c = layer.c, s = layer.s, u = layer.u, v = layer.v
            let px = x * layer.frequency, py = y * layer.frequency, pz = z * layer.frequency
            // Opposite hemispheres have independent registrations. Their blend weights
            // and first derivatives both vanish before crossing the corresponding axis.
            let hx = wx != 0
                ? stochastic(c * pz + s * py + u + (x < 0 ? 0.413 : 0), c * py - s * pz + v, seed)
                : 0
            let hy = wy != 0
                ? stochastic(c * px + s * pz + u + 0.213, c * pz - s * px + v + (y < 0 ? 0.757 : 0.327), seed + 1)
                : 0
            let hz = wz != 0
                ? stochastic(c * px + s * py + u + (z < 0 ? 0.192 : 0.609), c * py - s * px + v + 0.194, seed + 2)
                : 0
            height += layer.amplitude * (wx * hx + wy * hy + wz * hz)
        }
        return min(Self.maxHeight, max(Self.minHeight, height / (wx + wy + wz)))
    }
}

// MARK: Shared maths helpers (kept scalar and in three.js / V8 operation order so the
// port tracks the TypeScript to the last few bits; simd's own dot/normalize may
// reorder or fuse operations).

/// V8's Math.hypot: scale by the largest magnitude, Kahan-sum the squares.
@inline(__always) private func kahanSquare(_ n: Double, _ sum: inout Double, _ compensation: inout Double) {
    let summand = n * n - compensation
    let preliminary = sum + summand
    compensation = (preliminary - sum) - summand
    sum = preliminary
}

@inline(__always) func jsHypot(_ a: Double, _ b: Double) -> Double {
    let x = abs(a), y = abs(b)
    let m = x > y ? x : y
    if m == 0 { return 0 }
    var sum = 0.0, compensation = 0.0
    kahanSquare(x / m, &sum, &compensation)
    kahanSquare(y / m, &sum, &compensation)
    return sum.squareRoot() * m
}

@inline(__always) func jsHypot(_ a: Double, _ b: Double, _ c: Double) -> Double {
    let x = abs(a), y = abs(b), z = abs(c)
    var m = x > y ? x : y
    if z > m { m = z }
    if m == 0 { return 0 }
    var sum = 0.0, compensation = 0.0
    kahanSquare(x / m, &sum, &compensation)
    kahanSquare(y / m, &sum, &compensation)
    kahanSquare(z / m, &sum, &compensation)
    return sum.squareRoot() * m
}

@inline(__always) func jsHypot(_ v: SIMD3<Double>) -> Double { jsHypot(v.x, v.y, v.z) }

/// three.js Vector3 arithmetic.
enum V3 {
    @inline(__always) static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        a.x * b.x + a.y * b.y + a.z * b.z
    }

    @inline(__always) static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    @inline(__always) static func lengthSq(_ a: SIMD3<Double>) -> Double { a.x * a.x + a.y * a.y + a.z * a.z }
    @inline(__always) static func length(_ a: SIMD3<Double>) -> Double { lengthSq(a).squareRoot() }

    /// divideScalar: three multiplies by the reciprocal.
    @inline(__always) static func divide(_ a: SIMD3<Double>, _ s: Double) -> SIMD3<Double> { a * (1 / s) }

    @inline(__always) static func normalize(_ a: SIMD3<Double>) -> SIMD3<Double> {
        let l = length(a)
        return divide(a, l == 0 ? 1 : l)
    }

    /// a + b * s
    @inline(__always) static func addScaled(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ s: Double) -> SIMD3<Double> {
        SIMD3(a.x + b.x * s, a.y + b.y * s, a.z + b.z * s)
    }

    /// Vector3.applyQuaternion.
    @inline(__always) static func rotate(_ v: SIMD3<Double>, by q: simd_quatd) -> SIMD3<Double> {
        let qx = q.imag.x, qy = q.imag.y, qz = q.imag.z, qw = q.real
        let tx = 2 * (qy * v.z - qz * v.y)
        let ty = 2 * (qz * v.x - qx * v.z)
        let tz = 2 * (qx * v.y - qy * v.x)
        return SIMD3(v.x + qw * tx + qy * tz - qz * ty,
                     v.y + qw * ty + qz * tx - qx * tz,
                     v.z + qw * tz + qx * ty - qy * tx)
    }
}

/// three.js Quaternion arithmetic on simd_quatd storage.
enum Quat {
    @inline(__always) static func make(_ x: Double, _ y: Double, _ z: Double, _ w: Double) -> simd_quatd {
        simd_quatd(ix: x, iy: y, iz: z, r: w)
    }

    static let identity = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)

    /// a.multiply(b)
    @inline(__always) static func multiply(_ a: simd_quatd, _ b: simd_quatd) -> simd_quatd {
        let ax = a.imag.x, ay = a.imag.y, az = a.imag.z, aw = a.real
        let bx = b.imag.x, by = b.imag.y, bz = b.imag.z, bw = b.real
        return make(ax * bw + aw * bx + ay * bz - az * by,
                    ay * bw + aw * by + az * bx - ax * bz,
                    az * bw + aw * bz + ax * by - ay * bx,
                    aw * bw - ax * bx - ay * by - az * bz)
    }

    @inline(__always) static func conjugate(_ q: simd_quatd) -> simd_quatd {
        make(-q.imag.x, -q.imag.y, -q.imag.z, q.real)
    }

    @inline(__always) static func length(_ q: simd_quatd) -> Double {
        (q.imag.x * q.imag.x + q.imag.y * q.imag.y + q.imag.z * q.imag.z + q.real * q.real).squareRoot()
    }

    @inline(__always) static func normalize(_ q: simd_quatd) -> simd_quatd {
        var l = length(q)
        if l == 0 { return identity }
        l = 1 / l
        return make(q.imag.x * l, q.imag.y * l, q.imag.z * l, q.real * l)
    }

    @inline(__always) static func dot(_ a: simd_quatd, _ b: simd_quatd) -> Double {
        a.imag.x * b.imag.x + a.imag.y * b.imag.y + a.imag.z * b.imag.z + a.real * b.real
    }

    /// setFromAxisAngle: axis must be normalized.
    @inline(__always) static func axisAngle(_ axis: SIMD3<Double>, _ angle: Double) -> simd_quatd {
        let half = angle / 2, s = sin(half)
        return make(axis.x * s, axis.y * s, axis.z * s, cos(half))
    }

    /// setFromUnitVectors: the shortest rotation taking unit `from` to unit `to`.
    static func fromUnitVectors(_ from: SIMD3<Double>, _ to: SIMD3<Double>) -> simd_quatd {
        var r = V3.dot(from, to) + 1
        var x: Double, y: Double, z: Double
        if r < 1e-8 {
            // Opposite vectors: any perpendicular axis.
            r = 0
            if abs(from.x) > abs(from.z) {
                x = -from.y; y = from.x; z = 0
            } else {
                x = 0; y = -from.z; z = from.y
            }
        } else {
            x = from.y * to.z - from.z * to.y
            y = from.z * to.x - from.x * to.z
            z = from.x * to.y - from.y * to.x
        }
        return normalize(make(x, y, z, r))
    }

    /// setFromRotationMatrix(makeBasis(x, y, z)): columns are the basis vectors.
    static func fromBasis(_ bx: SIMD3<Double>, _ by: SIMD3<Double>, _ bz: SIMD3<Double>) -> simd_quatd {
        let m11 = bx.x, m12 = by.x, m13 = bz.x
        let m21 = bx.y, m22 = by.y, m23 = bz.y
        let m31 = bx.z, m32 = by.z, m33 = bz.z
        let trace = m11 + m22 + m33
        if trace > 0 {
            let s = 0.5 / (trace + 1.0).squareRoot()
            return make((m32 - m23) * s, (m13 - m31) * s, (m21 - m12) * s, 0.25 / s)
        } else if m11 > m22 && m11 > m33 {
            let s = 2.0 * (1.0 + m11 - m22 - m33).squareRoot()
            return make(0.25 * s, (m12 + m21) / s, (m13 + m31) / s, (m32 - m23) / s)
        } else if m22 > m33 {
            let s = 2.0 * (1.0 + m22 - m11 - m33).squareRoot()
            return make((m12 + m21) / s, 0.25 * s, (m23 + m32) / s, (m13 - m31) / s)
        } else {
            let s = 2.0 * (1.0 + m33 - m11 - m22).squareRoot()
            return make((m13 + m31) / s, (m23 + m32) / s, 0.25 * s, (m21 - m12) / s)
        }
    }

    /// a.slerp(b, t), three.js r182.
    static func slerp(_ a: simd_quatd, _ b: simd_quatd, _ t: Double) -> simd_quatd {
        if t <= 0 { return a }
        if t >= 1 { return b }
        var x = b.imag.x, y = b.imag.y, z = b.imag.z, w = b.real
        var d = dot(a, b)
        if d < 0 {
            x = -x; y = -y; z = -z; w = -w
            d = -d
        }
        var s = 1 - t
        var t = t
        if d < 0.9995 {
            // Spherical interpolation
            let theta = acos(d)
            let sine = sin(theta)
            s = sin(s * theta) / sine
            t = sin(t * theta) / sine
            return make(a.imag.x * s + x * t, a.imag.y * s + y * t, a.imag.z * s + z * t, a.real * s + w * t)
        }
        // For small angles, lerp then normalize
        return normalize(make(a.imag.x * s + x * t, a.imag.y * s + y * t, a.imag.z * s + z * t, a.real * s + w * t))
    }
}
