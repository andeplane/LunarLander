// Metal Shading Language source, compiled at runtime so the package needs no
// Metal build step (works with `swift build` and Xcode alike).

let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float4x4 viewProj;      // projection * camera rotation (camera at origin)
    float4x4 invViewProj;
    float4 cameraPos;       // xyz = camera world position
    float4 sunDir;          // xyz = direction to sun, w = sun intensity (after horizon fade)
    float4 earthDir;        // xyz = direction to Earth, w = earthshine intensity
    float4 params0;         // planetRadius, ambientFill, backscatter, oppositionSurge
    float4 params1;         // exposure, time, sunHorizonFade, starBrightness
    float4 skyRotation;     // quaternion: local sky -> world (curvature from travel)
};

struct DrawUniforms {
    float4x4 model;         // local -> camera-relative world
    float4 color;           // rgb albedo, a = opacity
    float4 emissive;        // rgb emissive radiance
    float4 flags;           // x = curvature on, y = unlit
};

struct ShadowFrame {
    float4x4 matrix[5];     // camera-relative world -> shadow texture space (3 terrain cascades, moving map, contact map)
    float4 warp[5];         // xy = curvature centre (camera-relative xz), z = 1/(2R) or 0, w = active
    float4 texel;           // world size of a texel per cascade (x, y, z) and the moving map (w)
    float4 contact;         // x = world size of a contact-map texel
};

// Contact shading: where stones meet the ground (see ContactShading.swift)
#define MAX_ROCK_OCCLUDERS 48
struct ContactUniforms {
    float4 params;                      // x = strength (0 = off), y = rock occluder count
    float4 rocks[MAX_ROCK_OCCLUDERS];   // xyz = camera-relative sphere centre, w = radius
};

struct ShadowPassUniforms {
    float4x4 lightViewProj; // camera-relative world -> light clip
    float4 warp;            // xy = curvature centre, z = 1/(2R)
};

constant float3 MOON_SOIL_COLOR = float3(0.122, 0.110, 0.094);
constant float PI_F = 3.14159265358979;

struct VSOut {
    float4 position [[position]];
    float3 rel;        // camera-relative world position before curvature
    float3 viewRel;    // camera-relative position after curvature (eye at origin)
    float3 normal;
};

static float4 curvedClip(constant FrameUniforms& f, float3 rel, float curvature, thread float3& viewRel) {
    float3 p = rel;
    if (curvature > 0.5) {
        p.y -= dot(rel.xz, rel.xz) / (2.0 * f.params0.x);
    }
    viewRel = p;
    return f.viewProj * float4(p, 1.0);
}

vertex VSOut mesh_vertex(uint vid [[vertex_id]],
                         const device packed_float3* positions [[buffer(0)]],
                         const device packed_float3* normals [[buffer(1)]],
                         constant FrameUniforms& f [[buffer(2)]],
                         constant DrawUniforms& d [[buffer(3)]]) {
    VSOut o;
    float3 rel = (d.model * float4(float3(positions[vid]), 1.0)).xyz;
    o.rel = rel;
    o.normal = normalize((d.model * float4(float3(normals[vid]), 0.0)).xyz);
    o.position = curvedClip(f, rel, d.flags.x, o.viewRel);
    return o;
}

// --- Sun shadows (port of SunShadows.ts) ---
vertex float4 shadow_vertex(uint vid [[vertex_id]],
                            const device packed_float3* positions [[buffer(0)]],
                            constant ShadowPassUniforms& s [[buffer(2)]],
                            constant DrawUniforms& d [[buffer(3)]]) {
    float3 p = (d.model * float4(float3(positions[vid]), 1.0)).xyz;
    float2 fc = p.xz - s.warp.xy;
    p.y -= dot(fc, fc) * s.warp.z;
    return s.lightViewProj * float4(p, 1.0);
}

static float3 shadowCoord(float4x4 m, float4 warp, float3 p, float3 n, float texel) {
    p += n * (texel * 1.5);
    float2 fc = p.xz - warp.xy;
    p.y -= dot(fc, fc) * warp.z;
    float4 c = m * float4(p, 1.0);
    return c.xyz;
}

static float shadowPcf(depth2d<float> map, sampler cmp, float3 c) {
    float2 o = float2(0.75 / float(map.get_width()));
    return 0.25 * (map.sample_compare(cmp, c.xy + float2(-o.x, -o.y), c.z)
                 + map.sample_compare(cmp, c.xy + float2(o.x, -o.y), c.z)
                 + map.sample_compare(cmp, c.xy + float2(-o.x, o.y), c.z)
                 + map.sample_compare(cmp, c.xy + float2(o.x, o.y), c.z));
}

static float shadowEdge(float3 c) {
    float2 fc = abs(c.xy - 0.5) * 2.0;
    return (c.z >= 1.0 || c.z <= 0.0) ? 1.0 : max(fc.x, fc.y);
}

static float sunVisibility(constant ShadowFrame& sf, depth2d<float> m0, depth2d<float> m1, depth2d<float> m2,
                           depth2d<float> mm, depth2d<float> mc, sampler cmp, float3 p, float3 n, float3 l) {
    float vis = 1.0;
    float blendOut = 1.0;   // how much of the result still comes from coarser cascades
    float accumulated = 0.0;
    // Contact map: millimetre texels around a camera near the ground, so pebbles and rock
    // bases cast shadows that start right where they touch the soil.
    if (sf.warp[4].w > 0.5) {
        // A wider normal offset on faces the sun grazes keeps faceted stones off their own shadow
        float grazing = 1.0 - saturate(dot(n, l));
        float3 c = shadowCoord(sf.matrix[4], sf.warp[4], p, n, sf.contact.x * (0.67 + grazing));
        float edge = shadowEdge(c);
        if (edge < 1.0) {
            float w = 1.0 - smoothstep(0.85, 1.0, edge);
            accumulated = w * shadowPcf(mc, cmp, c);
            blendOut = 1.0 - w;
        }
    }
    for (int i = 0; i < 3; i++) {
        if (blendOut < 0.001) break;
        if (sf.warp[i].w < 0.5) continue;
        float texel = sf.texel[i];
        float3 c = shadowCoord(sf.matrix[i], sf.warp[i], p, n, texel);
        float edge = shadowEdge(c);
        if (edge >= 1.0) continue;
        float v = i == 0 ? shadowPcf(m0, cmp, c) : (i == 1 ? shadowPcf(m1, cmp, c) : shadowPcf(m2, cmp, c));
        float w = 1.0 - smoothstep(0.85, 1.0, edge);
        accumulated += blendOut * w * v;
        blendOut *= (1.0 - w);
        if (blendOut < 0.001) break;
    }
    vis = accumulated + blendOut;
    if (sf.warp[3].w > 0.5 && vis > 0.0) {
        float3 c = (sf.matrix[3] * float4(p + n * (2.6 * sf.texel.w), 1.0)).xyz;
        if (all(c > 0.0) && all(c < 1.0)) {
            c.z -= 0.0005;
            vis = min(vis, shadowPcf(mm, cmp, c));
        }
    }
    return vis;
}

