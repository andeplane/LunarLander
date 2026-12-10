// Solid boulders for the rover: hull fitting, wheel and chassis contacts,
// refresh policy and parking (RoverRocks.swift).

import XCTest
import simd
@testable import QuietMoonCore

/// Level ground at y = 0.
private final class FlatGround: RoverGround {
    func height(_ x: Double, _ z: Double) -> Double { 0 }
    func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) { (p.y, [0, 1, 0]) }
}

/// A rock field handed to the rover the way the renderer would.
private final class FakeRocks: RoverRockSource {
    static let box = 0, dome = 1
    var rockRevision = 0
    var placements: [RoverRockPlacement] = []
    private(set) var queries = 0

    func rockPlacements(x: Double, z: Double, reach: Double) -> [RoverRockPlacement] {
        queries += 1
        return placements.filter { simd_distance(SIMD2($0.origin.x, $0.origin.z), SIMD2(x, z)) <= reach }
    }

    func rockShape(_ shape: Int) -> RockShapeMesh? {
        switch shape {
        case Self.box: return Self.boxMesh
        case Self.dome: return Self.domeMesh
        default: return nil
        }
    }

    /// Unit footprint, 0.6 high, standing on y = 0.
    static let boxMesh: RockShapeMesh = {
        var p: [SIMD3<Float>] = []
        for i in 0..<8 { p.append(SIMD3(i & 1 == 0 ? -0.5 : 0.5, i & 2 == 0 ? 0 : 0.6, i & 4 == 0 ? -0.5 : 0.5)) }
        let quads: [[UInt32]] = [[0, 1, 3, 2], [4, 6, 7, 5], [0, 4, 5, 1], [2, 3, 7, 6], [0, 2, 6, 4], [1, 5, 7, 3]]
        return RockShapeMesh(positions: p, indices: quads.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] })
    }()

    /// An ellipsoid with a unit footprint, 0.6 high, standing on y = 0.
    static let domeMesh: RockShapeMesh = {
        let rings = 10, segments = 16
        var p: [SIMD3<Float>] = []
        for r in 0...rings {
            let phi = Float.pi * Float(r) / Float(rings)
            for s in 0..<segments {
                let theta = 2 * Float.pi * Float(s) / Float(segments)
                p.append(SIMD3(0.5 * sin(phi) * cos(theta), 0.3 + 0.3 * cos(phi), 0.5 * sin(phi) * sin(theta)))
            }
        }
        var indices: [UInt32] = []
        for r in 0..<rings {
            for s in 0..<segments {
                let a = UInt32(r * segments + s), b = UInt32(r * segments + (s + 1) % segments)
                let c = a + UInt32(segments), d = b + UInt32(segments)
                indices += [a, c, b, b, c, d]
            }
        }
        return RockShapeMesh(positions: p, indices: indices)
    }()

    /// A rock of this footprint diameter standing on y = 0 (height 0.6 × `tall` × diameter).
    func add(_ shape: Int, x: Double, z: Double, diameter: Double, tall: Double = 1, yaw: Double = 0) {
        let rotation = simd_double3x3(simd_quatd(angle: yaw, axis: [0, 1, 0]))
        let scale = simd_double3x3(diagonal: [diameter, diameter * tall, diameter])
        placements.append(RoverRockPlacement(origin: [x, 0, z], basis: rotation * scale, shape: shape))
        rockRevision += 1
    }
}

final class RoverRocksTests: XCTestCase {
    private func advance(_ rover: RoverBody, on ground: RoverRockGround, _ seconds: Double, each: (() -> Void)? = nil) {
        for _ in 0..<Int((seconds * 60).rounded()) {
            ground.update(x: rover.position.x, z: rover.position.z)
            rover.step(dt: 1.0 / 60)
            each?()
        }
    }

