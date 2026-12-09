// Shaders for SurfaceEffects: tyre tracks, the descent-engine blast on the
// ground, the exhaust plume and ballistic dust grains. Appended to
// `shaderSource`, so the frame uniforms, shadows and regolith lighting are
// shared with the terrain.

let surfaceEffectsShaderSource = #"""

// ===== Surface effects =====

/// Airborne fines are brighter than the packed surface they came from.
constant float3 DUST_ALBEDO = float3(0.205, 0.188, 0.165);

/// Light scattered by a thin cloud of grains. Unlike the ground, whose brightness falls with
/// the sine of the sun's height, every grain is lit square on, so under a low sun the cloud is
/// brighter than the surface from any side, and brightest looking towards the sun.
static float3 dustLight(constant FrameUniforms& f, float3 toEye, float sunVis) {
    float cosPhase = dot(toEye, f.sunDir.xyz);
    float lit = 0.55 + 0.45 * pow(0.5 + 0.5 * cosPhase, 1.5);
    float forward = 2.0 * pow(saturate(0.5 - 0.5 * cosPhase), 3.0);
    float3 sun = float3(1.0) * (f.sunDir.w * sunVis * (lit + forward));
    float3 earth = float3(0.667, 0.733, 0.8) * (f.earthDir.w * 0.6);
    float3 ambient = float3(1.0, 0.96, 0.9) * (f.params0.y * f.params1.z);
    return DUST_ALBEDO / PI_F * (sun + earth + ambient);
}

static float dustHash(float2 cell) {
    uint2 q = uint2(int2(cell)) * uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    return float(n >> 8) * (1.0 / 16777216.0);
}

/// Value noise on a ring: `turn` in [0, 1) wraps after `cells` cells, `along` runs free.
static float ringNoise(float turn, float along, float cells) {
    float a = fract(turn) * cells;
    float a0 = min(floor(a), cells - 1.0), x0 = floor(along);
    float ta = saturate(a - a0), tx = along - x0;
    ta = ta * ta * (3.0 - 2.0 * ta);
    tx = tx * tx * (3.0 - 2.0 * tx);
    float a1 = fmod(a0 + 1.0, cells);
    return mix(mix(dustHash(float2(a0, x0)), dustHash(float2(a1, x0)), ta),
               mix(dustHash(float2(a0, x0 + 1.0)), dustHash(float2(a1, x0 + 1.0)), ta), tx);
}

/// Value noise on a plane, one cell per unit.
static float soilNoise(float2 p) {
    float2 i = floor(p), t = p - i;
    t = t * t * (3.0 - 2.0 * t);
    return mix(mix(dustHash(i), dustHash(i + float2(1.0, 0.0)), t.x),
               mix(dustHash(i + float2(0.0, 1.0)), dustHash(i + float2(1.0, 1.0)), t.x), t.y);
}

// --- Tyre tracks: ribbons pressed into the ground, multiplied over the terrain ---

struct TrackVertexData {
    packed_float3 position;   // metres from the track anchor, on the displayed ground
    float side;               // -1 left edge, +1 right edge
    float along;              // metres rolled (wrapped to a whole number of tread periods)
    float alpha;
    packed_float2 dir;        // rolling direction (x, z)
    packed_float2 slope;      // ground slope (dh/dx, dh/dz)
};

struct TrackUniforms {
    float4 anchor;            // xyz: track anchor, camera-relative
    float4 params;            // x: lift off the ground (m), y: depth bias
};

struct TrackVSOut {
    float4 position [[position]];
    float3 rel;
    float3 viewRel;
    float3 normal;
    float2 dir;
    float side;
    float along;
    float alpha;
};

vertex TrackVSOut track_vertex(uint vid [[vertex_id]],
                               const device TrackVertexData* verts [[buffer(0)]],
                               constant FrameUniforms& f [[buffer(2)]],
                               constant TrackUniforms& u [[buffer(3)]]) {
    TrackVSOut o;
    TrackVertexData t = verts[vid];
    float3 n = normalize(float3(-t.slope[0], 1.0, -t.slope[1]));
    float3 rel = u.anchor.xyz + float3(t.position) + n * u.params.x;
    o.rel = rel;
    o.normal = n;
    o.dir = float2(t.dir);
    o.side = t.side;
    o.along = t.along;
    o.alpha = t.alpha;
    o.position = curvedClip(f, rel, 1.0, o.viewRel);
    o.position.z *= 1.0 + u.params.y;   // reversed Z: a little nearer than the ground under it
    return o;
}

