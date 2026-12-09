// Solid boulders for the rover (the web's src/rover/RoverRocks.ts).
//
// The web game builds a Rapier convex hull for every boulder within 18 m of
// the rover, from the renderer's own instance transforms. This does the same
// on the hand-rolled rover body: `RoverRockGround` wraps the terrain and adds
// the rocks a `RoverRockSource` reports as drawn near the rover, each as a
// convex polytope around its prototype mesh, moved by the very matrix the
// renderer draws it with.
//
// A rock touches the rover in three ways:
//  - the tyre rides over it: the suspension ray becomes a fan of rays under
//    the lower arc of the tyre disc, so a wheel rolls up a stone instead of
//    sinking into it until its centre arrives;
//  - the tyre runs into it: points on the rim the suspension cannot lift
//    (the front and back of the wheel, or all of it once the suspension is
//    on its stop) are rigid contacts;
//  - the chassis hits it: points over the chassis faces against the rock, and
//    the rock's extreme points against the chassis boxes (the two mass boxes
//    plus the equipment on the nose, which only boulders can touch).
// Away from rocks every query returns exactly what the terrain returns.

import Foundation
import simd

/// One rock exactly as the renderer draws it: the world transform of its unit prototype mesh.
public struct RoverRockPlacement {
    /// World position of the mesh origin (the middle of the rock's base).
    public var origin: SIMD3<Double>
    /// Rotation and scale: the first three columns of the instance matrix.
    public var basis: simd_double3x3
    /// Prototype shape in the rock library.
    public var shape: Int

    public init(origin: SIMD3<Double>, basis: simd_double3x3, shape: Int) {
        self.origin = origin
        self.basis = basis
        self.shape = shape
    }

    /// From a column-major instance matrix (16 floats, relative to `center`), as placed by `RockPlacer`.
    public init(matrix m: [Float], center: SIMD3<Double>, shape: Int) {
        func column(_ i: Int) -> SIMD3<Double> { SIMD3(Double(m[i]), Double(m[i + 1]), Double(m[i + 2])) }
        self.init(origin: center + column(12), basis: simd_double3x3(columns: (column(0), column(4), column(8))), shape: shape)
    }

    /// Footprint diameter (m): the longer horizontal axis of the scaled mesh.
    public var diameter: Double { max(simd_length(basis.columns.0), simd_length(basis.columns.2)) }
}

/// A prototype mesh for collision: a moderately detailed mesh for the face
/// directions and, optionally, the vertices of a finer one to fit them to.
public struct RockShapeMesh {
    public var positions: [SIMD3<Float>]
    public var indices: [UInt32]
    public var finePositions: [SIMD3<Float>]
    public init(positions: [SIMD3<Float>], indices: [UInt32], finePositions: [SIMD3<Float>] = []) {
        self.positions = positions
        self.indices = indices
        self.finePositions = finePositions
    }
}

/// Whoever draws the rocks tells the rover which ones are there.
public protocol RoverRockSource: AnyObject {
    /// Changes whenever the set of drawn rocks may have changed.
    var rockRevision: Int { get }
    /// Every rock drawn within `reach` metres (horizontally) of (x, z).
    func rockPlacements(x: Double, z: Double, reach: Double) -> [RoverRockPlacement]
    /// The prototype mesh of a shape (unit footprint, standing on y = 0).
    func rockShape(_ shape: Int) -> RockShapeMesh?
}

/// Convex polytope around a prototype mesh, in mesh space: the half-spaces
/// `dot(normal, p) <= offset`. Every plane touches the mesh, so the polytope
/// contains its convex hull and equals it wherever a hull face is among the
/// directions (the mesh's own outer triangles, plus an even spread).
public struct RockHull {
    public let normals: [SIMD3<Double>]
    public let offsets: [Double]
    /// The mesh vertices that touch a plane: the polytope's extreme points.
    public let vertices: [SIMD3<Double>]

    /// A triangle counts as an outer face when no vertex is further out than this (mesh units).
    static let faceTolerance = 0.004
    static let spreadDirections = 96