// --- Regolith lighting (MoonMaterial.ts moonRegolithResponse) ---
static float regolithResponse(float3 n, float3 v, float3 l, float backscatter, float surgeAmount) {
    float nl = max(dot(n, l), 0.0);
    float nv = max(dot(n, v), 0.0);
    float seeliger = min(2.0 / (nl + nv + 0.04), 3.0);
    float phaseAngle = acos(clamp(dot(v, l), -1.0, 1.0));
    float surge = 1.0 + surgeAmount * exp(-phaseAngle / 0.3);
    float phase = 1.0 - 0.3 * backscatter * smoothstep(0.6, 2.6, phaseAngle);
    return mix(1.0, seeliger, backscatter) * surge * phase;
}

// --- Contact occlusion ---
/// Cosine-weighted occlusion of a sphere seen from a surface point, with the part below the
/// surface's horizon clipped (Quilez, "Sphere ambient occlusion"). `d` = sphere centre - point.
static float sphereOcclusion(float3 d, float l, float3 n, float radius) {
    float nl = dot(n, d / l);
    float h = max(l / radius, 1.0005);
    float h2 = h * h;
    float k2 = 1.0 - h2 * nl * nl;
    float res = max(0.0, nl) / h2;
    if (k2 > 0.001) {
        res = nl * acos(clamp(-nl * sqrt((h2 - 1.0) / max(1.0 - nl * nl, 1e-4)), -1.0, 1.0)) - sqrt(k2 * (h2 - 1.0));
        res = (res / h2 + atan(sqrt(k2 / (h2 - 1.0)))) / PI_F;
    }
    return saturate(res);
}

/// How much of the hemisphere the nearby boulders leave open (1 = nothing in the way).
/// `p` is the camera-relative position before curvature.
static float rockOpenness(constant ContactUniforms& cu, float3 p, float3 n) {
    float open = 1.0;
    int count = min(int(cu.params.y), MAX_ROCK_OCCLUDERS);
    for (int i = 0; i < count; i++) {
        float4 s = cu.rocks[i];
        float3 d = s.xyz - p;
        float l2 = dot(d, d);
        float reach = 3.0 * s.w;
        if (l2 >= reach * reach) continue;
        float l = sqrt(l2);
        open *= 1.0 - sphereOcclusion(d, l, n, s.w) * (1.0 - smoothstep(2.0 * s.w, reach, l));
    }
    return open;
}

/// Light factors (x = sun, y = bounce and sky) for a surface next to boulders. In the vacuum
/// there is no sky light to block, so most of the cue has to come from the sun term itself:
/// the grains in a crease shadow each other long before the crease is geometrically closed.
static float2 contactLight(constant ContactUniforms& cu, float3 p, float3 n) {
    float strength = cu.params.x;
    if (strength <= 0.0 || dot(p, p) > 90.0 * 90.0) return float2(1.0);
    float closed = (1.0 - rockOpenness(cu, p, n)) * strength * (1.0 - smoothstep(60.0, 90.0, length(p)));
    return float2(1.0 - 0.6 * closed, 1.0 - closed);
}

/// baseNormal != 0 (rocks): a fracture catches light only on the exposed side of its parent surface.
/// occlusion: x scales the sun, y the earthshine and fill light.
static float3 shadeRegolith(constant FrameUniforms& f, float3 albedo, float3 n, float3 v, float sunVis, float3 baseNormal,
                            float2 occlusion) {
    float3 l = f.sunDir.xyz;
    float3 e = f.earthDir.xyz;
    float backscatter = f.params0.z, surge = f.params0.w;
    float3 brdf = albedo / PI_F;
    bool gated = dot(baseNormal, baseNormal) > 0.5;
    float sunGate = gated ? smoothstep(0.0, 0.12, dot(baseNormal, l)) : 1.0;
    float earthGate = gated ? smoothstep(0.0, 0.12, dot(baseNormal, e)) : 1.0;
    float3 sun = float3(1.0) * (f.sunDir.w * sunVis * sunGate) * max(dot(n, l), 0.0) * regolithResponse(n, v, l, backscatter, surge);
    float3 earth = float3(0.667, 0.733, 0.8) * (f.earthDir.w * earthGate) * max(dot(n, e), 0.0) * regolithResponse(n, v, e, backscatter, surge);
    float3 ambient = float3(1.0, 0.96, 0.9) * (f.params0.y * f.params1.z);
    return brdf * (sun * occlusion.x + (earth + ambient) * occlusion.y);
}

// --- MoonMaterial surface detail (port of src/shaders/MoonMaterial.ts, regolithTiling.ts, regolithNoise.ts) ---
constant float MOON_SLOPE_RANGE = 1.5;
constant float FINE_PEBBLE_FREQUENCY = 0.3448;
constant float MEDIUM_PEBBLE_FREQUENCY = 0.04348;

static float2 moonLimitSlope(float2 slope, float2 sunAlong, float limit) {
    float away = max(dot(slope, sunAlong), 0.0);
    return slope - sunAlong * (away - limit * away / (limit + away));
}

static float moonHash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float moonNoise(float2 p) {
    float2 cell = floor(p);
    float2 f = p - cell;
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = moonHash(cell);
    float b = moonHash(cell + float2(1.0, 0.0));
    float c = moonHash(cell + float2(0.0, 1.0));
    float d = moonHash(cell + float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y) * 2.0 - 1.0;
}

