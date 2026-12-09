// Where the low road starts: the Porch, the crest by the mirror, placed on the
// orbital geology so that the climb, the coast and the catch fly over real
// relief. Heron's orbit plane runs through it, westwards.
//
// The spot was chosen by simulation (see LowRoadTests): a crest about 1.7 km
// above the mean radius, nothing higher than about 2.6 km under the climb
// ("nothing in front of you higher than three"), and a coast on 96 tanks that
// meets the ground about 39 minutes after engine stop (the book's radar says forty-four).

import Foundation
import simd

public struct LowRoadSite: Equatable {
    /// Unit radial of the pad.
    public let up: SIMD3<Double>
    /// Unit horizontal launch heading: west, the way Heron travels.
    public let west: SIMD3<Double>
    /// Unit normal of the orbit plane (up × west).
    public let north: SIMD3<Double>
    /// Terrain height of the pad above the mean radius, in metres.
    public let elevation: Double

    public init(longitudeDegrees: Double, geology: OrbitGeology) {
        // Heron's plane is the default orbit plane of the Orbital descent mode (the
        // x-z plane, travelling +z at +x). Longitude runs along it.
        let p = longitudeDegrees * Double.pi / 180
        up = SIMD3(cos(p), 0, sin(p))
        west = SIMD3(-sin(p), 0, cos(p))
        north = simd_cross(up, west)
        elevation = geology.height(up)
    }

    public static func porch(geology: OrbitGeology) -> LowRoadSite {
        LowRoadSite(longitudeDegrees: 4, geology: geology)
    }

    /// Ground direction `arc` metres downrange (west) along the plane.
    public func direction(downrange arc: Double) -> SIMD3<Double> {
        let a = arc / OrbitConstants.moonRadius
        return cos(a) * up + sin(a) * west
    }

    /// In-plane position and velocity at downrange angle `angle` (radians).
    public func state(angle: Double, radius: Double, radialSpeed: Double, horizontalSpeed: Double) -> TwoBody.State {
        let u = cos(angle) * up + sin(angle) * west
        let t = -sin(angle) * up + cos(angle) * west
        return TwoBody.State(position: radius * u, velocity: radialSpeed * u + horizontalSpeed * t)
    }

    /// Sun direction for a sun `elevation` degrees above the western horizon,
    /// swung `azimuth` degrees north of the launch heading.
    public func sunDirection(elevation: Double, azimuth: Double = 8) -> SIMD3<Double> {
        let e = elevation * Double.pi / 180, az = azimuth * Double.pi / 180
        return simd_normalize(cos(e) * (cos(az) * west + sin(az) * north) + sin(e) * up)
    }

    /// Body orientation standing on the pad: thrust axis up, instrument top west.
    public var padOrientation: simd_quatd {
        Quat.fromBasis(north, up, west)
    }
}