    public init?(mesh: RockShapeMesh) {
        let coarse = mesh.positions.map { SIMD3<Double>($0) }
        let fine = mesh.finePositions.isEmpty ? coarse : mesh.finePositions.map { SIMD3<Double>($0) }
        guard coarse.count >= 4 else { return nil }
        let centroid = coarse.reduce(SIMD3<Double>.zero, +) / Double(coarse.count)

        var directions: [SIMD3<Double>] = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]]
        func add(_ n: SIMD3<Double>) {
            for d in directions where simd_dot(d, n) > 0.9997 { return }
            directions.append(n)
        }
        var t = 0
        while t + 2 < mesh.indices.count {
            defer { t += 3 }
            let (ia, ib, ic) = (Int(mesh.indices[t]), Int(mesh.indices[t + 1]), Int(mesh.indices[t + 2]))
            guard ia < coarse.count, ib < coarse.count, ic < coarse.count else { continue }
            let a = coarse[ia]
            var n = simd_cross(coarse[ib] - a, coarse[ic] - a)
            let area = simd_length(n)
            guard area > 1e-9 else { continue }
            n /= area
            if simd_dot(n, a - centroid) < 0 { n = -n }
            let level = simd_dot(n, a) + Self.faceTolerance
            if coarse.allSatisfy({ simd_dot(n, $0) <= level }) { add(n) }
        }
        // Fibonacci sphere: bounds the shape wherever the mesh is concave
        let golden = Double.pi * (3 - 5.0.squareRoot())
        for i in 0..<Self.spreadDirections {
            let y = 1 - 2 * (Double(i) + 0.5) / Double(Self.spreadDirections)
            let r = (1 - y * y).squareRoot()
            add(SIMD3(r * cos(golden * Double(i)), y, r * sin(golden * Double(i))))
        }

        var offsets: [Double] = []
        var touching = Set<Int>()
        offsets.reserveCapacity(directions.count)
        for n in directions {
            var best = -Double.infinity, at = 0
            for (i, p) in fine.enumerated() {
                let d = simd_dot(n, p)
                if d > best { best = d; at = i }
            }
            offsets.append(best)
            touching.insert(at)
        }
        normals = directions
        self.offsets = offsets
        vertices = touching.sorted().map { fine[$0] }
    }
}

/// A placed rock in world space.
struct SolidRock {
    /// Bounding sphere.
    let center: SIMD3<Double>
    let radius: Double
    /// Unit plane normals; a point is inside when `dot(n, p - center) <= offset` for all of them.
    let normals: [SIMD3<Double>]
    let offsets: [Double]
    let vertices: [SIMD3<Double>]
    let top: Double

    init?(_ placement: RoverRockPlacement, hull: RockHull) {
        let det = simd_determinant(placement.basis)
        guard det.isFinite, abs(det) > 1e-12, !hull.vertices.isEmpty else { return nil }
        let world = hull.vertices.map { placement.origin + placement.basis * $0 }
        var lo = world[0], hi = world[0]
        for v in world { lo = simd_min(lo, v); hi = simd_max(hi, v) }
        let c = (lo + hi) / 2
        center = c
        radius = world.map { simd_distance($0, c) }.max() ?? 0
        top = hi.y
        vertices = world
        // A plane n·p <= h in mesh space becomes (B^-T n)·(p - origin) <= h in the world
        let inverseTranspose = placement.basis.inverse.transpose
        var n: [SIMD3<Double>] = [], o: [Double] = []
        n.reserveCapacity(hull.normals.count)
        o.reserveCapacity(hull.normals.count)
        for (local, h) in zip(hull.normals, hull.offsets) {
            let m = inverseTranspose * local
            let length = simd_length(m)
            guard length > 1e-12 else { continue }
            let unit = m / length
            n.append(unit)
            o.append(h / length - simd_dot(unit, c - placement.origin))
        }
        normals = n
        offsets = o
    }

    /// Distance of `p` outside the rock (negative inside) and the normal of the nearest face,
    /// or nil when it is more than `limit` outside.
    func depth(_ p: SIMD3<Double>, limit: Double) -> (depth: Double, normal: SIMD3<Double>)? {
        let r = p - center
        let reach = radius + limit
        guard reach > 0, simd_length_squared(r) <= reach * reach else { return nil }
        var best = -Double.infinity, at = 0
        for i in normals.indices {
            let d = simd_dot(normals[i], r) - offsets[i]
            if d > limit { return nil }
            if d > best { best = d; at = i }
        }
        return (best, normals[at])
    }

