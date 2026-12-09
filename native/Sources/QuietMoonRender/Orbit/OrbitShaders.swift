// Metal shaders for the orbital descent mode: the Moon seen from orbit down to
// touchdown (port of src/orbit/FlightTerrain.ts and the GLSL half of
// src/orbit/geology.ts), the star backdrop (LunarBackdrop.ts) with a sun and
// an Earth, the LM, its descent plume (DescentPlume.ts), the RCS jets
// (RCSJets.ts) and the coast path of the orbit map.
//
// Compiled at runtime into its own library. The geology constants are written
// into the source from OrbitGeology, the way geology.ts builds its GLSL.

import Foundation
import QuietMoonCore

/// The orbit shader library source for this geology atlas.
func orbitShaderSource(geology: OrbitGeology) -> String {
    func f(_ value: Double) -> String { String(format: "%.12f", value) }
    var heightCalls = "", materialCalls = ""
    for (index, layer) in OrbitGeology.layers.enumerated() {
        let geometry = "atlas, gs, n, w, \(f(layer.frequency)), float2(\(f(layer.c)), \(f(layer.s))), "
            + "float2(\(f(layer.u)), \(f(layer.v))), \(3 * index)u, \(f(layer.amplitude))"
        heightCalls += "    h += geoHeightLayer(\(geometry));\n"
        materialCalls += "    geoMaterialLayer(\(geometry), \(f(layer.gain)), \(f(layer.tint)), footprint, height, albedo, gradient);\n"
    }
    let size = Double(OrbitGeology.size)
    let replacements: [(String, String)] = [
        ("@GEO_BLEND@", f(OrbitGeology.blend)),
        ("@GEO_MEAN_HEIGHT@", f(geology.meanHeight)),
        ("@GEO_MEAN_TINT@", f(geology.meanTint)),
        ("@GEO_MAX_LOD@", f(log2(size))),
        ("@GEO_TEXELS_PER_RADIUS@", f(size / OrbitConstants.moonRadius)),
        ("@MOON_RADIUS@", f(OrbitConstants.moonRadius)),
        ("@TERRAIN_MIN@", f(OrbitGeology.minHeight)),
        ("@TERRAIN_MAX@", f(OrbitGeology.maxHeight)),
        ("@HEIGHT_LAYERS@", heightCalls),
        ("@MATERIAL_LAYERS@", materialCalls),
    ]
    var source = orbitShaderTemplate
    for (key, value) in replacements { source = source.replacingOccurrences(of: key, with: value) }
    return source
}

private let orbitShaderTemplate = #"""
#include <metal_stdlib>
using namespace metal;

constant float ORBIT_PI = 3.14159265358979;
constant float ORBIT_TAU = 6.28318530717959;

struct OrbitFrame {
    float4x4 viewProj;   // projection * camera rotation; positions are inertial, relative to the eye
    float4 camRight;     // xyz = camera right (inertial), w = tan(fovY / 2) * aspect
    float4 camUp;        // xyz = camera up, w = tan(fovY / 2)
    float4 camBack;      // xyz = camera +Z (towards the viewer)
    float4 sunDir;       // xyz = direction to the sun, w = sun intensity
    float4 earthDir;     // xyz = direction to the Earth, w = earthshine intensity
    float4 craftUp;      // xyz = local vertical at the craft, w = moonshine reaching it from below
    float4 params;       // x = simulation seconds, y = star brightness, z = craft ambient, w = sunlight on the craft (0..1)
    float4 viewport;     // xy = target size in pixels
    float4x4 shadow;     // eye-relative inertial -> craft shadow map clip space
    float4 shadowInfo;   // x = 1 when the craft shadow map is valid, y = texel size in uv, z = metres per uv unit
    float4 ground;       // rgb = radiance of the sunlit ground below the craft, w = Milky Way lift
};

struct OrbitTerrain {
    float4x4 patchToClip;
    float4 axisRight;    // patch -> inertial, columns
    float4 axisUp;
    float4 axisForward;
    float4 grid;         // xy = first sector (cos, sin), z = grid scale, w = grid exponent
    float4 eye;          // x = eye altitude above the mean radius
    float4 sun;          // patch frame, w = intensity
    float4 earth;        // patch frame, w = earthshine intensity
    float4 phase;        // xyz = eye position modulo 64 m
    float4 craft;        // xyz = craft in the patch frame (raised 1.8 m), w = 1 when it casts its shadow
    float4 tune;         // x = ambient, y = albedo gain, z = backscatter, w = opposition surge
    float4 tune2;        // x = has albedo map, y = grain strength, z = craft shadow map valid, w = Seeliger cap
    float4x4 craftShadow; // patch frame (eye-relative) -> craft shadow map clip space
    float4 shadowInfo;   // y = texel size in uv, z = metres per uv unit
    float4 glow;         // xyz = engine light in the patch frame, w = its strength
    float4 blast;        // xyz = point on the ground under the engine (patch frame), w = dust blast strength
    float4 time;         // x = seconds, y = 1 when the baked regolith detail map is bound, zw = ground metres at the eye (mod 64)
};

struct OrbitDraw {
    float4x4 model;      // local -> inertial relative to the eye
    float4 color;
    float4 params;       // model: x = has texture, y = metalness, z = roughness, w = foil crinkle. jet: x = gain
};

struct OrbitPlume {
    float4x4 model;      // nozzle -> inertial relative to the eye
    float4 right;        // camera axes in nozzle space
    float4 up;
    float4 eye;
    float4 params;       // x = nozzle radius, y = reach, z = power, w = flow
    float4 tune;         // x = haze gain, y = core gain, z = number of slices
};

struct OrbitLine {
    float4 color;        // linear rgb, a = opacity
    float4 params;       // x = width in pixels
};

// --- Fullscreen backdrop: stars, sun and Earth ---
struct OrbitFSOut { float4 position [[position]]; float2 ndc; };

