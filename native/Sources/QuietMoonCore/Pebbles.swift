// Raised regolith pebbles: port of src/terrain/pebblePlacement.ts (PebbleAtlas),
// pebbleField.ts (PebbleField.window, pack) and pebbleLod.ts. The stones are the
// actual marks of the regolith detail map, found by inverting each randomly
// turned copy of the map that covers a world tile, so the meshes sit exactly on
// the texture's own pebbles.

import Foundation

public let finePebbleFrequency = 0.3448
public let mediumPebbleFrequency = 0.04348
public let pebbleTexturePx = 1.25
public let pebbleFullPx = 3.0
public let pebbleArrivalSeconds = 0.3
public let pebbleTileSize = 4.0
public let pebbleShapes = 8
public let pebbleDetails = [0, 1, 4, 11]
/// Four interleaved instance attributes (15 floats), then a CPU-only shape index.
public let pebbleInstanceStride = 15
public let pebbleFieldStride = 16

/// A pebble mark in the regolith detail map (texture space).
public struct PebbleStamp: Sendable {
    public var u, v, radius, height, angle, tone: Double
    public var outline: [Double]
    public init(u: Double, v: Double, radius: Double, height: Double, angle: Double, tone: Double, outline: [Double]) {
        self.u = u; self.v = v; self.radius = radius; self.height = height; self.angle = angle; self.tone = tone
        self.outline = outline
    }
}

/// regolithTiling.ts patchTransform: rotation and offset of one copy of the detail map.
public func patchTransform(_ x: Int, _ z: Int) -> (angle: Double, c: Double, s: Double, u: Double, v: Double) {
    var key = UInt32(truncatingIfNeeded: x) &* 0x8da6_b343 ^ UInt32(truncatingIfNeeded: z) &* 0xd816_3841
    key = (key ^ (key >> 16)) &* 0x7feb_352d
    key = (key ^ (key >> 15)) &* 0x846c_a68b
    key ^= key >> 16
    let a = Double(key & 65535) / 65536, b = Double(key >> 16) / 65536
    let angle = a * 2 * Double.pi
    return (angle, cos(angle), sin(angle), b, (a * 7.31 + b * 3.17).truncatingRemainder(dividingBy: 1))
}

public struct PlacedPebble: Sendable {
    public var x, z, radius, height, burial, angle: Double
    public var stamp: PebbleStamp
}

private let bins = 16
private let skew = 0.57735027, stretch = 1.15470054, patchScale = 3.464

/// The cubed barycentric weight moonPatchWeights gives patch (vx, vz) at (u, v).
func patchWeight(_ u: Double, _ v: Double, _ vx: Int, _ vz: Int) -> Double {
    let qx = (u - skew * v) * patchScale, qz = v * stretch * patchScale
    let bx = Int(floor(qx)), bz = Int(floor(qz))
    let fx = qx - Double(bx), fz = qz - Double(bz), top = 1 - fx - fz
    // b weighs vertex (bx, bz+1), c vertex (bx+1, bz). In the upper triangle (bx+1, bz) is 1 - fz
    // and (bx, bz+1) is 1 - fx, as in the shader's moonPatchWeights.
    let a = pow(abs(top), 3), b = pow(top > 0 ? fz : 1 - fx, 3), c = pow(top > 0 ? fx : 1 - fz, 3)
    if vx == bx && vz == bz + 1 { return b / (a + b + c) }
    if vx == bx + 1 && vz == bz { return c / (a + b + c) }
    let diagonal = top > 0 ? 0 : 1
    return vx == bx + diagonal && vz == bz + diagonal ? a / (a + b + c) : 0
}

public final class PebbleAtlas: @unchecked Sendable {
    private var binned: [[PebbleStamp]] = Array(repeating: [], count: bins * bins)
    private static let exposure = SimplexNoise2D(alea: Alea(strings: ["regolith burial"]))

    public init(_ stamps: [PebbleStamp]) {
        for s in stamps { binned[Int(floor(s.v * Double(bins))) * bins + Int(floor(s.u * Double(bins)))].append(s) }
    }