    /// First hit of the ray with the rock. A ray that starts inside hits at t = 0 with the nearest face's normal.
    func raycast(origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double) -> (t: Double, normal: SIMD3<Double>)? {
        let r = origin - center
        // Closest approach of the segment to the bounding sphere
        let along = min(max(-simd_dot(r, direction), 0), maxDistance)
        guard simd_length_squared(r + direction * along) <= radius * radius else { return nil }
        var enter = 0.0, exit = maxDistance
        var face = -1
        var nearest = -Double.infinity, nearestFace = 0
        for i in normals.indices {
            let distance = simd_dot(normals[i], r) - offsets[i]
            let rate = simd_dot(normals[i], direction)
            if distance > nearest { nearest = distance; nearestFace = i }
            if abs(rate) < 1e-12 {
                if distance > 0 { return nil }
                continue
            }
            let t = -distance / rate
            if rate < 0 {
                if t > enter { enter = t; face = i }
            } else if t < exit {
                exit = t
            }
            if enter > exit { return nil }
        }
        if face < 0 { return nearest <= 0 ? (0, normals[nearestFace]) : nil }
        return (enter, normals[face])
    }
}

/// The terrain plus the boulders drawn near the rover.
public final class RoverRockGround: RoverGround {
    public let base: RoverGround
    public let source: RoverRockSource?

    /// Rocks within this distance of the rover are solid (RoverRocks.ts `reach`).
    public static let reach = 18.0
    /// The rock set is gathered again once the rover has moved this far (or the drawn rocks changed).
    public static let refreshDistance = 3.0
    /// Contacts start this far from a surface (as for the chassis corners).
    static let contactMargin = 0.02
    /// The tyre rolls, so a rock grips it far less than it grips the chassis.
    static let tyreFriction = 0.15
    /// At most this many contacts press on the chassis per rock (the deepest ones).
    static let maxChassisPoints = 16

    private(set) var rocks: [SolidRock] = []
    private var hulls: [Int: RockHull] = [:]
    private var missingShapes = Set<Int>()
    private var gatheredAt: SIMD2<Double>?
    private var gatheredRevision = 0
    /// How many times the rock set has been gathered (for tests and logs).
    public private(set) var refreshCount = 0
    public var rockCount: Int { rocks.count }

    public init(base: RoverGround, source: RoverRockSource?) {
        self.base = base
        self.source = source
    }

    /// Call with the rover's position before stepping it. Cheap unless the rover has moved
    /// `refreshDistance` or the source's revision changed.
    public func update(x: Double, z: Double) {
        guard let source else { return }
        let revision = source.rockRevision
        if let at = gatheredAt, revision == gatheredRevision, simd_distance(at, SIMD2(x, z)) < Self.refreshDistance { return }
        gatheredAt = SIMD2(x, z)
        gatheredRevision = revision
        refreshCount += 1
        rocks = source.rockPlacements(x: x, z: z, reach: Self.reach + Self.refreshDistance).compactMap { placement in
            guard let hull = hull(placement.shape, source: source) else { return nil }
            return SolidRock(placement, hull: hull)
        }
    }

    private func hull(_ shape: Int, source: RoverRockSource) -> RockHull? {
        if let hull = hulls[shape] { return hull }
        if missingShapes.contains(shape) { return nil }
        guard let mesh = source.rockShape(shape), let hull = RockHull(mesh: mesh) else {
            missingShapes.insert(shape)
            return nil
        }
        hulls[shape] = hull
        return hull
    }

    // MARK: RoverGround

    public func height(_ x: Double, _ z: Double) -> Double { base.height(x, z) }

    public func raycast(origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double) -> (t: Double, normal: SIMD3<Double>)? {
        var best = base.raycast(origin: origin, direction: direction, maxDistance: maxDistance)
        for rock in rocks {
            if let hit = rock.raycast(origin: origin, direction: direction, maxDistance: best?.t ?? maxDistance) { best = hit }
        }
        return best
    }

    public func penetration(_ p: SIMD3<Double>) -> (depth: Double, normal: SIMD3<Double>) {
        var best = base.penetration(p)
        for rock in rocks {
            if let hit = rock.depth(p, limit: min(best.depth, Self.contactMargin)), hit.depth < best.depth { best = hit }
        }
        return best
    }