vertex OrbitFSOut orbit_fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    OrbitFSOut o;
    o.ndc = p * 2.0 - 1.0;
    o.position = float4(o.ndc, 0.0, 1.0);
    return o;
}

static float3 orbitSrgbToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

// Equirectangular lookup used by the web backdrop and the albedo globe. Image row 0 is north.
static float2 orbitGlobeUV(float3 n) {
    return float2(atan2(-n.z, n.x) / ORBIT_TAU + 0.5, 0.5 - asin(clamp(n.y, -1.0, 1.0)) / ORBIT_PI);
}

static float3 orbitGlobeSample(texture2d<float> image, sampler s, float2 uv) {
    float2 dx = dfdx(uv), dy = dfdy(uv);
    // Longitude wraps at the antimeridian: keep the seam off the coarsest mip.
    dx.x -= floor(dx.x + 0.5);
    dy.x -= floor(dy.x + 0.5);
    return image.sample(s, uv, gradient2d(dx, dy)).rgb;
}

fragment float4 orbit_backdrop_fragment(OrbitFSOut in [[stage_in]], constant OrbitFrame& f [[buffer(0)]],
                                        texture2d<float> stars [[texture(0)]], texture2d<float> earthTex [[texture(1)]],
                                        sampler s [[sampler(0)]]) {
    float3 dir = normalize(f.camRight.xyz * (in.ndc.x * f.camRight.w) + f.camUp.xyz * (in.ndc.y * f.camUp.w) - f.camBack.xyz);
    float3 sky = orbitSrgbToLinear(orbitGlobeSample(stars, s, orbitGlobeUV(dir)));
    // Lift the faint haze of the Milky Way more than the stars, which are bright already
    float skyLuma = dot(sky, float3(0.2126, 0.7152, 0.0722));
    float3 color = sky * (f.params.y * (1.0 + f.ground.w * exp(-skyLuma * 24.0)));

    // Sun: a small hard disc, a corona that falls off fast, and thin streaks like a lens would add
    float3 l = f.sunDir.xyz;
    float sunAngle = acos(clamp(dot(dir, l), -1.0, 1.0));
    float sunRadius = 0.0065;
    color += float3(1.0, 0.97, 0.9) * 40.0 * (1.0 - smoothstep(sunRadius * 0.85, sunRadius * 1.1, sunAngle));
    color += float3(1.0, 0.95, 0.86) * (0.8 * exp(-sunAngle / 0.012) + 0.09 * exp(-sunAngle / 0.06) + 0.010 * exp(-sunAngle / 0.32));
    float sunDepth = -dot(l, f.camBack.xyz);
    if (sunDepth > 0.05) {
        // Straight on screen, in units of half the view height
        float2 sunNdc = float2(dot(l, f.camRight.xyz) / (sunDepth * f.camRight.w), dot(l, f.camUp.xyz) / (sunDepth * f.camUp.w));
        float2 sp = (in.ndc - sunNdc) * float2(f.camRight.w / f.camUp.w, 1.0);
        float streaks = exp(-abs(sp.y) / 0.0028) * exp(-abs(sp.x) / 0.16) + 0.5 * exp(-abs(sp.x) / 0.0028) * exp(-abs(sp.y) / 0.07);
        color += float3(1.0, 0.93, 0.82) * (0.16 * streaks);
    }

    // Earth: a lit sphere with the day map
    float3 e = f.earthDir.xyz;
    float earthRadius = 0.0375;
    float earthAngle = acos(clamp(dot(dir, e), -1.0, 1.0));
    if (earthAngle < earthRadius) {
        float3 pole = abs(e.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
        float3 right = normalize(cross(pole, e));
        float3 eup = cross(e, right);
        float2 q = float2(dot(dir - e, right), dot(dir - e, eup)) / earthRadius;
        float z = sqrt(max(1.0 - dot(q, q), 0.0));
        float3 sn = normalize(q.x * right + q.y * eup - z * e);
        float lon = atan2(q.x, z) / ORBIT_TAU + 0.5;
        float lat = 0.5 - asin(clamp(q.y, -1.0, 1.0)) / ORBIT_PI;
        float3 albedo = orbitSrgbToLinear(earthTex.sample(s, float2(fract(lon + 0.3 * f.params.x / 600.0), lat)).rgb);
        float diffuse = max(dot(sn, l), 0.0);
        float edge = 1.0 - smoothstep(earthRadius * 0.97, earthRadius, earthAngle);
        float3 earthColor = albedo * diffuse * 3.0 + float3(0.02, 0.04, 0.08) * diffuse;
        color = mix(color, earthColor, edge);
    }
    return float4(color, 1.0);
}

// --- Geology atlas (terrainGeologyGLSL in src/orbit/geology.ts) ---
// One fetch supplies height (r), tangent-space slopes (g, b) and lithology (a).
// Displacement always reads mip zero; shading averages terrain finer than a pixel.
constant float GEO_MEAN_HEIGHT = @GEO_MEAN_HEIGHT@;
constant float GEO_MEAN_TINT = @GEO_MEAN_TINT@;
constant float GEO_MOON_RADIUS = @MOON_RADIUS@;

struct GeologySurface { float height; float albedo; float3 normal; };
struct GeoTaps { float4 a; float4 b; float4 c; };

static float3 geoWeights(float3 n) {
    float3 w = n * n;
    w *= w;
    return w / dot(w, float3(1.0));
}

static float2 geoUV(float2 p, float2 rotation, float2 offset) {
    return float2(dot(p, rotation), dot(p, float2(-rotation.y, rotation.x))) + offset;
}

static uint geoHash(int2 cell, uint seed) {
    uint2 c = uint2(cell + int2(65536));
    uint h = (seed * 0x9E3779B9u) ^ (c.x * 0x85EBCA6Bu) ^ (c.y * 0xC2B2AE35u);
    h ^= h >> 16u; h *= 0x7FEB352Du;
    h ^= h >> 15u; h *= 0x846CA68Bu;
    h ^= h >> 16u;
    return h;
}

static float2 geoGradient(float4 texel, float2 rotation) {
    return float2(dot(texel.yz, float2(rotation.x, -rotation.y)), dot(texel.yz, rotation.yx));
}

// Normalized seam weights and their derivatives along one axis: (w0, w1, dw0, dw1).
static float4 geoBlend(float fr) {
    const float B = @GEO_BLEND@;
    float t = clamp((fr - 0.5 + B) / (2.0 * B), 0.0, 1.0);
    float s = t * t * (3.0 - 2.0 * t), ds = 3.0 * t * (1.0 - t) / B;
    float norm = length(float2(1.0 - s, s)), cube = norm * norm * norm;
    return float4((1.0 - s) / norm, s / norm, -s * ds / cube, (1.0 - s) * ds / cube);
}

// Height, slope (d/dq) and albedo of a layer whose tile-sized cells each show
// the atlas under a hashed rotation and offset (stochastic() in OrbitGeology).
static float4 geoStochastic(texture2d<float> atlas, sampler gs, float2 q, uint seed, float lod) {
    const float4 mean = float4(GEO_MEAN_HEIGHT, 0.0, 0.0, GEO_MEAN_TINT);
    // The last mip level is the atlas mean: a layer this far below a pixel is flat.
    if (lod >= @GEO_MAX_LOD@) return mean;
    float2 g = q - 0.5;
    float2 cell = floor(g);
    float2 fr = g - cell;
    float4 bx = geoBlend(fr.x), by = geoBlend(fr.y);
    float4 sum = float4(0.0);
    for (int k = 0; k < 4; k++) {
        int2 d = int2(k & 1, k >> 1);
        float wx = d.x == 0 ? bx.x : bx.y, dwx = d.x == 0 ? bx.z : bx.w;
        float wy = d.y == 0 ? by.x : by.y, dwy = d.y == 0 ? by.z : by.w;
        float weight = wx * wy;
        if (weight <= 0.0) continue;
        uint h = geoHash(int2(cell) + d, seed);
        uint spin = h * 0x2C1B3C6Du;
        float angle = float(spin >> 8u) / 16777216.0 * ORBIT_TAU;
        float2 rotation = float2(cos(angle), sin(angle));
        float2 offset = float2(float(h & 0xFFFFu), float(h >> 16u)) / 65536.0;
        float4 t = atlas.sample(gs, geoUV(fr - float2(d), rotation, offset), level(lod));
        float anomaly = t.r - GEO_MEAN_HEIGHT;
        float2 slope = weight * geoGradient(t, rotation) + anomaly * float2(dwx * wy, wx * dwy);
        sum += float4(weight * anomaly, slope.x, slope.y, weight * (t.a - GEO_MEAN_TINT));
    }
    return sum + mean;
}

// Triplanar taps. Shading may skip projections whose blend weight is negligible; geometry never does.
static GeoTaps geoSamples(texture2d<float> atlas, sampler gs, float3 n, float3 w, float freq, float2 rotation,
                          float2 phase, uint seed, float lod, float cutoff) {
    const float4 mean = float4(GEO_MEAN_HEIGHT, 0.0, 0.0, GEO_MEAN_TINT);
    float3 p = n * freq;
    GeoTaps t;
    t.a = mean; t.b = mean; t.c = mean;
    if (w.x > cutoff) t.a = geoStochastic(atlas, gs, geoUV(p.zy, rotation, phase + float2(n.x < 0.0 ? 0.413 : 0.0, 0.0)), seed, lod);
    if (w.y > cutoff) t.b = geoStochastic(atlas, gs, geoUV(p.xz, rotation, phase + float2(0.213, n.y < 0.0 ? 0.757 : 0.327)), seed + 1u, lod);
    if (w.z > cutoff) t.c = geoStochastic(atlas, gs, geoUV(p.xy, rotation, phase + float2(n.z < 0.0 ? 0.192 : 0.609, 0.194)), seed + 2u, lod);
    return t;
}

static float geoHeightLayer(texture2d<float> atlas, sampler gs, float3 n, float3 w, float freq, float2 rotation,
                            float2 phase, uint seed, float amplitude) {
    GeoTaps t = geoSamples(atlas, gs, n, w, freq, rotation, phase, seed, 0.0, -1.0);
    return amplitude * dot(w, float3(t.a.r, t.b.r, t.c.r));
}

static float orbitTerrainHeight(texture2d<float> atlas, sampler gs, float3 n) {
    float3 w = geoWeights(n);
    float h = 0.0;
@HEIGHT_LAYERS@
    return clamp(h, @TERRAIN_MIN@, @TERRAIN_MAX@);
}

static void geoMaterialLayer(texture2d<float> atlas, sampler gs, float3 n, float3 w, float freq, float2 rotation,
                             float2 phase, uint seed, float amplitude, float gain, float tint, float footprint,
                             thread float& height, thread float& albedo, thread float3& gradient) {
    float lod = log2(max(1.0, footprint * freq * @GEO_TEXELS_PER_RADIUS@));
    GeoTaps t = geoSamples(atlas, gs, n, w, freq, rotation, phase, seed, lod, 0.002);
    float3 heights = amplitude * float3(t.a.r, t.b.r, t.c.r);
    float h = dot(w, heights);
    height += h;
    albedo += tint * (dot(w, float3(t.a.a, t.b.a, t.c.a)) - 1.0);
    float2 ga = geoGradient(t.a, rotation), gb = geoGradient(t.b, rotation), gc = geoGradient(t.c, rotation);
    gradient += gain * (w.x * float3(0.0, ga.y, ga.x) + w.y * float3(gb.x, 0.0, gb.y) + w.z * float3(gc.x, gc.y, 0.0));
    // Chain rule for normalized fourth-power weights on the unit sphere.
    float3 n2 = n * n;
    gradient += (4.0 / GEO_MOON_RADIUS) * n * n2 * (heights - h) / dot(n2, n2);
}

static GeologySurface sampleTerrainGeology(texture2d<float> atlas, sampler gs, float3 n, float footprint) {
    float3 w = geoWeights(n);
    float3 gradient = float3(0.0);
    float height = 0.0, albedo = 1.0;
@MATERIAL_LAYERS@
    float3 tangential = gradient - n * dot(n, gradient);
    GeologySurface s;
    s.height = height;
    s.albedo = albedo;
    s.normal = normalize(n - tangential / (1.0 + height / GEO_MOON_RADIUS));
    return s;
}

// --- Terrain: one continuous polar grid centred beneath the eye (FlightTerrain.ts) ---
struct OrbitTerrainVSOut {
    float4 position [[position]];
    float3 patchDatum;
    float3 patchRadial;
    float vertexHeight;
};

vertex OrbitTerrainVSOut orbit_terrain_vertex(uint vid [[vertex_id]],
                                              const device packed_float3* positions [[buffer(0)]],
                                              constant OrbitTerrain& u [[buffer(1)]],
                                              texture2d<float> atlas [[texture(0)]], sampler gs [[sampler(0)]]) {
    float3 position = float3(positions[vid]);
    float arc = u.grid.z * (exp(position.y * u.grid.w) - 1.0) / GEO_MOON_RADIUS;
    float sinHalf = sin(0.5 * arc);
    float2 first = u.grid.xy;
    float2 heading = float2x2(float2(first.x, first.y), float2(-first.y, first.x)) * position.xz;
    OrbitTerrainVSOut o;
    o.patchRadial = float3(heading.x * sin(arc), cos(arc), heading.y * sin(arc));
    // cos(arc) - 1 loses all precision at metre scale on a lunar-sized sphere.
    o.patchDatum = float3(GEO_MOON_RADIUS * o.patchRadial.x, -u.eye.x - 2.0 * GEO_MOON_RADIUS * sinHalf * sinHalf,
                          GEO_MOON_RADIUS * o.patchRadial.z);
    float3x3 patchToWorld = float3x3(u.axisRight.xyz, u.axisUp.xyz, u.axisForward.xyz);
    o.vertexHeight = orbitTerrainHeight(atlas, gs, patchToWorld * o.patchRadial);
    o.position = u.patchToClip * float4(o.patchDatum + o.patchRadial * o.vertexHeight, 1.0);
    return o;
}

// Lommel-Seeliger style response of regolith (Shaders.swift regolithResponse).
static float orbitRegolithResponse(float3 n, float3 v, float3 l, float backscatter, float surgeAmount, float cap) {
    float nl = max(dot(n, l), 0.0);
    float nv = max(dot(n, v), 0.0);
    float seeliger = min(2.0 / (nl + nv + 0.04), cap);
    float phaseAngle = acos(clamp(dot(v, l), -1.0, 1.0));
    float surge = 1.0 + surgeAmount * exp(-phaseAngle / 0.3);
    float phase = 1.0 - 0.3 * backscatter * smoothstep(0.6, 2.6, phaseAngle);
    return mix(1.0, seeliger, backscatter) * surge * phase;
}

static float regolithGrain(texture2d<float> regolith, sampler s, float3 coords, float3 weights) {
    return dot(weights, float3(regolith.sample(s, coords.yz).r, regolith.sample(s, coords.zx).r, regolith.sample(s, coords.xy).r));
}

// One octave of the surface game's baked regolith detail map (rg = slopes, b = tone), laid flat
// on the ground around the eye: adds its relief as a height gradient in the patch frame and
// returns its tone around zero.
static float orbitDetailLayer(texture2d<float> map, sampler s, float2 uv, float gain, thread float3& gradient) {
    float4 texel = map.sample(s, uv);
    float2 slope = texel.rg * 2.0 - 1.0;
    gradient += gain * float3(slope.x, 0.0, slope.y);
    return texel.b - 0.5;
}

static float orbitHash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float orbitValueNoise(float2 p) {
    float2 cell = floor(p), fr = p - cell;
    fr = fr * fr * (3.0 - 2.0 * fr);
    return mix(mix(orbitHash21(cell), orbitHash21(cell + float2(1.0, 0.0)), fr.x),
               mix(orbitHash21(cell + float2(0.0, 1.0)), orbitHash21(cell + float2(1.0, 1.0)), fr.x), fr.y);
}

// Sixteen points on a disc (golden-angle spiral) for the soft shadow of the craft.
static float2 orbitDiscTap(int i, float turn) {
    float r = sqrt((float(i) + 0.5) / 16.0);
    float a = float(i) * 2.39996323 + turn;
    return r * float2(cos(a), sin(a));
}

static float orbitScreenNoise(float2 pixel) {
    return fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715))));
}

