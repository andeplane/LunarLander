// Saved player preferences shared by every host.
//
// The JSON shape and the UserDefaults key match the Mac's PlayerSettings
// (QuietMoonMac/FrontEnd.swift), so the Mac can adopt this type without losing
// saved settings. Decoding is tolerant: a missing key keeps its default, so
// settings saved by an older or a different host still load.

import Foundation

public struct GameSettings: Codable, Equatable, Sendable {
    // Shared
    /// Rocks and boulder fields across the surface.
    public var drawRocks = true
    /// Raised stones and chips close to the camera.
    public var drawPebbles = true
    /// Sun height above the horizon in degrees. Low sun gives long Apollo-style shadows.
    public var sunElevationDeg = 25.0
    /// Short hints the first time each mode starts.
    public var showTips = true
    /// Mac: invert vertical mouse look. Vision Pro: invert the lander's tilt stick (pull back to tilt forward).
    public var invertY = false

    // Mac
    public var renderScale = 1.0
    public var showFPS = false
    public var mouseSensitivity = 1.0
    public var cockpitLook = true

    // Vision Pro
    /// Turn in 30° steps instead of smoothly (a comfort option).
    public var snapTurn = false
    /// Explore base flight speed in m/s (the d-pad changes it in flight, the boost triples it).
    public var flightSpeed = 20.0
    /// Rover: start in the chase view behind the rover instead of the driver's seat.
    public var roverChaseView = false
    /// Fly, steer and drive with pinch gestures (needs hand tracking; works next to a game controller).
    public var handControls = true
    /// How the steering hand tilts the lander.
    public var handSteering = HandSteering.tilt
    /// Left-handed play: steer with the left hand, throttle and turn with the right.
    public var swapHands = false

    public static let sunElevationRange = 5.0...75.0
    public static let flightSpeedRange = 2.0...400.0

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case drawRocks, drawPebbles, sunElevationDeg, showTips, invertY
        case renderScale, showFPS, mouseSensitivity, cockpitLook
        case snapTurn, flightSpeed, roverChaseView
        case handControls, handSteering, swapHands
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GameSettings()
        drawRocks = try c.decodeIfPresent(Bool.self, forKey: .drawRocks) ?? d.drawRocks
        drawPebbles = try c.decodeIfPresent(Bool.self, forKey: .drawPebbles) ?? d.drawPebbles
        sunElevationDeg = try c.decodeIfPresent(Double.self, forKey: .sunElevationDeg) ?? d.sunElevationDeg
        showTips = try c.decodeIfPresent(Bool.self, forKey: .showTips) ?? d.showTips
        invertY = try c.decodeIfPresent(Bool.self, forKey: .invertY) ?? d.invertY
        renderScale = try c.decodeIfPresent(Double.self, forKey: .renderScale) ?? d.renderScale
        showFPS = try c.decodeIfPresent(Bool.self, forKey: .showFPS) ?? d.showFPS
        mouseSensitivity = try c.decodeIfPresent(Double.self, forKey: .mouseSensitivity) ?? d.mouseSensitivity
        cockpitLook = try c.decodeIfPresent(Bool.self, forKey: .cockpitLook) ?? d.cockpitLook
        snapTurn = try c.decodeIfPresent(Bool.self, forKey: .snapTurn) ?? d.snapTurn
        flightSpeed = try c.decodeIfPresent(Double.self, forKey: .flightSpeed) ?? d.flightSpeed
        roverChaseView = try c.decodeIfPresent(Bool.self, forKey: .roverChaseView) ?? d.roverChaseView
        handControls = try c.decodeIfPresent(Bool.self, forKey: .handControls) ?? d.handControls
        // An unknown steering name (a newer build's) falls back to the default instead of failing the load
        handSteering = (try? c.decodeIfPresent(HandSteering.self, forKey: .handSteering)) ?? d.handSteering
        swapHands = try c.decodeIfPresent(Bool.self, forKey: .swapHands) ?? d.swapHands
        sunElevationDeg = min(max(sunElevationDeg, Self.sunElevationRange.lowerBound), Self.sunElevationRange.upperBound)
        flightSpeed = min(max(flightSpeed, Self.flightSpeedRange.lowerBound), Self.flightSpeedRange.upperBound)
    }
}

/// Loads and saves GameSettings and the per-mode "tips seen" flags. Inject the
/// defaults (tests use a private suite).
public final class GameSettingsStore {
    /// Same key as the Mac's PlayerSettings.
    public static let settingsKey = "quietmoon.settings"
    public static func tipsSeenKey(_ mode: GameMode) -> String { "quietmoon.tipsSeen.\(mode.rawValue)" }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> GameSettings {
        guard let data = defaults.data(forKey: Self.settingsKey),
              let settings = try? JSONDecoder().decode(GameSettings.self, from: data) else { return GameSettings() }
        return settings
    }

    public func save(_ settings: GameSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.settingsKey) }
    }

    public func tipsSeen(_ mode: GameMode) -> Bool { defaults.bool(forKey: Self.tipsSeenKey(mode)) }

    public func markTipsSeen(_ mode: GameMode) { defaults.set(true, forKey: Self.tipsSeenKey(mode)) }

    public func resetTips() {
        for mode in GameMode.allCases { defaults.removeObject(forKey: Self.tipsSeenKey(mode)) }
    }
}