static float2 moonHash2(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

static float2 moonPatchUV(float2 uv, float2 cellVertex, thread float2x2& rot) {
    // Integer mixing gives the CPU and GPU the same rotations, including at negative cells.
    uint2 cell = uint2(int2(cellVertex));
    uint key = (cell.x * 0x8da6b343u) ^ (cell.y * 0xd8163841u);
    key = (key ^ (key >> 16u)) * 0x7feb352du;
    key = (key ^ (key >> 15u)) * 0x846ca68bu;
    key ^= key >> 16u;
    float2 h = float2(float(key & 65535u), float(key >> 16u)) / 65536.0;
    float angle = h.x * 6.2831853;
    float2 turn = float2(cos(angle), sin(angle));
    rot = float2x2(float2(turn.x, turn.y), float2(-turn.y, turn.x));
    return rot * uv + float2(h.y, fract(h.x * 7.31 + h.y * 3.17));
}

static void moonPatchWeights(float2 uv, thread float2& v1, thread float2& v2, thread float2& v3, thread float3& w) {
    float2 skewed = float2x2(float2(1.0, 0.0), float2(-0.57735027, 1.15470054)) * (uv * 3.464);
    float2 base = floor(skewed);
    float3 bary = float3(fract(skewed), 0.0);
    bary.z = 1.0 - bary.x - bary.y;
    bool lower = bary.z > 0.0;
    w = lower ? float3(bary.z, bary.y, bary.x) : float3(-bary.z, 1.0 - bary.y, 1.0 - bary.x);
    v1 = lower ? base : base + float2(1.0, 1.0);
    v2 = lower ? base + float2(0.0, 1.0) : base + float2(1.0, 0.0);
    v3 = lower ? base + float2(1.0, 0.0) : base + float2(0.0, 1.0);
    w = w * w * w;
    w /= w.x + w.y + w.z;
}

static float moonGradientNoise(float2 p) {
    float2 cell = floor(p);
    float2 f = p - cell;
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = dot(moonHash2(cell) * 2.0 - 1.0, f);
    float b = dot(moonHash2(cell + float2(1.0, 0.0)) * 2.0 - 1.0, f - float2(1.0, 0.0));
    float c = dot(moonHash2(cell + float2(0.0, 1.0)) * 2.0 - 1.0, f - float2(0.0, 1.0));
    float d = dot(moonHash2(cell + float2(1.0, 1.0)) * 2.0 - 1.0, f - float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y) * 1.6;
}

static float moonMottle(float2 p, float footprint) {
    float sum = 0.0;
    float wavelength = 5.0;
    float amplitude = 0.05;
    for (int i = 0; i < 7; i++) {
        float visible = 1.0 - smoothstep(wavelength * 0.12, wavelength * 0.4, footprint);
        if (visible > 0.0) {
            sum += moonGradientNoise(p / wavelength) * amplitude * visible;
        }
        p = float2(0.8 * p.x + 0.6 * p.y, -0.6 * p.x + 0.8 * p.y) + 91.7;
        wavelength *= 2.7;
        amplitude *= 1.12;
    }
    return sum;
}

static uint regolithHash(int2 cell, uint seed) {
    uint2 p = uint2(cell);
    uint state = ((p.x * 1597334677u) ^ (p.y * 3812015801u) ^ seed) * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

static float3 regolithCorner(int2 id, float2 d, uint seed) {
    float k = max(0.5 - dot(d, d), 0.0);
    float h = float(regolithHash(id, seed) >> 16u) / 65536.0 * 4.0;
    float2 g = float2(abs(h - 2.0) - 1.0, abs(fmod(h + 1.0, 4.0) - 2.0) - 1.0);
    g *= rsqrt(dot(g, g));
    float ramp = dot(g, d);
    float k3 = k * k * k;
    return float3(k * g - 8.0 * ramp * d, k * ramp) * k3;
}

static float3 regolithNoise(float2 p, uint seed) {
    const float skew = 0.366025404;
    const float unskew = 0.211324865;
    float2 cell = floor(p + dot(p, float2(skew)));
    float2 d = p - (cell - dot(cell, float2(unskew)));
    float2 stepToMiddle = d.x > d.y ? float2(1, 0) : float2(0, 1);
    int2 id = int2(cell);
    return 70.0 * (regolithCorner(id, d, seed)
        + regolithCorner(id + int2(stepToMiddle), d - stepToMiddle + unskew, seed)
        + regolithCorner(id + int2(1), d - 1.0 + 2.0 * unskew, seed));
}

static float3 moonBroadSoil(float2 ground, float footprint) {
    const float2x2 turn = float2x2(float2(0.8, 0.6), float2(-0.6, 0.8));
    const float2 bend = float2(0.44, -0.31);
    float broadWeight = 1.0 - smoothstep(2.7, 9.0, footprint);
    if (broadWeight <= 0.0) return float3(0.0);
    float3 broad = regolithNoise(ground / 22.5 + float2(5.4, -8.6), 1823u);
    float3 field = float3(broad.xy * 0.009, broad.z * 0.066) * broadWeight;
    float fineWeight = 1.0 - smoothstep(0.60, 2.0, footprint);
    if (fineWeight > 0.0) {
        float2 p = turn * ground / 5.0 + bend * broad.z;
        float3 fine = regolithNoise(p, 8147u);
        float2 slope = fine.xy * turn + dot(fine.xy, bend) * broad.xy * (5.0 / 22.5);
        field += float3(slope * 0.012, fine.z * 0.043) * fineWeight;
    }
    return field;
}

static float4 moonDetailTap(texture2d<float> map, sampler s, float2 uv, float2 dx, float2 dy, float2 cellVertex) {
    float2x2 rot;
    float2 at = moonPatchUV(uv, cellVertex, rot);
    float4 texel = map.sample(s, at, gradient2d(rot * dx, rot * dy));
    float2 slope = (texel.rg * 2.0 - 1.0) * rot;
    return float4(slope, texel.b - 0.5, texel.a - 0.45);
}

static float4 moonDetail(texture2d<float> map, sampler s, float2 uv, float2 dx, float2 dy) {
    float2 v1, v2, v3;
    float3 w;
    moonPatchWeights(uv, v1, v2, v3, w);
    float4 sum = moonDetailTap(map, s, uv, dx, dy, v1) * w.x;
    if (w.y > 0.003) sum += moonDetailTap(map, s, uv, dx, dy, v2) * w.y;
    if (w.z > 0.003) sum += moonDetailTap(map, s, uv, dx, dy, v3) * w.z;
    float4 corrected = sum * rsqrt(dot(w, w));
    float retained = w.x + (w.y > 0.003 ? w.y : 0.0) + (w.z > 0.003 ? w.z : 0.0);
    corrected.w = sum.w / retained;
    return corrected;
}

static float3 moonCraterLayer(float2 p, float cell, float seed) {
    float2 q = p / cell;
    float2 id = floor(q);
    float occupancy = 0.38 + 0.24 * moonNoise(id * 0.083 + seed);
    float pick = moonHash(id + seed);
    if (pick > occupancy) return float3(0.0);
    float sizeRoll = moonHash(id + seed + 17.7);
    float radius = 0.07 * rsqrt(1.0 - 0.915 * sizeRoll);
    float2 jitter = float2(moonHash(id.yx + seed + 41.3), moonHash(id + seed + 73.1)) - 0.5;
    float2 d = q - (id + 0.5 + jitter * (1.0 - 3.1 * radius));
    float dist = length(d);
    float t = dist / radius;
    if (t >= 1.5) return float3(0.0);
    float age = moonHash(id.yx + seed + 91.7);
    float fresh = age * age * age * age;
    float steepness = mix(0.07, 0.4, fresh);
    float wall = t * (1.0 - smoothstep(0.75, 1.0, t));
    float apron = 0.55 * smoothstep(0.85, 1.0, t) * (1.0 - smoothstep(1.0, 1.5, t));
    float2 gradient = d / max(dist, 1e-5) * (steepness * (wall - apron));
    float bright = 0.3 * smoothstep(0.86, 1.0, fresh) * (1.0 - smoothstep(0.4, 1.5, t));
    return float3(gradient, bright);
}

static float3 moonCraterField(float2 p, float footprint) {
    float level = log2(max(footprint, 1e-3) * 6.0);
    float base = floor(level);
    float blend = level - base;
    float2 turned = float2(0.6 * p.x + 0.8 * p.y, -0.8 * p.x + 0.6 * p.y);
    float3 sum = float3(0.0);
    for (int i = 0; i < 4; i++) {
        float n = base + float(i);
        if (n < 1.0 || n > 9.0) continue;
        float weight = i == 0 ? 1.0 - blend : (i == 3 ? blend : 1.0);
        float cell = exp2(n);
        float3 a = moonCraterLayer(p, cell, n * 13.1);
        float3 b = moonCraterLayer(turned + cell * 0.37, cell * 1.31, n * 7.7 + 3.3);
        b.xy = float2(0.6 * b.x - 0.8 * b.y, 0.8 * b.x + 0.6 * b.y);
        sum += (a + b) * weight;
    }
    return sum;
}

#define SHADOW_ARGS constant ShadowFrame& sf [[buffer(4)]], depth2d<float> sm0 [[texture(2)]], depth2d<float> sm1 [[texture(3)]], depth2d<float> sm2 [[texture(4)]], depth2d<float> smm [[texture(5)]], depth2d<float> smc [[texture(10)]], sampler cmp [[sampler(1)]]
#define SUN_VISIBILITY(p, n) sunVisibility(sf, sm0, sm1, sm2, smm, smc, cmp, p, n, f.sunDir.xyz)
#define CONTACT_ARGS constant ContactUniforms& cu [[buffer(6)]]

/// Terrain: fine regolith detail and broader relief, all anchored in world metres (TERRAIN_SURFACE).
fragment float4 terrain_fragment(VSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS, CONTACT_ARGS,
                                 texture2d<float> detailMap [[texture(6)]], sampler detailSampler [[sampler(2)]]) {
    float3 meshNormal = normalize(in.normal);
    // World xz in metres (float keeps sub-millimetre precision within ~10 km of the origin)
    float2 groundPos = in.rel.xz + f.cameraPos.xz;
    float2 groundDx = dfdx(groundPos), groundDy = dfdy(groundPos);
    float footprint = sqrt(length(groundDx) * length(groundDy));
    float fineFade = 1.0 - smoothstep(0.045, 0.18, footprint);
    float mediumFade = 1.0 - smoothstep(0.36, 1.44, footprint);

    float4 fine = float4(0.0), medium = float4(0.0);
    if (fineFade > 0.0) {
        fine = moonDetail(detailMap, detailSampler, groundPos * FINE_PEBBLE_FREQUENCY,
                          groundDx * FINE_PEBBLE_FREQUENCY, groundDy * FINE_PEBBLE_FREQUENCY) * fineFade;
    }
    if (mediumFade > 0.0) {
        medium = moonDetail(detailMap, detailSampler, groundPos * MEDIUM_PEBBLE_FREQUENCY + float2(0.37, 0.11),
                            groundDx * MEDIUM_PEBBLE_FREQUENCY, groundDy * MEDIUM_PEBBLE_FREQUENCY) * mediumFade;
    }
    float2 materialSlope = medium.xy * (0.45 * MOON_SLOPE_RANGE);
    float tone = fine.z * 0.6 + medium.z * 0.38 + medium.w * 0.12;
    float widestPixel = max(length(groundDx), length(groundDy));
    float3 soil = moonBroadSoil(groundPos, widestPixel);
    materialSlope += soil.xy;
    tone += soil.z;

    float3 sunDir = f.sunDir.xyz;
    float meshNdotL = max(dot(meshNormal, sunDir), 0.0);
    float sunGroundLength = max(length(sunDir.xz), 1e-4);
    float2 sunAlong = sunDir.xz / sunGroundLength;
    float3 craterlets = moonCraterField(groundPos, widestPixel);
    float2 broadSlope = materialSlope + craterlets.xy;
    float terminatorSlope = meshNdotL / sunGroundLength;
    broadSlope = moonLimitSlope(broadSlope, sunAlong, 0.5 * terminatorSlope + 0.02);
    broadSlope = moonLimitSlope(broadSlope, -sunAlong, 0.8 * terminatorSlope + 0.08);
    float grazing = mix(0.7, 1.0, smoothstep(0.03, 0.4, meshNdotL));
    float2 grainSlope = fine.xy * (0.8 * MOON_SLOPE_RANGE * grazing);
    float2 slope = broadSlope + moonLimitSlope(grainSlope, sunAlong, 0.4 * terminatorSlope + 0.03);
    float3 n = normalize(meshNormal - float3(slope.x, 0.0, slope.y) * max(meshNormal.y, 0.3));

    tone += moonMottle(groundPos, footprint);
    float3 albedo = MOON_SOIL_COLOR * max(1.0 + tone + craterlets.z, 0.15);

    float3 v = normalize(-in.viewRel);
    float sunVis = dot(meshNormal, sunDir) > -0.02 ? SUN_VISIBILITY(in.rel, meshNormal) : 1.0;
    return float4(shadeRegolith(f, albedo, n, v, sunVis, float3(0.0), contactLight(cu, in.rel, meshNormal)), 1.0);
}

// --- Rocks (instanced prototypes, MoonMaterial rock variant) ---
constant float3 MOON_ROCK_COLOR = float3(0.108, 0.100, 0.090);

struct RockInstance {
    float4x4 model;         // chunk-local transform of a unit-footprint prototype
    float4 color;           // rgb tint, a = how deep the rock sits in the soil (prototype y units)
};

struct RockVSOut {
    float4 position [[position]];
    float3 rel;
    float3 viewRel;
    float3 normal;
    float3 tint;
    float2 footing;         // metres above the rock's soil line, footprint diameter in metres
};

vertex RockVSOut rock_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                             const device packed_float3* positions [[buffer(0)]],
                             const device packed_float3* normals [[buffer(1)]],
                             constant FrameUniforms& f [[buffer(2)]],
                             constant DrawUniforms& d [[buffer(3)]],
                             const device RockInstance* rocks [[buffer(5)]]) {
    RockInstance r = rocks[iid];
    float4x4 m = d.model * r.model;
    float3 c0 = m[0].xyz, c1 = m[1].xyz, c2 = m[2].xyz;
    // Cofactor matrix = inverse transpose up to scale: keeps normals right under non-uniform scale
    float3x3 cof = float3x3(cross(c1, c2), cross(c2, c0), cross(c0, c1));
    RockVSOut o;
    float3 rel = (m * float4(float3(positions[vid]), 1.0)).xyz;
    o.rel = rel;
    o.normal = normalize(cof * float3(normals[vid]));
    o.tint = r.color.rgb;
    o.footing = float2((float3(positions[vid]).y - r.color.a) * length(c1), 0.5 * (length(c0) + length(c2)));
    o.position = curvedClip(f, rel, d.flags.x, o.viewRel);
    return o;
}

vertex float4 rock_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 const device packed_float3* positions [[buffer(0)]],
                                 constant ShadowPassUniforms& s [[buffer(2)]],
                                 constant DrawUniforms& d [[buffer(3)]],
                                 const device RockInstance* rocks [[buffer(5)]]) {
    float3 p = (d.model * (rocks[iid].model * float4(float3(positions[vid]), 1.0))).xyz;
    float2 fc = p.xz - s.warp.xy;
    p.y -= dot(fc, fc) * s.warp.z;
    return s.lightViewProj * float4(p, 1.0);
}