constant float TRACK_HALF_WIDTH = 0.125;

/// The print of an LRV tyre: x = height (m), y = how much the soil darkened.
/// The tyres were woven wire mesh with titanium chevron cleats over half the tread.
static float2 trackPrint(float across, float along, float chevronFade, float meshFade) {
    float a = abs(across) / TRACK_HALF_WIDTH;
    float tread = 1.0 - smoothstep(0.62, 0.92, a);
    // Soil is not uniform: the print is deep and sharp in places, shallow and crumbled in others
    float firm = 0.7 + 0.3 * soilNoise(float2(across * 3.0, along * 1.3));
    // Rotated off the tread axes, or the noise lattice shows as rows of dots
    float crumble = soilNoise(float2(across * 0.80 + along * 0.60, along * 0.80 - across * 0.60) * 47.0);
    float h = -0.006 * tread * firm;                                            // pressed floor
    h += 0.003 * smoothstep(0.66, 0.9, a) * (1.0 - smoothstep(0.9, 1.0, a));    // soil squeezed up at the edges
    float phase = along / 0.066 + a * 1.2;                                      // chevrons, point leading
    float tri = abs(fract(phase) - 0.5) * 2.0;
    // Rounded ridges, not cut steps: regolith slumps as the cleat lifts out
    float cleat = smoothstep(0.24, 0.76, tri) * tread * chevronFade * firm;
    h -= 0.0045 * cleat * (0.7 + 0.3 * crumble);
    h += 0.0005 * (crumble - 0.5) * tread * chevronFade;                        // loose crumbs in the print
    float2 m = float2(across + along, across - along) * (PI_F / 0.00825);       // wire mesh between the cleats
    h += 0.0003 * sin(m.x) * sin(m.y) * tread * (1.0 - cleat) * meshFade;
    return float2(h, 0.09 * tread + 0.03 * cleat);
}

fragment float4 track_fragment(TrackVSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS) {
    float across = in.side * TRACK_HALF_WIDTH;
    float along = in.along;
    // Fade each scale of relief before it turns to noise in the distance
    float footprint = max(fwidth(along), fwidth(across));
    float chevronFade = 1.0 - smoothstep(0.012, 0.045, footprint);
    float meshFade = 1.0 - smoothstep(0.001, 0.003, footprint);
    float rutFade = 1.0 - smoothstep(0.05, 0.2, footprint);

    float3 n = normalize(in.normal);
    float2 heading = normalize(in.dir);
    float3 level = float3(heading.x, 0.0, heading.y);
    float3 rolling = normalize(level - n * dot(level, n));
    float3 rightward = cross(rolling, n);

    const float e = 0.0015;
    float2 here = trackPrint(across, along, chevronFade, meshFade);
    float hx = trackPrint(across + e, along, chevronFade, meshFade).x;
    float hy = trackPrint(across, along + e, chevronFade, meshFade).x;
    float2 grad = float2(hx - here.x, hy - here.x) / e * rutFade;
    float3 pressed = normalize(n - rightward * grad.x - rolling * grad.y);

    // The ribbon multiplies the terrain already drawn under it by pressed / untouched lighting,
    // so the grooves catch the sun and the ground's own detail and shadows stay.
    float3 v = normalize(-in.viewRel);
    float sunVis = dot(n, f.sunDir.xyz) > -0.02 ? sunVisibility(sf, sm0, sm1, sm2, smm, cmp, in.rel, n) : 1.0;
    float base = dot(shadeRegolith(f, float3(1.0), n, v, sunVis, float3(0.0)), float3(1.0 / 3.0));
    float lit = dot(shadeRegolith(f, float3(1.0), pressed, v, sunVis, float3(0.0)), float3(1.0 / 3.0));
    float ratio = clamp((1.0 - here.y) * lit / max(base, 1e-5), 0.2, 2.2);
    float mask = in.alpha * (1.0 - smoothstep(0.93, 1.0, abs(in.side)));
    return float4(float3(mix(1.0, ratio, mask)), 1.0);
}

// --- Engine blast: the terrain under the lander drawn again with the dust sheet over it ---

