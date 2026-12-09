// Metal Shading Language for the surface map lookup (SurfaceClipmap.swift),
// spliced into shaderSource ahead of the terrain fragment shader.

let surfaceMapShaderSource = #"""
// --- Surface map: per-pixel slope and albedo from a camera-centred clipmap ---
struct SurfaceMapUniforms {
    float4 level[5];        // xy = min corner relative to the camera, z = 1 / width, w = metres per texel (0 = not loaded)
    float4 params;          // slope range, tone strength, ejecta brightness, slope darkening
    float4 params2;         // x = craterlet cut in texels
};

struct SurfaceSample {
    float2 slope;           // dH/dx, dH/dz of the terrain (valid where weight > 0)
    float tone;             // albedo offset as a fraction (dark patches, highland, old floors)
    float ejecta;           // 0...1 bright young ejecta
    float texel;            // metres per texel of the level(s) sampled
    float weight;           // 0 = no level covers this point
};

#define SURFACE_MAP_ARGS constant SurfaceMapUniforms& su [[buffer(12)]], texture2d<float> sfm0 [[texture(20)]], texture2d<float> sfm1 [[texture(21)]], texture2d<float> sfm2 [[texture(22)]], texture2d<float> sfm3 [[texture(23)]], texture2d<float> sfm4 [[texture(24)]]
#define SURFACE_MAP_PASS su, sfm0, sfm1, sfm2, sfm3, sfm4

// Clamped, not repeating: a level covers one window of the ground, and wide mip or anisotropic
// footprints near its border must not pull in texels from the opposite side, kilometres away
constexpr sampler surfaceMapSampler(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(16));

/// Finest level that covers `rel` (camera-relative ground xz), cross-faded into the next
/// one near its border. `dx`, `dy` are the screen derivatives of `rel` (mip selection).
static SurfaceSample surfaceMapSample(constant SurfaceMapUniforms& su, texture2d<float> m0, texture2d<float> m1,
                                      texture2d<float> m2, texture2d<float> m3, texture2d<float> m4, sampler s,
                                      float2 rel, float2 dx, float2 dy) {
    SurfaceSample o;
    o.slope = float2(0.0); o.tone = 0.0; o.ejecta = 0.0; o.texel = 0.0; o.weight = 0.0;
    float remaining = 1.0;
    for (int i = 0; i < 5; i++) {
        float4 lv = su.level[i];
        if (lv.w <= 0.0) continue;
        float2 uv = (rel - lv.xy) * lv.z;
        float2 fromCentre = abs(uv - 0.5) * 2.0;
        float edge = max(fromCentre.x, fromCentre.y);
        if (edge >= 0.98) continue;
        float2 gx = dx * lv.z, gy = dy * lv.z;
        float4 t;
        if (i == 0) t = m0.sample(s, uv, gradient2d(gx, gy));
        else if (i == 1) t = m1.sample(s, uv, gradient2d(gx, gy));
        else if (i == 2) t = m2.sample(s, uv, gradient2d(gx, gy));
        else if (i == 3) t = m3.sample(s, uv, gradient2d(gx, gy));
        else t = m4.sample(s, uv, gradient2d(gx, gy));
        float w = remaining * (1.0 - smoothstep(0.8, 0.98, edge));
        o.slope += t.rg * w;
        o.tone += t.b * w;
        o.ejecta += t.a * w;
        o.texel += lv.w * w;
        remaining -= w;
        if (remaining < 0.004) break;
    }
    o.weight = 1.0 - remaining;
    if (o.weight > 0.0) {
        o.slope *= su.params.x / o.weight;
        o.texel /= o.weight;
    }
    return o;
}
"""#
