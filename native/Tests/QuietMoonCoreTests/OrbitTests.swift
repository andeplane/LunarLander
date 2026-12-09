// Compares the Swift orbital descent core (QuietMoonCore/Orbit) against values
// generated from the TypeScript in src/orbit (native/scripts/golden-orbit.ts).
// A failure here means the native orbit mode would fly, collide or draw its
// instruments differently from the web build.

import XCTest
import simd
import QuietMoonAssets
@testable import QuietMoonCore

final class OrbitTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "orbit-golden", withExtension: "json", subdirectory: "Fixtures")!
        let data = try! Data(contentsOf: url)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    static let geology: OrbitGeology = {
        let url = QuietMoonAssets.url("geology-atlas.bin")!
        return OrbitGeology(atlas: try! Data(contentsOf: url))!
    }()

    static let flight = OrbitFlight(geology: geology)

    var g: [String: Any] { Self.golden }
    var flight: OrbitFlight { Self.flight }

    // MARK: Helpers

    struct Tolerance {
        var position, velocity, rotation, rates, fuel, rcsFuel, elapsed, throttle: Double
        var firing: Float

        static let tight = Tolerance(position: 1e-5, velocity: 1e-8, rotation: 1e-10, rates: 1e-10, fuel: 1e-8,
                                     rcsFuel: 1e-9, elapsed: 1e-9, throttle: 1e-9, firing: 1e-6)
        /// Long flights (thousands of steps, contact with the terrain): tiny libm differences add up.
        static let loose = Tolerance(position: 1.0, velocity: 1e-2, rotation: 1e-5, rates: 1e-5, fuel: 1e-2,
                                     rcsFuel: 1e-3, elapsed: 1e-2, throttle: 1e-4, firing: 1e-3)
    }

    static func vec(_ any: Any?) -> SIMD3<Double> {
        let a = any as! [Double]
        return SIMD3(a[0], a[1], a[2])
    }

    static func state(_ j: [String: Any]) -> OrbitFlightState {
        let q = j["q"] as! [Double]
        return OrbitFlightState(
            position: vec(j["p"]),
            velocity: vec(j["v"]),
            orientation: simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3]),
            angularVelocity: vec(j["w"]),
            thrustAxis: vec(j["thrust"]),
            throttle: j["throttle"] as! Double,
            fuel: j["fuel"] as! Double,
            rcsFuel: j["rcsFuel"] as! Double,
            rcsFiring: (j["rcsFiring"] as! [Double]).map { Float($0) },
            arrestingSpin: j["arrestingSpin"] as! Bool,
            elapsed: j["elapsed"] as! Double,
            status: OrbitFlightState.Status(rawValue: j["status"] as! String)!)
    }

    func assertVec(_ actual: SIMD3<Double>, _ expected: Any?, accuracy: Double, _ message: String,
                   file: StaticString = #filePath, line: UInt = #line) {
        let e = Self.vec(expected)
        XCTAssertEqual(actual.x, e.x, accuracy: accuracy, "\(message) x", file: file, line: line)
        XCTAssertEqual(actual.y, e.y, accuracy: accuracy, "\(message) y", file: file, line: line)
        XCTAssertEqual(actual.z, e.z, accuracy: accuracy, "\(message) z", file: file, line: line)
    }

    func assertState(_ s: OrbitFlightState, _ j: [String: Any], _ t: Tolerance, _ message: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(s.status.rawValue, j["status"] as! String, "\(message) status", file: file, line: line)
        assertVec(s.position, j["p"], accuracy: t.position, "\(message) position", file: file, line: line)
        assertVec(s.velocity, j["v"], accuracy: t.velocity, "\(message) velocity", file: file, line: line)
        let q = j["q"] as! [Double]
        XCTAssertEqual(s.orientation.imag.x, q[0], accuracy: t.rotation, "\(message) qx", file: file, line: line)
        XCTAssertEqual(s.orientation.imag.y, q[1], accuracy: t.rotation, "\(message) qy", file: file, line: line)
        XCTAssertEqual(s.orientation.imag.z, q[2], accuracy: t.rotation, "\(message) qz", file: file, line: line)
        XCTAssertEqual(s.orientation.real, q[3], accuracy: t.rotation, "\(message) qw", file: file, line: line)
        assertVec(s.angularVelocity, j["w"], accuracy: t.rates, "\(message) rates", file: file, line: line)
        assertVec(s.thrustAxis, j["thrust"], accuracy: t.rotation * 10, "\(message) thrust axis", file: file, line: line)
        XCTAssertEqual(s.throttle, j["throttle"] as! Double, accuracy: t.throttle, "\(message) throttle", file: file, line: line)
        XCTAssertEqual(s.fuel, j["fuel"] as! Double, accuracy: t.fuel, "\(message) fuel", file: file, line: line)
        XCTAssertEqual(s.rcsFuel, j["rcsFuel"] as! Double, accuracy: t.rcsFuel, "\(message) RCS fuel", file: file, line: line)
        XCTAssertEqual(s.elapsed, j["elapsed"] as! Double, accuracy: t.elapsed, "\(message) elapsed", file: file, line: line)
        XCTAssertEqual(s.arrestingSpin, j["arrestingSpin"] as! Bool, "\(message) arresting spin", file: file, line: line)
        let firing = j["rcsFiring"] as! [Double]
        XCTAssertEqual(s.rcsFiring.count, firing.count, "\(message) jets", file: file, line: line)
        for (i, duty) in firing.enumerated() where i < s.rcsFiring.count {
            XCTAssertEqual(s.rcsFiring[i], Float(duty), accuracy: t.firing, "\(message) jet \(i)", file: file, line: line)
        }
    }

    static func attitude(_ name: String) -> OrbitAttitude {
        switch name {
        case "retrograde": return .retrograde
        case "prograde": return .prograde
        case "upright": return .upright
        case "pitch": return .pitch
        case "guided": return .guided
        default: return .inertial
        }
    }

    // MARK: Geology

    func testAtlas() {
        let geology = Self.geology
        XCTAssertEqual(geology.texels.count, OrbitGeology.size * OrbitGeology.size * 4)
        XCTAssertEqual(OrbitGeology.layers.count, 4)
        XCTAssertEqual(OrbitGeology.halfToFloat(0x3c00), 1)
        XCTAssertEqual(OrbitGeology.halfToFloat(0xc000), -2)
        XCTAssertEqual(OrbitGeology.halfToFloat(0x3555), 0.33325195)
        XCTAssertEqual(OrbitGeology.halfToFloat(0x0001), 5.9604645e-8)
        XCTAssertEqual(OrbitGeology.halfToFloat(0), 0)
        // The atlas relief is a small fraction of a tile and its tint averages near one.
        XCTAssertLessThan(abs(geology.meanHeight), 0.018)
        XCTAssertGreaterThan(geology.meanTint, 0.2)
    }

    func testTerrainHeight() {
        for e in g["geology"] as! [[Double]] {
            XCTAssertEqual(Self.geology.height(SIMD3(e[0], e[1], e[2])), e[3], accuracy: 1e-6,
                           "terrain height toward \(e[0]), \(e[1]), \(e[2])")
        }
    }

    // MARK: Flight

    func testLaunch() {
        for entry in g["launch"] as! [[String: Any]] {
            let inclination = entry["inclination"] as! Double
            let s = OrbitFlight.launch(inclinationDegrees: inclination)
            assertState(s, entry["state"] as! [String: Any], .tight, "launch \(inclination)")
            let v = OrbitFlight.velocities(s)
            XCTAssertEqual(v.radial, entry["radial"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(v.tangent, entry["tangent"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(OrbitFlight.altitude(s.position), entry["altitude"] as! Double, accuracy: 1e-6)
            XCTAssertEqual(flight.groundClearance(s.position), entry["clearance"] as! Double, accuracy: 1e-6)
            XCTAssertEqual(OrbitFlight.deltaV(fuel: s.fuel, rcsFuel: s.rcsFuel), entry["deltaV"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(OrbitFlight.deltaV(fuel: s.fuel), entry["deltaVDefault"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(OrbitFlight.fullThrustAcceleration(s), entry["fullThrust"] as! Double, accuracy: 1e-12)
            let frame = OrbitFlight.groundFrame(s)
            let expected = entry["groundFrame"] as! [String: Any]
            assertVec(frame.radial, expected["radial"], accuracy: 1e-12, "radial")
            assertVec(frame.downrange, expected["downrange"], accuracy: 1e-12, "downrange")
            assertVec(frame.normal, expected["normal"], accuracy: 1e-12, "normal")
        }
        XCTAssertEqual(OrbitFlight.warpLevels.count, 9)
        XCTAssertEqual(OrbitRCS.nozzles.count, 16)
        XCTAssertEqual(OrbitRCS.nozzles[2], SIMD3(-1, 0, 0))
        XCTAssertEqual(OrbitRCS.nozzles[15], SIMD3(0, 0, 1))
    }

    func testScriptedFlights() {
        for entry in g["flights"] as! [[String: Any]] {
            let name = entry["name"] as! String
            var s = Self.state(entry["start"] as! [String: Any])
            for (index, segment) in (entry["segments"] as! [[String: Any]]).enumerated() {
                var controls = OrbitControls(attitude: Self.attitude(segment["attitude"] as! String),
                                             lever: segment["lever"] as! Double,
                                             hold: segment["hold"] as! Bool)
                controls.pitchInput = segment["pitchInput"] as! Double
                controls.yawInput = segment["yawInput"] as! Double
                controls.rollInput = segment["rollInput"] as! Double
                controls.pitchDeg = segment["pitchDeg"] as! Double
                if segment["kill"] as! Bool { OrbitFlight.killRotation(&s) }
                let dt = segment["dt"] as! Double, warp = segment["warp"] as! Double
                for _ in 0..<(segment["steps"] as! Int) {
                    flight.advance(&s, controls: controls, seconds: dt, requestedWarp: warp)
                }
                let loose = (segment["tol"] as! String) == "loose"
                let t: Tolerance = loose ? .loose : .tight
                let label = "\(name), segment \(index)"
                assertState(s, segment["after"] as! [String: Any], t, label)
                let v = OrbitFlight.velocities(s)
                XCTAssertEqual(v.radial, segment["radial"] as! Double, accuracy: t.velocity * 10, "\(label) radial speed")
                XCTAssertEqual(v.tangent, segment["tangent"] as! Double, accuracy: t.velocity * 10, "\(label) tangent speed")
                XCTAssertEqual(flight.groundClearance(s.position), segment["clearance"] as! Double,
                               accuracy: t.position * 10, "\(label) clearance")
                XCTAssertEqual(OrbitFlight.altitude(s.position), segment["altitude"] as! Double,
                               accuracy: t.position * 10, "\(label) altitude")
            }
        }
    }

    /// The headline behaviour, independent of exact numbers: the guided descent lands softly with fuel left.
    func testGuidedDescentLands() {
        var s = OrbitFlight.launch()
        XCTAssertGreaterThan(OrbitFlight.deltaV(fuel: s.fuel), 2500)
        let controls = OrbitControls(attitude: .guided)
        var steps = 0
        while steps < 3000 && s.status == .flying {
            flight.advance(&s, controls: controls, seconds: 1)
            steps += 1
        }
        XCTAssertEqual(s.status, .landed)
        XCTAssertGreaterThan(s.fuel, 0)
        let v = OrbitFlight.velocities(s)
        XCTAssertLessThan(abs(v.tangent), 1.5)
        XCTAssertLessThan(abs(v.radial), 3)
        XCTAssertGreaterThan(s.elapsed, 300)
        XCTAssertEqual(flight.groundClearance(s.position), 0, accuracy: 1e-4)
        // A finished flight no longer advances.
        let frozen = s
        flight.advance(&s, controls: controls, seconds: 1)
        XCTAssertEqual(s.position, frozen.position)
        XCTAssertEqual(s.elapsed, frozen.elapsed)
    }

    func testPredictPath() {
        for entry in g["paths"] as! [[String: Any]] {
            let name = entry["name"] as! String
            let s = Self.state(entry["state"] as! [String: Any])
            let path = flight.predictPath(s)
            let expected = entry["path"] as! [String: Any]
            XCTAssertEqual(path.points.count, expected["count"] as! Int, "\(name) point count")
            for sample in expected["points"] as! [[Double]] {
                let i = Int(sample[0])
                guard i < path.points.count else { continue }
                assertVec(path.points[i], Array(sample[1...]), accuracy: 1e-2, "\(name) point \(i)")
            }
            XCTAssertEqual(path.periAltitude, expected["periAltitude"] as! Double, accuracy: 1e-4, "\(name) periapsis altitude")
            if let apo = expected["apoAltitude"] as? Double {
                XCTAssertNotNil(path.apoAltitude, "\(name) apoapsis altitude")
                XCTAssertEqual(path.apoAltitude ?? .nan, apo, accuracy: 1e-4, "\(name) apoapsis altitude")
            } else {
                XCTAssertNil(path.apoAltitude, "\(name) is unbound")
            }
            for (key, actual) in [("periapsis", path.periapsis), ("apoapsis", path.apoapsis), ("impact", path.impact)] {
                if expected[key] is [Double] {
                    XCTAssertNotNil(actual, "\(name) \(key)")
                    if let actual { assertVec(actual, expected[key], accuracy: 1e-2, "\(name) \(key)") }
                } else {
                    XCTAssertNil(actual, "\(name) has no \(key)")
                }
            }
            if let impact = path.impact {
                XCTAssertEqual(flight.groundClearance(impact), 0, accuracy: 1e-4, "\(name) impact is on the ground")
            }
        }
    }

    func testSafeWarp() {
        for entry in g["warp"] as! [[String: Any]] {
            var s = OrbitFlight.launch()
            s.position = Self.vec(entry["p"])
            let requested = entry["requested"] as! Double
            XCTAssertEqual(flight.safeWarp(s, requested: requested), entry["warp"] as! Double,
                           "warp \(requested) at altitude \(OrbitFlight.altitude(s.position))")
        }
    }

    // MARK: Navball

    func testNavball() {
        for (index, entry) in (g["navball"] as! [[String: Any]]).enumerated() {
            let s = Self.state(entry["state"] as! [String: Any])
            let f = OrbitNavball.instrumentFrame(s)
            assertVec(f.up, entry["up"], accuracy: 1e-10, "navball \(index) up")
            assertVec(f.east, entry["east"], accuracy: 1e-10, "navball \(index) east")
            assertVec(f.north, entry["north"], accuracy: 1e-10, "navball \(index) north")
            if entry["prograde"] is [Double] {
                XCTAssertNotNil(f.prograde, "navball \(index) prograde")
                if let prograde = f.prograde { assertVec(prograde, entry["prograde"], accuracy: 1e-10, "navball \(index) prograde") }
            } else {
                XCTAssertNil(f.prograde, "navball \(index) has no velocity")
            }
            XCTAssertEqual(OrbitNavball.headingDegrees(f), entry["heading"] as! Int, "navball \(index) heading")

            let cues = OrbitNavball.navigationCues(f)
            let groups = entry["groups"] as! [[[String: Any]]]
            XCTAssertEqual(cues.groups.count, groups.count, "navball \(index) cue groups")
            for (gi, group) in groups.enumerated() where gi < cues.groups.count {
                XCTAssertEqual(cues.groups[gi].count, group.count, "navball \(index) group \(gi)")
                for (mi, mark) in group.enumerated() where mi < cues.groups[gi].count {
                    let cue = cues.groups[gi][mi]
                    XCTAssertEqual(cue.name, mark["name"] as! String)
                    XCTAssertEqual(cue.aft, mark["aft"] as! Bool, "navball \(index) \(cue.name) aft")
                    XCTAssertEqual(cue.arrow, mark["arrow"] as! Bool, "navball \(index) \(cue.name) arrow")
                    XCTAssertEqual(cue.x, mark["x"] as! Double, accuracy: 1e-7, "navball \(index) \(cue.name) x")
                    XCTAssertEqual(cue.y, mark["y"] as! Double, accuracy: 1e-7, "navball \(index) \(cue.name) y")
                }
            }
            let captions = entry["captions"] as! [[String: Any]]
            XCTAssertEqual(cues.captions.count, captions.count, "navball \(index) captions")
            for (ci, caption) in captions.enumerated() where ci < cues.captions.count {
                let c = cues.captions[ci]
                XCTAssertEqual(c.text, caption["text"] as! String)
                XCTAssertEqual(c.x, caption["x"] as! Double, accuracy: 1e-7, "navball \(index) caption \(c.text) x")
                XCTAssertEqual(c.y, caption["y"] as! Double, accuracy: 1e-7, "navball \(index) caption \(c.text) y")
                XCTAssertEqual(c.half, caption["half"] as! Double, accuracy: 1e-9)
                XCTAssertEqual(c.names.joined(separator: "/") + (c.text.hasSuffix(" AFT") ? " AFT" : ""), c.text)
            }
        }
        // The graticule helpers.
        let north = OrbitNavball.localDirection(heading: 0, pitch: 0)
        XCTAssertEqual(north.z, 1, accuracy: 1e-12)
        let east = OrbitNavball.localDirection(heading: 90, pitch: 0)
        XCTAssertEqual(east.x, 1, accuracy: 1e-12)
        let f = OrbitNavball.instrumentFrame(OrbitFlight.launch())
        let shown = OrbitNavball.onDisplay(SIMD3(0, 1, 0), f)
        XCTAssertEqual(shown.x, f.up.x, accuracy: 1e-12)
        XCTAssertEqual(shown.y, f.up.y, accuracy: 1e-12)
        XCTAssertEqual(shown.z, f.up.z, accuracy: 1e-12)
    }

    // MARK: Cameras

    func testCameras() {
        for entry in g["cameras"] as! [[String: Any]] {
            let name = entry["name"] as! String
            let mode = OrbitCameraRig.Mode(rawValue: entry["mode"] as! String)!
            let aspect = entry["aspect"] as! Double
            var rig = OrbitCameraRig()
            let states = (entry["track"] as! [[String: Any]]).map(Self.state)
            for s in states { rig.track(s) }
            for action in entry["actions"] as! [[Any]] {
                switch action[0] as! String {
                case "drag":
                    rig.drag(dx: action[1] as! Double, dy: action[2] as! Double,
                             mode: OrbitCameraRig.Mode(rawValue: action[3] as! String)!)
                case "zoom":
                    rig.zoom(pixels: action[1] as! Double, mode: OrbitCameraRig.Mode(rawValue: action[2] as! String)!,
                             aspect: action[3] as! Double)
                case "mapRange": rig.mapRange = action[1] as! Double
                case "flightRange": rig.flightRange = action[1] as! Double
                default: XCTFail("unknown camera action in \(name)")
                }
            }
            let expectedRig = entry["rig"] as! [String: Double]
            XCTAssertEqual(rig.flightYaw, expectedRig["flightYaw"]!, accuracy: 1e-12, "\(name) flight yaw")
            XCTAssertEqual(rig.flightPitch, expectedRig["flightPitch"]!, accuracy: 1e-12, "\(name) flight pitch")
            XCTAssertEqual(rig.flightRange, expectedRig["flightRange"]!, accuracy: 1e-9, "\(name) flight range")
            XCTAssertEqual(rig.mapYaw, expectedRig["mapYaw"]!, accuracy: 1e-12, "\(name) map yaw")
            XCTAssertEqual(rig.mapPitch, expectedRig["mapPitch"]!, accuracy: 1e-12, "\(name) map pitch")
            XCTAssertEqual(rig.mapRange, expectedRig["mapRange"]!, accuracy: 1e-15, "\(name) map range")
            assertVec(rig.radial, entry["radial"], accuracy: 1e-12, "\(name) radial")
            assertVec(rig.localX, entry["localX"], accuracy: 1e-10, "\(name) local X")
            assertVec(rig.localZ, entry["localZ"], accuracy: 1e-10, "\(name) local Z")
            // The frame quaternion carries the same axes.
            assertVec(simd_act(rig.frame, SIMD3(0, 1, 0)), entry["radial"], accuracy: 1e-10, "\(name) frame up")
            assertVec(simd_act(rig.frame, SIMD3(1, 0, 0)), entry["localX"], accuracy: 1e-10, "\(name) frame X")

            let view = rig.view(mode: mode, state: states[states.count - 1], aspect: aspect, flight: flight)
            assertVec(view.eye, entry["eye"], accuracy: 1e-4, "\(name) eye")
            assertVec(view.right, entry["x"], accuracy: 1e-8, "\(name) camera right")
            assertVec(view.up, entry["y"], accuracy: 1e-8, "\(name) camera up")
            assertVec(-view.forward, entry["z"], accuracy: 1e-8, "\(name) camera back")
            XCTAssertEqual(view.fovY, entry["fov"] as! Double, accuracy: 1e-12, "\(name) field of view")
            XCTAssertEqual(flight.groundClearance(view.eye), entry["eyeClearance"] as! Double, accuracy: 1e-3,
                           "\(name) eye clearance")
            for (index, projection) in (entry["projections"] as! [[String: Any]]).enumerated() {
                let point = Self.vec(projection["point"])
                XCTAssertEqual(view.occulted(point), projection["occulted"] as! Bool, "\(name) point \(index) occulted")
                if let ndc = projection["ndc"] as? [Double] {
                    let actual = view.project(point, aspect: aspect)
                    XCTAssertNotNil(actual, "\(name) point \(index) is in front of the camera")
                    if let actual {
                        XCTAssertEqual(actual.x, ndc[0], accuracy: 1e-6 * max(1, abs(ndc[0])), "\(name) point \(index) x")
                        XCTAssertEqual(actual.y, ndc[1], accuracy: 1e-6 * max(1, abs(ndc[1])), "\(name) point \(index) y")
                    }
                } else {
                    XCTAssertNil(view.project(point, aspect: aspect), "\(name) point \(index) is behind the camera")
                }
            }
        }
    }

    func testCameraFocusAndReset() {
        var rig = OrbitCameraRig()
        rig.focusVessel(aspect: 1.6)
        // The "map, focused on the vessel" golden case sets the same range.
        let focused = (g["cameras"] as! [[String: Any]]).first { ($0["name"] as! String) == "map, focused on the vessel" }!
        XCTAssertEqual(rig.mapRange, (focused["rig"] as! [String: Double])["mapRange"]!, accuracy: 1e-18)
        XCTAssertEqual(rig.mapFollow(aspect: 1.6), 1)
        rig.focusMoon()
        XCTAssertEqual(rig.mapRange, 1)
        XCTAssertEqual(rig.mapFollow(aspect: 1.6), 0)

        // Restarting (elapsed goes backwards) returns the transported frame to its launch pose.
        var s = OrbitFlight.launch(inclinationDegrees: 20)
        rig.track(s)
        let first = (rig.radial, rig.localX, rig.localZ)
        flight.advance(&s, controls: OrbitControls(attitude: .prograde), seconds: 2, requestedWarp: 256)
        rig.track(s)
        XCTAssertNotEqual(rig.radial, first.0)
        rig.track(OrbitFlight.launch(inclinationDegrees: 20))
        XCTAssertEqual(rig.radial, first.0)
        XCTAssertEqual(rig.localX, first.1)
        XCTAssertEqual(rig.localZ, first.2)
        rig.reset()
        XCTAssertEqual(rig.localZ, SIMD3(0, 0, 1))
    }
}
