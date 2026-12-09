// Contact shading: what makes a stone sit in the soil instead of on top of it.
//
// Two cues, neither of them screen-space (they survive MSAA, any render scale
// and both eyes of a headset):
//
//  1. A contact shadow map (SunShadows): a fourth sun map around a camera
//     near the ground, with texels of 1 to 8 mm depending on the eye's height,
//     so the shadow of a pebble or a rock's foot starts right where it touches
//     the soil. The regular cascades have 2 cm texels at best, which leaves
//     stones smaller than a fist with no shadow at all.
//  2. Footing. Dust banked against the foot of every stone (albedo and normal
//     ease into the soil along a ragged line) and a crease above it that
//     closes off the light.
//
// There is no ambient occlusion on purpose: under a black sky the only light
// is the sun, and darkening sunlit soil around a stone reads as a smudge.

import Foundation
import simd

/// ContactUniforms in the shaders.
func contactUniforms(footing: Float) -> [SIMD4<Float>] {
    [[footing, 0, 0, 0]]
}