    public func tile(_ tx: Int, _ tz: Int, fine: Bool, tileSize: Double = pebbleTileSize) -> [PlacedPebble] {
        let frequency = fine ? finePebbleFrequency : mediumPebbleFrequency
        let offsetU = fine ? 0 : 0.37, offsetV = fine ? 0 : 0.11
        let x0 = Double(tx) * tileSize, z0 = Double(tz) * tileSize
        let x1 = x0 + tileSize, z1 = z0 + tileSize
        let extent = tileSize * frequency
        let u0 = x0 * frequency + offsetU, v0 = z0 * frequency + offsetV
        var output: [PlacedPebble] = []
        let pzMin = Int(floor(v0 * stretch * patchScale)), pzMax = Int(ceil((v0 + extent) * stretch * patchScale))
        for pz in pzMin...pzMax {
            let minX = Int(floor((u0 - skew * (v0 + extent)) * patchScale))
            let maxX = Int(ceil((u0 + extent - skew * v0) * patchScale))
            for px in minX...maxX {
                let patchV = Double(pz) / (stretch * patchScale), patchU = Double(px) / patchScale + skew * patchV
                let loU = max(u0, patchU - 1.001 / patchScale), hiU = min(u0 + extent, patchU + 1.001 / patchScale)
                let loV = max(v0, patchV - 1.001 / (stretch * patchScale)), hiV = min(v0 + extent, patchV + 1.001 / (stretch * patchScale))
                if loU >= hiU || loV >= hiV { continue }
                let t = patchTransform(px, pz)
                let centerU = (loU + hiU) / 2, centerV = (loV + hiV) / 2
                let halfU = (hiU - loU) / 2, halfV = (hiV - loV) / 2
                let midU = t.c * centerU - t.s * centerV + t.u, midV = t.s * centerU + t.c * centerV + t.v
                let spanU = abs(t.c) * halfU + abs(t.s) * halfV
                let spanV = abs(t.s) * halfU + abs(t.c) * halfV
                for bz in Int(floor((midV - spanV) * Double(bins)))...Int(floor((midV + spanV) * Double(bins))) {
                    for bx in Int(floor((midU - spanU) * Double(bins)))...Int(floor((midU + spanU) * Double(bins))) {
                        let bin = (bz & (bins - 1)) * bins + (bx & (bins - 1))
                        for stamp in binned[bin] {
                            let radius = stamp.radius / frequency
                            if fine && radius < 0.017 { continue }
                            let du = stamp.u + floor(Double(bx) / Double(bins)) - t.u
                            let dv = stamp.v + floor(Double(bz) / Double(bins)) - t.v
                            let u = t.c * du + t.s * dv, v = -t.s * du + t.c * dv
                            let x = (u - offsetU) / frequency, z = (v - offsetV) / frequency
                            if x < x0 || x >= x1 || z < z0 || z >= z1 { continue }
                            let weight = patchWeight(u, v, px, pz)
                            if weight < 0.23 { continue }
                            output.append(PlacedPebble(
                                x: x, z: z,
                                radius: radius * (0.79 + 0.21 * weight),
                                height: (stamp.height / frequency) * (0.86 + 0.94 * (stamp.u * 17.19).truncatingRemainder(dividingBy: 1))
                                    * pow(weight, 0.75),
                                burial: 0.32 + 0.3 * stamp.u + 0.13 * (1 - weight) + 0.17 * Self.exposure.noise(x * 0.21, z * 0.21),
                                angle: stamp.angle - t.angle,
                                stamp: stamp))
                        }
                    }
                }
            }
        }
        return output
    }
}

// MARK: - Screen-space window (pebbleLod.ts)

public struct PebbleView: Sendable, Equatable {
    public var x: Int, z: Int
    public var range: Double
    public var support: [Double]
    public var down: Double, up: Double
    public var floor: Double, ceiling: Double
}

private let diagonal = 0.5.squareRoot()
private let pebbleAxes: [(Double, Double)] = [
    (1, 0), (0, 1), (-1, 0), (0, -1), (diagonal, diagonal), (-diagonal, diagonal), (-diagonal, -diagonal), (diagonal, -diagonal),
]

/// pebbleView. `right`, `up`, `back` are the camera's world axes (three's matrixWorld columns),
/// `tanX`/`tanY` the half-angle tangents of the frustum.
public func pebbleView(x: Int, z: Int, projection: Double, right m0: SIMD3<Double>, up m4: SIMD3<Double>,
                       back m8: SIMD3<Double>, tanX: Double, tanY: Double, floor: Double, ceiling: Double) -> PebbleView {
    let scale = projection / pebbleTexturePx
    let support = pebbleAxes.map { (nx, nz) -> Double in
        let center = -m8.x * nx - m8.z * nz
        let span = abs(m0.x * nx + m0.z * nz) * tanX + abs(m4.x * nx + m4.z * nz) * tanY
        return scale * max(0, center + span)
    }
    let verticalSpan = abs(m0.y) * tanX + abs(m4.y) * tanY
    return PebbleView(x: x, z: z, range: scale, support: support,
                      down: scale * (verticalSpan + m8.y), up: scale * (verticalSpan - m8.y),
                      floor: floor, ceiling: ceiling)
}

