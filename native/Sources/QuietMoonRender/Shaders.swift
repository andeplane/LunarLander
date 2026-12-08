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
};

struct DrawUniforms {
    float4x4 model;         // local -> camera-relative world
    float4 color;           // rgb albedo, a = opacity
    float4 emissive;        // rgb emissive radiance
    float4 flags;           // x = curvature on, y = unlit
};

struct ShadowFrame {
    float4x4 matrix[4];     // camera-relative world -> shadow texture space (3 terrain cascades + moving map)
    float4 warp[4];         // xy = curvature centre (camera-relative xz), z = 1/(2R) or 0, w = active
    float4 texel;           // world size of a texel per cascade (x, y, z) and the moving map (w)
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
                           depth2d<float> mm, sampler cmp, float3 p, float3 n) {
    float vis = 1.0;
    float blendOut = 1.0;   // how much of the result still comes from coarser cascades
    float accumulated = 0.0;
    for (int i = 0; i < 3; i++) {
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

static float3 shadeRegolith(constant FrameUniforms& f, float3 albedo, float3 n, float3 v, float sunVis) {
    float3 l = f.sunDir.xyz;
    float3 e = f.earthDir.xyz;
    float backscatter = f.params0.z, surge = f.params0.w;
    float3 brdf = albedo / PI_F;
    float3 sun = float3(1.0) * (f.sunDir.w * sunVis) * max(dot(n, l), 0.0) * regolithResponse(n, v, l, backscatter, surge);
    float3 earth = float3(0.667, 0.733, 0.8) * f.earthDir.w * max(dot(n, e), 0.0) * regolithResponse(n, v, e, backscatter, surge);
    float3 ambient = float3(1.0, 0.96, 0.9) * (f.params0.y * f.params1.z);
    return brdf * (sun + earth + ambient);
}

// Value noise for broad soil mottling (stand-in until the full MoonMaterial port).
static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}
static float valueNoise(float2 p) {
    float2 i = floor(p), fr = fract(p);
    float2 u = fr * fr * (3.0 - 2.0 * fr);
    float a = hash21(i), b = hash21(i + float2(1, 0)), c = hash21(i + float2(0, 1)), d = hash21(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 2.0 - 1.0;
}
static float mottle(float2 g, float footprint) {
    float tone = 0.0;
    float amp = 0.10;
    float wavelength = 160.0;
    for (int i = 0; i < 6; i++) {
        float fade = 1.0 - smoothstep(wavelength * 0.12, wavelength * 0.5, footprint);
        tone += amp * fade * valueNoise(g / wavelength + float2(i * 17.1, i * 3.7));
        wavelength *= 0.42;
        amp *= 0.72;
    }
    return tone;
}

#define SHADOW_ARGS constant ShadowFrame& sf [[buffer(4)]], depth2d<float> sm0 [[texture(2)]], depth2d<float> sm1 [[texture(3)]], depth2d<float> sm2 [[texture(4)]], depth2d<float> smm [[texture(5)]], sampler cmp [[sampler(1)]]

fragment float4 terrain_fragment(VSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS) {
    float3 n = normalize(in.normal);
    float2 ground = in.rel.xz + f.cameraPos.xz;
    float2 gdx = dfdx(ground), gdy = dfdy(ground);
    float footprint = sqrt(length(gdx) * length(gdy));
    float tone = mottle(ground, footprint);
    float3 albedo = MOON_SOIL_COLOR * max(1.0 + tone, 0.15);
    float3 v = normalize(-in.viewRel);
    float sunVis = dot(n, f.sunDir.xyz) > -0.02 ? sunVisibility(sf, sm0, sm1, sm2, smm, cmp, in.rel, n) : 1.0;
    return float4(shadeRegolith(f, albedo, n, v, sunVis), 1.0);
}

// --- Rocks (instanced prototypes, MoonMaterial rock variant) ---
constant float3 MOON_ROCK_COLOR = float3(0.108, 0.100, 0.090);

struct RockInstance {
    float4x4 model;         // chunk-local transform of a unit-footprint prototype
    float4 color;           // rgb tint
};

struct RockVSOut {
    float4 position [[position]];
    float3 rel;
    float3 viewRel;
    float3 normal;
    float3 tint;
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

fragment float4 rock_fragment(RockVSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS) {
    float3 n = normalize(in.normal);
    // Bare rock (average detail-map cavity) with dust settled on faces that point up
    float3 bare = MOON_ROCK_COLOR * 0.88;
    float3 albedo = mix(bare, MOON_SOIL_COLOR, smoothstep(0.6, 0.97, n.y) * 0.6) * in.tint;
    float3 v = normalize(-in.viewRel);
    float sunVis = dot(n, f.sunDir.xyz) > -0.02 ? sunVisibility(sf, sm0, sm1, sm2, smm, cmp, in.rel, n) : 1.0;
    return float4(shadeRegolith(f, albedo, n, v, sunVis), 1.0);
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
    float sunVis = dot(n, l) > 0.0 ? sunVisibility(sf, sm0, sm1, sm2, smm, cmp, in.rel, n) : 1.0;
    float3 lit = brdf * (f.sunDir.w * sunVis * max(dot(n, l), 0.0)
                         + f.earthDir.w * max(dot(n, f.earthDir.xyz), 0.0)
                         + f.params0.y * f.params1.z + 0.02);
    return float4(lit + d.emissive.rgb, d.color.a);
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

    // Milky Way sphere rotated PI/2 about X (CelestialSystem), three.js sphere UVs.
    float3 sd = float3(dir.x, -dir.z, dir.y);
    float u = atan2(sd.z, -sd.x) / (2.0 * PI_F) + 0.5;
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

fragment float4 tonemap_fragment(FSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]],
                                 texture2d<float> hdr [[texture(0)]], texture2d<float> bloom [[texture(1)]],
                                 sampler s [[sampler(0)]]) {
    float3 color = hdr.sample(s, in.uv).rgb + bloom.sample(s, in.uv).rgb * 0.5;
    const float3x3 ACESInputMat = float3x3(float3(0.59719, 0.07600, 0.02840),
                                           float3(0.35458, 0.90834, 0.13383),
                                           float3(0.04823, 0.01566, 0.83777));
    const float3x3 ACESOutputMat = float3x3(float3(1.60475, -0.10208, -0.00327),
                                            float3(-0.53108, 1.10813, -0.07276),
                                            float3(-0.07367, -0.00605, 1.07602));
    color *= f.params1.x / 0.6;
    color = ACESInputMat * color;
    color = RRTAndODTFit(color);
    color = ACESOutputMat * color;
    return float4(saturate(color), 1.0);
}
"""#