/// Rocks: triplanar stone detail so every face gets undistorted relief (ROCK_SURFACE).
fragment float4 rock_fragment(RockVSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS, CONTACT_ARGS,
                              texture2d<float> stoneMap [[texture(7)]], sampler detailSampler [[sampler(2)]]) {
    float3 meshNormal = normalize(in.normal);
    float3 weights = pow(abs(meshNormal), float3(4.0));
    weights /= weights.x + weights.y + weights.z;
    float3 rockPos = (in.rel + f.cameraPos.xyz) * 2.4;
    float4 sideX = stoneMap.sample(detailSampler, rockPos.zy);
    float4 top = stoneMap.sample(detailSampler, rockPos.xz + float2(0.31, 0.67));
    float4 sideZ = stoneMap.sample(detailSampler, rockPos.xy + float2(0.59, 0.23));
    float2 slopeX = sideX.rg * 2.0 - 1.0;
    float2 slopeY = top.rg * 2.0 - 1.0;
    float2 slopeZ = sideZ.rg * 2.0 - 1.0;
    float3 bump = float3(0.0, slopeX.y, slopeX.x) * weights.x
                + float3(slopeY.x, 0.0, slopeY.y) * weights.y
                + float3(slopeZ.x, slopeZ.y, 0.0) * weights.z;
    bump -= meshNormal * dot(bump, meshNormal);
    float3 n = normalize(meshNormal - bump * (MOON_SLOPE_RANGE * 0.7));

    float tone = dot(weights, float3(sideX.b, top.b, sideZ.b)) - 0.5;
    float cavity = 1.0 - dot(weights, float3(sideX.a, top.a, sideZ.a));
    float3 bareRock = MOON_ROCK_COLOR * max(1.0 + (tone * 1.1 - cavity * 0.24), 0.15);
    float3 dusted = MOON_SOIL_COLOR * max(1.0 + tone * 0.5, 0.15);
    float3 albedo = mix(bareRock, dusted, smoothstep(0.6, 0.97, meshNormal.y) * 0.6) * in.tint;

    // Where the rock meets the ground: soil banked against the foot (a ragged line, broken up by
    // the stone's own relief) and the crease above it closing off the light.
    float2 occlusion = float2(1.0);
    float strength = cu.params.x;
    if (strength > 0.0) {
        float lift = in.footing.x, size = in.footing.y;
        float ragged = lift + (tone * 0.9 - cavity * 0.5) * (0.05 * size);
        float fillet = strength * (1.0 - smoothstep(0.0, 0.035 * size + 0.006, ragged));
        albedo = mix(albedo, dusted * 0.96, fillet * 0.9);
        n = normalize(mix(n, float3(0.0, 1.0, 0.0), fillet * 0.55));
        float crease = strength * (1.0 - smoothstep(-0.02 * size, 0.2 * size, lift));
        occlusion = float2(1.0 - 0.32 * crease, 1.0 - 0.7 * crease);
    }

    float3 v = normalize(-in.viewRel);
    float sunVis = dot(meshNormal, f.sunDir.xyz) > -0.02 ? SUN_VISIBILITY(in.rel, meshNormal) : 1.0;
    return float4(shadeRegolith(f, albedo, n, v, sunVis, meshNormal, occlusion), 1.0);
}

