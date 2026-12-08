// Raised regolith pebbles (port of src/terrain/PebbleSurface.ts): the marks of
// the regolith detail map stand up as small instanced stone meshes once they
// cover more than about a pixel, fading in over 0.3 s, resting on the actual
// displayed terrain triangle. Windows of candidate stones are computed off
// the main thread (PebbleField); each rebuild picks the visible ones and a
// mesh detail per stone from its projected size.

import Foundation
import Metal
import simd
import QuietMoonCore

struct PebbleUniforms {
    var eye: SIMD4<Float>        // world camera position
    var params: SIMD4<Float>     // projection (px per unit tan), time, relief strength, 0
}

final class PebbleRenderer {
    private let device: MTLDevice
    let meshes: [SimpleMesh]
    private let field: PebbleField
    private let queue = DispatchQueue(label: "pebble.window", qos: .userInitiated)
    private let lock = NSLock()
    private var arrived: [Float]?
    private var pending = false
    private var requested: PebbleView?
    private var window: PebbleView?

    private var stones: [Float] = []
    private var levels: [UInt8] = []
    private(set) var batches: [(key: Int, buffer: MTLBuffer, count: Int)] = []
    private(set) var instanceCount = 0
    private(set) var uniforms = PebbleUniforms(eye: .zero, params: .zero)

    private var dirty = false
    private var revision = -1
    private var previousEye = SIMD3<Double>(repeating: .infinity)
    private var previousForward = SIMD3<Double>(repeating: 0)
    private var previousProjection = -1.0
    private var fadingUntil = 0.0
    private var shadowEye = SIMD3<Double>(repeating: .infinity)
    /// Bumps whenever the stones' cast shadows need re-rendering.
    private(set) var shadowRevision = 0
    let strength: Float = 1
    let maxRadius: Double

    init(device: MTLDevice, data: PebbleData) {
        self.device = device
        meshes = data.prototypes.map { SimpleMesh(device: device, packedPositions: $0.positions, packedNormals: $0.normals, indices: $0.indices) }
        field = PebbleField(stamps: data.stamps)
        maxRadius = field.maxRadius
    }

    /// Horizontal reach of any mark (PebbleSurface.groundReach), for chunk LOD decisions.
    func groundReach(focal: Double) -> Double { 12 + (2 * focal * maxRadius * 1.08) / pebbleTexturePx }