    /// Body-local points through the chassis and equipment boxes, finer than the lattice the collision itself uses.
    private static let lattice: [SIMD3<Double>] = {
        var points: [SIMD3<Double>] = []
        for (center, half) in RoverConfig.boxes.map({ ($0.0, $0.1) }) + RoverConfig.equipmentBoxes {
            let n = (0..<3).map { max(2, Int((2 * half[$0] / 0.13).rounded(.up))) }
            for i in 0...n[0] {
                for j in 0...n[1] {
                    for k in 0...n[2] {
                        let unit = SIMD3(Double(i) / Double(n[0]), Double(j) / Double(n[1]), Double(k) / Double(n[2]))
                        points.append(center + half * (2 * unit - 1))
                    }
                }
            }
        }
        return points
    }()

    /// Deepest point of the rover inside any rock (m, 0 when clear): a lattice through the chassis and equipment boxes, and the tyre rims.
    private func intrusion(_ rover: RoverBody, _ ground: RoverRockGround) -> Double {
        // Only rocks within reach of the rover's farthest point (1.9 m from its origin) can be in it
        let near = ground.rocks.filter { simd_distance($0.center, rover.position) < $0.radius + 2.3 }
        guard !near.isEmpty else { return 0 }
        let turn = simd_double3x3(rover.orientation)
        // Only the lattice points inside some rock's bounding sphere can be inside a rock
        let centres = near.map { (turn.transpose * ($0.center - rover.position), $0.radius * $0.radius) }
        var points = Self.lattice.filter { local in centres.contains { simd_distance_squared(local, $0.0) <= $0.1 } }
            .map { rover.position + turn * $0 }
        let down = rover.orientation.act(SIMD3<Double>(0, -1, 0))
        for i in 0..<4 {
            let hub = rover.position + rover.orientation.act(RoverConfig.wheels[i]) + down * rover.lengths[i]
            let axle = rover.orientation.act(simd_quatd(angle: rover.angles[i], axis: [0, 1, 0]).act(SIMD3<Double>(1, 0, 0)))
            let forward = simd_cross(axle, down)
            for step in 0..<24 {
                let a = Double(step) * .pi / 12
                points.append(hub + (forward * sin(a) + down * cos(a)) * RoverConfig.wheelRadius)
            }
        }
        // Rock depth only, and only above the level ground: the tyres always rest on the terrain itself
        var deepest = 0.0
        for p in points {
            for rock in near {
                if let hit = rock.depth(p, limit: 0), hit.depth < p.y { deepest = min(deepest, hit.depth) }
            }
        }
        return -deepest
    }

    // MARK: Hull

    func testHullHugsTheMesh() throws {
        let hull = try XCTUnwrap(RockHull(mesh: FakeRocks.boxMesh))
        // Every mesh vertex is on or inside every plane, and each plane touches the mesh
        for (n, h) in zip(hull.normals, hull.offsets) {
            let support = FakeRocks.boxMesh.positions.map { simd_dot(n, SIMD3<Double>($0)) }.max() ?? 0
            XCTAssertEqual(support, h, accuracy: 1e-9)
        }
        // The six faces of the box are among the planes, so the polytope is the box itself
        for face in [SIMD3<Double>(1, 0, 0), [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]] {
            XCTAssertTrue(hull.normals.contains { simd_dot($0, face) > 0.9999 })
        }
        XCTAssertEqual(hull.vertices.count, 8)

        let dome = try XCTUnwrap(RockHull(mesh: FakeRocks.domeMesh))
        let rock = try XCTUnwrap(SolidRock(RoverRockPlacement(origin: [10, 2, -5], basis: simd_double3x3(diagonal: [2, 2, 2]), shape: 1), hull: dome))
        // A 2 m dome: 1.2 m high, standing on y = 2
        XCTAssertEqual(rock.top, 3.2, accuracy: 1e-6)
        let down = try XCTUnwrap(rock.raycast(origin: [10, 6, -5], direction: [0, -1, 0], maxDistance: 10))
        XCTAssertEqual(down.t, 2.8, accuracy: 1e-6)
        XCTAssertGreaterThan(down.normal.y, 0.99)
        // The polytope stays within a few millimetres of the ellipsoid it wraps
        for i in 0..<200 {
            let a = Double(i) * 0.7, b = Double(i) * 0.37
            let direction = SIMD3(cos(a) * cos(b), sin(b), sin(a) * cos(b))
            let hit = try XCTUnwrap(rock.raycast(origin: SIMD3(10, 2.6, -5) + direction * 3, direction: -direction, maxDistance: 3))
            let p = (SIMD3(10, 2.6, -5) + direction * (3 - hit.t) - SIMD3(10, 2.6, -5)) / SIMD3(1, 0.6, 1)
            XCTAssertEqual(simd_length(p), 1, accuracy: 0.03)
        }
        XCTAssertNil(rock.raycast(origin: [13, 6, -5], direction: [0, -1, 0], maxDistance: 10))
        // Inside: depth to the nearest face; outside beyond the limit: nothing
        XCTAssertEqual(try XCTUnwrap(rock.depth([10, 2.6, -5], limit: 0.02)).depth, -0.6, accuracy: 0.01)
        XCTAssertNil(rock.depth([10, 3.4, -5], limit: 0.02))
        XCTAssertEqual(try XCTUnwrap(rock.depth([10, 3.21, -5], limit: 0.02)).depth, 0.01, accuracy: 1e-6)
    }