struct BlastUniforms {
    float4 center;      // xyz: where the exhaust meets the ground (camera-relative), w: nozzle height above it
    float4 params;      // x: metres the sheet has flowed, y: scour ring radius, z: outer radius
    float4 glow;        // rgb: engine light on the ground, w: its radius (0 = off)
    float4 scour;       // xyz: centre of the swept patch (camera-relative), w: how swept (0...1)
    float4 history[8];  // blast strength k steps ago; a step is the time the sheet takes to cross outer / 31
};

vertex VSOut blast_vertex(uint vid [[vertex_id]],
                          const device packed_float3* positions [[buffer(0)]],
                          const device packed_float3* normals [[buffer(1)]],
                          constant FrameUniforms& f [[buffer(2)]],
                          constant DrawUniforms& d [[buffer(3)]]) {
    VSOut o;
    o.normal = normalize((d.model * float4(float3(normals[vid]), 0.0)).xyz);
    // d.color.x lifts the sheet just clear of the ground, d.color.y is the depth bias
    float3 rel = (d.model * float4(float3(positions[vid]), 1.0)).xyz + o.normal * d.color.x;
    o.rel = rel;
    o.position = curvedClip(f, rel, 1.0, o.viewRel);
    o.position.z *= 1.0 + d.color.y;
    return o;
}

/// Strength of the blast when the dust now at radius `r` left the scour ring.
static float blastStrength(constant BlastUniforms& b, float r) {
    float x = saturate(r / b.params.z) * 31.0;
    int i = min(int(x), 30);
    int j = i + 1;
    return mix(b.history[i >> 2][i & 3], b.history[j >> 2][j & 3], x - float(i));
}

/// sunVisibility with one filtered tap per map instead of four: the sheet covers most of the
/// screen near touchdown and its soft dust does not show the difference.
static float sheetSunVisibility(constant ShadowFrame& sf, depth2d<float> m0, depth2d<float> m1, depth2d<float> m2,
                                depth2d<float> mm, sampler cmp, float3 p, float3 n) {
    float blendOut = 1.0;
    float accumulated = 0.0;
    for (int i = 0; i < 3; i++) {
        if (sf.warp[i].w < 0.5) continue;
        float3 c = shadowCoord(sf.matrix[i], sf.warp[i], p, n, sf.texel[i]);
        float edge = shadowEdge(c);
        if (edge >= 1.0) continue;
        float v = i == 0 ? m0.sample_compare(cmp, c.xy, c.z)
            : (i == 1 ? m1.sample_compare(cmp, c.xy, c.z) : m2.sample_compare(cmp, c.xy, c.z));
        float w = 1.0 - smoothstep(0.85, 1.0, edge);
        accumulated += blendOut * w * v;
        blendOut *= (1.0 - w);
        if (blendOut < 0.001) break;
    }
    float vis = accumulated + blendOut;
    if (sf.warp[3].w > 0.5 && vis > 0.0) {
        float3 c = (sf.matrix[3] * float4(p + n * (2.6 * sf.texel.w), 1.0)).xyz;
        if (all(c > 0.0) && all(c < 1.0)) {
            c.z -= 0.0005;
            vis = min(vis, mm.sample_compare(cmp, c.xy, c.z));
        }
    }
    return vis;
}

constant float SCOUR_REACH = 14.0;

