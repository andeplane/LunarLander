// The Well's mouth, cut out of the terrain (The Long Quiet, phase 3). Spliced into shaderSource
// ahead of the terrain fragment shader. FrameUniforms.hole: xy = the pit's axis (world x/z),
// z = mouth radius (0 = no pit).
//
// The outline must match WellSite.outlineTerms (QuietMoonCore/Well/WellSite.swift):
// r(a) = mouthRadius * (1 + sum of amp * cos(k * a + phase)). WellRenderer checks the text
// below against those numbers when it starts.

import Foundation

let wellHoleShaderSource = #"""
// Terrain pipelines built with this constant true discard fragments inside the pit's mouth;
// the default pipeline leaves it out (a discard anywhere in the shader costs the whole terrain
// its early depth test).
constant bool WELL_HOLE_SET [[function_constant(20)]];
constant bool WELL_HOLE = is_function_constant_defined(WELL_HOLE_SET) && WELL_HOLE_SET;

static float wellOutline(float a) {
    return 1.0 + 0.034 * cos(2.0 * a + 0.7) + 0.024 * cos(3.0 * a + 2.1) + 0.013 * cos(5.0 * a + 4.0) + 0.007 * cos(7.0 * a + 1.3);
}

/// True over the void of the pit's mouth (world x/z).
// hole: xy = the mouth's centre (in the same frame as xz), z = radius (0 = no Well)
static bool wellInHoleAt(float4 hole, float2 xz) {
    if (hole.z <= 0.0) return false;
    float2 d = xz - hole.xy;
    float r2 = dot(d, d);
    float outer = hole.z * 1.1;
    if (r2 > outer * outer) return false;
    return sqrt(r2) < hole.z * wellOutline(atan2(d.y, d.x));
}

static bool wellInHole(constant FrameUniforms& f, float2 xz) { return wellInHoleAt(f.hole, xz); }
"""#

/// The outline expression as wellHoleShaderSource must spell it, from WellSite.outlineTerms.
func wellOutlineExpression(_ terms: [SIMD3<Double>]) -> String {
    func f(_ x: Double) -> String {
        var s = String(format: "%.3f", x)
        while s.hasSuffix("0") && !s.hasSuffix(".0") { s.removeLast() }
        return s
    }
    return "1.0" + terms.map { " + \(f($0.y)) * cos(\(f($0.x)) * a + \(f($0.z)))" }.joined()
}
