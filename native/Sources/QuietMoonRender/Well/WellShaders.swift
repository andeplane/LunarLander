// Shaders for the Well's own geometry (walls, floor, the crew's things, packs and lines).
// Appended to the renderer's library, so they share FrameUniforms, curvedClip, the shadow maps
// and the regolith response with the rest of the surface pass.
//
// Light inside the pit: the Sun by an exact test against the mouth (the shadow maps cannot
// help: the terrain cut out of the mouth still sits in them), the helmet lamp, and a faint
// bounce off the sunlit band of wall. Above the rim the shadow maps apply as usual.

let wellShaderSource = #"""
struct WellVertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float4 color;      // rgb albedo, a = material
};

struct WellUniforms {
    float4 axis;      // x, y = the pit's axis (world x/z), z = rim height (world y), w = mouth radius
    float4 lamp;      // xyz = lamp direction (world), w = lamp intensity (0 = off)
    float4 params;    // x = bounce light at the bottom, y = depth of the straight throat, z = time
};

struct WellVSOut {
    float4 position [[position]];
    float3 rel;
    float3 viewRel;
    float3 normal;
    float3 color;
    float material [[flat]];
};

vertex WellVSOut well_vertex(uint vid [[vertex_id]],
                             const device WellVertex* verts [[buffer(0)]],
                             constant FrameUniforms& f [[buffer(2)]],
                             constant DrawUniforms& d [[buffer(3)]]) {
    WellVertex v = verts[vid];
    float3 c0 = d.model[0].xyz, c1 = d.model[1].xyz, c2 = d.model[2].xyz;
    float3x3 cof = float3x3(cross(c1, c2), cross(c2, c0), cross(c0, c1));
    WellVSOut o;
    float3 rel = (d.model * float4(float3(v.position), 1.0)).xyz;
    o.rel = rel;
    o.normal = normalize(cof * float3(v.normal));
    float4 c = float4(v.color);
    o.color = c.rgb * d.color.rgb;
    o.material = d.flags.y > 0.5 ? d.flags.z : c.a;
    o.position = curvedClip(f, rel, d.flags.x, o.viewRel);
    return o;
}

/// Does a point in the pit see the Sun past the mouth? The same test as WellSite.sunlit: the ray
/// must pass inside the mouth outline at the rim and through the straight throat below it.
static bool wellSunlit(float3 world, float3 sun, constant WellUniforms& w) {
    float d = w.axis.z - world.y;
    if (d <= 0.05) return true;
    if (sun.y <= 1e-4) return false;
    for (int k = 0; k < 3; k++) {
        float plane = w.params.y * 0.5 * float(k);
        if (plane >= d) break;
        float t = (d - plane) / sun.y;
        float2 q = world.xz + sun.xz * t - w.axis.xy;
        if (length(q) > w.axis.w * wellOutline(atan2(q.y, q.x)) - 0.02) return false;
    }
    return true;
}

static float wellHash(float3 p) {
    p = fract(p * 0.3183099 + 0.1);
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

/// 3-D value noise in [0, 1]: no direction is favoured, so the rock has no streaks.
static float wellNoise3(float3 x) {
    float3 i = floor(x), f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(mix(wellHash(i), wellHash(i + float3(1, 0, 0)), f.x),
                   mix(wellHash(i + float3(0, 1, 0)), wellHash(i + float3(1, 1, 0)), f.x), f.y),
               mix(mix(wellHash(i + float3(0, 0, 1)), wellHash(i + float3(1, 0, 1)), f.x),
                   mix(wellHash(i + float3(0, 1, 1)), wellHash(i + float3(1, 1, 1)), f.x), f.y), f.z);
}