fragment float4 blast_fragment(VSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS,
                               constant BlastUniforms& b [[buffer(5)]]) {
    float2 d = in.rel.xz - b.center.xz;
    float r = length(d);
    float outer = b.params.z;
    float2 ds = in.rel.xz - b.scour.xz;
    float rs = length(ds);
    bool swept = b.scour.w > 0.001 && rs < SCOUR_REACH;
    if (r > max(outer, b.glow.w * 6.0) && !swept) discard_fragment();

    float3 n = normalize(in.normal);
    float3 v = normalize(-in.viewRel);

    // The dust sheet: fines scoured from a ring under the engine leave in straight lines,
    // low and fast, as radial streaks that thin out with distance.
    float alpha = 0.0;
    float selfShade = 1.0;
    if (r < outer) {
        float s = blastStrength(b, r);
        if (s > 0.001) {
            float ring = b.params.y;
            float rise = smoothstep(0.3 * ring, ring, r);
            // The sheet thins with distance from a fixed radius, not from the ring: close to the ground
            // the ring is small but the engine digs harder, and the far sheet must not thin
            float fall = min(pow(8.0 / max(r, ring), 0.8), 1.6);
            float edge = 1.0 - smoothstep(0.5 * outer, outer, r);
            float turn = atan2(d.y, d.x) / (2.0 * PI_F) + 0.5;
            float xi = r - b.params.x;
            float lobes = ringNoise(turn, xi * 0.03, 23.0);
            float streaks = ringNoise(turn, xi * 0.10 + 17.0, 97.0);
            float pattern = (0.3 + lobes) * (0.15 + 1.7 * streaks * streaks);
            // Fade each finer scale of streak before it is finer than a pixel
            float turnWidth = length(fwidth(d)) / (2.0 * PI_F * max(r, 0.5));
            float fineFade = 1.0 - smoothstep(0.25, 0.7, turnWidth * 389.0);
            float hairFade = 1.0 - smoothstep(0.25, 0.7, turnWidth * 1021.0);
            if (fineFade > 0.0) pattern *= mix(1.0, 0.4 + 1.2 * ringNoise(turn, xi * 0.27 + 5.0, 389.0), fineFade);
            if (hairFade > 0.0) pattern *= mix(1.0, 0.45 + 1.1 * ringNoise(turn, xi * 0.45 + 31.0, 1021.0), hairFade);
            // Ground facing the flow catches the sheet; ground falling away behind a rim lies in its lee
            float2 outward = d / max(r, 1e-3);
            float lee = dot(n.xz, outward) / max(n.y, 0.2);
            float catches = mix(1.2, 0.6, smoothstep(-0.3, 0.3, lee));
            float depth = s * rise * fall * edge * pattern * catches * 2.4;
            // A thin sheet looks denser the more edge-on it is seen
            float grazing = clamp(dot(v, n), 0.14, 1.0);
            alpha = min(1.0 - exp(-depth / grazing), 0.82);
            // Thin dust is lit square on, but where the sheet is opaque it is a surface again and
            // dims with the sun's height like the ground does (Lommel-Seeliger), so under a low sun
            // it cannot outshine the ground many times over
            float sunHeight = max(dot(n, f.sunDir.xyz), 0.0);
            selfShade = mix(1.0, min(2.0 * sunHeight / (sunHeight + grazing), 1.0), alpha);
        }
    }
    bool lit = b.glow.w > 0.0 && r < b.glow.w * 6.0;
    // Most of the rectangle the pass covers has nothing on it: leave before the shadow lookups
    if (alpha < 0.002 && !swept && !lit) discard_fragment();

    float sunVis = sheetSunVisibility(sf, sm0, sm1, sm2, smm, cmp, in.rel, n);
    float3 added = float3(0.0);

    // Ground the engine swept: the loose top layer is gone, leaving a paler patch with rays
    // (the "blast zones" still visible from orbit around every Apollo landing site).
    if (swept) {
        float turn = atan2(ds.y, ds.x) / (2.0 * PI_F) + 0.5;
        float rays = 0.25 + 2.6 * ringNoise(turn, rs * 0.07, 71.0) * ringNoise(turn, rs * 0.045 + 9.0, 19.0);
        float fall = 1.0 - smoothstep(2.0, SCOUR_REACH, rs);
        added += shadeRegolith(f, MOON_SOIL_COLOR, n, v, sunVis, float3(0.0)) * (0.34 * b.scour.w * fall * rays);
    }

    // Light from the exhaust on the ground under the engine
    if (lit) {
        float q = r / b.glow.w;
        float pool = 1.0 / ((1.0 + q * q) * (1.0 + q * q));
        added += b.glow.rgb * MOON_SOIL_COLOR * (pool * max(n.y, 0.0));
    }

    float3 dust = alpha > 0.0 ? dustLight(f, v, sunVis * selfShade) : float3(0.0);
    if (alpha < 0.002 && max(added.r, max(added.g, added.b)) < 0.00004) discard_fragment();
    return float4(added * (1.0 - alpha) + dust * alpha, alpha);
}

// --- Exhaust plume (port of src/orbit/DescentPlume.ts): camera-facing slices through the gas ---

struct PlumeUniforms {
    float4x4 model;     // nozzle frame (aft = -Y, units of metres) -> camera-relative world
    float4 right;       // the camera's right, up and backward axes in the nozzle frame
    float4 up;
    float4 eye;
    float4 params;      // x: nozzle radius (m), y: reach (radii), z: power, w: flow
    float4 look;        // x: brightness
};

