import simd

public extension simd_float4x4 {
    /// Reversed-Z, infinite-far projection for an off-axis frustum given by its half-angle
    /// tangents (left and down negative), as headsets report them.
    static func perspectiveReversedZ(tangents t: SIMD4<Float>, near: Float) -> simd_float4x4 {
        let (l, r, d, u) = (t.x, t.y, t.z, t.w)   // tan(left) < 0, tan(right) > 0, tan(down) < 0, tan(up) > 0
        let sx = 2 / (r - l), sy = 2 / (u - d)
        return simd_float4x4(columns: (
            SIMD4<Float>(sx, 0, 0, 0),
            SIMD4<Float>(0, sy, 0, 0),
            SIMD4<Float>((r + l) / (r - l), (u + d) / (u - d), 0, -1),
            SIMD4<Float>(0, 0, near, 0)
        ))
    }

    /// Right-handed perspective with reversed Z (near → 1, far → 0) and an infinite far plane.
    static func perspectiveReversedZ(fovY: Float, aspect: Float, near: Float) -> simd_float4x4 {
        let y = 1 / tan(fovY * 0.5)
        let x = y / aspect
        return simd_float4x4(columns: (
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, 0, -1),
            SIMD4<Float>(0, 0, near, 0)
        ))
    }

    init(translation t: SIMD3<Float>) {
        self = matrix_identity_float4x4
        columns.3 = SIMD4<Float>(t.x, t.y, t.z, 1)
    }

    init(scale s: SIMD3<Float>) {
        self = simd_float4x4(diagonal: SIMD4<Float>(s.x, s.y, s.z, 1))
    }

    init(rotationX a: Float) {
        let c = cos(a), s = sin(a)
        self = simd_float4x4(columns: (SIMD4<Float>(1, 0, 0, 0), SIMD4<Float>(0, c, s, 0),
                                       SIMD4<Float>(0, -s, c, 0), SIMD4<Float>(0, 0, 0, 1)))
    }

    init(rotationY a: Float) {
        let c = cos(a), s = sin(a)
        self = simd_float4x4(columns: (SIMD4<Float>(c, 0, -s, 0), SIMD4<Float>(0, 1, 0, 0),
                                       SIMD4<Float>(s, 0, c, 0), SIMD4<Float>(0, 0, 0, 1)))
    }
}

public extension SIMD3 where Scalar == Double {
    var float3: SIMD3<Float> { SIMD3<Float>(Float(x), Float(y), Float(z)) }
}

public extension simd_quatd {
    var floatQuat: simd_quatf { simd_quatf(ix: Float(imag.x), iy: Float(imag.y), iz: Float(imag.z), r: Float(real)) }
}

/// A camera in double-precision world space. Rendering is camera-relative:
/// the GPU only ever sees positions minus `position`, in floats.
public struct Camera: Sendable {
    public var position = SIMD3<Double>(0, 100, 0)
    public var orientation = simd_quatd(angle: 0, axis: [0, 1, 0])
    public var fovYRadians: Double = 75 * .pi / 180
    public var near: Double = 0.1
    public init() {}

    /// Rotation-only view matrix (world-relative-to-camera → view).
    public var viewRotation: simd_float4x4 {
        simd_float4x4(orientation.floatQuat.inverse)
    }

    /// Fixed projection (e.g. a headset eye's asymmetric frustum); overrides fovYRadians when set.
    public var projectionOverride: simd_float4x4?

    public func projection(aspect: Float) -> simd_float4x4 {
        projectionOverride ?? .perspectiveReversedZ(fovY: Float(fovYRadians), aspect: aspect, near: Float(near))
    }

    public var forward: SIMD3<Double> { orientation.act([0, 0, -1]) }
}
