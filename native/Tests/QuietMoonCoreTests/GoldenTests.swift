// Compares the Swift core against values generated from the TypeScript web
// engine (native/scripts/golden.ts). A failure here means the native moon,
// missions or flight model would differ from the web build.

import XCTest
import simd
@testable import QuietMoonCore

final class GoldenTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "golden", withExtension: "json", subdirectory: "Fixtures")!
        let data = try! Data(contentsOf: url)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    var g: [String: Any] { Self.golden }

    func testAlea() {
        for entry in g["alea"] as! [[String: Any]] {
            let seed = entry["seed"] as! [String]
            var rng = Alea(strings: seed)
            for expected in entry["values"] as! [Double] {
                XCTAssertEqual(rng.next(), expected, "seed \(seed)")
            }
        }
    }

    func testSimplex() {
        let s = g["simplex"] as! [String: Any]
        let noise = SimplexNoise2D(alea: Alea(s["seed"] as! Int))
        for sample in s["samples"] as! [[Double]] {
            XCTAssertEqual(noise(sample[0], sample[1]), sample[2], accuracy: 1e-12)
        }
    }

    func testCratersRegion() {
        let c = g["cratersRegion00"] as! [String: Any]
        let craters = generateCratersForRegion(gridX: 0, gridZ: 0, chunkWidth: 400, chunkDepth: 400,
                                               params: TerrainConfig.default.crater)
        XCTAssertEqual(craters.count, c["count"] as! Int)
        for (i, e) in (c["first"] as! [[Double]]).enumerated() {
            XCTAssertEqual(craters[i].centerX, e[0], accuracy: 1e-9)
            XCTAssertEqual(craters[i].centerZ, e[1], accuracy: 1e-9)
            XCTAssertEqual(craters[i].radius, e[2], accuracy: 1e-9)
            XCTAssertEqual(craters[i].depth, e[3], accuracy: 1e-9)
            XCTAssertEqual(craters[i].rimHeight, e[4], accuracy: 1e-9)
            XCTAssertEqual(craters[i].freshness, e[5], accuracy: 1e-9)
        }
    }

    func testHeights() {
        let sampler = TerrainHeightSampler()
        for e in g["heights"] as! [[Double]] {
            XCTAssertEqual(sampler.height(e[0], e[1]), e[2], accuracy: 1e-6, "height at \(e[0]), \(e[1])")
            XCTAssertEqual(sampler.slope(e[0], e[1]), e[3], accuracy: 1e-4, "slope at \(e[0]), \(e[1])")
        }
    }

    func testChunkMesh() {
        let m = g["chunkMesh"] as! [String: Any]
        let mesh = generateChunk(config: .default, gridX: m["gridX"] as! Int, gridZ: m["gridZ"] as! Int,
                                 resolution: m["resolution"] as! Int)
        let positions = m["positions"] as! [Double]
        let normals = m["normals"] as! [Double]
        XCTAssertEqual(mesh.positions.count, positions.count)
        for i in 0..<min(positions.count, mesh.positions.count) {
            XCTAssertEqual(Double(mesh.positions[i]), positions[i], accuracy: 1e-3, "position \(i)")
            XCTAssertEqual(Double(mesh.normals[i]), normals[i], accuracy: 1e-4, "normal \(i)")
        }
    }

    func testLod() {
        for e in g["lod"] as! [[Double]] {
            let lod = lodLevelForScreenSize(distance: e[0], chunkWidth: 400, fovRadians: 70 * .pi / 180,
                                            screenHeight: 1080, targetPixels: 4)
            XCTAssertEqual(lod, Int(e[1]), "distance \(e[0])")
        }
    }

    func testMissions() {
        for e in g["missions"] as! [[String: Any]] {
            let m = missionParams(index: e["index"] as! Int)
            XCTAssertEqual(m.seed, e["seed"] as! Double)
            XCTAssertEqual(m.spawnDistance, e["spawnDistance"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(m.spawnAltitudeAGL, e["spawnAltitudeAGL"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(m.spawnHorizontalSpeed, e["spawnHorizontalSpeed"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(m.spawnDescentRate, e["spawnDescentRate"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(m.spawnBearingError, e["spawnBearingError"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(m.padRadius, e["padRadius"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(fuelCapacity(for: m), e["fuel"] as! Double, accuracy: 1e-9)
        }
    }

    func testAttitude() {
        let a = g["attitude"] as! [String: Any]
        let q = a["quat"] as! [Double], w = a["angVel"] as! [Double], cmd = a["cmd"] as! [Double]
        var ctl = AttitudeController()
        ctl.reset(yawHeading: a["initialYaw"] as! Double)
        let quat = simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3])
        for expected in a["outputs"] as! [[Double]] {
            let out = ctl.update(dt: 1.0 / 60, cmd: AttitudeCommand(tiltX: cmd[0], tiltY: cmd[1], yaw: cmd[2]),
                                 current: quat, angularVelocity: [w[0], w[1], w[2]])
            for k in 0..<3 { XCTAssertEqual(out[k], expected[k], accuracy: 1e-9) }
        }
    }

    func testEngine() {
        var eng = EngineModel(fuelCapacityKg: 900)
        let expected = g["engine"] as! [[Double]]
        let inputs = [EngineInput(throttleHeld: 1), EngineInput(fullThrust: true), EngineInput(throttleHeld: -1)]
        for (i, inp) in inputs.enumerated() {
            let r = eng.step(dt: 1.0 / 60, input: inp, massKg: 4900, cosTilt: 0.95, verticalSpeed: -3)
            XCTAssertEqual(r.thrustN, expected[i][0], accuracy: 1e-9)
            XCTAssertEqual(r.burnedKg, expected[i][1], accuracy: 1e-12)
            XCTAssertEqual(eng.fuelKg, expected[i][3], accuracy: 1e-9)
        }
        eng.toggleHoverHold()
        let r = eng.step(dt: 1.0 / 60, input: EngineInput(), massKg: 4900, cosTilt: 0.95, verticalSpeed: -3)
        XCTAssertEqual(r.effectiveThrottle, expected[3][2], accuracy: 1e-12)
    }

    func testScore() {
        let e = g["score"] as! [String: Any]
        var s = TouchdownStats()
        s.maxVerticalSpeed = 0.8; s.maxDriftSpeed = 0.3; s.maxTiltDeg = 3; s.slopeDeg = 2
        s.distanceToPadCenter = 2.5; s.onPad = true; s.siteQuality = 0.9; s.fuelFraction = 0.4
        let r = scoreLanding(s, mission: missionParams(index: 0))
        XCTAssertEqual(r.grade.rawValue, e["grade"] as! String)
        XCTAssertEqual(r.total, e["total"] as! Double)
        XCTAssertEqual(r.stars, e["stars"] as! Int)
    }

    func testPadSearch() {
        let p = g["pad0"] as! [String: Any]
        let m = missionParams(index: 0)
        let (cx, cz, _) = LanderGame.landingArea(for: m)
        XCTAssertEqual(cx, p["centerX"] as! Double, accuracy: 1e-9)
        XCTAssertEqual(cz, p["centerZ"] as! Double, accuracy: 1e-9)
        guard let expected = p["pad"] as? [String: Any] else { return }
        let rocks = RockPlacer(terrainSeed: 0).rocksInArea(chunkWidth: 400, chunkDepth: 400, minX: cx - 400, maxX: cx + 400,
                                                          minZ: cz - 400, maxZ: cz + 400)
        XCTAssertEqual(rocks.count, p["rockCount"] as! Int)
        XCTAssertEqual(rocks.filter { $0.diameter >= 1 }.count, p["blockingRocks"] as! Int)
        var rng = Alea(strings: ["lander-pad", jsNumberString(m.seed)])
        let pad = findLandingPad(sampler: TerrainHeightSampler(), centerX: cx, centerZ: cz, searchRadius: 350,
                                 padRadius: m.padRadius, maxSlopeDeg: 6, maxHeightSpread: 2.5, rocks: rocks, rng: &rng)
        XCTAssertNotNil(pad)
        XCTAssertEqual(pad!.x, expected["x"] as! Double, accuracy: 1e-6)
        XCTAssertEqual(pad!.z, expected["z"] as! Double, accuracy: 1e-6)
    }
    func testRockPlacement() {
        let sampler = TerrainHeightSampler()
        let placer = RockPlacer(terrainSeed: 0)
        for case let e as [String: Any] in g["rocks"] as! [Any] {
            let gx = e["gridX"] as! Int, gz = e["gridZ"] as! Int, lod = e["lod"] as! Int
            let posX = Double(gx) * 400, posZ = Double(gz) * 400
            let rocks = placer.place(gridX: gx, gridZ: gz, width: 400, depth: 400, lod: lod) { x, z in
                sampler.height(posX + x, posZ + z)
            }
            XCTAssertEqual(rocks.count, e["count"] as! Int, "rock count of chunk \(gx),\(gz) lod \(lod)")
            // The web groups rocks by (tier, shape), keeping placement order within a group
            let grouped = rocks.enumerated().sorted {
                ($0.element.meshTier, $0.element.shape, $0.offset) < ($1.element.meshTier, $1.element.shape, $1.offset)
            }.map(\.element)
            for (i, exp) in (e["first"] as! [[Double]]).enumerated() where i < grouped.count {
                let r = grouped[i]
                XCTAssertEqual(r.meshTier, Int(exp[0]), "tier of rock \(i)")
                XCTAssertEqual(r.shape, Int(exp[1]), "shape of rock \(i)")
                // Sunk no deeper than half its height (rockPlacement.ts MAX_SINK), in prototype units
                XCTAssert(r.sink >= 0 && Double(r.sink) <= 0.5 * rockHeightRatio(r.shape) + 1e-5, "sink of rock \(i)")
                for k in 0..<16 { XCTAssertEqual(Double(r.matrix[k]), exp[2 + k], accuracy: 1e-4, "matrix[\(k)] of rock \(i)") }
                XCTAssertEqual(Double(r.color.x), exp[18], accuracy: 1e-5)
                XCTAssertEqual(Double(r.color.z), exp[20], accuracy: 1e-5)
            }
        }
    }
    func testPebbleWindow() throws {
        let e = g["pebbles"] as! [String: Any]
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/QuietMoonAssets/GameData/pebbles.bin")
        let data = try XCTUnwrap(PebbleData(url: url))
        XCTAssertEqual(data.stamps.count, 1200)
        XCTAssertEqual(data.prototypes.count, 32)
        func v3(_ k: String) -> SIMD3<Double> { let a = e[k] as! [Double]; return SIMD3(a[0], a[1], a[2]) }
        let cam = v3("camera")
        let view = paddedPebbleView(pebbleView(
            x: Int(floor(cam.x / pebbleTileSize)), z: Int(floor(cam.z / pebbleTileSize)), projection: e["focal"] as! Double,
            right: v3("right"), up: v3("up"), back: v3("back"), tanX: e["tanX"] as! Double, tanY: e["tanY"] as! Double,
            floor: e["floor"] as! Double, ceiling: e["ceiling"] as! Double))
        let ev = e["view"] as! [String: Any]
        XCTAssertEqual(view.x, ev["x"] as! Int)
        XCTAssertEqual(view.z, ev["z"] as! Int)
        XCTAssertEqual(view.range, ev["range"] as! Double, accuracy: 1e-6)
        for (a, b) in zip(view.support, ev["support"] as! [Double]) { XCTAssertEqual(a, b, accuracy: 1e-6) }
        XCTAssertEqual(view.down, ev["down"] as! Double, accuracy: 1e-6)
        XCTAssertEqual(view.up, ev["up"] as! Double, accuracy: 1e-6)

        let stones = PebbleField(stamps: data.stamps).window(view)
        XCTAssertEqual(stones.count / pebbleFieldStride, e["count"] as! Int)
        var sumX = 0.0, sumR = 0.0
        for at in stride(from: 0, to: stones.count, by: pebbleFieldStride) { sumX += Double(stones[at]); sumR += Double(stones[at + 3]) }
        XCTAssertEqual(sumX, e["sumX"] as! Double, accuracy: abs(sumX) * 1e-7)
        XCTAssertEqual(sumR, e["sumR"] as! Double, accuracy: 1e-3)
        for (i, row) in (e["every97"] as! [[Double]]).enumerated() {
            let at = i * 97 * pebbleFieldStride
            guard at + pebbleFieldStride <= stones.count else { break }
            for j in 0..<pebbleFieldStride where j != 1 {
                XCTAssertEqual(Double(stones[at + j]), row[j], accuracy: 1e-4, "stone \(i * 97) field \(j)")
            }
        }
    }
}

final class PhysicsTests: XCTestCase {
    /// A lander dropped from a few metres with no thrust lands on its feet and comes to rest upright.
    func testDropSettlesOnLegs() {
        let sampler = TerrainHeightSampler()
        let body = LanderPhysics(sampler: sampler)
        let ground = sampler.height(0, 0)
        body.spawn(position: [0, ground + LanderConfig.gearHeight + 2, 0], yawHeading: 0, velocity: .zero, fuelCapacityKg: 500)
        body.launch()
        for _ in 0..<(60 * 6) {
            body.step(dt: 1.0 / 60, command: AttitudeCommand(), engineInput: EngineInput(), toggleHoverHold: false)
        }
        XCTAssertGreaterThanOrEqual(body.legContactCount, 3)
        XCTAssertLessThan(simd_length(body.velocity), 0.2)
        XCTAssertLessThan(body.tiltDeg, 8)
        XCTAssertEqual(body.altitudeAGL, 0, accuracy: 0.5)
    }

    /// Hover throttle holds altitude roughly constant.
    func testHoverHold() {
        let sampler = TerrainHeightSampler()
        let body = LanderPhysics(sampler: sampler)
        body.spawn(position: [0, sampler.height(0, 0) + 100, 0], yawHeading: 0, velocity: .zero, fuelCapacityKg: 1000)
        body.launch()
        body.step(dt: 1.0 / 60, command: AttitudeCommand(), engineInput: EngineInput(), toggleHoverHold: true)
        for _ in 0..<(60 * 10) {
            body.step(dt: 1.0 / 60, command: AttitudeCommand(), engineInput: EngineInput(), toggleHoverHold: false)
        }
        XCTAssertEqual(body.velocity.y, 0, accuracy: 0.3)
    }
}