// How much of the sun the craft hides from a point of the ground: the shadow map is an
// orthographic view along the sunlight, so it reaches any distance below the craft, and
// the penumbra widens with that distance like the real one (the sun is half a degree wide).
static float orbitCraftShadow(depth2d<float> map, sampler s, float3 clip, float alongSun, float2 info, float2 pixel) {
    float2 uv = float2(0.5 + 0.5 * clip.x, 0.5 - 0.5 * clip.y);
    float radius = (0.02 + 0.0047 * alongSun) / info.y;
    if (any(uv < float2(-radius)) || any(uv > float2(1.0 + radius))) return 0.0;
    float turn = ORBIT_TAU * orbitScreenNoise(pixel);
    float hidden = 0.0;
    for (int i = 0; i < 16; i++) {
        float2 at = uv + orbitDiscTap(i, turn) * max(radius, 0.75 * info.x);
        float d = map.sample(s, at);
        hidden += (d < 0.9999 && d < clip.z - 0.004) ? 1.0 : 0.0;
    }
    return hidden / 16.0;
}

fragment float4 orbit_terrain_fragment(OrbitTerrainVSOut in [[stage_in]], constant OrbitTerrain& u [[buffer(1)]],
                                       texture2d<float> atlas [[texture(0)]], texture2d<float> albedoMap [[texture(1)]],
                                       texture2d<float> regolith [[texture(2)]],
                                       depth2d<float> craftShadowMap [[texture(3)]],
                                       texture2d<float> detailMap [[texture(4)]],
                                       sampler gs [[sampler(0)]], sampler globeSampler [[sampler(1)]],
                                       sampler grainSampler [[sampler(2)]], sampler shadowSampler [[sampler(3)]]) {
    float3x3 patchToWorld = float3x3(u.axisRight.xyz, u.axisUp.xyz, u.axisForward.xyz);
    float3 n = normalize(in.patchRadial);
    float3 worldNormal = patchToWorld * n;
    float3 surface = in.patchDatum + n * in.vertexHeight;   // relative to the eye, patch frame
    float distanceToEye = length(surface);
    float3 sdx = dfdx(surface), sdy = dfdy(surface);
    float footprint = max(length(sdx), length(sdy));
    GeologySurface geology = sampleTerrainGeology(atlas, gs, worldNormal, footprint);

    float3 base = orbitGlobeSample(albedoMap, globeSampler, orbitGlobeUV(worldNormal));
    float3 rock = (u.tune2.x > 0.5 ? base : float3(0.31)) * geology.albedo;
    float3 normal = transpose(patchToWorld) * geology.normal;

    // Regolith grain close to the eye, anchored in world metres
    float3 coords = u.phase.xyz + patchToWorld * surface;
    float3 weights = worldNormal * worldNormal;
    weights *= weights;
    weights /= dot(weights, float3(1.0));
    float coarse = regolithGrain(regolith, grainSampler, coords / 64.0, weights);
    float fine = regolithGrain(regolith, grainSampler, coords / 4.0, weights);
    float fineAmount = 1.0 - smoothstep(0.08, 1.5, footprint);
    float strength = (1.0 - smoothstep(1700.0, 4500.0, distanceToEye)) * u.tune2.y;
    float detail = (coarse - 0.5) * 0.75 + (fine - 0.5) * fineAmount * 0.28;
    float grainHeight = strength * ((coarse - 0.5) * 0.115 + (fine - 0.5) * fineAmount * 0.007);
    float ghx = dfdx(grainHeight), ghy = dfdy(grainHeight);
    if (distanceToEye < 4500.0) {
        if (u.time.y > 0.5) {
            // Close to the ground the surface game's baked regolith relief takes over from the
            // photo grain: three octaves (21 m, 8 m and 2.9 m tiles, whole repeats per 64 m).
            float mediumFade = (1.0 - smoothstep(0.15, 0.9, footprint)) * u.tune2.y;
            float midFade = (1.0 - smoothstep(0.05, 0.35, footprint)) * u.tune2.y;
            float fineFade = (1.0 - smoothstep(0.012, 0.09, footprint)) * u.tune2.y;
            float3 gradient = float3(0.0);
            float tone = 0.0;
            // Metres across the ground, anchored to it (the renderer adds up the eye's travel)
            float2 ground = u.time.zw + surface.xz;
            float2 turned = float2(0.8 * ground.x - 0.6 * ground.y, 0.6 * ground.x + 0.8 * ground.y);
            if (mediumFade > 0.0) tone += 0.38 * mediumFade * orbitDetailLayer(detailMap, grainSampler, ground * 0.046875 + float2(0.37, 0.11), 0.5 * mediumFade, gradient);
            if (midFade > 0.0) {
                // Turned 36.87 degrees (a 3-4-5 triangle keeps whole repeats per 64 m) so the octaves never line up
                float3 g = float3(0.0);
                tone += 0.42 * midFade * orbitDetailLayer(detailMap, grainSampler, turned * 0.15625 + float2(0.19, 0.61), 0.6 * midFade, g);
                gradient += float3(0.8 * g.x + 0.6 * g.z, 0.0, -0.6 * g.x + 0.8 * g.z);
            }
            if (fineFade > 0.0) tone += 0.6 * fineFade * orbitDetailLayer(detailMap, grainSampler, ground * 0.34375 + float2(0.53, 0.29), 0.9 * fineFade, gradient);
            // The photo grain stays as a soft mottle; its screen-space bump is no longer needed
            rock *= max(1.0 + (detail * 0.45 + tone) * strength, 0.15);
            float3 slope = gradient - normal * dot(normal, gradient);
            // Under a low sun, limit how far the fine relief may lean away from the light, or it
            // breaks into black specks (the surface game's moonLimitSlope)
            float3 sunward = u.sun.xyz - normal * dot(normal, u.sun.xyz);
            float sunFlat = length(sunward);
            if (sunFlat > 1e-4) {
                sunward /= sunFlat;
                float limit = 0.45 * max(dot(normal, u.sun.xyz), 0.0) / sunFlat + 0.03;
                float away = max(dot(slope, sunward), 0.0);
                slope -= sunward * (away - limit * away / (limit + away));
            }
            normal = normalize(normal - slope);
        } else {
            rock *= 1.0 + detail * strength;
            float3 perturbation = ghx * cross(sdy, normal) + ghy * cross(normal, sdx);
            float determinant = dot(sdx, cross(sdy, normal));
            normal = normalize(abs(determinant) * normal - sign(determinant) * perturbation);
        }
    }

    float3 v = normalize(-surface);
    float3 l = u.sun.xyz;
    float3 e = u.earth.xyz;
    float backscatter = u.tune.z, surge = u.tune.w, cap = u.tune2.w;
    float sunLight = u.sun.w * max(dot(normal, l), 0.0) * orbitRegolithResponse(normal, v, l, backscatter, surge, cap);
    // The vehicle's shadow, cast along the sunlight onto the actual relief.
    float3 toCraft = u.craft.xyz - surface;
    float alongSun = dot(toCraft, l);
    if (u.craft.w > 0.5 && alongSun > 0.0) {
        if (u.tune2.z > 0.5) {
            if (alongSun < 420.0) {
                float3 clip = (u.craftShadow * float4(surface, 1.0)).xyz;
                float hidden = orbitCraftShadow(craftShadowMap, shadowSampler, clip, alongSun, u.shadowInfo.yz, in.position.xy);
                sunLight *= 1.0 - 0.94 * hidden * (1.0 - smoothstep(160.0, 420.0, alongSun));
            }
        } else if (alongSun < 70.0) {
            // No shadow map (the model is missing): the web's soft disc
            float separation = length(toCraft - l * alongSun);
            float shadow = (1.0 - smoothstep(1.6, 2.5 + alongSun * 0.018, separation)) * (1.0 - smoothstep(28.0, 70.0, alongSun));
            sunLight *= 1.0 - 0.64 * shadow;
        }
    }
    float3 earthLight = float3(0.667, 0.733, 0.8)
        * (u.earth.w * max(dot(normal, e), 0.0) * orbitRegolithResponse(normal, v, e, backscatter, surge, cap));
    float3 ambient = float3(1.0, 0.96, 0.9) * u.tune.x;
    float3 light = float3(sunLight) + earthLight + ambient;
    // The descent engine lights the ground under it during the last metres
    if (u.glow.w > 0.0) {
        float3 toGlow = u.glow.xyz - surface;
        float d2 = dot(toGlow, toGlow);
        if (d2 < 3600.0) {
            float facing = max(dot(normal, toGlow * rsqrt(max(d2, 1e-4))), 0.0);
            light += float3(1.0, 0.62, 0.36) * (u.glow.w * facing / (d2 + 6.0)) * (1.0 - smoothstep(1600.0, 3600.0, d2));
        }
    }
    float3 color = rock * (u.tune.y / ORBIT_PI) * light;
    // Dust driven out along the ground by the exhaust: a thin bright sheet of fast streaks
    // radiating from under the bell, as in the Apollo landing films
    if (u.blast.w > 0.0) {
        float3 fromBlast = surface - u.blast.xyz;
        float range = length(fromBlast);
        if (range < 70.0) {
            float bearing = atan2(fromBlast.z, fromBlast.x) / ORBIT_TAU;
            float flow = u.time.x * 17.0;
            float rays = orbitValueNoise(float2(bearing * 150.0, 3.7)) * 0.6 + orbitValueNoise(float2(bearing * 420.0, 9.1)) * 0.4;
            float gusts = orbitValueNoise(float2(bearing * 60.0, range * 0.55 - flow));
            float streaks = smoothstep(0.38, 0.8, rays) * (0.35 + 0.65 * gusts);
            float sheet = u.blast.w * exp(-range / 13.0) * smoothstep(0.2, 2.6, range) * (0.22 + 0.78 * streaks);
            // Lit from the side all through its depth, so it does not darken like the ground under a low sun
            float3 dust = float3(0.33, 0.32, 0.30) * (u.tune.y / ORBIT_PI) * (u.sun.w * (0.9 + 0.6 * max(dot(n, l), 0.0)) + u.tune.x);
            color = mix(color, dust, clamp(sheet, 0.0, 0.8));
        }
    }
    return float4(color, 1.0);
}