struct PlumeVSOut {
    float4 position [[position]];
    float3 gas;         // position in the nozzle frame, in nozzle radii
    float stepLength;
};

constant float PLUME_SLICES = 32.0;
constant float2 PLUME_CORNERS[6] = {
    float2(-1.0, -1.0), float2(1.0, -1.0), float2(1.0, 1.0),
    float2(-1.0, -1.0), float2(1.0, 1.0), float2(-1.0, 1.0)
};

vertex PlumeVSOut plume_vertex(uint vid [[vertex_id]],
                               constant FrameUniforms& f [[buffer(2)]],
                               constant PlumeUniforms& u [[buffer(3)]]) {
    PlumeVSOut o;
    float2 corner = PLUME_CORNERS[vid % 6];
    float slice = (2.0 * (float(vid / 6) + 0.5)) / PLUME_SLICES - 1.0;
    float reach = u.params.y;
    float spread = 1.25 + 0.38 * reach;
    float3 halfBox = float3(spread, 0.5 * reach, spread);
    float depth = dot(abs(u.eye.xyz), halfBox);
    float3 gas = float3(0.0, -halfBox.y, 0.0)
        + u.right.xyz * (dot(abs(u.right.xyz), halfBox) * corner.x)
        + u.up.xyz * (dot(abs(u.up.xyz), halfBox) * corner.y)
        + u.eye.xyz * (depth * slice);
    o.gas = gas;
    o.stepLength = 2.0 * depth / PLUME_SLICES;
    float3 rel = (u.model * float4(gas * u.params.x, 1.0)).xyz;
    float3 viewRel;
    o.position = curvedClip(f, rel, 1.0, viewRel);
    return o;
}

fragment float4 plume_fragment(PlumeVSOut in [[stage_in]], constant PlumeUniforms& u [[buffer(3)]]) {
    float reach = u.params.y, power = u.params.z, flow = u.params.w;
    float3 gas = in.gas;
    float aft = -gas.y;
    if (aft <= 0.0 || aft >= reach) discard_fragment();
    float spread = 1.0 + aft * 0.68;
    float radiusSquared = dot(gas.xz, gas.xz);
    if (radiusSquared >= spread * spread) discard_fragment();
    float progress = aft / reach;
    float width = 0.69 + aft * 0.27;
    // Broadening streamlines carry faint, irregular ribbons away from the bell.
    float2 drift = float2(sin(aft * 0.91 - flow), cos(aft * 0.68 - flow * 0.83));
    float2 radial = (gas.xz - drift * progress * 0.22) / width;
    float r2 = dot(radial, radial);
    float aperture = 1.0 - smoothstep(0.86, 1.0, sqrt(radiusSquared) / spread);
    float strand = sin(radial.x * 5.0 + sin(radial.y * 4.0 + aft * 0.56 - flow));
    float density = exp(-1.65 * r2) * (0.72 + 0.28 * strand)
        * aperture * exp(-2.3 * progress) * (1.0 - smoothstep(0.52, 1.0, progress));
    float opacity = density * in.stepLength * (0.19 + 0.08 * power) * sqrt(power) / (1.0 + 0.10 * aft);
    float3 color = mix(float3(0.70, 0.47, 0.35), float3(0.40, 0.40, 0.53), smoothstep(0.0, 0.39, progress));
    // Beyond the web plume: a hot core in the first radii below the bell, bright enough to bloom
    float core = exp(-7.0 * r2) * exp(-0.9 * aft) * in.stepLength * power;
    float3 radiance = color * opacity + float3(1.0, 0.86, 0.7) * (core * 2.2);
    return float4(radiance * u.look.x, 0.0);
}

// --- Ballistic dust grains: instanced streaks on parabolas ---

struct DustGrainData {
    packed_float3 origin;     // metres from the dust anchor
    float birth;              // effect time of launch
    packed_float3 velocity;   // launch velocity (m/s)
    float life;               // seconds of flight; 0 = empty slot
    float size;               // half width at launch (m)
    float seed;
    float stretch;            // shutter time (s)
    float opacity;
};

struct GrainUniforms {
    float4 anchor;            // xyz: dust anchor (camera-relative), w: effect time
    float4 params;            // x: pixels per metre at 1 m, y: gravity (m/s2)
};

