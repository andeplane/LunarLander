// Orbit cameras: the camera maths of src/orbit/OrbitView.ts (pointer handling,
// updateLocalFrame, drawFlight, drawChart, label occlusion), free of any renderer.

import Foundation
import simd

/// A camera in the Moon-centred inertial frame. It looks down its -Z axis with +Y up.
public struct OrbitView {
    /// Inertial metres from the Moon's centre.
    public var eye: SIMD3<Double>
    /// Camera axes -> inertial.
    public var orientation: simd_quatd
    /// Vertical field of view in radians.
    public var fovY: Double
    public static let near = 0.08

    public init(eye: SIMD3<Double>, orientation: simd_quatd, fovY: Double) {
        self.eye = eye
        self.orientation = orientation
        self.fovY = fovY
    }

    public var right: SIMD3<Double> { V3.rotate(SIMD3(1, 0, 0), by: orientation) }
    public var up: SIMD3<Double> { V3.rotate(SIMD3(0, 1, 0), by: orientation) }
    public var forward: SIMD3<Double> { V3.rotate(SIMD3(0, 0, -1), by: orientation) }

    /// NDC (x right, y up, each -1...1 on screen) of an inertial point, nil when behind the camera.
    public func project(_ point: SIMD3<Double>, aspect: Double) -> SIMD2<Double>? {
        let c = V3.rotate(point - eye, by: Quat.conjugate(orientation))
        guard c.z < 0 else { return nil }
        let f = 1 / tan(fovY / 2)
        return SIMD2((c.x * f / aspect) / -c.z, (c.y * f) / -c.z)
    }

    /// True when the sightline from the eye to `point` passes through the solid Moon
    /// (the web's placeLabel test, in lunar radii).
    public func occulted(_ point: SIMD3<Double>) -> Bool {
        let camera = V3.divide(eye, OrbitConstants.moonRadius)
        let target = V3.divide(point, OrbitConstants.moonRadius)
        let eyeRay = target - camera
        let lengthSq = V3.lengthSq(eyeRay)
        guard lengthSq > 0 else { return false }
        let closest = max(0, min(1, -V3.dot(camera, eyeRay) / lengthSq))
        return V3.lengthSq(V3.addScaled(camera, eyeRay, closest)) < 0.99998
    }
}

/// The chase camera of the flight view and the orbit-map camera, with the
/// parallel-transported local horizon frame they share.
public struct OrbitCameraRig {
    public enum Mode: String { case flight, map }

    public var flightYaw = 2.26, flightPitch = 0.19, flightRange = 17.0
    public var mapYaw = 0.34, mapPitch = 0.52
    /// Distance relative to the opening globe view. Zoom transfers focus to the LM.
    public var mapRange = 1.0

    public private(set) var radial = SIMD3<Double>(1, 0, 0)
    public private(set) var localX = SIMD3<Double>(0, -1, 0)
    public private(set) var localZ = SIMD3<Double>(0, 0, 1)
    private var lastRadial = SIMD3<Double>(1, 0, 0)
    private var lastElapsed = -1.0

    public static let flightFovY = 46 * (Double.pi / 180)
    public static let mapFovY = 40 * (Double.pi / 180)

    public init() {}

    /// Forget the transported frame (a restart: elapsed time went backwards). Camera angles stay.
    public mutating func reset() {
        lastRadial = SIMD3(1, 0, 0)
        radial = SIMD3(1, 0, 0)
        localX = SIMD3(0, -1, 0)
        localZ = SIMD3(0, 0, 1)
        lastElapsed = -1
    }

    /// Parallel-transport the observer's horizontal axis. Geographic east flips
    /// at a pole, while the external camera should move smoothly overhead.
    /// Call once per frame, before `view`.
    public mutating func track(_ s: OrbitFlightState) {
        if s.elapsed < lastElapsed {
            lastRadial = SIMD3(1, 0, 0)
            localZ = SIMD3(0, 0, 1)
        }
        lastElapsed = s.elapsed
        radial = V3.normalize(s.position)
        let transport = Quat.fromUnitVectors(lastRadial, radial)
        localZ = V3.rotate(localZ, by: transport)
        localX = V3.normalize(V3.cross(radial, localZ))
        localZ = V3.normalize(V3.cross(localX, radial))
        lastRadial = radial
    }

    /// Local (X, radial, Z) -> inertial.
    public var frame: simd_quatd { Quat.fromBasis(localX, radial, localZ) }

    /// Local horizon components -> inertial direction (the web's `frame` matrix).
    public func toInertial(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(localX.x * v.x + radial.x * v.y + localZ.x * v.z,
              localX.y * v.x + radial.y * v.y + localZ.y * v.z,
              localX.z * v.x + radial.z * v.y + localZ.z * v.z)
    }

    /// Pointer drag in points; dy positive = pointer moved down (web clientY).
    public mutating func drag(dx: Double, dy: Double, mode: Mode) {
        switch mode {
        case .map:
            mapYaw += dx * 0.006
            mapPitch = min(max(mapPitch + dy * 0.006, -1.48), 1.48)
        case .flight:
            flightYaw -= dx * 0.008
            flightPitch = min(max(flightPitch + dy * 0.006, -0.2), 1.3)
        }
    }

    /// Web wheel deltaY in pixels (positive zooms out).
    public mutating func zoom(pixels: Double, mode: Mode, aspect: Double) {
        let ratio = exp(min(max(pixels, -500), 500) * (mode == .map ? 0.005 : 0.002))
        zoomBy(ratio: ratio, mode: mode, aspect: aspect)
    }