    func testRotatedAndStretchedPlacementMovesThePlanes() throws {
        // A box 2 m long, 1 m wide and 0.9 m high, turned 90° about Y: its long axis lies along Z
        let basis = simd_double3x3(simd_quatd(angle: .pi / 2, axis: [0, 1, 0])) * simd_double3x3(diagonal: [2, 1.5, 1])
        let hull = try XCTUnwrap(RockHull(mesh: FakeRocks.boxMesh))
        let rock = try XCTUnwrap(SolidRock(RoverRockPlacement(origin: [0, 0, 0], basis: basis, shape: 0), hull: hull))
        XCTAssertEqual(rock.top, 0.9, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(rock.raycast(origin: [0, 0.4, 5], direction: [0, 0, -1], maxDistance: 10)).t, 4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(rock.raycast(origin: [5, 0.4, 0], direction: [-1, 0, 0], maxDistance: 10)).t, 4.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(rock.depth([0, 0.4, 0.9], limit: 0.02)).depth, -0.1, accuracy: 1e-6)
    }

    func testCollisionUsesThePlacersInstanceMatrices() throws {
        // The instance matrix RockPlacer hands the renderer is the collision transform: mesh origin
        // at the matrix translation, mesh axes along its columns.
        let placer = RockPlacer(terrainSeed: 0)
        let instances = placer.place(gridX: 2, gridZ: -3, width: 400, depth: 400, lod: 0) { x, z in 0.02 * x - 0.01 * z }
        let instance = try XCTUnwrap(instances.first { $0.diameter > 1 })
        let center = SIMD3<Double>(800, 0, -1200)
        let placement = RoverRockPlacement(matrix: instance.matrix, center: center, shape: FakeRocks.box)
        XCTAssertEqual(placement.diameter, instance.diameter, accuracy: instance.diameter * 0.13)
        let hull = try XCTUnwrap(RockHull(mesh: FakeRocks.boxMesh))
        let rock = try XCTUnwrap(SolidRock(placement, hull: hull))
        let m = instance.matrix.map(Double.init)
        for (i, v) in hull.vertices.enumerated() {
            let drawn = center + SIMD3(m[0] * v.x + m[4] * v.y + m[8] * v.z + m[12],
                                       m[1] * v.x + m[5] * v.y + m[9] * v.z + m[13],
                                       m[2] * v.x + m[6] * v.y + m[10] * v.z + m[14])
            XCTAssertLessThan(simd_distance(rock.vertices[i], drawn), 1e-9)
            // Each drawn corner lies on the collision surface
            XCTAssertEqual(try XCTUnwrap(rock.depth(drawn, limit: 0.02)).depth, 0, accuracy: 1e-6)
        }
    }

    // MARK: Ground queries