fragment float4 mesh_fragment(VSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]],
                              constant DrawUniforms& d [[buffer(3)]], SHADOW_ARGS) {
    if (d.flags.y > 0.5) {
        return float4(d.emissive.rgb, d.color.a);
    }
    float3 n = normalize(in.normal);
    float3 v = normalize(-in.viewRel);
    float3 l = f.sunDir.xyz;
    float3 brdf = d.color.rgb / PI_F;
    float sunVis = dot(n, l) > 0.0 ? SUN_VISIBILITY(in.rel, n) : 1.0;
    float3 lit = brdf * (f.sunDir.w * sunVis * max(dot(n, l), 0.0)
                         + f.earthDir.w * max(dot(n, f.earthDir.xyz), 0.0)
                         + f.params0.y * f.params1.z + 0.02);
    return float4(lit + d.emissive.rgb, d.color.a);
}

// --- Raised pebbles (pebbleRelief.ts + MoonMaterial MOON_PEBBLE_STONE) ---
struct PebbleUniforms {
    float4 eye;      // world camera position
    float4 params;   // projection, time, relief strength
};

struct PebbleVSOut {
    float4 position [[position]];
    float3 rel;
    float3 viewRel;
    float3 normal;
    float3 world;
    float3 chipSurface;   // albedo, exposed fraction, mineral exposure
};

static float3 chipPosition(const device float* s, float3 position, float3 normal, constant PebbleUniforms& pu,
                           thread float3& surfaceNormal, thread float3& chipSurface) {
    float4 ground = float4(s[0], s[1], s[2], s[3]);
    float4 form = float4(s[4], s[5], s[6], s[7]);
    float4 bed = float4(s[8], s[9], s[10], s[11]);
    float3 profile = float3(s[12], s[13], s[14]);
    float strength = pu.params.z;
    float2x2 turn = float2x2(float2(form.y, form.z), float2(-form.z, form.y));
    float2 axes = ground.w * profile.xy;
    float2 delta = turn * (position.xz * axes);
    float range = distance(ground.xyz, pu.eye.xyz);
    float pixels = max(axes.x, axes.y) * pu.params.x / max(0.001, range);
    // Scale lengths by the square root so projected area follows the coverage fade
    float relief = sqrt(smoothstep(1.25, 3.0, pixels) * smoothstep(0.0, 0.30, pu.params.y - form.w));
    delta *= relief;
    float exposed = (position.y * strength - bed.w) * form.x * relief;
    float ny = normal.y / max(form.x * strength, ground.w * 0.015);
    float2 nxz = turn * (normal.xz / axes) - bed.xy * ny;
    surfaceNormal = normalize(float3(nxz.x, ny, nxz.y));
    chipSurface = float3(bed.z, clamp(exposed / form.x, 0.0, 1.0), profile.z);
    return ground.xyz + float3(delta.x, dot(bed.xy, delta) + exposed, delta.y);
}

vertex PebbleVSOut pebble_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 const device packed_float3* positions [[buffer(0)]],
                                 const device packed_float3* normals [[buffer(1)]],
                                 constant FrameUniforms& f [[buffer(2)]],
                                 constant DrawUniforms& d [[buffer(3)]],
                                 const device float* stones [[buffer(5)]],
                                 constant PebbleUniforms& pu [[buffer(7)]]) {
    PebbleVSOut o;
    float3 n, surface;
    float3 world = chipPosition(stones + iid * 15, float3(positions[vid]), float3(normals[vid]), pu, n, surface);
    float3 rel = world - f.cameraPos.xyz;
    o.rel = rel;
    o.world = world;
    o.normal = n;
    o.chipSurface = surface;
    o.position = curvedClip(f, rel, d.flags.x, o.viewRel);
    return o;
}

vertex float4 pebble_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   const device packed_float3* positions [[buffer(0)]],
                                   const device packed_float3* normals [[buffer(1)]],
                                   constant ShadowPassUniforms& s [[buffer(2)]],
                                   constant DrawUniforms& d [[buffer(3)]],
                                   const device float* stones [[buffer(5)]],
                                   constant PebbleUniforms& pu [[buffer(7)]]) {
    float3 n, surface;
    float3 world = chipPosition(stones + iid * 15, float3(positions[vid]), float3(normals[vid]), pu, n, surface);
    float3 p = world + d.model[3].xyz;   // model translation = -camera (camera-relative)
    float2 fc = p.xz - s.warp.xy;
    p.y -= dot(fc, fc) * s.warp.z;
    return s.lightViewProj * float4(p, 1.0);
}

