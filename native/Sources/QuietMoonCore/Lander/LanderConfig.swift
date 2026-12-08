// Port of src/lander/config.ts (ADR-0002..0004). SI units.

import Foundation

public enum LanderConfig {
    public static let gravity = 1.62
    public static let dryMass = 4000.0
    public static let fuelMass = 2000.0
    public static let maxThrust = (4000.0 + 2000.0) * 1.62 * 2.2
    public static let maxBurnRate = 2000.0 / (0.45 * 120)
    public static let throttleStep = 0.05
    public static let throttleSlewRate = 0.5

    public static let maxTiltRad = 25 * Double.pi / 180
    public static let tiltSlewRate = 60 * Double.pi / 180
    public static let yawRate = 60 * Double.pi / 180
    public static let attitudeOmega = 6.0
    public static let attitudeZeta = 1.0

    public static let bodyHalfExtents = SIMD3<Double>(1.6, 1.1, 1.6)
    public static let legRadialOffset = 2.6
    public static let legFootRadius = 0.25
    public static let gearHeight = 2.6
    public static let eyeOffset = SIMD3<Double>(0, 0.55, -0.55)
    public static let cockpitViewPitchRad = 20 * Double.pi / 180
    public static let cockpitFovDeg = 75.0

    public enum Touchdown {
        public static let goodVSpeed = 3.0
        public static let goodDrift = 1.5
        public static let goodTiltDeg = 12.0
        public static let goodSlopeDeg = 12.0
        public static let perfectVSpeed = 1.0
        public static let perfectDrift = 0.5
        public static let perfectTiltDeg = 5.0
        public static let hardFactor = 2.0
        public static let restSpeed = 0.2
        public static let stabilityTimeS = 1.0
    }

    public enum Scoring {
        public static let touchdownGood = 500.0
        public static let touchdownHard = 200.0
        public static let softnessMax = 300.0
        public static let softnessBestVSpeed = 0.5
        public static let precisionMaxOnPad = 300.0
        public static let precisionMaxOffPad = 200.0
        public static let fuelBonusMax = 300.0
        public static let instrumentsBonus = 100.0
        public static let hoverHoldMultiplier = 0.8
        public static let starThresholds: [Double] = [600, 900, 1150]
    }

    public enum HUD {
        public static let vspeedGreen = 2.0
        public static let vspeedAmber = 3.0
        public static let readinessRevealAGL = 15.0
    }

    /// LanderMode: tilt beyond this is a tip-over crash.
    public static let tipOverDeg = 60.0
    public static let aftermathSeconds = 3.5
}