    func testWheelRayHitsABoulder() {
        let rocks = FakeRocks()
        rocks.add(FakeRocks.box, x: 0, z: -3, diameter: 1, tall: 0.5)   // 0.3 m high
        let ground = RoverRockGround(base: FlatGround(), source: rocks)
        ground.update(x: 0, z: 0)
        XCTAssertEqual(ground.rockCount, 1)
        func wheel(z: Double) -> RoverWheelRay {
            RoverWheelRay(origin: [0, 0.6, z], down: [0, -1, 0], forward: [0, 0, -1], axle: [1, 0, 0], maxDistance: 0.646, radius: 0.406)
        }
        // Over the rock the ray stops on its top
        XCTAssertEqual(ground.wheelcast(wheel(z: -3))?.t ?? 0, 0.3, accuracy: 1e-6)
        XCTAssertEqual(ground.surfaceHeight(0, -3), 0.3, accuracy: 1e-6)
        XCTAssertEqual(ground.surfaceHeight(0, -4), 0, accuracy: 1e-9)
        // Well short of it: the plain terrain hit
        let far = ground.wheelcast(wheel(z: 0))
        XCTAssertEqual(far?.t ?? 0, 0.6, accuracy: 1e-3)
        XCTAssertEqual(far?.normal.y ?? 0, 1, accuracy: 1e-9)
        // The front of the tyre reaches the rock's edge (z = -2.5) before the hub does: the wheel
        // starts to lift, pushed back along the line from that rim point to the hub
        let touching = ground.wheelcast(wheel(z: -2.3))
        XCTAssertLessThan(touching?.t ?? 1, 0.59)
        XCTAssertGreaterThan(touching?.t ?? 0, 0.3)
        XCTAssertGreaterThan(touching?.normal.z ?? 0, 0.2)
        XCTAssertGreaterThan(touching?.normal.y ?? 0, 0.5)
        // The lifted tyre rests on the rock: its rim is nowhere inside
        if let t = touching?.t {
            let hub = SIMD3(0, 0.6 - (t - 0.406), -2.3)
            for step in -6...6 {
                let a = Double(step) * .pi / 12
                let rim = hub + SIMD3(0, -cos(a), -sin(a)) * 0.406
                XCTAssertGreaterThan(ground.penetration(rim).depth, -0.012)
            }
        }
        // The chase camera's boom stops at the rock too
        XCTAssertEqual(ground.raycast(origin: [0, 0.2, 0], direction: [0, 0, -1], maxDistance: 10)?.t ?? 0, 2.5, accuracy: 1e-9)
        XCTAssertNil(ground.raycast(origin: [0, 0.5, 0], direction: [0, 0, -1], maxDistance: 10))
        XCTAssertLessThan(ground.penetration([0, 0.2, -3]).depth, -0.09)
    }

    func testRockSetRefreshesOnlyAfterMovingOrAChange() {
        let rocks = FakeRocks()
        rocks.add(FakeRocks.dome, x: 0, z: -10, diameter: 1)
        rocks.add(FakeRocks.dome, x: 0, z: -40, diameter: 1)
        rocks.add(7, x: 2, z: 0, diameter: 1)   // a shape the library does not have: not solid
        let ground = RoverRockGround(base: FlatGround(), source: rocks)
        ground.update(x: 0, z: 0)
        XCTAssertEqual(ground.rockCount, 1)
        for i in 0..<100 { ground.update(x: 0, z: -Double(i) * 0.02) }   // 2 m of driving
        XCTAssertEqual(rocks.queries, 1)
        ground.update(x: 0, z: -3.1)
        XCTAssertEqual(rocks.queries, 2)
        ground.update(x: 0, z: -20)
        XCTAssertEqual(ground.rockCount, 2)
        // A rock streams in
        rocks.add(FakeRocks.box, x: 3, z: -20, diameter: 0.5)
        ground.update(x: 0, z: -20)
        XCTAssertEqual(ground.rockCount, 3)
        XCTAssertEqual(ground.refreshCount, 4)
        // Without a source it is just the terrain
        let bare = RoverRockGround(base: FlatGround(), source: nil)
        bare.update(x: 0, z: 0)
        XCTAssertEqual(bare.rockCount, 0)
    }