fragment float4 pebble_fragment(PebbleVSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS, CONTACT_ARGS,
                                texture2d<float> chipDetail [[texture(7)]], sampler detailSampler [[sampler(2)]]) {
    float3 meshNormal = normalize(in.normal);
    float3 planes = pow(abs(meshNormal), float3(4.0));
    planes /= planes.x + planes.y + planes.z;
    float exposure = in.chipSurface.z;
    float3 p = in.world * mix(6.8, 4.0, exposure);
    float4 sideX = chipDetail.sample(detailSampler, p.zy + float2(0.43, 0.19));
    float4 top = chipDetail.sample(detailSampler, p.xz);
    float4 sideZ = chipDetail.sample(detailSampler, p.xy + float2(0.12, 0.71));
    float4 grit = sideX * planes.x + top * planes.y + sideZ * planes.z;
    float3 bump = float3(0.0, sideX.g - 0.5, sideX.r - 0.5) * planes.x
                + float3(top.r - 0.5, 0.0, top.g - 0.5) * planes.y + float3(sideZ.r - 0.5, sideZ.g - 0.5, 0.0) * planes.z;
    bump -= meshNormal * dot(bump, meshNormal);
    float3 n = normalize(meshNormal - bump * (2.0 * MOON_SLOPE_RANGE * mix(0.39, 0.91, exposure)));
    float dust = smoothstep(0.18, 0.96, meshNormal.y) * (0.64 - 0.29 * exposure + 0.12 * (1.0 - grit.a));
    float3 stone = mix(MOON_ROCK_COLOR * 0.95, MOON_SOIL_COLOR * 1.12, dust);
    float3 albedo = stone * (0.81 + 0.46 * in.chipSurface.x) * (1.0 + (grit.b - 0.5) * mix(0.74, 1.25, exposure))
        * mix(0.93, 1.0, grit.a) * mix(0.88, 1.0, smoothstep(0.0, 0.26, in.chipSurface.y));
    // Where the stone meets the soil: dust banked against its foot, and a crease that closes off
    // the light just above it. chipSurface.y is the height above the soil line (fraction of the stone).
    float2 occlusion = contactLight(cu, in.rel, meshNormal);
    float bounce = 1.0;
    float strength = cu.params.x;
    if (strength > 0.0) {
        float lift = in.chipSurface.y;
        float fillet = strength * (1.0 - smoothstep(0.0, 0.07, lift + (grit.b - 0.5) * 0.06));
        albedo = mix(albedo, MOON_SOIL_COLOR * (1.0 + (grit.b - 0.5) * 0.5), fillet * 0.85);
        n = normalize(mix(n, float3(0.0, 1.0, 0.0), fillet * 0.5));
        float crease = strength * (1.0 - smoothstep(0.0, 0.2, lift));
        occlusion *= float2(1.0 - 0.3 * crease, 1.0 - 0.7 * crease);
        bounce = occlusion.y;
    }
    float3 v = normalize(-in.viewRel);
    float sunVis = dot(meshNormal, f.sunDir.xyz) > -0.02 ? SUN_VISIBILITY(in.rel, meshNormal) : 1.0;
    float3 lit = shadeRegolith(f, albedo, n, v, sunVis, meshNormal, occlusion);
    // Sunlit dust reflects a little light onto the neighbour-facing rock faces
    lit += albedo / PI_F * float3(1.0, 0.95, 0.88) * (max(f.sunDir.y, 0.0) * f.params1.z) * (0.30 - 0.18 * max(meshNormal.y, 0.0)) * bounce;
    return float4(lit, 1.0);
}

// --- Contact halos: the soil right around a raised pebble sees less of the sun-lit world ---
struct PebbleContactVSOut {
    float4 position [[position]];
    float2 q;                     // footprint coordinates (1 = the stone's outline along its long axis)
    float2 sunward [[flat]];      // direction to the sun in the same coordinates
    float3 shape [[flat]];        // soil-line radius, halo width, strength
};

vertex PebbleContactVSOut pebble_contact_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                                constant FrameUniforms& f [[buffer(2)]],
                                                const device float* stones [[buffer(5)]],
                                                constant PebbleUniforms& pu [[buffer(7)]]) {
    const device float* s = stones + iid * 15;
    float4 ground = float4(s[0], s[1], s[2], s[3]);
    float4 form = float4(s[4], s[5], s[6], s[7]);
    float4 bed = float4(s[8], s[9], s[10], s[11]);
    float2 profile = float2(s[12], s[13]);
    // The same growth as the stone itself (chipPosition)
    float2x2 turn = float2x2(float2(form.y, form.z), float2(-form.z, form.y));
    float2 axes = ground.w * profile;
    float range = distance(ground.xyz, pu.eye.xyz);
    float pixels = max(axes.x, axes.y) * pu.params.x / max(0.001, range);
    float relief = sqrt(smoothstep(1.25, 3.0, pixels) * smoothstep(0.0, 0.30, pu.params.y - form.w));
    // Prototypes span x in [-1, 1], z in about [-0.8, 0.8], y in [0, 1]; the soil line cuts them at y = buried
    const float2 extent = float2(1.0, 0.8);
    float buried = clamp(bed.w / max(pu.params.z, 1e-3), 0.0, 1.0);
    float rim = buried < 0.5 ? 1.0 : sqrt(max(1.0 - (2.0 * buried - 1.0) * (2.0 * buried - 1.0), 0.0));
    float footprint = max(0.5 * (axes.x + axes.y * extent.y) * rim, 1e-4);
    float exposed = max(pu.params.z - bed.w, 0.0) * form.x;
    // A taller stone hides more of the sky from the soil next to it, and from further away
    float steep = exposed / footprint;
    float width = clamp(1.3 * steep, 0.2, 1.3) * rim;
    float strength = 0.42 * saturate(steep * 1.6) * relief * relief * (1.0 - smoothstep(18.0, 30.0, range));

    float2 corner = float2((vid & 1u) != 0u ? 1.0 : -1.0, (vid & 2u) != 0u ? 1.0 : -1.0);
    float2 q = corner * (rim + width) * extent * 1.03;
    float2 delta = turn * (q * axes) * relief;
    float3 world = ground.xyz + float3(delta.x, dot(bed.xy, delta), delta.y);
    PebbleContactVSOut o;
    float3 viewRel;
    curvedClip(f, world - f.cameraPos.xyz, 1.0, viewRel);
    // Pulled 0.4 % towards the eye: wins the depth test against its own ground without moving on screen
    o.position = f.viewProj * float4(viewRel * 0.996, 1.0);
    o.q = q / extent;
    float sunLength = max(length(f.sunDir.xz), 1e-4);
    float2 local = (f.sunDir.xz / sunLength) * turn / (axes * extent);   // v * M = transpose(M) * v
    o.sunward = local / max(length(local), 1e-6);
    o.shape = float3(rim, max(width, 1e-3), strength > 0.004 ? strength : 0.0);
    if (o.shape.z <= 0.0) o.position = float4(0.0, 0.0, -1.0, 1.0);   // nothing to draw: clip the quad away
    return o;
}

fragment float4 pebble_contact_fragment(PebbleContactVSOut in [[stage_in]]) {
    float r = length(in.q);
    float t = saturate((r - in.shape.x) / in.shape.y);
    float halo = in.shape.z * (1.0 - t) * (1.0 - t);
    // The stone's sunlit face throws light back onto the soil in front of it
    float away = 0.5 - 0.5 * dot(in.q / max(r, 1e-3), in.sunward);
    halo *= mix(0.45, 1.0, away);
    return float4(float3(1.0 - halo), 1.0);
}

// --- Lander model (CurvedStandardMaterial: matte, roughness 0.9, no metal) ---
struct ModelVSOut {
    float4 position [[position]];
    float3 rel;
    float3 viewRel;
    float3 normal;
    float2 uv;
};