struct GrainVSOut {
    float4 position [[position]];
    float3 rel;
    float2 uv;                // x along the streak, y across, each -1...1
    float alpha;
    float aspect;             // streak half length / half width
};

vertex GrainVSOut dust_grain_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    const device DustGrainData* grains [[buffer(0)]],
                                    constant FrameUniforms& f [[buffer(2)]],
                                    constant GrainUniforms& u [[buffer(3)]]) {
    GrainVSOut o;
    DustGrainData g = grains[iid];
    float age = u.anchor.w - g.birth;
    o.rel = float3(0.0);
    o.uv = float2(0.0);
    o.alpha = 0.0;
    o.aspect = 1.0;
    if (g.life <= 0.0 || age < 0.0 || age >= g.life) {
        o.position = float4(2.0, 2.0, 2.0, 1.0);    // landed or not launched: outside the view
        return o;
    }
    float gravity = u.params.y;
    float3 launch = float3(g.velocity);
    float3 velocity = launch + float3(0.0, -gravity * age, 0.0);
    float3 center = u.anchor.xyz + float3(g.origin) + launch * age + float3(0.0, -0.5 * gravity * age * age, 0.0);
    float dist = max(length(center), 0.05);
    float3 toEye = -center / dist;

    // Face the camera, stretched along the motion as the eye sees it
    float speed = length(velocity);
    float3 heading = speed > 1e-4 ? velocity / speed : float3(0.0, 1.0, 0.0);
    float3 across = cross(heading, toEye);
    float sideways = length(across);
    if (sideways < 1e-3) {
        across = cross(abs(toEye.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0), toEye);
    }
    across = normalize(across);
    float3 streak = cross(toEye, across);

    // A clump of fines spreads and thins as it flies
    float spread = 1.0 + 0.8 * age;
    float halfWidth = g.size * spread;
    // Never thinner than about a pixel: widen and fade instead, so distant dust does not sparkle
    float pixels = halfWidth * u.params.x / dist;
    float widen = max(1.0, 0.7 / max(pixels, 1e-4));
    float halfLength = halfWidth * widen + 0.5 * speed * g.stretch * sideways;
    halfWidth *= widen;

    float2 corner = float2((vid & 1u) != 0u ? 1.0 : -1.0, (vid & 2u) != 0u ? 1.0 : -1.0);
    float3 rel = center + streak * (corner.x * halfLength) + across * (corner.y * halfWidth);
    o.rel = rel;
    o.uv = corner;
    o.aspect = halfLength / halfWidth;
    float fadeIn = saturate(age / 0.05);
    float fadeOut = 1.0 - smoothstep(0.8, 1.0, age / g.life);
    // Grains passing right by the lens would be large blurred flakes: let them go unseen
    float near = smoothstep(1.2, 3.5, dist);
    o.alpha = g.opacity * fadeIn * fadeOut * near / (widen * pow(spread, 1.2) * pow(o.aspect, 0.25));
    float3 viewRel;
    o.position = curvedClip(f, rel, 1.0, viewRel);
    return o;
}

fragment float4 dust_grain_fragment(GrainVSOut in [[stage_in]], constant FrameUniforms& f [[buffer(2)]], SHADOW_ARGS) {
    // Soft capsule: round ends, soft edge
    float dx = max(abs(in.uv.x) * in.aspect - (in.aspect - 1.0), 0.0);
    float d2 = dx * dx + in.uv.y * in.uv.y;
    float a = in.alpha * exp(-3.2 * d2) * (1.0 - smoothstep(0.64, 1.0, d2));
    if (a < 0.003) discard_fragment();
    float3 toEye = normalize(-in.rel);
    float sunVis = sunVisibility(sf, sm0, sm1, sm2, smm, cmp, in.rel, float3(0.0, 1.0, 0.0));
    // Thin dust in shadow hides almost nothing of the lit ground beyond it
    a *= mix(0.3, 1.0, sunVis);
    // Each grain is lit square on, so under a low sun it would outshine the ground it flies over many
    // times and sparkle; hold it to a few times the ground's brightness
    float lowSun = min(1.0, 0.3 + 2.8 * max(f.sunDir.y, 0.0));
    return float4(dustLight(f, toEye, sunVis * lowSun) * a, a);
}
"""#