fragment float4 well_fragment(WellVSOut in [[stage_in]],
                              constant FrameUniforms& f [[buffer(2)]], constant DrawUniforms& d [[buffer(3)]],
                              SHADOW_ARGS, constant WellUniforms& w [[buffer(8)]]) {
    float3 meshNormal = normalize(in.normal);
    // Every surface here is lit on the side the eye sees (walls from inside, floor from above,
    // thin props from either side), whatever way its triangles wind
    if (dot(meshNormal, -in.viewRel) < 0.0) meshNormal = -meshNormal;
    float3 n = meshNormal;
    float3 world = in.rel + f.cameraPos.xyz;
    int material = int(in.material + 0.5);
    float3 albedo = in.color;
    float3 v = normalize(-in.viewRel);
    float3 l = f.sunDir.xyz;

    // Glowing things: the radio's screen, the recorder, the packs' gauges
    if (material == 5) {
        return float4(albedo * 0.6 + d.emissive.rgb, 1.0);
    }

    // Rock and dust: broken-up tone and a rough surface, in world metres
    float spec = 0.0, shininess = 1.0;
    if (material <= 1) {
        // Octaves of noise in pit-local metres (world metres are too big for float detail):
        // each one is dropped as it gets finer than a pixel
        float3 local = world - float3(w.axis.x, w.axis.z, w.axis.y);
        float footprint = length(fwidth(world));
        float3 grad = float3(0.0);
        float tone = 0.0, amp = 1.0, freq = material == 0 ? 0.8 : 2.0;
        const float e = 0.09;
        for (int o = 0; o < 4; o++) {
            float fade = 1.0 - smoothstep(0.12, 0.8, footprint * freq);
            float3 p = local * freq + float(o) * 17.0;
            float b = wellNoise3(p);
            grad += float3(wellNoise3(p + float3(e, 0, 0)) - b, wellNoise3(p + float3(0, e, 0)) - b,
                           wellNoise3(p + float3(0, 0, e)) - b) / e * (amp * fade);
            tone += (b - 0.5) * amp * fade;
            amp *= 0.55;
            freq *= 2.7;
        }
        if (material == 0) {
            // Lava beds: the wall is layered, thin bands of darker and lighter rock with ledges
            float bed = local.y * 1.6 + tone * 2.2;
            float band = smoothstep(-0.2, 0.7, sin(bed)) - 0.5;
            albedo *= 1.0 + 0.32 * band + 0.08 * sin(bed * 3.1 + 1.3);
            // Each bed ends in a small ledge
            grad.y += smoothstep(0.75, 1.0, sin(bed)) * 2.2;
        }
        grad -= meshNormal * dot(grad, meshNormal);
        n = normalize(meshNormal - grad * (material == 0 ? 0.30 : 0.16));
        albedo *= clamp(1.0 + tone * (material == 0 ? 0.75 : 0.5), 0.45, 1.6);
        // Fine dust lies on whatever faces up
        if (material == 0) albedo = mix(albedo, MOON_SOIL_COLOR, smoothstep(0.55, 0.95, meshNormal.y) * 0.5);
    } else if (material == 2) {
        spec = 0.18; shininess = 28.0;
    } else if (material == 4) {
        // Foil: crinkled, so its highlight is broad and bright
        spec = 0.9; shininess = 9.0;
        n = normalize(n + (float3(wellNoise3(world * 30.0), wellNoise3(world * 30.0 + 3.0), wellNoise3(world * 30.0 + 7.0)) * 0.25));
    } else if (material == 6) {
        spec = 0.12; shininess = 12.0;
    }

    // Sun: shadow maps above the rim, the exact mouth test inside the pit
    float depth = w.axis.z - world.y;
    float2 fromAxis = world.xz - w.axis.xy;
    // Rim ground can dip a little under the mean rim height: away from the mouth it is still open
    // ground under the shadow maps, not pit
    bool besideMouth = depth < 3.0 && length(fromAxis) > w.axis.w * wellOutline(atan2(fromAxis.y, fromAxis.x)) + 3.0;
    float sunVis;
    if (depth < 0.3 || besideMouth) {
        sunVis = dot(meshNormal, l) > -0.02 ? SUN_VISIBILITY(in.rel, meshNormal) : 1.0;
    } else {
        sunVis = wellSunlit(world + meshNormal * 0.05, l, w) ? 1.0 : 0.0;
    }
    float nl = max(dot(n, l), 0.0);
    float response = material <= 1 ? regolithResponse(n, v, l, f.params0.z, f.params0.w) : 1.0;
    float3 sunLight = float3(1.0) * f.sunDir.w * sunVis * nl * response;

    // Helmet lamp: a spot from the eye along the view, good for about thirty metres
    float3 lampLight = float3(0.0), lampSpec = float3(0.0);
    if (w.lamp.w > 0.0) {
        float dist = length(in.rel);
        float3 dir = in.rel / max(dist, 1e-3);
        float cone = smoothstep(0.80, 0.96, dot(dir, w.lamp.xyz));
        // Softened close in, so a hand-span away is bright but not a white-out
        float falloff = w.lamp.w / (dist * dist + 2.0) * (1.0 - smoothstep(28.0, 48.0, dist));
        lampLight = float3(1.0, 0.94, 0.84) * falloff * (0.08 + 0.92 * cone) * max(dot(n, -dir), 0.0)
                  * (material <= 1 ? regolithResponse(n, v, -dir, f.params0.z, f.params0.w) : 1.0);
        // The spot's own highlight on metal and foil
        float3 hl = normalize(v - dir);
        lampSpec = float3(1.0, 0.94, 0.84) * falloff * cone * spec * pow(max(dot(n, hl), 0.0), shininess) * 0.25;
    }

    // Fill: open sky light at the rim, fading to the faint bounce off the lit band below
    float rimFill = f.params0.y * f.params1.z;
    float fill = mix(rimFill, w.params.x, smoothstep(0.0, 18.0, depth));
    float3 brdf = albedo / PI_F;
    float3 h = normalize(v + l);
    float3 sunSpec = float3(1.0) * f.sunDir.w * sunVis * spec * pow(max(dot(n, h), 0.0), shininess) * step(0.0, dot(meshNormal, l));
    float3 lit = brdf * (sunLight + lampLight + float3(1.0, 0.97, 0.92) * fill) + sunSpec * 0.25 + lampSpec;
    return float4(lit + d.emissive.rgb, 1.0);
}
"""#