// --- Apollo LM ---
struct OrbitModelVSOut {
    float4 position [[position]];
    float3 rel;
    float3 normal;
    float3 local;
    float2 uv;
};

// Depth-only view of the craft from the sun (its own shadow map).
vertex float4 orbit_shadow_vertex(uint vid [[vertex_id]],
                                  const device packed_float3* positions [[buffer(0)]],
                                  constant OrbitDraw& d [[buffer(4)]]) {
    return d.model * float4(float3(positions[vid]), 1.0);
}

static float3 orbitHash33(float3 p) {
    p = fract(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx);
}

// Crinkled foil: flat facets a few centimetres across, each tilted its own way.
static float3 orbitFoilTilt(float3 p) {
    float3 cell = floor(p), fr = p - cell;
    float best = 8.0;
    float3 tilt = float3(0.0);
    for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float3 o = float3(x, y, z);
        float3 h = orbitHash33(cell + o);
        float3 d = o + h - fr;
        float dist = dot(d, d);
        if (dist < best) { best = dist; tilt = orbitHash33(cell + o + 17.0) * 2.0 - 1.0; }
    }
    return tilt;
}

static float orbitCraftSun(depth2d<float> map, sampler cmp, float3 clip, float texel) {
    float2 uv = float2(0.5 + 0.5 * clip.x, 0.5 - 0.5 * clip.y);
    if (any(uv < float2(0.0)) || any(uv > float2(1.0))) return 1.0;
    float lit = 0.0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        lit += map.sample_compare(cmp, uv + float2(x, y) * texel * 1.25, clip.z);
    }
    return lit / 9.0;
}