    // MARK: Driving

    func testBoulderStopsTheRover() {
        for shape in [FakeRocks.box, FakeRocks.dome] {
            let rocks = FakeRocks()
            rocks.add(shape, x: 0, z: -8, diameter: 2.4, yaw: 0.3)   // 1.44 m high, wider than the track
            let ground = RoverRockGround(base: FlatGround(), source: rocks)
            let rover = RoverBody(ground: ground, spawn: [0, 0.71, 0])
            advance(rover, on: ground, 0.5)
            rover.throttle = 1
            var deepest = 0.0, fastest = 0.0
            advance(rover, on: ground, 8) {
                deepest = max(deepest, self.intrusion(rover, ground))
                fastest = max(fastest, rover.speed)
            }
            XCTAssertGreaterThan(fastest, 2.5, "shape \(shape)")
            // It never gets into or through the rock, and ends up held against it
            XCTAssertLessThan(deepest, 0.1, "shape \(shape)")
            XCTAssertGreaterThan(rover.position.z, -6.8 + 1, "shape \(shape)")
            XCTAssertLessThan(rover.position.z, -3, "shape \(shape)")
            XCTAssertLessThan(abs(rover.speed), 0.3, "shape \(shape)")
            XCTAssertGreaterThan(rover.orientation.act(SIMD3<Double>(0, 1, 0)).y, 0.8, "shape \(shape)")
        }
    }

    func testNoseStopsAtABoulderBetweenTheWheels() {
        // A tall rock narrower than the track: the wheels pass either side and the nose meets it
        let rocks = FakeRocks()
        rocks.add(FakeRocks.box, x: 0, z: -8, diameter: 1, tall: 2.5)   // 1 m square, 1.5 m high: front face at z = -7.5
        let ground = RoverRockGround(base: FlatGround(), source: rocks)
        let rover = RoverBody(ground: ground, spawn: [0, 0.71, 0])
        advance(rover, on: ground, 0.5)
        rover.throttle = 1
        var deepest = 0.0
        advance(rover, on: ground, 7) { deepest = max(deepest, self.intrusion(rover, ground)) }
        XCTAssertLessThan(deepest, 0.08)
        // The front of the equipment (1.6 m ahead of the origin) rests against the rock's face
        XCTAssertEqual(rover.position.z - 1.6, -7.5, accuracy: 0.12)
        XCTAssertLessThan(abs(rover.speed), 0.2)
        XCTAssertTrue(rover.chassisContact)
        XCTAssertEqual(rover.grounded, 4)
        // Reversing gets it away again
        rover.throttle = -1
        advance(rover, on: ground, 3)
        XCTAssertGreaterThan(rover.position.z, -4.5)
        XCTAssertFalse(rover.chassisContact)
    }

    func testWheelClimbsOverAStone() {
        let rocks = FakeRocks()
        // A 0.5 m stone, 0.15 m high, in the path of the left wheels only
        rocks.add(FakeRocks.dome, x: -0.915, z: -8, diameter: 0.5, tall: 0.5)
        let ground = RoverRockGround(base: FlatGround(), source: rocks)
        let rover = RoverBody(ground: ground, spawn: [0, 0.71, 0])
        advance(rover, on: ground, 1)
        let rest = rover.lengths[0]
        rover.throttle = 1
        var deepest = 0.0, shortest = rest, lowest = 1.0
        advance(rover, on: ground, 8) {
            deepest = max(deepest, self.intrusion(rover, ground))
            shortest = min(shortest, rover.lengths[0])
            lowest = min(lowest, rover.orientation.act(SIMD3<Double>(0, 1, 0)).y)
        }
        // Past the stone, having ridden over it on the suspension without sinking into it
        XCTAssertLessThan(rover.position.z, -12)
        XCTAssertLessThan(shortest, rest - 0.05)
        XCTAssertLessThan(deepest, 0.06)
        XCTAssertGreaterThan(lowest, 0.9)
        XCTAssertGreaterThan(rover.speed, 2)
    }