vertex ModelVSOut model_vertex(uint vid [[vertex_id]],
                               const device packed_float3* positions [[buffer(0)]],
                               const device packed_float3* normals [[buffer(1)]],
                               constant FrameUniforms& f [[buffer(2)]],
                               constant DrawUniforms& d [[buffer(3)]],
                               const device packed_float2* uvs [[buffer(6)]]) {
    ModelVSOut o;
    float3 rel = (d.model * float4(float3(positions[vid]), 1.0)).xyz;
    o.rel = rel;
    float3 c0 = d.model[0].xyz, c1 = d.model[1].xyz, c2 = d.model[2].xyz;
    o.normal = normalize(float3x3(cross(c1, c2), cross(c2, c0), cross(c0, c1)) * float3(normals[vid]));
    o.uv = float2(uvs[vid]);
    o.position = curvedClip(f, rel, d.flags.x, o.viewRel);
    return o;
}

fragment float4 model_fragment(ModelVSOut in [[stage_in]], bool front [[front_facing]],
                               constant FrameUniforms& f [[buffer(2)]], constant DrawUniforms& d [[buffer(3)]],
                               SHADOW_ARGS, texture2d<float> albedoMap [[texture(8)]], sampler linearRepeat [[sampler(2)]]) {
    float3 n = normalize(in.normal) * (front ? 1.0 : -1.0);   // double-sided panels
    float3 albedo = d.color.rgb;
    if (d.flags.z > 0.5) albedo *= albedoMap.sample(linearRepeat, in.uv).rgb;
    float3 v = normalize(-in.viewRel);
    float3 l = f.sunDir.xyz;
    float sunVis = dot(n, l) > 0.0 ? SUN_VISIBILITY(in.rel, n) : 1.0;
    // Lambert plus a faint broad sheen standing in for three's rough GGX lobe
    float3 h = normalize(l + v);
    float sheen = 0.04 * pow(max(dot(n, h), 0.0), 8.0);
    float3 lit = (albedo / PI_F + sheen) * f.sunDir.w * sunVis * max(dot(n, l), 0.0)
               + albedo / PI_F * (f.earthDir.w * max(dot(n, f.earthDir.xyz), 0.0) + f.params0.y * f.params1.z + 0.02);
    return float4(lit, 1.0);
}

// --- Apollo rover (MeshStandardMaterial finishes: GGX metal/rough, alpha-tested wire mesh) ---
struct RoverMaterial {
    float4 pbr;       // metalness, roughness, alphaTest, has alpha map
    float4 repeats;   // map repeat xy, alpha map repeat zw
};

fragment float4 rover_fragment(ModelVSOut in [[stage_in]], bool front [[front_facing]],
                               constant FrameUniforms& f [[buffer(2)]], constant DrawUniforms& d [[buffer(3)]],
                               constant RoverMaterial& m [[buffer(5)]], SHADOW_ARGS,
                               texture2d<float> albedoMap [[texture(8)]], texture2d<float> alphaMap [[texture(9)]],
                               sampler linearRepeat [[sampler(2)]]) {
    // three.js UVs start at the bottom of the image
    if (m.pbr.w > 0.5) {
        float2 uv = in.uv * m.repeats.zw;
        if (alphaMap.sample(linearRepeat, float2(uv.x, 1.0 - uv.y)).g < m.pbr.z) discard_fragment();
    }
    float3 albedo = d.color.rgb;
    if (d.flags.z > 0.5) {
        float2 uv = in.uv * m.repeats.xy;
        albedo *= albedoMap.sample(linearRepeat, float2(uv.x, 1.0 - uv.y)).rgb;
    }
    float3 n = normalize(in.normal) * (front ? 1.0 : -1.0);
    float3 v = normalize(-in.viewRel);
    float3 l = f.sunDir.xyz;
    float metal = m.pbr.x;
    float rough = clamp(m.pbr.y, 0.06, 1.0);
    float a = rough * rough;
    float3 diffuse = albedo * (1.0 - metal);
    float3 f0 = mix(float3(0.04), albedo, metal);
    float nv = max(dot(n, v), 1e-3);
    float nl = max(dot(n, l), 0.0);
    float3 h = normalize(l + v);
    float nh = max(dot(n, h), 0.0);
    float a2 = a * a;
    float dd = nh * nh * (a2 - 1.0) + 1.0;
    float D = a2 / (PI_F * dd * dd);
    float k = a * 0.5;
    float G = (nv / (nv * (1.0 - k) + k)) * (nl / (nl * (1.0 - k) + k));
    float3 F = f0 + (1.0 - f0) * pow(1.0 - max(dot(h, v), 0.0), 5.0);
    float3 spec = D * G * F / max(4.0 * nv * nl, 1e-3);
    float sunVis = nl > 0.0 ? SUN_VISIBILITY(in.rel, n) : 1.0;
    float3 lit = (diffuse / PI_F + spec) * f.sunDir.w * sunVis * nl;
    // Sunlit regolith below is the only big light source besides the sun: diffuse bounce
    // on down-facing surfaces and a grey horizon in reflections; the sky above is black.
    float3 groundRadiance = MOON_SOIL_COLOR * f.sunDir.w * max(f.sunDir.y, 0.0) / PI_F;
    lit += diffuse * groundRadiance * (0.5 - 0.5 * n.y);
    lit += diffuse / PI_F * (f.earthDir.w * max(dot(n, f.earthDir.xyz), 0.0) + f.params0.y * f.params1.z + 0.02);
    float3 r = reflect(-v, n);
    float3 fr = f0 + (max(float3(1.0 - rough), f0) - f0) * pow(1.0 - nv, 5.0);
    float below = smoothstep(0.05, -0.25 - rough, r.y);
    lit += fr * groundRadiance * below;
    return float4(lit, 1.0);
}

// --- Fullscreen passes ---
struct FSOut { float4 position [[position]]; float2 ndc; float2 uv; };