vertex OrbitModelVSOut orbit_model_vertex(uint vid [[vertex_id]],
                                          const device packed_float3* positions [[buffer(0)]],
                                          const device packed_float3* normals [[buffer(1)]],
                                          const device packed_float2* uvs [[buffer(2)]],
                                          constant OrbitFrame& f [[buffer(3)]],
                                          constant OrbitDraw& d [[buffer(4)]]) {
    OrbitModelVSOut o;
    float3 rel = (d.model * float4(float3(positions[vid]), 1.0)).xyz;
    o.rel = rel;
    o.local = float3(positions[vid]);
    float3 c0 = d.model[0].xyz, c1 = d.model[1].xyz, c2 = d.model[2].xyz;
    o.normal = normalize(float3x3(cross(c1, c2), cross(c2, c0), cross(c0, c1)) * float3(normals[vid]));
    o.uv = float2(uvs[vid]);
    o.position = f.viewProj * float4(rel, 1.0);
    return o;
}

fragment float4 orbit_model_fragment(OrbitModelVSOut in [[stage_in]], bool front [[front_facing]],
                                     constant OrbitFrame& f [[buffer(3)]], constant OrbitDraw& d [[buffer(4)]],
                                     texture2d<float> albedoMap [[texture(0)]], depth2d<float> shadowMap [[texture(1)]],
                                     sampler s [[sampler(0)]], sampler shadowCompare [[sampler(1)]]) {
    float3 meshNormal = normalize(in.normal) * (front ? 1.0 : -1.0);   // double-sided panels
    float3 n = meshNormal;
    float3 albedo = d.color.rgb;
    if (d.params.x > 0.5) albedo *= albedoMap.sample(s, in.uv).rgb;
    float metal = d.params.y, rough = clamp(d.params.z, 0.08, 1.0), crinkle = d.params.w;
    if (crinkle > 0.0) {
        // Thermal blanket: crumpled facets, larger folds under them
        float3 tilt = orbitFoilTilt(in.local * 21.0) * 0.5 + orbitFoilTilt(in.local * 6.5 + 5.3) * 0.5;
        float3x3 toWorld = float3x3(d.model[0].xyz, d.model[1].xyz, d.model[2].xyz);
        float3 bend = normalize(toWorld * tilt);
        n = normalize(n + crinkle * (bend - n * dot(bend, n)) * length(tilt));
    }
    float3 v = normalize(-in.rel);
    float3 l = f.sunDir.xyz;
    float nl = max(dot(n, l), 0.0);
    float nv = max(dot(n, v), 1e-3);

    // Sunlight, unless another part of the craft (or the Moon) is in the way
    float sunVis = f.params.w;
    if (f.shadowInfo.x > 0.5 && dot(meshNormal, l) > 0.0) {
        float3 clip = (f.shadow * float4(in.rel + meshNormal * 0.03, 1.0)).xyz;
        clip.z -= 0.0025;
        sunVis *= orbitCraftSun(shadowMap, shadowCompare, clip, f.shadowInfo.y);
    } else if (dot(meshNormal, l) <= 0.0) {
        sunVis = 0.0;
    }

    float3 diffuse = albedo * (1.0 - metal);
    float3 f0 = mix(float3(0.04), albedo, metal);
    float a = rough * rough, a2 = a * a;
    float3 h = normalize(l + v);
    float nh = max(dot(n, h), 0.0);
    float dd = nh * nh * (a2 - 1.0) + 1.0;
    float D = a2 / (ORBIT_PI * dd * dd);
    float k = a * 0.5;
    float G = (nv / (nv * (1.0 - k) + k)) * (nl / (nl * (1.0 - k) + k));
    float3 F = f0 + (1.0 - f0) * pow(1.0 - max(dot(h, v), 0.0), 5.0);
    float3 spec = min(D * G * F / max(4.0 * nv * nl, 1e-3), float3(2.5));
    float3 lit = (diffuse / ORBIT_PI + spec) * (f.sunDir.w * sunVis * nl);

    // The sunlit Moon below is the only other big light: it fills surfaces that face down
    // and shows as a grey horizon in anything shiny. The sky above is black.
    float3 up = f.craftUp.xyz;
    float3 ground = f.ground.rgb;
    lit += diffuse * ground * (0.5 - 0.5 * dot(n, up));
    float3 r = reflect(-v, n);
    float3 fr = f0 + (max(float3(1.0 - rough), f0) - f0) * pow(1.0 - nv, 5.0);
    float below = smoothstep(0.08 + 0.5 * rough, -0.12 - 0.6 * rough, dot(r, up));
    lit += fr * ground * below;
    // Earthshine and a trace of fill
    lit += (diffuse + 0.5 * f0 * metal) / ORBIT_PI
         * (float3(0.667, 0.733, 0.8) * (f.earthDir.w * max(dot(n, f.earthDir.xyz), 0.0)) + float3(f.params.z));
    return float4(lit, 1.0);
}