    /// Angles (from straight down, in the wheel plane) of the rim points the suspension rides on.
    static let ridingArc: [(sin: Double, cos: Double)] = stride(from: -60.0, through: 60.0, by: 15.0).map {
        (sin($0 * .pi / 180), cos($0 * .pi / 180))
    }
    /// Rim points beyond the riding arc: always rigid.
    static let rigidArc: [(sin: Double, cos: Double)] = [-150.0, -120, -90, -75, 75, 90, 120, 150, 180].map {
        (sin($0 * .pi / 180), cos($0 * .pi / 180))
    }

    public func wheelcast(_ wheel: RoverWheelRay) -> (t: Double, normal: SIMD3<Double>)? {
        var best = base.wheelcast(wheel)
        let r = wheel.radius
        let reach = wheel.maxDistance + r
        for rock in rocks {
            let near = rock.radius + reach
            guard simd_distance_squared(wheel.origin, rock.center) < near * near else { continue }
            // The tyre disc rests on the rock where a rim point touches it: a ray under the rim
            // point at angle a hits r(1 - cos a) sooner than the ray under the hub would.
            for a in Self.ridingArc {
                let rise = r * (1 - a.cos)
                let limit = (best?.t ?? wheel.maxDistance) - rise
                guard limit > 0 else { continue }
                for side in [-RoverConfig.treadHalfWidth, RoverConfig.treadHalfWidth] {
                    let origin = wheel.origin + wheel.forward * (r * a.sin) + wheel.axle * side
                    guard let hit = rock.raycast(origin: origin, direction: wheel.down, maxDistance: limit) else { continue }
                    let t = hit.t + rise
                    if t < (best?.t ?? .infinity) {
                        // A disc is pushed along the line from the touching rim point to its hub
                        best = (t, simd_normalize(-wheel.down * a.cos - wheel.forward * a.sin))
                    }
                }
            }
        }
        return best
    }

    public func obstacleContacts(_ rover: RoverContactQuery) -> [RoverObstacleContact] {
        var out = base.obstacleContacts(rover)
        guard !rocks.isEmpty else { return out }
        let down = rover.orientation.act(SIMD3<Double>(0, -1, 0))
        let r = RoverConfig.wheelRadius, w = RoverConfig.treadHalfWidth
        let toBody = rover.orientation.inverse
        let chassisCenter = rover.position + rover.orientation.act(SIMD3<Double>(0, 0.15, 0))
        let chassisReach = 1.9
        let boxes = RoverConfig.boxes.map { ($0.0, $0.1) } + RoverConfig.equipmentBoxes
        let turn = simd_double3x3(rover.orientation)
        for rock in rocks {
            // Tyres against the rock
            for i in rover.hubs.indices {
                let hub = rover.hubs[i]
                let near = rock.radius + r + w + Self.contactMargin
                guard simd_distance_squared(hub, rock.center) < near * near else { continue }
                let axle = rover.axles[i]
                let forward = simd_cross(axle, down)
                func touch(_ a: (sin: Double, cos: Double)) {
                    for side in [-w, w] {
                        let p = hub + (forward * a.sin + down * a.cos) * r + axle * side
                        if let hit = rock.depth(p, limit: Self.contactMargin) {
                            out.append(RoverObstacleContact(point: p, normal: hit.normal, depth: hit.depth, friction: Self.tyreFriction))
                        }
                    }
                }
                for a in Self.rigidArc { touch(a) }
                // The suspension lifts the wheel over whatever the riding arc meets, until it is on its stop
                if rover.bottomed[i] { for a in Self.ridingArc { touch(a) } }
            }
            let near = rock.radius + chassisReach
            guard simd_distance_squared(chassisCenter, rock.center) < near * near else { continue }
            var found: [RoverObstacleContact] = []
            // The chassis faces against the rock
            let rockInBody = toBody.act(rock.center - rover.position)
            let touching = (rock.radius + Self.contactMargin) * (rock.radius + Self.contactMargin)
            for local in RoverConfig.obstaclePoints where simd_distance_squared(local, rockInBody) <= touching {
                let p = rover.position + turn * local
                if let hit = rock.depth(p, limit: Self.contactMargin) {
                    found.append(RoverObstacleContact(point: p, normal: hit.normal, depth: hit.depth, friction: RoverConfig.chassisFriction))
                }
            }
            // The rock's extreme points against the chassis boxes
            for v in rock.vertices {
                let local = toBody.act(v - rover.position)
                for (boxCenter, half) in boxes {
                    let offset = local - boxCenter
                    let d = simd_abs(offset) - half
                    guard d.x < 0, d.y < 0, d.z < 0 else { continue }
                    // It leaves through the nearest face, so that face's normal pushes the chassis off it
                    var axis = 0
                    if d.y > d[axis] { axis = 1 }
                    if d.z > d[axis] { axis = 2 }
                    var face = SIMD3<Double>.zero
                    face[axis] = offset[axis] < 0 ? -1 : 1
                    found.append(RoverObstacleContact(point: v, normal: -rover.orientation.act(face), depth: d[axis],
                                                      friction: RoverConfig.chassisFriction))
                }
            }
            if found.count > Self.maxChassisPoints {
                found.sort { $0.depth < $1.depth }
                found.removeLast(found.count - Self.maxChassisPoints)
            }
            out += found
        }
        return out
    }