public func paddedPebbleView(_ view: PebbleView) -> PebbleView {
    let turn = max(1, view.support.max() ?? 0, view.down, view.up) * 0.12
    var v = view
    v.range = view.range * 1.08
    v.support = view.support.map { $0 + turn }
    v.down = view.down + turn
    v.up = view.up + turn
    v.floor = view.floor - 8
    v.ceiling = view.ceiling + 8
    return v
}

public func coversPebbleView(_ old: PebbleView, _ view: PebbleView) -> Bool {
    old.x == view.x && old.z == view.z && old.range >= view.range && old.floor <= view.floor
        && old.ceiling >= view.ceiling && old.down >= view.down && old.up >= view.up
        && zip(old.support, view.support).allSatisfy { $0 >= $1 }
}

public func pebbleInWindow(_ view: PebbleView, _ dx: Double, _ dz: Double, _ radius: Double, _ pad: Double,
                           _ groundLimit: Double = .infinity) -> Bool {
    let dy = max(0, view.floor, -view.ceiling)
    let reach = radius * view.range + pad
    if dx * dx + dy * dy + dz * dz > reach * reach { return false }
    let frustumRadius = min(radius, groundLimit)
    if view.ceiling < -max(0, view.down) * radius - pad || view.floor > max(0, view.up) * radius + pad { return false }
    for i in 0..<pebbleAxes.count {
        let (nx, nz) = pebbleAxes[i]
        if dx * nx + dz * nz > frustumRadius * view.support[i] + pad { return false }
    }
    return true
}

// MARK: - PebbleField

func packPebbles(_ stones: [PlacedPebble]) -> [Float] {
    var data = [Float](repeating: 0, count: stones.count * pebbleFieldStride)
    for (i, p) in stones.enumerated() {
        let at = i * pebbleFieldStride
        data[at] = Float(p.x)
        data[at + 2] = Float(p.z)
        data[at + 3] = Float(p.radius)
        data[at + 4] = Float(p.height)
        data[at + 5] = Float(cos(p.angle))
        data[at + 6] = Float(sin(p.angle))
        data[at + 1] = .nan   // the renderer samples the displayed terrain
        data[at + 10] = Float(min(1, max(0, p.stamp.tone * 2.2 + 0.55)))
        data[at + 11] = Float(p.burial)
        let r = p.stamp.outline
        data[at + 12] = Float((r[0] + r[3]) * 0.5)
        data[at + 13] = Float((r[1] + r[2] + r[4] + r[5]) * 0.25)
        let seed = Int32(truncatingIfNeeded: Int(jsRound(p.x * 512))) &* Int32(bitPattern: 0x8da6_b343)
            ^ Int32(truncatingIfNeeded: Int(jsRound(p.z * 512)))
        let variety = hashToUnit(Int(seed)) * Double(pebbleShapes)
        let shape = floor(variety)
        data[at + 14] = Float(variety - shape)
        data[at + pebbleInstanceStride] = Float(shape)
    }
    return data
}

/// Caches immutable placements in size bands; only the larger marks need distant tiles.
public final class PebbleField: @unchecked Sendable {
    private struct TileKey: Hashable { let x: Int, z: Int }
    private struct CachedTile { var stones: [Float]; var slots: [UInt32] }
    private struct Band {
        let atlas: PebbleAtlas
        let fine: Bool
        let maxRadius: Double
        let tileSize: Double
        var tiles: [TileKey: CachedTile] = [:]
    }
    private var bands: [Band] = []
    /// Largest stone radius in metres (PebbleSurface.maxRadius).
    public let maxRadius: Double

    public init(stamps: [PebbleStamp]) {
        for fine in [true, false] {
            let frequency = fine ? finePebbleFrequency : mediumPebbleFrequency
            var lower = 0.0
            for upper in [0.0048, 0.008, .infinity] {
                let group = stamps.filter { $0.radius >= lower && $0.radius < upper && (!fine || $0.radius / frequency >= 0.017) }
                lower = upper
                if group.isEmpty { continue }
                bands.append(Band(atlas: PebbleAtlas(group), fine: fine,
                                  maxRadius: group.map(\.radius).max()! / frequency, tileSize: fine ? 2 : 10))
            }
        }
        maxRadius = (stamps.map(\.radius).max() ?? 0) / mediumPebbleFrequency
    }