// --- Descent plume: camera-facing sections through the gas (DescentPlume.ts). Local aft is -Y. ---
struct OrbitPlumeVSOut {
    float4 position [[position]];
    float3 gas;
    float stepLength;
};

vertex OrbitPlumeVSOut orbit_plume_vertex(uint vid [[vertex_id]],
                                          const device packed_float3* positions [[buffer(0)]],
                                          constant OrbitFrame& f [[buffer(3)]],
                                          constant OrbitPlume& p [[buffer(4)]]) {
    float3 position = float3(positions[vid]);
    float reach = p.params.y;
    float spread = 1.25 + 0.38 * reach;
    float3 halfBox = float3(spread, 0.5 * reach, spread);
    float3 right = p.right.xyz, up = p.up.xyz, eye = p.eye.xyz;
    float depth = dot(abs(eye), halfBox);
    OrbitPlumeVSOut o;
    o.gas = float3(0.0, -halfBox.y, 0.0)
        + right * (dot(abs(right), halfBox) * position.x)
        + up * (dot(abs(up), halfBox) * position.y)
        + eye * (depth * position.z);
    o.stepLength = 2.0 * depth / p.tune.z;
    float4 rel = p.model * float4(o.gas * p.params.x, 1.0);
    o.position = f.viewProj * float4(rel.xyz, 1.0);
    return o;
}