    func testNeverTunnelsThroughABoulderField() {
        // Rocks of every size strewn across the path, hit head-on, with one wheel and at a slant
        var deepestEver = 0.0
        for run in 0..<2 {
            let rocks = FakeRocks()
            var seed = UInt32(run * 7919 + 1)
            func unit() -> Double {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return Double(seed >> 8) / Double(1 << 24)
            }
            // Close together, so that a short drive meets many of them
            for i in 0..<24 {
                let diameter = 0.35 + 2.6 * pow(unit(), 3)
                rocks.add(i % 2 == 0 ? FakeRocks.dome : FakeRocks.box, x: (unit() - 0.5) * 6, z: -4 - unit() * 16,
                          diameter: diameter, tall: 0.5 + unit(), yaw: unit() * 6)
            }
            let ground = RoverRockGround(base: FlatGround(), source: rocks)
            let rover = RoverBody(ground: ground, spawn: [0, 0.71, 0])
            advance(rover, on: ground, 0.5)
            let rest = rover.position.y
            var deepest = 0.0, fastest = 0.0, highest = 0.0, step = 0, touched = 0
            advance(rover, on: ground, 10) {
                step += 1
                rover.throttle = 1
                rover.steer = sin(Double(step) * 0.02 + Double(run) * 2) * 0.5
                // Back off and try another line after a while against something solid
                if step % 300 > 240 { rover.throttle = -1 }
                if rover.chassisContact { touched += 1 }
                deepest = max(deepest, self.intrusion(rover, ground))
                fastest = max(fastest, simd_length(rover.velocity))
                highest = max(highest, rover.position.y)
            }
            XCTAssertTrue(rover.position.x.isFinite && rover.position.y.isFinite && rover.position.z.isFinite, "run \(run)")
            XCTAssertLessThan(deepest, 0.08, "run \(run)")
            XCTAssertLessThan(fastest, 6, "run \(run)")
            XCTAssertLessThan(highest, 3.5, "run \(run)")
            XCTAssertGreaterThan(rover.position.y, 0.2, "run \(run)")
            // The drive did meet rocks: the rover left its line or its chassis touched one
            // (climbing one lifts the chassis well above its settled height on the flat)
            XCTAssertTrue(touched > 0 || highest > rest + 0.25, "run \(run)")
            deepestEver = max(deepestEver, deepest)
        }
        XCTAssertLessThan(deepestEver, 0.08)
    }

    func testUnchangedAwayFromRocks() {
        let rocks = FakeRocks()
        rocks.add(FakeRocks.box, x: 9, z: -6, diameter: 2)       // in the gathered set, well off the path
        rocks.add(FakeRocks.dome, x: -60, z: -60, diameter: 3)   // out of reach
        let plain = FlatGround()
        let ground = RoverRockGround(base: FlatGround(), source: rocks)
        let a = RoverBody(ground: plain, spawn: [0, 0.71, 0])
        let b = RoverBody(ground: ground, spawn: [0, 0.71, 0])
        for step in 0..<(60 * 9) {
            let steer = step > 200 && step < 320 ? -0.6 : 0.0
            for rover in [a, b] { rover.throttle = 1; rover.steer = steer }
            ground.update(x: b.position.x, z: b.position.z)
            a.step(dt: 1.0 / 60)
            b.step(dt: 1.0 / 60)
        }
        XCTAssertGreaterThan(ground.rockCount, 0)
        XCTAssertGreaterThan(simd_distance(a.position, SIMD3<Double>(0, 0.71, 0)), 15)
        XCTAssertEqual(a.position, b.position)
        XCTAssertEqual(a.velocity, b.velocity)
        XCTAssertEqual(a.orientation.vector, b.orientation.vector)
        XCTAssertEqual(a.lengths, b.lengths)
        XCTAssertFalse(b.chassisContact)
    }

    // MARK: Parking

