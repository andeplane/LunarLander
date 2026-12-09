// Contact shading: what makes a stone sit in the soil instead of on top of it.
//
// Three cues, none of them screen-space (they survive MSAA, any render scale
// and both eyes of a headset):
//
//  1. A contact shadow map (SunShadows): a fourth sun map with millimetre
//     texels around a camera near the ground, so the shadow of a pebble or a
//     rock's foot starts right where it touches the soil. The regular
//     cascades have 2 cm texels at best, which leaves stones smaller than a
//     fist with no shadow at all.
//  2. Contact occlusion. The soil around a raised pebble gets a soft halo
//     (one instanced quad per stone, multiplied into the frame); around the
//     boulders that matter on screen the terrain and the pebbles work out the
//     occlusion of a sphere per boulder analytically.
//  3. Footing. Dust banked against the foot of every stone (albedo and normal
//     ease into the soil along a ragged line) and a crease above it that
//     closes off the light.

import Foundation
import simd
import QuietMoonCore

/// A boulder as the sphere whose cap above the soil matches its footprint and height.
struct RockOccluder {
    /// Boulders further than this from the eye cast no contact occlusion (the shader fades it out).
    static let range = 90.0
    /// MAX_ROCK_OCCLUDERS in the shaders.
    static let limit = 48

    var center: SIMD3<Double>   // world
    var radius: Float

    /// `model`: the instance transform of a unit-footprint prototype standing on y = 0;
    /// `world`: its origin in world space; `sink`: how deep it sits in the soil (prototype y units).
    init(world: SIMD3<Double>, model: simd_float4x4, sink: Float, shape: Int) {
        let c = model.columns
        let sx = simd_length(SIMD3(c.0.x, c.0.y, c.0.z)), sz = simd_length(SIMD3(c.2.x, c.2.y, c.2.z))
        let axis = SIMD3(c.1.x, c.1.y, c.1.z)
        let sy = simd_length(axis)
        let up = sy > 0 ? axis / sy : SIMD3<Float>(0, 1, 0)
        // Footprint radius (a little inside the widest outline) and height above the soil
        let exposed = (Float(rockHeightRatio(shape)) - sink) * sy
        let cap = rockContactCap(footprintRadius: Double(0.47 * 0.5 * (sx + sz)), exposedHeight: Double(exposed))
        let onSoil = up * (sink * sy - Float(cap.depth))
        center = world + SIMD3<Double>(Double(onSoil.x), Double(onSoil.y), Double(onSoil.z))
        radius = Float(cap.radius)
    }
}

/// ContactUniforms in the shaders: params, then the occluder spheres relative to the camera.
func contactUniforms(strength: Float, occluders: [RockOccluder], camera: SIMD3<Double>) -> [SIMD4<Float>] {
    var data = [SIMD4<Float>](repeating: .zero, count: 1 + RockOccluder.limit)
    let count = strength > 0 ? min(occluders.count, RockOccluder.limit) : 0
    data[0] = [strength, Float(count), 0, 0]
    for i in 0..<count {
        data[1 + i] = SIMD4((occluders[i].center - camera).float3, occluders[i].radius)
    }
    return data
}