fragment float4 orbit_plume_fragment(OrbitPlumeVSOut in [[stage_in]], constant OrbitPlume& p [[buffer(4)]]) {
    float reach = p.params.y, power = p.params.z, flow = p.params.w;
    float3 gas = in.gas;
    float aft = -gas.y;
    if (aft <= 0.0 || aft >= reach) discard_fragment();
    float spread = 1.0 + aft * 0.68;
    float radiusSquared = dot(gas.xz, gas.xz);
    if (radiusSquared >= spread * spread) discard_fragment();
    float progress = aft / max(reach, 1e-4);
    float width = 0.69 + aft * 0.27;
    // Broadening streamlines carry faint, irregular ribbons away from the bell.
    float2 drift = float2(sin(aft * 0.91 - flow), cos(aft * 0.68 - flow * 0.83));
    float2 radial = (gas.xz - drift * progress * 0.22) / width;
    float r2 = dot(radial, radial);
    float aperture = 1.0 - smoothstep(0.86, 1.0, sqrt(radiusSquared) / spread);
    float strand = sin(radial.x * 5.0 + sin(radial.y * 4.0 + aft * 0.56 - flow));
    float density = exp(-1.65 * r2) * (0.72 + 0.28 * strand) * aperture * exp(-2.3 * progress)
        * (1.0 - smoothstep(0.52, 1.0, progress));
    float opacity = density * in.stepLength * (0.19 + 0.08 * power) * sqrt(max(power, 0.0)) / (1.0 + 0.10 * aft);
    float3 tint = mix(float3(0.70, 0.47, 0.35), float3(0.40, 0.40, 0.53), smoothstep(0.0, 0.39, progress));
    float3 glow = tint * (opacity * p.tune.x);
    // Hot gas leaving the bell: a narrow bright core that cools from amber to violet within a few radii
    float coreWidth = 0.42 + 0.16 * aft;
    float core = exp(-radiusSquared / (coreWidth * coreWidth)) * exp(-0.55 * aft) / (coreWidth * coreWidth)
        * (0.85 + 0.15 * sin(aft * 3.1 - flow * 2.3));
    float3 coreTint = mix(float3(1.0, 0.66, 0.34), float3(0.50, 0.46, 0.95), smoothstep(0.0, 4.5, aft));
    glow += coreTint * (core * in.stepLength * p.tune.y * power * (0.35 + 0.65 * power));
    return float4(glow, 0.0);
}

