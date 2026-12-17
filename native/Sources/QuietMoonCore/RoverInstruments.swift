// What the rover's instruments read (ports of the logic in
// src/rover/RoverPanel.ts and src/rover/RoverHUD.ts). The drawing lives in
// the renderer and the HUD; the numbers, the rounding and the "has the
// reading changed" test live here.

import Foundation
import simd

/// The reading on the cab instrument panel. Two readings are equal exactly when
/// the panel would look the same, so the panel is redrawn only when this changes
/// (the web's `${kmh}/${heading}/${meters}` key).
public struct RoverPanelReading: Equatable, Sendable {
    /// Speed in tenths of a km/h (the needle moves in 0.1 km/h steps).
    public let speedTenths: Int
    /// Compass heading, 0...359.
    public let heading: Int
    /// Trip distance in whole metres.
    public let meters: Int

    /// `speed` in m/s (either direction), `bearingDegrees` from -180 to 180 or 0 to 360, `trip` in metres.
    public init(speed: Double, bearingDegrees: Double, trip: Double) {
        speedTenths = Int(jsRound(abs(speed) * 36))
        heading = ((Int(jsRound(bearingDegrees)) % 360) + 360) % 360
        meters = Int(jsRound(trip))
    }

    public static let zero = RoverPanelReading(speed: 0, bearingDegrees: 0, trip: 0)

    public var kmh: Double { Double(speedTenths) / 10 }

    /// Needle direction in canvas terms (radians clockwise from +X, y down): 145° at rest,
    /// 12.5° per km/h, pegged at 20 km/h.
    public var needleAngle: Double { (RoverPanelLayout.dialStartDegrees + RoverPanelLayout.dialDegreesPerKmh * min(RoverPanelLayout.dialMaxKmh, kmh)) * .pi / 180 }

    /// Tip of the needle on the panel canvas.
    public var needleTip: SIMD2<Double> {
        RoverPanelLayout.dialCenter + SIMD2(cos(needleAngle), sin(needleAngle)) * RoverPanelLayout.needleLength
    }

    /// Three-digit drum counter, e.g. "045".
    public var headingText: String { Self.padded(heading, 3) }
    /// Four-digit drum counter, e.g. "0123".
    public var distanceText: String { Self.padded(meters, 4) }

    private static func padded(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

/// Geometry of the panel face (the web's 768 × 440 canvas on a 0.441 × 0.25 m plate).
public enum RoverPanelLayout {
    public static let width = 768, height = 440
    public static let dialCenter = SIMD2<Double>(156, 174)
    public static let dialRadius = 72.0
    public static let needleLength = 54.0
    public static let dialStartDegrees = 145.0
    public static let dialDegreesPerKmh = 12.5
    public static let dialMaxKmh = 20.0
    /// Centres of the three instrument windows: velocity, heading, distance.
    public static let windowCenters: [Double] = [156, 389, 614]
    public static let windowTitles = ["VELOCITY", "HEADING", "DISTANCE"]
    public static let switchLabels = ["NAV RESET", "GYRO", "FRONT", "REAR", "DRIVE", "STEER", "POWER"]

    /// Direction of dial tick `i` (0...20, one per km/h) in canvas terms.
    public static func tickDirection(_ i: Int) -> SIMD2<Double> {
        let angle = (dialStartDegrees + Double(i) * dialDegreesPerKmh) * .pi / 180
        return SIMD2(cos(angle), sin(angle))
    }
}

/// Text of the driving HUD (RoverHUD.update).
public enum RoverHUDText {
    /// Speed in km/h with one decimal, never negative.
    public static func speed(_ metersPerSecond: Double) -> String {
        String(format: "%.1f", abs(metersPerSecond) * 3.6)
    }

    /// "123 m" below a kilometre, "1.23 km" from there.
    public static func trip(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(jsRound(meters))) m" : String(format: "%.2f km", meters / 1000)
    }

    /// "045°", wrapping 360 to 000.
    public static func heading(_ bearingDegrees: Double) -> String {
        RoverPanelReading(speed: 0, bearingDegrees: bearingDegrees, trip: 0).headingText + "°"
    }
}

/// The faint instrument backlight behind the panel's readouts (needle, dial ticks and numerals,
/// heading and distance digits), so they stay legible when the dash is in shadow.
///
/// The panel texture carries the backlight mask in its alpha byte, inverted: an ordinary opaque
/// map (alpha 255) has no backlight, so the rover's other materials are unaffected.
public enum RoverPanelBacklight {
    /// Radiance of a fully backlit white mark, as a fraction of what a white surface facing the
    /// sun reflects. Low enough to vanish beside sunlit paint and to stay far under the bloom.
    public static let level = 0.08

    /// The emissive radiance for a sun of this intensity (the renderer's light units).
    public static func radiance(sunIntensity: Double) -> Float {
        Float(level * sunIntensity / Double.pi)
    }

    /// The alpha byte that stores a mask value (0 = unlit ... 255 = fully backlit).
    public static func alpha(mask: UInt8) -> UInt8 { 255 - mask }

    /// What the shader makes of an alpha byte: the backlit fraction, 0 for an opaque texel.
    public static func backlit(alpha: UInt8) -> Double { Double(255 - alpha) / 255 }

    /// Writes the mask (one byte per pixel) into the fourth byte of each four-byte colour pixel.
    /// Returns nil when the two do not describe the same number of pixels.
    public static func encode(pixels: [UInt8], mask: [UInt8]) -> [UInt8]? {
        guard pixels.count == mask.count * 4 else { return nil }
        var out = pixels
        for i in mask.indices { out[i * 4 + 3] = alpha(mask: mask[i]) }
        return out
    }
}