    private func requestWindow() {
        guard !pending, let view = window else { return }
        pending = true
        requested = view
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.field.window(view)
            self.lock.lock()
            self.arrived = result
            self.lock.unlock()
        }
    }

    /// Carry samples, birth times and detail hysteresis over from the last window (acceptField).
    private func accept(_ next: [Float]) {
        var next = next
        var newLevels = [UInt8](repeating: 0, count: next.count / pebbleFieldStride)
        var i = 0
        while i < next.count {
            let prevSlot = Int(next[i + 7])
            if prevSlot < 0 || (prevSlot + 1) * pebbleFieldStride > stones.count {
                next[i + 7] = -1
            } else {
                let prev = prevSlot * pebbleFieldStride
                next[i + 1] = stones[prev + 1]
                next[i + 7] = stones[prev + 7]
                next[i + 8] = stones[prev + 8]
                next[i + 9] = stones[prev + 9]
                newLevels[i / pebbleFieldStride] = levels[prevSlot]
            }
            i += pebbleFieldStride
        }
        stones = next
        levels = newLevels
    }

    /// Per frame. Returns true when the stones changed (their shadows need refreshing).
    func update(camera: Camera, aspect: Double, viewportHeight: Double, time: Double, terrain: TerrainStreamer) {
        // Adopt a finished window
        lock.lock()
        let result = arrived
        arrived = nil
        lock.unlock()
        if let result {
            pending = false
            accept(result)
            dirty = true
            if requested != window { requestWindow() }
        }

        let eye = camera.position
        let tanY = tan(camera.fovYRadians / 2)
        let projection = viewportHeight / tanY
        uniforms = PebbleUniforms(eye: SIMD4(eye.float3, 0), params: [Float(projection), Float(time), strength, 0])

        // Displayed terrain heights around the eye (minPebbleGround / maxPebbleGround)
        let cw = terrain.config.chunkWidth, cd = terrain.config.chunkDepth
        let gx = Int(jsRound(eye.x / cw)), gz = Int(jsRound(eye.z / cd))
        var minGround = Double.infinity, maxGround = -Double.infinity
        for dz in -1...1 { for dx in -1...1 {
            if let c = terrain.chunks[GridKey(x: gx + dx, z: gz + dz)] {
                minGround = min(minGround, Double(c.minHeight)); maxGround = max(maxGround, Double(c.maxHeight))
            }
        } }
        if !minGround.isFinite { batches = []; instanceCount = 0; return }

        let q = camera.orientation
        let right = q.act(SIMD3<Double>(1, 0, 0)), up = q.act(SIMD3<Double>(0, 1, 0)), back = q.act(SIMD3<Double>(0, 0, 1))
        let footprint = pebbleView(x: Int(floor(eye.x / pebbleTileSize)), z: Int(floor(eye.z / pebbleTileSize)),
                                   projection: projection, right: right, up: up, back: back,
                                   tanX: tanY * aspect, tanY: tanY, floor: minGround - eye.y, ceiling: maxGround - eye.y)
        if !pebbleInWindow(footprint, 0, 0, maxRadius, 8) {
            if instanceCount > 0 { shadowRevision += 1 }
            batches = []; instanceCount = 0
            return
        }
        let moved = window.map { !coversPebbleView($0, footprint) } ?? true
        if moved {
            window = paddedPebbleView(footprint)
            requestWindow()
        }
        let moveStep = 0.35
        let forward = -back
        let groundChanged = revision != terrain.revision
        // The cockpit FOV breathes with throttle every frame; only a real zoom change should rebuild
        // (an exact compare re-ran upload() every frame, ~7.5 ms of CPU).
        let zoomed = abs(projection - previousProjection) > 0.02 * abs(previousProjection)
        let rebuild = dirty || moved || groundChanged || zoomed
            || simd_length_squared(previousEye - eye) > moveStep * moveStep || simd_dot(previousForward, forward) < 0.994
        if rebuild {
            dirty = false
            upload(eye: eye, right: right, up: up, forward: forward, tanX: tanY * aspect, tanY: tanY, projection: projection,
                   moveStep: moveStep, groundChanged: groundChanged, time: time, terrain: terrain)
            revision = terrain.revision
            previousProjection = projection
            previousEye = eye
            previousForward = forward
        }
        if rebuild || (instanceCount > 0 && time <= fadingUntil) || simd_length_squared(shadowEye - eye) > 0.0625 {
            shadowEye = eye
            shadowRevision += 1
        }
    }

    /// ChunkManager.sampleVisibleGround: height and slope of the displayed triangle.
    private func sampleGround(_ x: Double, _ z: Double, _ terrain: TerrainStreamer) -> (height: Double, slopeX: Double, slopeZ: Double)? {
        let cw = terrain.config.chunkWidth, cd = terrain.config.chunkDepth
        let gridX = Int(jsRound(x / cw)), gridZ = Int(jsRound(z / cd))
        guard let chunk = terrain.chunks[GridKey(x: gridX, z: gridZ)] else { return nil }
        let res = terrain.lodLevels[chunk.lod]
        let u = max(0, min(Double(res), (x / cw - Double(gridX) + 0.5) * Double(res)))
        let v = max(0, min(Double(res), (z / cd - Double(gridZ) + 0.5) * Double(res)))
        let ix = min(res - 1, Int(floor(u))), iz = min(res - 1, Int(floor(v)))
        let fx = u - Double(ix), fz = v - Double(iz)
        let a = iz * (res + 1) + ix
        let p = chunk.positions.contents().assumingMemoryBound(to: Float.self)
        func y(_ i: Int) -> Double { Double(p[i * 3 + 1]) }
        let right = y(a + 1), below = y(a + res + 1)
        let riseX: Double, riseZ: Double, height: Double
        if fx + fz <= 1 {
            let corner = y(a)
            riseX = right - corner; riseZ = below - corner
            height = corner + fx * riseX + fz * riseZ
        } else {
            let corner = y(a + res + 2)
            riseX = corner - below; riseZ = corner - right
            height = corner - (1 - fx) * riseX - (1 - fz) * riseZ
        }
        // Slope of the ground plane: -n.x / n.y with n = (-riseX·res/w, 1, -riseZ·res/d)
        return (height, riseX * Double(res) / cw, riseZ * Double(res) / cd)
    }

    private func upload(eye: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>,
                        tanX: Double, tanY: Double, projection: Double, moveStep: Double, groundChanged: Bool,
                        time: Double, terrain: TerrainStreamer) {
        // Frustum side-plane normals (pointing inwards) for sphere tests
        let planes = [simd_normalize(forward * tanX + right), simd_normalize(forward * tanX - right),
                      simd_normalize(forward * tanY + up), simd_normalize(forward * tanY - up)]
        func visible(_ c: SIMD3<Double>, _ r: Double) -> Bool {
            let d = c - eye
            if simd_dot(d, forward) < -r { return false }
            for n in planes where simd_dot(d, n) < -r { return false }
            return true
        }
        var groups = [[Int]](repeating: [], count: meshes.count)
        var at = 0
        while at < stones.count {
            defer { at += pebbleFieldStride }
            let x = Double(stones[at]), z = Double(stones[at + 2]), radius = Double(stones[at + 3])
            let dx = x - eye.x, dz = z - eye.z
            let width = radius * Double(max(stones[at + 12], stones[at + 13]))
            let reach = width * projection / pebbleTexturePx + moveStep
            // Most of the window is out of reach: skip those before touching the terrain
            if dx * dx + dz * dz > reach * reach { continue }
            if groundChanged || !stones[at + 1].isFinite {
                guard let g = sampleGround(x, z, terrain) else { stones[at + 1] = .nan; continue }
                stones[at + 1] = Float(g.height)
                stones[at + 8] = Float(g.slopeX)
                stones[at + 9] = Float(g.slopeZ)
            }
            let dy = Double(stones[at + 1]) - eye.y
            let distanceSq = dx * dx + dy * dy + dz * dz
            if distanceSq > reach * reach { continue }
            let distance = distanceSq.squareRoot()
            let pixels = width * projection / max(distance, 0.001)
            let motionMargin = moveStep + 0.11 * distance
            let center = SIMD3(x, Double(stones[at + 1]), z)
            if !visible(center, 1.45 + 8 * radius + motionMargin) { continue }
            if stones[at + 7] < 0 {
                stones[at + 7] = Float(time)
                fadingUntil = time + pebbleArrivalSeconds
            }
            let i = at / pebbleFieldStride
            let previous = levels[i]
            let coarse = pixels > (previous >= 1 ? 9 : 12)
            let medium = pixels > (previous >= 2 ? 16 : 21)
            let close = pixels > (previous == 3 ? 59 : 76)
            var level = close ? 3 : medium ? 2 : (coarse ? 1 : 0)
            if level > 0 && !visible(center, 1.5 * radius + motionMargin) { level -= 1 }
            levels[i] = UInt8(level)
            groups[Int(stones[at + pebbleInstanceStride]) + level * pebbleShapes].append(at)
        }
        var newBatches: [(key: Int, buffer: MTLBuffer, count: Int)] = []
        var total = 0
        for (key, list) in groups.enumerated() where !list.isEmpty {
            var data = [Float](repeating: 0, count: list.count * pebbleInstanceStride)
            for (n, src) in list.enumerated() {
                for j in 0..<pebbleInstanceStride { data[n * pebbleInstanceStride + j] = stones[src + j] }
            }
            // A fresh buffer per rebuild: frames still in flight keep reading the old one
            guard let buffer = device.makeBuffer(bytes: data, length: data.count * 4, options: .storageModeShared) else { continue }
            newBatches.append((key, buffer, list.count))
            total += list.count
        }
        batches = newBatches
        instanceCount = total
    }
}