    public func surfaceHeight(_ x: Double, _ z: Double) -> Double {
        let ground = base.surfaceHeight(x, z)
        var top = ground
        for rock in rocks where rock.top > top {
            let dx = x - rock.center.x, dz = z - rock.center.z
            guard dx * dx + dz * dz <= rock.radius * rock.radius else { continue }
            let from = SIMD3(x, rock.top + 1, z)
            if let hit = rock.raycast(origin: from, direction: [0, -1, 0], maxDistance: from.y - ground) {
                top = max(top, from.y - hit.t)
            }
        }
        return top
    }
}

/// Where to put the rover down (RoverMode.findParking): the flattest nearby
/// patch under all four wheels, never on a boulder.
public enum RoverParking {
    /// Candidate offsets from the wanted spot, nearest first.
    public static let offsets: [SIMD2<Double>] = [[0, 0], [3, 0], [-3, 0], [0, 3], [0, -3], [4, 4], [-4, -4], [-4, 4], [4, -4],
                                                  [12, 0], [-12, 0], [0, 12], [0, -12]]
    /// Anything standing higher than this over the ground is a boulder, not a bump (web: 0.5 m).
    public static let obstacleHeight = 0.5
    /// Spawn height of the body origin over the highest support point.
    public static let rideHeight = 0.67
    /// The body centre and the four wheels carry the flatness score.
    static let supports: [SIMD2<Double>] = [[0, 0]] + RoverConfig.wheels.map { SIMD2($0.x, $0.z) }
    /// The chassis edges between the wheels are checked for boulders too.
    static let clearance: [SIMD2<Double>] = [[0, -1.15], [0, 1.15], [-0.915, 0], [0.915, 0]]

    /// Flatness of one spot (lower is better) and its ride height, or nil when a boulder stands there.
    public static func site(x: Double, z: Double, on ground: RoverGround) -> (roughness: Double, y: Double)? {
        var low = Double.infinity, high = -Double.infinity
        for p in supports {
            let top = ground.surfaceHeight(x + p.x, z + p.y)
            if top - ground.height(x + p.x, z + p.y) > obstacleHeight { return nil }
            low = min(low, top)
            high = max(high, top)
        }
        for p in clearance where ground.surfaceHeight(x + p.x, z + p.y) - ground.height(x + p.x, z + p.y) > obstacleHeight {
            return nil
        }
        return (high - low, high + rideHeight)
    }

    public static func find(x: Double, z: Double, on ground: RoverGround) -> SIMD3<Double>? {
        var best: SIMD3<Double>?, bestScore = Double.infinity
        for offset in offsets {
            let px = x + offset.x, pz = z + offset.y
            guard let site = site(x: px, z: pz, on: ground) else { continue }
            let score = site.roughness + 0.025 * simd_length(offset)
            if score < bestScore { bestScore = score; best = SIMD3(px, site.y, pz) }
        }
        return best
    }

    /// Last resort when a boulder stands at every offset: the wanted spot itself, high enough to
    /// clear whatever stands under the wheels, so recovery always lifts the rover out.
    public static func fallback(x: Double, z: Double, on ground: RoverGround) -> SIMD3<Double> {
        let top = (supports + clearance).map { ground.surfaceHeight(x + $0.x, z + $0.y) }.max() ?? ground.height(x, z)
        return SIMD3(x, top + rideHeight, z)
    }
}
