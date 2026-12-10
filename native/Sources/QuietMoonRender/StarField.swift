// Stars as sharp points with their true colours (kept in step with src/environment/StarField.ts).
//
// Without air, stars are steady pin-points; only their brightness and a pale tint
// (blue-white to orange, from the B-V colour index) tell them apart. star-points.bin
// comes from scripts/bake_star_sky.py: the naked-eye catalog to magnitude 6 plus fainter
// stars measured from the Milky Way photo, whose stars were removed from the sky texture
// (milky-way-glow.jpg) so none is drawn twice.
//
// Each star is a small Gaussian spot that carries its whole flux: faint stars stay
// sub-pixel sharp, and only bright ones spread a little, as in an eye or a lens.

import Foundation
import Metal
import simd

let starFieldShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct StarRecord {
    packed_float3 dir;   // sky-sphere local frame (three.js SphereGeometry)
    uint colorMag;       // bytes r, g, b (sRGB), magnitude as (mag + 2) * 20
};

struct StarUniforms {
    float4x4 viewProj;   // projection * camera rotation (camera at origin)
    float4 skyRotation;  // quaternion: local sky -> world (curvature from travel)
    float4 earthDir;     // xyz = direction to Earth, w = its angular radius (stars behind it are hidden)
    float4 params;       // x = flux of a magnitude 0 star (with visibility), y = max core peak, z = pixel scale
};

struct StarOut {
    float4 position [[position]];
    float size [[point_size]];
    float3 color;
    float sigma;
    float radius;
};

static float starSrgbToLinear(float c) {
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

vertex StarOut star_vertex(uint vid [[vertex_id]], const device StarRecord* stars [[buffer(0)]],
                           constant StarUniforms& u [[buffer(1)]]) {
    StarRecord s = stars[vid];
    float3 l = float3(s.dir);
    // The sky sphere is turned PI/2 about X (CelestialSystem), then by the travel curvature
    float3 d = float3(l.x, -l.z, l.y);
    float4 q = u.skyRotation;
    d = d + 2.0 * cross(q.xyz, cross(q.xyz, d) + q.w * d);

    StarOut o;
    o.position = u.viewProj * float4(d, 0.0);
    o.position.z = 0.0;   // at infinity (reversed Z)
    float4 cm = float4(float(s.colorMag & 0xffu), float((s.colorMag >> 8) & 0xffu),
                       float((s.colorMag >> 16) & 0xffu), float(s.colorMag >> 24));
    float mag = cm.w / 20.0 - 2.0;
    float flux = u.params.x * pow(10.0, -0.4 * mag);
    float scale = u.params.z;
    // Sharp (sigma 0.65 px) until the core reaches the max peak, then wider so the flux is kept
    float sigma = max(max(0.65, sqrt(flux / (6.2831853 * u.params.y))) * scale, 0.6);
    float peak = flux / (6.2831853 * sigma * sigma) * scale * scale;
    float3 rgb = float3(starSrgbToLinear(cm.x / 255.0), starSrgbToLinear(cm.y / 255.0), starSrgbToLinear(cm.z / 255.0));
    o.color = rgb * peak;
    o.sigma = sigma;
    o.radius = ceil(3.0 * sigma) + 1.0;
    o.size = 2.0 * o.radius;
    // Too faint to see, or behind the Earth: drop it
    bool hidden = peak < 0.0008 || acos(clamp(dot(d, u.earthDir.xyz), -1.0, 1.0)) < u.earthDir.w;
    if (hidden) { o.position = float4(2.0, 2.0, 0.0, 1.0); o.size = 0.0; }
    return o;
}

fragment float4 star_fragment(StarOut in [[stage_in]], float2 pc [[point_coord]]) {
    float2 d = (pc - 0.5) * 2.0 * in.radius;
    float g = exp(-dot(d, d) / (2.0 * in.sigma * in.sigma));
    return float4(in.color * g, 1.0);
}
"""#

private struct StarUniforms {
    var viewProj: simd_float4x4
    var skyRotation: SIMD4<Float>
    var earthDir: SIMD4<Float>
    var params: SIMD4<Float>
}

/// Draws the point stars into the scene pass, right after the sky.
final class StarField {
    /// Flux of a magnitude 0 star, in linear radiance x pixels (web: STAR_FLUX_MAG0).
    static let fluxMag0: Float = 50
    /// Brightest a star's core may get before it spreads (web: STAR_MAX_PEAK).
    static let maxPeak: Float = 6
    /// Render height that draws stars at 1 pixel per web CSS pixel (a 1440x900 point window).
    static let referenceHeight: Float = 900
    /// Lighting.starBrightness that draws the stars at full brightness: the sky pass passes
    /// starBrightness x eye adaptation (FrameUniforms.params1.w), the stars use it relative to this.
    static let referenceBrightness: Float = 2.6
    /// Earth's angular radius in the sky (Shaders.swift EARTH_ANGULAR_RADIUS): stars behind it are hidden.
    static let earthAngularRadius: Float = 0.0375

    private let pipeline: MTLRenderPipelineState
    private let buffer: MTLBuffer
    let count: Int

    /// Loads star-points.bin; nil when the file is missing or empty.
    init?(device: MTLDevice, url: URL, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat, sampleCount: Int) {
        guard let data = try? Data(contentsOf: url), data.count >= 16 else {
            print("stars: star-points.bin not found, the sky shows only the Milky Way glow")
            return nil
        }
        let starCount = data.count / 16
        count = starCount
        guard let buffer = data.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: starCount * 16) }) else { return nil }
        self.buffer = buffer
        do {
            let lib = try device.makeLibrary(source: starFieldShaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "star_vertex")
            d.fragmentFunction = lib.makeFunction(name: "star_fragment")
            d.inputPrimitiveTopology = .point
            let c = d.colorAttachments[0]!
            c.pixelFormat = colorFormat
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .zero
            c.destinationAlphaBlendFactor = .one
            d.depthAttachmentPixelFormat = depthFormat
            d.rasterSampleCount = sampleCount
            pipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            print("stars: pipeline failed: \(error)")
            return nil
        }
    }

    /// Encodes the stars. `visibility` scales their brightness (eye adaptation), `renderHeight`
    /// is the height of the target in pixels.
    func draw(_ enc: MTLRenderCommandEncoder, viewProj: simd_float4x4, skyRotation: SIMD4<Float>,
              earthDirection: SIMD3<Float>, earthAngularRadius: Float, visibility: Float, renderHeight: Int) {
        guard visibility > 0 else { return }
        var u = StarUniforms(viewProj: viewProj, skyRotation: skyRotation,
                             earthDir: SIMD4<Float>(earthDirection, earthAngularRadius),
                             params: [Self.fluxMag0 * visibility, Self.maxPeak,
                                      max(Float(renderHeight) / Self.referenceHeight, 0.5), 0])
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.setVertexBytes(&u, length: MemoryLayout<StarUniforms>.stride, index: 1)
        enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
    }
}