    func testParkingAvoidsABoulder() throws {
        let rocks = FakeRocks()
        let ground = RoverRockGround(base: FlatGround(), source: rocks)
        ground.update(x: 100, z: 50)
        // Bare level ground: right where it was asked for
        XCTAssertEqual(try XCTUnwrap(RoverParking.find(x: 100, z: 50, on: ground)), SIMD3(100, RoverParking.rideHeight, 50))

        // A boulder under the left front wheel: that spot is out, and so is every spot it reaches
        rocks.add(FakeRocks.dome, x: 100 - 0.915, z: 50 - 1.15, diameter: 1.6)
        ground.update(x: 100, z: 50)
        XCTAssertNil(RoverParking.site(x: 100, z: 50, on: ground))
        let spot = try XCTUnwrap(RoverParking.find(x: 100, z: 50, on: ground))
        XCTAssertGreaterThan(simd_distance(SIMD2(spot.x, spot.z), SIMD2(100, 50)), 2.9)
        XCTAssertEqual(spot.y, RoverParking.rideHeight, accuracy: 1e-9)
        for wheel in RoverConfig.wheels {
            XCTAssertEqual(ground.surfaceHeight(spot.x + wheel.x, spot.z + wheel.z), 0, accuracy: 1e-9)
        }
        // The rover put there sits clear of the rock
        let rover = RoverBody(ground: ground, spawn: spot)
        advance(rover, on: ground, 2)
        XCTAssertEqual(intrusion(rover, ground), 0, accuracy: 1e-9)
        XCTAssertEqual(rover.grounded, 4)

        // A boulder between the wheels (missed by the wheel and centre samples alone) is caught
        let between = FakeRocks()
        between.add(FakeRocks.box, x: 0, z: 1.15, diameter: 0.9, tall: 1.2)
        let straddled = RoverRockGround(base: FlatGround(), source: between)
        straddled.update(x: 0, z: 0)
        XCTAssertNil(RoverParking.site(x: 0, z: 0, on: straddled))

        // A low stone is not an obstacle, but a flatter patch wins
        let stones = FakeRocks()
        stones.add(FakeRocks.box, x: 0.915, z: 1.15, diameter: 0.5, tall: 0.5)   // 0.15 m high
        let stony = RoverRockGround(base: FlatGround(), source: stones)
        stony.update(x: 0, z: 0)
        XCTAssertEqual(try XCTUnwrap(RoverParking.site(x: 0, z: 0, on: stony)).roughness, 0.15, accuracy: 1e-6)
        let flatter = try XCTUnwrap(RoverParking.find(x: 0, z: 0, on: stony))
        XCTAssertEqual(simd_length(SIMD2(flatter.x, flatter.z)), 3, accuracy: 1e-9)

        // Boulders on every candidate: nowhere to park
        let field = FakeRocks()
        for offset in RoverParking.offsets { field.add(FakeRocks.dome, x: offset.x, z: offset.y, diameter: 3) }
        let blocked = RoverRockGround(base: FlatGround(), source: field)
        blocked.update(x: 0, z: 0)
        XCTAssertNil(RoverParking.find(x: 0, z: 0, on: blocked))
    }

    func testParkingOnBareTerrainMatchesTheFlattestPatch() throws {
        // Without rocks the wrapper parks exactly where the terrain alone would
        let sampler = TerrainHeightSampler()
        let terrain = TerrainRoverGround(sampler: sampler)
        let wrapped = RoverRockGround(base: terrain, source: nil)
        let a = try XCTUnwrap(RoverParking.find(x: 640, z: -2700, on: terrain))
        let b = try XCTUnwrap(RoverParking.find(x: 640, z: -2700, on: wrapped))
        XCTAssertEqual(a, b)
        let heights = ([SIMD2<Double>(0, 0)] + RoverConfig.wheels.map { SIMD2($0.x, $0.z) }).map { sampler.height(a.x + $0.x, a.z + $0.y) }
        XCTAssertEqual(a.y, (heights.max() ?? 0) + 0.67, accuracy: 1e-9)
    }
}