    /// All stones that can show in the view (pebbleField.ts window), FIELD_STRIDE floats each.
    /// Slot 7 holds the stone's index in the previous window, or -1.
    public func window(_ view: PebbleView) -> [Float] {
        let cx = (Double(view.x) + 0.5) * pebbleTileSize, cz = (Double(view.z) + 0.5) * pebbleTileSize
        let s = view.support
        let pad = pebbleTileSize * 1.5
        let groundLimit = view.up < 0 ? (view.floor - pad) / view.up
            : view.down < 0 ? (view.ceiling + pad) / -view.down : .infinity
        var chunks: [(tile: [Float], indices: [Int], previous: [UInt32])] = []
        var count = 0
        for b in bands.indices {
            let band = bands[b]
            let tileSize = band.tileSize
            if !pebbleInWindow(view, 0, 0, band.maxRadius, pad) {
                bands[b].tiles.removeAll()
                continue
            }
            let radius = min(band.maxRadius, max(0, groundLimit))
            let reach = band.maxRadius * view.range
            func extent(_ axis: Int) -> Double { min(reach, radius * s[axis]) + pad }
            var keep: [TileKey: CachedTile] = [:]
            let zMin = Int(floor((cz - extent(3)) / tileSize)), zMax = Int(floor((cz + extent(1)) / tileSize))
            let xMin = Int(floor((cx - extent(2)) / tileSize)), xMax = Int(floor((cx + extent(0)) / tileSize))
            if zMin <= zMax && xMin <= xMax {
                for z in zMin...zMax {
                    for x in xMin...xMax {
                        let dx = (Double(x) + 0.5) * tileSize - cx, dz = (Double(z) + 0.5) * tileSize - cz
                        if !pebbleInWindow(view, dx, dz, band.maxRadius, pad + tileSize * diagonal, radius) { continue }
                        let key = TileKey(x: x, z: z)
                        let cached = band.tiles[key]
                        let tile = cached?.stones ?? packPebbles(band.atlas.tile(x, z, fine: band.fine, tileSize: tileSize))
                        var slots = [UInt32](repeating: 0, count: tile.count / pebbleFieldStride)
                        var indices: [Int] = []
                        var at = 0
                        while at < tile.count {
                            let width = Double(tile[at + 3]) * Double(max(tile[at + 12], tile[at + 13]))
                            if pebbleInWindow(view, Double(tile[at]) - cx, Double(tile[at + 2]) - cz, width, pad, radius) {
                                slots[at / pebbleFieldStride] = UInt32(count + indices.count + 1)
                                indices.append(at)
                            }
                            at += pebbleFieldStride
                        }
                        keep[key] = CachedTile(stones: tile, slots: slots)
                        if !indices.isEmpty {
                            chunks.append((tile, indices, cached?.slots ?? []))
                            count += indices.count
                        }
                    }
                }
            }
            bands[b].tiles = keep
        }
        var data = [Float](repeating: 0, count: count * pebbleFieldStride)
        var out = 0
        for (tile, indices, previous) in chunks {
            for at in indices {
                for j in 0..<pebbleFieldStride { data[out + j] = tile[at + j] }
                let slot = at / pebbleFieldStride
                data[out + 7] = Float(Int(slot < previous.count ? previous[slot] : 0) - 1)
                out += pebbleFieldStride
            }
        }
        return data
    }
}

// MARK: - Baked data (scripts/bake-pebbles.ts)

public struct PebblePrototype: Sendable {
    public var positions: [Float]
    public var normals: [Float]
    public var indices: [UInt32]
}

public struct PebbleData: Sendable {
    public var stamps: [PebbleStamp]
    /// Index = shape + detailLevel * pebbleShapes.
    public var prototypes: [PebblePrototype]

    public init?(url: URL) {
        guard let data = try? Data(contentsOf: url), data.count > 12, data.prefix(4) == Data("QMPB".utf8) else { return nil }
        var cursor = 4
        func u32() -> Int {
            defer { cursor += 4 }
            return Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: UInt32.self) }))
        }
        func f64() -> Double {
            defer { cursor += 8 }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: Double.self) }
        }
        func floats(_ n: Int) -> [Float] {
            defer { cursor += n * 4 }
            return data.withUnsafeBytes { raw in (0..<n).map { raw.loadUnaligned(fromByteOffset: cursor + $0 * 4, as: Float.self) } }
        }
        guard u32() == 1 else { return nil }
        let stampCount = u32()
        stamps = []
        stamps.reserveCapacity(stampCount)
        for _ in 0..<stampCount {
            let u = f64(), v = f64(), radius = f64(), height = f64(), angle = f64(), tone = f64()
            let n = u32()
            stamps.append(PebbleStamp(u: u, v: v, radius: radius, height: height, angle: angle, tone: tone,
                                      outline: (0..<n).map { _ in f64() }))
        }
        let protoCount = u32()
        prototypes = []
        for _ in 0..<protoCount {
            let vc = u32(), ic = u32()
            let p = floats(vc * 3), n = floats(vc * 3)
            let idx: [UInt32] = data.withUnsafeBytes { raw in (0..<ic).map { raw.loadUnaligned(fromByteOffset: cursor + $0 * 4, as: UInt32.self) } }
            cursor += ic * 4
            prototypes.append(PebblePrototype(positions: p, normals: n, indices: idx))
        }
    }
}