vertex FSOut fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    FSOut o;
    o.ndc = p * 2.0 - 1.0;
    o.position = float4(o.ndc, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float3 srgbToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

fragment float4 sky_fragment(FSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]],
                             texture2d<float> stars [[texture(0)]], texture2d<float> earthTex [[texture(1)]],
                             sampler s [[sampler(0)]]) {
    float4 h = f.invViewProj * float4(in.ndc, 1.0, 1.0);
    float3 dir = normalize(h.xyz / h.w);

    // Milky Way sphere rotated PI/2 about X (CelestialSystem): world = Rx(PI/2) * local,
    // so local = (x, z, -y). three.js SphereGeometry UVs: phi = atan2(z, -x) in [0, 2PI).
    // Undo the travel curvature rotation: world direction -> sky-local direction
    float4 q = float4(-f.skyRotation.xyz, f.skyRotation.w);
    float3 local = dir + 2.0 * cross(q.xyz, cross(q.xyz, dir) + q.w * dir);
    float3 sd = float3(local.x, local.z, -local.y);
    float u = atan2(sd.z, -sd.x) / (2.0 * PI_F);  // repeat addressing wraps negatives
    float v = acos(clamp(sd.y, -1.0, 1.0)) / PI_F;
    float3 color = srgbToLinear(stars.sample(s, float2(u, v)).rgb) * f.params1.w;

    // Sun disc and halo
    float3 l = f.sunDir.xyz;
    float cosSun = dot(dir, l);
    float sunAngle = acos(clamp(cosSun, -1.0, 1.0));
    float sunRadius = 0.01;
    float fade = f.params1.z;
    color += float3(1.0, 0.97, 0.9) * 60.0 * fade * (1.0 - smoothstep(sunRadius * 0.9, sunRadius * 1.05, sunAngle));
    color += float3(1.0, 0.95, 0.85) * fade * (0.6 * exp(-sunAngle / 0.02) + 0.05 * exp(-sunAngle / 0.12));

    // Earth: lit sphere, day texture
    float3 e = f.earthDir.xyz;
    float earthRadius = 0.0375;
    float earthAngle = acos(clamp(dot(dir, e), -1.0, 1.0));
    if (earthAngle < earthRadius) {
        float3 up = abs(e.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0);
        float3 right = normalize(cross(up, e));
        float3 eup = cross(e, right);
        float2 q = float2(dot(dir - e, right), dot(dir - e, eup)) / earthRadius;
        float z = sqrt(max(1.0 - dot(q, q), 0.0));
        float3 sn = normalize(q.x * right + q.y * eup - z * e);   // sphere normal facing viewer
        float lon = atan2(q.x, z) / (2.0 * PI_F) + 0.5;
        float lat = 0.5 - asin(clamp(q.y, -1.0, 1.0)) / PI_F;
        float3 albedo = srgbToLinear(earthTex.sample(s, float2(fract(lon + 0.3 * f.params1.y / 600.0), lat)).rgb);
        float diffuse = max(dot(sn, l), 0.0);
        float edge = 1.0 - smoothstep(earthRadius * 0.97, earthRadius, earthAngle);
        float3 earthColor = albedo * diffuse * 3.0 + float3(0.02, 0.04, 0.08) * diffuse;
        color = mix(color, earthColor, edge);
    }
    return float4(color, 1.0);
}

// --- Bloom (stand-in for three's UnrealBloomPass: threshold 0.85, strength 0.5) ---
fragment float4 bloom_prefilter(FSOut in [[stage_in]], texture2d<float> src [[texture(0)]], sampler s [[sampler(0)]],
                                constant float4& p [[buffer(0)]]) {
    float2 t = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = 0.25 * (src.sample(s, in.uv + t * float2(-0.5, -0.5)).rgb + src.sample(s, in.uv + t * float2(0.5, -0.5)).rgb
                     + src.sample(s, in.uv + t * float2(-0.5, 0.5)).rgb + src.sample(s, in.uv + t * float2(0.5, 0.5)).rgb);
    float lum = dot(c, float3(0.299, 0.587, 0.114));
    float a = smoothstep(p.x, p.x + 0.01, lum);
    return float4(min(c * a, float3(64.0)), 1.0);
}

fragment float4 bloom_down(FSOut in [[stage_in]], texture2d<float> src [[texture(0)]], sampler s [[sampler(0)]]) {
    float2 t = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = src.sample(s, in.uv).rgb * 0.5
        + 0.125 * (src.sample(s, in.uv + t * float2(-1, -1)).rgb + src.sample(s, in.uv + t * float2(1, -1)).rgb
                 + src.sample(s, in.uv + t * float2(-1, 1)).rgb + src.sample(s, in.uv + t * float2(1, 1)).rgb);
    return float4(c, 1.0);
}

fragment float4 bloom_up(FSOut in [[stage_in]], texture2d<float> src [[texture(0)]], sampler s [[sampler(0)]],
                         constant float4& p [[buffer(0)]]) {
    float2 t = 1.0 / float2(src.get_width(), src.get_height());
    float3 c = src.sample(s, in.uv).rgb * 4.0;
    c += 2.0 * (src.sample(s, in.uv + t * float2(-1, 0)).rgb + src.sample(s, in.uv + t * float2(1, 0)).rgb
              + src.sample(s, in.uv + t * float2(0, -1)).rgb + src.sample(s, in.uv + t * float2(0, 1)).rgb);
    c += src.sample(s, in.uv + t * float2(-1, -1)).rgb + src.sample(s, in.uv + t * float2(1, -1)).rgb
       + src.sample(s, in.uv + t * float2(-1, 1)).rgb + src.sample(s, in.uv + t * float2(1, 1)).rgb;
    return float4(c / 16.0 * p.x, 1.0);
}

static float3 RRTAndODTFit(float3 v) {
    float3 a = v * (v + 0.0245786) - 0.000090537;
    float3 b = v * (0.983729 * v + 0.4329510) + 0.238081;
    return a / b;
}

// d(RRTAndODTFit)/dv (ToneCurve.acesSlope)
static float RRTAndODTSlope(float v) {
    float num = v * (v + 0.0245786) - 0.000090537;
    float den = v * (0.983729 * v + 0.4329510) + 0.238081;
    return ((2.0 * v + 0.0245786) * den - num * (2.0 * 0.983729 * v + 0.4329510)) / (den * den);
}

// The SDR curve up to the knee, then a shoulder that rolls off towards the display peak
// (in multiples of SDR white) instead of 1. Mirrors ToneCurve.extended in QuietMoonCore.
static float3 toneCurve(float3 v, float peak) {
    float3 sdr = RRTAndODTFit(v);
    if (peak <= 1.0) return sdr;
    const float knee = 0.25;
    float y0 = RRTAndODTFit(float3(knee)).x;
    float range = peak - y0;
    float3 hdr = y0 + range * (1.0 - exp(-RRTAndODTSlope(knee) * max(v - knee, 0.0) / range));
    float w = min((peak - 1.0) / 0.5, 1.0);
    return select(sdr, mix(sdr, hdr, w), v > knee);
}

/// p.x = display peak in multiples of SDR white (1 = SDR target), p.y = extra HDR exposure.
fragment float4 tonemap_fragment(FSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]],
                                 constant float4& p [[buffer(0)]],
                                 texture2d<float> hdr [[texture(0)]], texture2d<float> bloom [[texture(1)]],
                                 sampler s [[sampler(0)]]) {
    float3 color = hdr.sample(s, in.uv).rgb + bloom.sample(s, in.uv).rgb * 0.5;
    const float3x3 ACESInputMat = float3x3(float3(0.59719, 0.07600, 0.02840),
                                           float3(0.35458, 0.90834, 0.13383),
                                           float3(0.04823, 0.01566, 0.83777));
    const float3x3 ACESOutputMat = float3x3(float3(1.60475, -0.10208, -0.00327),
                                            float3(-0.53108, 1.10813, -0.07276),
                                            float3(-0.07367, -0.00605, 1.07602));
    float peak = max(p.x, 1.0);
    color *= f.params1.x / 0.6 * p.y;
    color = ACESInputMat * color;
    color = toneCurve(color, peak);
    color = ACESOutputMat * color;
    return float4(clamp(color, 0.0, peak), 1.0);
}

/// Copies (and, when the sizes differ, bilinearly scales) a finished image into the target,
/// clamped to 0...p.x (the display peak).
fragment float4 copy_fragment(FSOut in [[stage_in]], constant float4& p [[buffer(0)]],
                              texture2d<float> src [[texture(0)]], sampler s [[sampler(0)]]) {
    return float4(clamp(src.sample(s, in.uv).rgb, 0.0, p.x), 1.0);
}
"""#
