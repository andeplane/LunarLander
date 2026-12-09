// Tone curve shared by SDR and HDR (EDR) output. The renderer's tonemap_fragment
// mirrors these functions in Metal; keep the two in step.

import Foundation

public enum ToneCurve {
    /// Hill's fit of the ACES RRT + ODT, per channel: the SDR curve (three.js ACESFilmicToneMapping).
    public static func aces(_ v: Double) -> Double {
        (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.4329510) + 0.238081)
    }

    /// d(aces)/dv.
    public static func acesSlope(_ v: Double) -> Double {
        let num = v * (v + 0.0245786) - 0.000090537
        let den = v * (0.983729 * v + 0.4329510) + 0.238081
        return ((2 * v + 0.0245786) * den - num * (2 * 0.983729 * v + 0.4329510)) / (den * den)
    }

    /// Below this input the HDR curve is the SDR curve, so shadows and mid tones look the same.
    public static let knee = 0.25
    /// Headroom over SDR white at which the HDR shoulder has fully replaced the SDR one.
    public static let fullHDRHeadroom = 1.5

    /// The curve for a display whose brightest level is `peak` times SDR white. Above the knee
    /// the highlights roll off towards `peak` instead of 1, starting with the SDR curve's slope.
    /// `peak` <= 1 gives the SDR curve exactly, and the two blend while the headroom ramps up.
    public static func extended(_ v: Double, peak: Double) -> Double {
        let sdr = aces(v)
        guard peak > 1, v > knee else { return sdr }
        let y0 = aces(knee)
        let range = peak - y0
        let hdr = y0 + range * (1 - exp(-acesSlope(knee) * (v - knee) / range))
        let w = min((peak - 1) / (fullHDRHeadroom - 1), 1)
        return sdr + (hdr - sdr) * w
    }

    /// Extra exposure for HDR output: fades in with the headroom and reaches `brightness`
    /// once the display has a full stop above SDR white.
    public static func hdrExposureBoost(brightness: Double, peak: Double) -> Double {
        1 + (brightness - 1) * min(max(peak - 1, 0), 1)
    }

    /// Size of the internal 3D render for an output size and render scale (0.25...1).
    public static func renderSize(output: (width: Int, height: Int), scale: Double) -> (width: Int, height: Int) {
        let s = min(max(scale, 0.25), 1)
        if s > 0.999 { return output }
        return (max(16, Int((Double(output.width) * s).rounded())), max(16, Int((Double(output.height) * s).rounded())))
    }
}