    /// Multiply the camera distance (pinch gestures use this directly).
    public mutating func zoomBy(ratio: Double, mode: Mode, aspect: Double) {
        switch mode {
        case .map: mapRange = min(max(mapRange * ratio, Self.vesselScale(6, aspect: aspect)), 4)
        case .flight: flightRange = min(max(flightRange * ratio, 6), 240)
        }
    }

    public mutating func focusMoon() {
        mapRange = 1
    }

    public mutating func focusVessel(aspect: Double) {
        mapRange = Self.vesselScale(13, aspect: aspect)
    }

    static func vesselScale(_ metres: Double, aspect: Double) -> Double {
        let halfFov = atan(tan(20 * (Double.pi / 180)) * min(1, aspect))
        return (metres * sin(halfFov * 0.78)) / OrbitConstants.moonRadius
    }

    /// Blend of the map camera between orbiting the Moon (0) and following the LM (1).
    public func mapFollow(aspect: Double) -> Double {
        1 - Self.smoothstep(mapDistance(aspect: aspect), 1.45, 3.35)
    }

    /// Map camera distance from its focus, in lunar radii.
    func mapDistance(aspect: Double) -> Double {
        let halfAngle = atan(tan(Self.mapFovY / 2) * min(1, aspect))
        return max(6 / OrbitConstants.moonRadius, mapRange / sin(halfAngle * 0.78))
    }

    /// three.js MathUtils.smoothstep(x, min, max).
    static func smoothstep(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        if x <= lo { return 0 }
        if x >= hi { return 1 }
        let t = (x - lo) / (hi - lo)
        return t * t * (3 - 2 * t)
    }

    /// three.js Matrix4.lookAt: camera basis (columns x, y, z) for an eye looking at target.
    static func lookAtBasis(eye: SIMD3<Double>, target: SIMD3<Double>, up: SIMD3<Double>)
        -> (x: SIMD3<Double>, y: SIMD3<Double>, z: SIMD3<Double>) {
        var z = eye - target
        if V3.lengthSq(z) == 0 { z.z = 1 }   // eye and target are in the same position
        z = V3.normalize(z)
        var x = V3.cross(up, z)
        if V3.lengthSq(x) == 0 {
            // up and z are parallel
            if abs(up.z) == 1 { z.x += 0.0001 } else { z.z += 0.0001 }
            z = V3.normalize(z)
            x = V3.cross(up, z)
        }
        x = V3.normalize(x)
        let y = V3.cross(z, x)
        return (x, y, z)
    }

    public func view(mode: Mode, state: OrbitFlightState, aspect: Double, flight: OrbitFlight) -> OrbitView {
        switch mode {
        case .flight: return flightView(state: state, aspect: aspect, flight: flight)
        case .map: return mapView(state: state, aspect: aspect, flight: flight)
        }
    }

    /// OrbitView.drawFlight: a chase camera in the local horizon frame, lifted clear of the ground.
    private func flightView(state: OrbitFlightState, aspect: Double, flight: OrbitFlight) -> OrbitView {
        let gear = LanderConfig.gearHeight
        let range = flightRange * max(1, 0.9 / aspect)
        var position = SIMD3<Double>(sin(flightYaw) * cos(flightPitch) * range,
                                     gear + 2 + sin(flightPitch) * range,
                                     cos(flightYaw) * cos(flightPitch) * range)
        var centreToEye = toInertial(position) + state.position
        let lift = max(0, 0.85 - flight.groundClearance(centreToEye))
        position.y += lift
        centreToEye = V3.addScaled(centreToEye, radial, lift)
        let basis = Self.lookAtBasis(eye: position, target: SIMD3(0, gear + 0.8, 0), up: SIMD3(0, 1, 0))
        let orientation = Quat.fromBasis(toInertial(basis.x), toInertial(basis.y), toInertial(basis.z))
        return OrbitView(eye: centreToEye, orientation: orientation, fovY: Self.flightFovY)
    }

    /// OrbitView.drawChart: at wide scales orbit the Moon; as the player zooms in, centre the
    /// camera on the moving vessel and orbit it in its local horizon frame. Worked in lunar radii.
    private func mapView(state: OrbitFlightState, aspect: Double, flight: OrbitFlight) -> OrbitView {
        let moonRadius = OrbitConstants.moonRadius
        let distance = mapDistance(aspect: aspect)
        let follow = 1 - Self.smoothstep(distance, 1.45, 3.35)
        let cosPitch = cos(mapPitch)
        var direction = SIMD3<Double>(cos(mapYaw) * cosPitch, sin(mapPitch), sin(mapYaw) * cosPitch)
        let rotation = Quat.slerp(Quat.identity, frame, follow)
        direction = V3.rotate(direction, by: rotation)
        var focus = state.position * (follow / moonRadius)
        if follow == 1 {
            focus = V3.addScaled(focus, radial, (LanderConfig.gearHeight + 0.8) / moonRadius)
        }
        var position = V3.addScaled(focus, direction, distance)
        var centreToEye = position * moonRadius
        let clearance = flight.groundClearance(centreToEye)
        if clearance < 0.85 {
            centreToEye = V3.normalize(centreToEye) * (V3.length(centreToEye) + 0.85 - clearance)
            position = V3.divide(centreToEye, moonRadius)
        }
        let up = V3.rotate(SIMD3(0, 1, 0), by: rotation)
        let basis = Self.lookAtBasis(eye: position, target: focus, up: up)
        return OrbitView(eye: centreToEye, orientation: Quat.fromBasis(basis.x, basis.y, basis.z), fovY: Self.mapFovY)
    }
}