// --- RCS jets (RCSJets.ts): a cone along +Y, mouth at the origin ---
struct OrbitJetVSOut {
    float4 position [[position]];
    float3 rel;
    float3 normal;
    float along;
};

vertex OrbitJetVSOut orbit_jet_vertex(uint vid [[vertex_id]],
                                      const device packed_float3* positions [[buffer(0)]],
                                      const device packed_float3* normals [[buffer(1)]],
                                      constant OrbitFrame& f [[buffer(3)]],
                                      constant OrbitDraw& d [[buffer(4)]]) {
    OrbitJetVSOut o;
    float3 local = float3(positions[vid]);
    float3 rel = (d.model * float4(local, 1.0)).xyz;
    o.rel = rel;
    float3 c0 = d.model[0].xyz, c1 = d.model[1].xyz, c2 = d.model[2].xyz;
    o.normal = float3x3(cross(c1, c2), cross(c2, c0), cross(c0, c1)) * float3(normals[vid]);
    o.along = local.y / 1.15;
    o.position = f.viewProj * float4(rel, 1.0);
    return o;
}

fragment float4 orbit_jet_fragment(OrbitJetVSOut in [[stage_in]], constant OrbitFrame& f [[buffer(3)]],
                                   constant OrbitDraw& d [[buffer(4)]]) {
    float t = in.along;
    float limb = abs(dot(normalize(in.normal), normalize(-in.rel)));
    float density = pow(max(1.0 - t, 0.0), 1.8) * smoothstep(0.0, 0.87, limb);
    float shimmer = 0.94 + 0.06 * sin(t * 25.0 - f.params.x * 43.0);
    float3 tint = mix(float3(1.0, 0.92, 0.78), float3(0.49, 0.69, 0.95), smoothstep(0.02, 0.60, t));
    // Both walls of the cone are drawn (no culling), so each carries half the glow
    return float4(tint * (0.5 * 0.73 * density * shimmer * d.params.x), 0.0);
}

// --- Coast path: screen-space lines between consecutive points ---
struct OrbitLineVSOut { float4 position [[position]]; };

vertex OrbitLineVSOut orbit_line_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        const device float4* points [[buffer(0)]],
                                        constant OrbitFrame& f [[buffer(3)]],
                                        constant OrbitLine& line [[buffer(4)]]) {
    float4 a = f.viewProj * float4(points[iid].xyz, 1.0);
    float4 b = f.viewProj * float4(points[iid + 1u].xyz, 1.0);
    OrbitLineVSOut o;
    const float nearW = 0.05;
    if (a.w < nearW && b.w < nearW) {
        o.position = float4(0.0, 0.0, -1.0, 1.0);   // behind the eye: clipped
        return o;
    }
    if (a.w < nearW) a = mix(a, b, (nearW - a.w) / (b.w - a.w));
    else if (b.w < nearW) b = mix(b, a, (nearW - b.w) / (a.w - b.w));
    float2 halfSize = 0.5 * f.viewport.xy;
    float2 pa = a.xy / a.w * halfSize, pb = b.xy / b.w * halfSize;
    float2 along = pb - pa;
    float len = length(along);
    along = len > 1e-5 ? along / len : float2(1.0, 0.0);
    float2 across = float2(-along.y, along.x);
    // Two triangles: corners 0 1 2, 2 1 3. Bit 0 picks the end, bit 1 the side.
    uint corner = vid == 3u ? 2u : (vid == 4u ? 1u : (vid == 5u ? 3u : vid));
    float side = (corner & 2u) != 0u ? 1.0 : -1.0;
    float4 p = (corner & 1u) != 0u ? b : a;
    p.xy += across * (side * 0.5 * line.params.x) / halfSize * p.w;
    o.position = p;
    return o;
}

fragment float4 orbit_line_fragment(OrbitLineVSOut in [[stage_in]], constant OrbitLine& line [[buffer(4)]]) {
    return line.color;
}
"""#
