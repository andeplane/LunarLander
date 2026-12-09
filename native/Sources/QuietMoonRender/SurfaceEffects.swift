// What the lander and the rover do to the regolith: the descent engine's dust
// sheet, exhaust plume and swept ground, footpad puffs, and the rover's tyre
// tracks and rooster tails.
//
// Everything is derived from the scene the host already hands the renderer
// (lander pose and throttle, rover pose), so every host gets it without code
// of its own. The simulation runs once per frame in `update`; `draw` is called
// per view inside the scene pass, after the opaque geometry.

import Foundation
import Metal
import simd
import QuietMoonCore

private struct TrackUniforms {
    var anchor: SIMD4<Float>
    var params: SIMD4<Float>
}

private struct GrainUniforms {
    var anchor: SIMD4<Float>
    var params: SIMD4<Float>
}

private struct PlumeUniforms {
    var model: simd_float4x4
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var eye: SIMD4<Float>
    var params: SIMD4<Float>
    var look: SIMD4<Float>
}

public final class SurfaceEffects {
    /// Simulate and draw dust, tracks and the exhaust plume.
    public var enabled = true
    /// Skips the drawing only; the simulation keeps running. For measuring what the effects cost
    /// on the GPU by leaving them out of every other frame (--bench-effects).
    public var hidden = false
    public let dust = DustField()
    public let tracks = WheelTracks()
    /// The engine blast on the ground this frame, if any.
    public private(set) var blast: BlastState?

    // Look (tuned against offscreen renders)
    public var plumeBrightness: Float = 1.1
    public var engineGlow: Float = 0.5

    private let trackPipeline: MTLRenderPipelineState
    private let blastPipeline: MTLRenderPipelineState
    private let plumePipeline: MTLRenderPipelineState
    private let grainPipeline: MTLRenderPipelineState
    /// The GPU copies of the grains and track vertices. The CPU writes one while the GPU may still be
    /// drawing earlier frames from the others; `inFlight` keeps it from getting more than
    /// `copies.count` frames ahead.
    private final class GPUCopy {
        let grains: MTLBuffer
        let tracks: MTLBuffer
        /// Grain ranges and track slots changed since this copy was last brought up to date.
        var grainRanges: [Range<Int>] = []
        var grainSlotsPending = 0
        var trackSlots = Set<Int>()
        init(grains: MTLBuffer, tracks: MTLBuffer) { self.grains = grains; self.tracks = tracks }
    }
    private let copies: [GPUCopy]
    private var current = 0
    private let inFlight: DispatchSemaphore
    /// CPU copy of every track vertex, the source of each GPU copy's updates.
    private var trackMirror: [Float]
    private let trackIndices: MTLBuffer
    private let device: MTLDevice
    /// Index buffers for a square window of terrain cells, by chunk resolution (see `blastWindow`).
    private var blastWindows: [Int: (buffer: MTLBuffer, cells: Int)] = [:]

    // Clock
    private var lastSceneTime: Double?
    private var clock = 0.0

    // Lander
    private var lastLander: SIMD3<Double>?
    private var landerVelocity = SIMD3<Double>(repeating: 0)
    private var footClearance: [Double]?
    private var blastCarry = 0.0
    private var lastBlast: BlastState?
    private var strengthLog: [(time: Double, strength: Double)] = []
    private var sheetStart: Double?
    private var history = [Float](repeating: 0, count: 32)
    private var scourCenter = SIMD3<Double>(repeating: 0)
    private var scourAmount = 0.0
    private var plumePower = 0.0
    private var plumeFlow = 0.0
    private var nozzle: (position: SIMD3<Double>, orientation: simd_quatd)?
    private var glowHeight = 0.0

    // Rover
    private var lastRover: SIMD3<Double>?
    private var roverVelocity = SIMD3<Double>(repeating: 0)
    private var wheelCarry = [Double](repeating: 0, count: 4)

    // Tracks on the GPU
    private static let floatsPerTrackVertex = 10
    private var trackAnchor: SIMD3<Double>?
    private var trackHighWater = 0
    private var trackRevision = -1
    private var refreshCursor = 0
    private var refreshRemaining = 0

    init(device: MTLDevice, library: MTLLibrary, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat,
         sampleCount: Int) throws {
        enum Blend { case multiply, over, add }
        func pipeline(_ vs: String, _ fs: String, _ blend: Blend) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vs)
            d.fragmentFunction = library.makeFunction(name: fs)
            let c = d.colorAttachments[0]!
            c.pixelFormat = colorFormat
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add
            c.alphaBlendOperation = .add
            // The target's alpha stays as the opaque pass left it
            c.sourceAlphaBlendFactor = .zero
            c.destinationAlphaBlendFactor = .one
            switch blend {
            case .multiply:
                c.sourceRGBBlendFactor = .destinationColor
                c.destinationRGBBlendFactor = .zero
            case .over:   // premultiplied
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            case .add:
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .one
            }
            d.depthAttachmentPixelFormat = depthFormat
            d.rasterSampleCount = sampleCount
            return try device.makeRenderPipelineState(descriptor: d)
        }
        trackPipeline = try pipeline("track_vertex", "track_fragment", .multiply)
        blastPipeline = try pipeline("blast_vertex", "blast_fragment", .over)
        plumePipeline = try pipeline("plume_vertex", "plume_fragment", .add)
        grainPipeline = try pipeline("dust_grain_vertex", "dust_grain_fragment", .over)

        precondition(MemoryLayout<DustGrain>.stride == 48, "DustGrain must match DustGrainData in the shader")
        let floatsPerSegment = 4 * Self.floatsPerTrackVertex
        self.device = device
        trackMirror = [Float](repeating: 0, count: tracks.capacity * floatsPerSegment)
        let frames = 3
        var copies: [GPUCopy] = []
        for _ in 0..<frames {
            let grains = device.makeBuffer(length: dust.capacity * MemoryLayout<DustGrain>.stride, options: .storageModeShared)!
            memset(grains.contents(), 0, grains.length)
            let tracks = device.makeBuffer(length: self.tracks.capacity * floatsPerSegment * 4, options: .storageModeShared)!
            memset(tracks.contents(), 0, tracks.length)
            copies.append(GPUCopy(grains: grains, tracks: tracks))
        }
        self.copies = copies
        inFlight = DispatchSemaphore(value: frames)
        var indices = [UInt32]()
        indices.reserveCapacity(tracks.capacity * 6)
        for slot in 0..<tracks.capacity {
            let b = UInt32(slot * 4)
            indices.append(contentsOf: [b, b + 1, b + 2, b + 2, b + 1, b + 3])
        }
        trackIndices = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared)!
    }

    // MARK: Simulation (once per frame)

    /// Forgets everything on the ground and in the air: tyre tracks, the swept patch, dust in flight.
    /// The host calls it when a run starts again at the same site.
    public func reset() {
        dust.clear()
        tracks.clear()
        blast = nil
        lastBlast = nil
        scourAmount = 0
        strengthLog.removeAll()
        sheetStart = nil
        history = [Float](repeating: 0, count: history.count)
        plumePower = 0
        plumeFlow = 0
        lastLander = nil
        footClearance = nil
        landerVelocity = .zero
        lastRover = nil
        roverVelocity = .zero
        wheelCarry = [Double](repeating: 0, count: wheelCarry.count)
        blastCarry = 0
        // New prints start from the first slot again: draw and refresh only what is in use
        trackHighWater = 0
        refreshRemaining = 0
        refreshCursor = 0
        trackAnchor = nil
    }

    /// Steps the simulation and brings this frame's GPU copy up to date. `cmd` is the frame's command
    /// buffer: the copy is free to write again once it has completed.
    func update(scene: SceneState, terrain: TerrainStreamer, sampler: TerrainHeightSampler, cmd: MTLCommandBuffer) {
        var dt = 0.0
        if let last = lastSceneTime, !scene.paused { dt = min(max(scene.time - last, 0), 0.1) }
        lastSceneTime = scene.time
        guard enabled else { blast = nil; return }
        // Wait until the GPU has finished the frame that last used the next copy. The timeout only
        // guards against a frame that was never committed.
        // A frame that waited in vain must not signal either, or the count would end up above the
        // number of copies and stop protecting them.
        if inFlight.wait(timeout: .now() + 1) == .success {
            let semaphore = inFlight
            cmd.addCompletedHandler { _ in semaphore.signal() }
        } else {
            print("effects: the GPU kept a frame for over a second; dust may tear for a frame")
        }
        current = (current + 1) % copies.count
        clock += dt
        dust.advance(dt: dt)
        let ground: (Double, Double) -> Double = { x, z in terrain.visibleGround(x, z)?.height ?? sampler.height(x, z) }

        updateLander(scene: scene, dt: dt, ground: ground)
        updateRover(scene: scene, dt: dt, ground: ground, sampler: sampler)
        uploadGrains()
        uploadTracks(terrain: terrain, sampler: sampler)
    }

    private func updateLander(scene: SceneState, dt: Double, ground: (Double, Double) -> Double) {
        blast = nil
        nozzle = nil
        guard let lp = scene.landerPosition else {
            lastLander = nil
            footClearance = nil
            plumePower = 0
            logStrength(0)
            return
        }
        let q = scene.landerOrientation
        // A new mission puts the lander somewhere else: forget the old flight
        if let last = lastLander, simd_length(lp - last) > 30 {
            footClearance = nil
            landerVelocity = .zero
            strengthLog.removeAll()
            lastLander = nil
        }
        if let last = lastLander, dt > 0 {
            let v = (lp - last) / dt
            landerVelocity += (v - landerVelocity) * min(1, dt * 20)
        }
        if dt > 0 || lastLander == nil { lastLander = lp }

        let throttle = min(max(scene.engineThrottle, 0), 1)
        let up = q.act(SIMD3<Double>(0, 1, 0))
        nozzle = (lp - up * EngineBlast.nozzleDrop, q)

        // Exhaust plume (DescentPlume.update)
        if throttle > 0 {
            plumePower += (throttle - plumePower) * (1 - exp(-16 * dt))
            plumeFlow += dt * (6 + plumePower * 3)
        } else {
            plumePower = 0
            plumeFlow = 0
        }

        if throttle > 0.01 {
            blast = EngineBlast.state(landerPosition: lp, orientation: q, throttle: throttle, ground: ground)
        }
        if let b = blast {
            lastBlast = b
            glowHeight = b.height
            if dt > 0 {
                EngineBlast.emit(into: dust, blast: b, dt: dt, carry: &blastCarry, ground: ground)
                // The engine sweeps the ground it hovers over; the patch stays after it shuts down
                let close = 1 - min(max((b.height - 4) / 10, 0), 1)
                let swept = b.strength * close * dt * 0.3
                if swept > 0 {
                    if simd_length(b.center - scourCenter) > 25 { scourAmount = 0 }
                    scourCenter += (b.center - scourCenter) * (swept / (scourAmount + swept))
                    scourAmount = min(1, scourAmount + swept)
                }
            }
        }
        logStrength(blast?.strength ?? 0)

        // Footpads kicking up dust as they come down
        var clearance = [Double](repeating: 0, count: 4)
        var feet = [SIMD3<Double>](repeating: .zero, count: 4)
        for i in 0..<4 {
            let foot = lp + q.act(LanderPhysics.footOffset(i))
            feet[i] = foot
            clearance[i] = foot.y - LanderConfig.legFootRadius - ground(foot.x, foot.z)
        }
        if let before = footClearance, dt > 0, landerVelocity.y < -0.15 {
            for i in 0..<4 where before[i] > 0.05 && clearance[i] <= 0.05 {
                EngineBlast.emitFootPuff(into: dust, foot: feet[i], impactSpeed: -landerVelocity.y, ground: ground)
            }
        }
        if dt > 0 || footClearance == nil { footClearance = clearance }
    }

    /// Keeps the last few seconds of blast strength, so dust already on its way keeps going
    /// after the engine throttles down, and a burst of throttle ripples outward.
    private func logStrength(_ strength: Double) {
        // While paused the clock stands still: keep one entry for this moment, not one per frame
        if let last = strengthLog.last, last.time >= clock {
            strengthLog[strengthLog.count - 1] = (clock, strength)
        } else {
            strengthLog.append((clock, strength))
        }
        let horizon = clock - EngineBlast.sheetRadius / EngineBlast.sheetSpeed - 0.5
        if let firstKept = strengthLog.firstIndex(where: { $0.time >= horizon }), firstKept > 0 {
            strengthLog.removeFirst(firstKept)
        }
        let step = EngineBlast.sheetRadius / EngineBlast.sheetSpeed / 31
        var any = false
        var index = strengthLog.count - 1
        for k in 0..<32 {
            let t = clock - Double(k) * step
            while index > 0 && strengthLog[index].time > t { index -= 1 }
            var value = 0.0
            if strengthLog[index].time <= t {
                let a = strengthLog[index]
                if index + 1 < strengthLog.count {
                    let b = strengthLog[index + 1]
                    let span = b.time - a.time
                    value = span > 1e-9 ? a.strength + (b.strength - a.strength) * min(max((t - a.time) / span, 0), 1) : b.strength
                } else {
                    value = a.strength
                }
            }
            history[k] = Float(value)
            if value > 0.002 { any = true }
        }
        if any {
            if sheetStart == nil { sheetStart = clock }
        } else {
            sheetStart = nil
        }
    }

    private func updateRover(scene: SceneState, dt: Double, ground: (Double, Double) -> Double, sampler: TerrainHeightSampler) {
        guard let pose = scene.rover else {
            lastRover = nil
            return
        }
        let p = pose.position, q = pose.orientation
        if let last = lastRover, simd_length(p - last) > 3 {
            // Recovered or re-spawned
            lastRover = nil
            roverVelocity = .zero
        }
        if let last = lastRover, dt > 0 {
            let v = (p - last) / dt
            roverVelocity += (v - roverVelocity) * min(1, dt * 12)
        }
        if dt > 0 || lastRover == nil { lastRover = p }

        let up = q.act(SIMD3<Double>(0, 1, 0))
        for i in 0..<4 {
            let mount = RoverConfig.wheels[i]
            let length = i < pose.lengths.count ? pose.lengths[i] : RoverConfig.restLength
            let hub = p + q.act(mount) - up * length
            var contact = hub - up * RoverConfig.wheelRadius
            let floor = sampler.height(contact.x, contact.z)
            let touching = contact.y - floor < 0.07
            guard touching else {
                tracks.record(wheel: i, contact: nil)
                continue
            }
            contact.y = floor
            tracks.record(wheel: i, contact: contact)

            guard dt > 0 else { continue }
            // Rolling direction of this wheel on the ground
            let steer = i < pose.angles.count ? pose.angles[i] : 0
            let axle = q.act(simd_quatd(angle: steer, axis: [0, 1, 0]).act(SIMD3<Double>(1, 0, 0)))
            let normal = sampler.normal(contact.x, contact.z, baseline: 0.3)
            var forward = simd_cross(normal, axle)   // chassis forward is -Z = cross(up, right)
            let len = simd_length(forward)
            guard len > 1e-6 else { continue }
            forward /= len
            let speed = simd_dot(roverVelocity, forward)
            WheelSpray.emit(into: dust, contact: contact, forward: forward, axle: axle, normal: normal, speed: speed,
                            wheelRadius: RoverConfig.wheelRadius, dt: dt, carry: &wheelCarry[i], ground: ground)
        }
    }

    // MARK: GPU buffers

    private func uploadGrains() {
        let fresh = dust.drainDirty()
        let count = fresh.reduce(0) { $0 + $1.count }
        for copy in copies where count > 0 {
            if copy.grainSlotsPending + count >= dust.capacity {
                copy.grainRanges = [0..<dust.capacity]
                copy.grainSlotsPending = dust.capacity
            } else {
                copy.grainRanges += fresh
                copy.grainSlotsPending += count
            }
        }
        let copy = copies[current]
        guard !copy.grainRanges.isEmpty else { return }
        let stride = MemoryLayout<DustGrain>.stride
        dust.grains.withUnsafeBytes { source in
            for range in copy.grainRanges {
                memcpy(copy.grains.contents() + range.lowerBound * stride, source.baseAddress! + range.lowerBound * stride,
                       range.count * stride)
            }
        }
        copy.grainRanges.removeAll(keepingCapacity: true)
        copy.grainSlotsPending = 0
    }

    /// Copies the track slots written since this frame's GPU copy was last brought up to date.
    private func flushTracks() {
        let copy = copies[current]
        guard !copy.trackSlots.isEmpty else { return }
        let floats = 4 * Self.floatsPerTrackVertex
        trackMirror.withUnsafeBytes { source in
            for slot in copy.trackSlots {
                memcpy(copy.tracks.contents() + slot * floats * 4, source.baseAddress! + slot * floats * 4, floats * 4)
            }
        }
        copy.trackSlots.removeAll(keepingCapacity: true)
    }

    private func uploadTracks(terrain: TerrainStreamer, sampler: TerrainHeightSampler) {
        let changed = tracks.drainChanged()
        // First track, or the rover has driven far from where the vertices are anchored: move the anchor
        let anchorNow = trackAnchor
        if let far = changed.lazy.compactMap({ self.tracks.segments[$0] })
            .first(where: { s in anchorNow.map { simd_length(s.start - $0) > 6000 } ?? true }) {
            trackAnchor = SIMD3(far.start.x.rounded(), far.start.y.rounded(), far.start.z.rounded())
            for slot in 0..<trackHighWater where tracks.segments[slot] != nil {
                writeTrack(slot: slot, terrain: terrain, sampler: sampler)
            }
        }
        for slot in changed {
            writeTrack(slot: slot, terrain: terrain, sampler: sampler)
            if tracks.segments[slot] != nil { trackHighWater = max(trackHighWater, slot + 1) }
        }
        // The displayed mesh changed (a chunk arrived or changed detail): lay the ribbons on it again,
        // a slice per frame.
        if terrain.revision != trackRevision {
            trackRevision = terrain.revision
            refreshRemaining = trackHighWater
        }
        var budget = 768, scanned = 0
        while refreshRemaining > 0 && budget > 0 && scanned < 4096 && trackHighWater > 0 {
            if refreshCursor >= trackHighWater { refreshCursor = 0 }
            if tracks.segments[refreshCursor] != nil {
                writeTrack(slot: refreshCursor, terrain: terrain, sampler: sampler)
                budget -= 1
            }
            refreshCursor += 1
            refreshRemaining -= 1
            scanned += 1
        }
        flushTracks()
    }

    private func writeTrack(slot: Int, terrain: TerrainStreamer, sampler: TerrainHeightSampler) {
        let perVertex = Self.floatsPerTrackVertex
        for copy in copies { copy.trackSlots.insert(slot) }
        let base = slot * 4 * perVertex
        guard let s = tracks.segments[slot], let anchor = trackAnchor else {
            for i in 0..<(4 * perVertex) { trackMirror[base + i] = 0 }
            return
        }
        // 66 m is a whole number of chevron and wire-mesh periods: keeps `along` small without a seam
        let wrap = 66.0
        let alongStart = s.startAlong.truncatingRemainder(dividingBy: wrap)
        let alongEnd = alongStart + (s.endAlong - s.startAlong)
        let joints: [(SIMD3<Double>, SIMD2<Double>, Double)] = [(s.start, s.startRight, alongStart), (s.end, s.endRight, alongEnd)]
        var v = 0
        for (center, right, along) in joints {
            for side in [-1.0, 1.0] {
                let x = center.x + right.x * WheelTracks.halfWidth * side
                let z = center.z + right.y * WheelTracks.halfWidth * side
                let g = terrain.visibleGround(x, z) ?? (sampler.height(x, z), 0, 0)
                let o = base + v * perVertex
                trackMirror[o] = Float(x - anchor.x); trackMirror[o + 1] = Float(g.height - anchor.y)
                trackMirror[o + 2] = Float(z - anchor.z)
                trackMirror[o + 3] = Float(side)
                trackMirror[o + 4] = Float(along)
                trackMirror[o + 5] = 1
                // Rolling direction from the across-track direction: right = cross(forward, up)
                trackMirror[o + 6] = Float(right.y); trackMirror[o + 7] = Float(-right.x)
                trackMirror[o + 8] = Float(g.slopeX); trackMirror[o + 9] = Float(g.slopeZ)
                v += 1
            }
        }
    }

    /// Indices of the first `cells` x `cells` cells of a chunk at `resolution`, wide enough for the
    /// dust sheet. Nil when the chunk's cells are so coarse that the whole chunk is no more.
    private func blastWindow(resolution: Int, cellSize: Double) -> (buffer: MTLBuffer, cells: Int)? {
        if let window = blastWindows[resolution] { return window }
        let cells = Int((2 * EngineBlast.sheetRadius / cellSize).rounded(.up)) + 2
        guard cells < resolution else { return nil }
        let side = resolution + 1
        var indices = [UInt32]()
        indices.reserveCapacity(cells * cells * 6)
        for z in 0..<cells {
            for x in 0..<cells {
                let a = UInt32(z * side + x), b = a + 1, c = a + UInt32(side), d = c + 1
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        guard let buffer = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared) else { return nil }
        blastWindows[resolution] = (buffer, cells)
        return (buffer, cells)
    }

    // MARK: Drawing (per view, inside the scene pass)

    func draw(enc: MTLRenderCommandEncoder, scene: SceneState, frame: inout FrameUniforms, terrain: TerrainStreamer,
              depthReadOnly: MTLDepthStencilState, viewportWidth: Int, viewportHeight: Int) -> (calls: Int, triangles: Int) {
        guard enabled, !hidden else { return (0, 0) }
        let cam = scene.camera
        var calls = 0, triangles = 0
        enc.setDepthStencilState(depthReadOnly)
        enc.setCullMode(.none)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        enc.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)

        // Tyre tracks
        if tracks.liveCount > 0, trackHighWater > 0, let anchor = trackAnchor {
            var u = TrackUniforms(anchor: SIMD4((anchor - cam.position).float3, 0), params: [0.004, 0.0015, 0, 0])
            enc.setRenderPipelineState(trackPipeline)
            enc.setVertexBuffer(copies[current].tracks, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<TrackUniforms>.stride, index: 3)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: trackHighWater * 6, indexType: .uint32,
                                      indexBuffer: trackIndices, indexBufferOffset: 0)
            calls += 1
            triangles += tracks.liveCount * 2
        }

        // Engine blast on the ground: dust sheet, engine light, swept patch
        let sheet = sheetStart != nil
        let glowing = blast != nil && plumePower > 0.01
        let swept = scourAmount > 0.01 && simd_length(scourCenter - cam.position) < 400
        if sheet || glowing || swept {
            let center = lastBlast?.center ?? scourCenter
            let height = lastBlast?.height ?? 0
            var u = [Float](repeating: 0, count: 48)
            let c = (center - cam.position).float3
            u[0] = c.x; u[1] = c.y; u[2] = c.z; u[3] = Float(height)
            u[4] = Float((clock - (sheetStart ?? clock)) * EngineBlast.sheetSpeed)
            u[5] = Float(EngineBlast.ringRadius(height: height))
            u[6] = sheet ? Float(EngineBlast.sheetRadius) : 0
            if glowing {
                let level = engineGlow * Float(plumePower / (1 + (glowHeight / 5) * (glowHeight / 5)))
                u[8] = 1.0 * level; u[9] = 0.62 * level; u[10] = 0.36 * level
                u[11] = Float(1.0 + 0.5 * glowHeight)
            }
            let sc = (scourCenter - cam.position).float3
            u[12] = sc.x; u[13] = sc.y; u[14] = sc.z; u[15] = swept ? Float(scourAmount) : 0
            if sheet { for k in 0..<32 { u[16 + k] = history[k] } }

            // Ground rectangle the pass has to cover
            var minX = Double.infinity, maxX = -Double.infinity, minZ = Double.infinity, maxZ = -Double.infinity
            func cover(_ p: SIMD3<Double>, _ radius: Double) {
                minX = min(minX, p.x - radius); maxX = max(maxX, p.x + radius)
                minZ = min(minZ, p.z - radius); maxZ = max(maxZ, p.z + radius)
            }
            if sheet { cover(center, EngineBlast.sheetRadius) }
            if glowing { cover(center, 6 * (1.0 + 0.5 * glowHeight)) }
            if swept { cover(scourCenter, 14) }

            enc.setRenderPipelineState(blastPipeline)
            enc.setFragmentBytes(&u, length: u.count * 4, index: 5)
            let cw = terrain.config.chunkWidth, cd = terrain.config.chunkDepth
            for chunk in terrain.chunks.values {
                let cx = Double(chunk.key.x) * cw, cz = Double(chunk.key.z) * cd
                if maxX < cx - cw / 2 || minX > cx + cw / 2 || maxZ < cz - cd / 2 || minZ > cz + cd / 2 { continue }
                // Cells of the chunk's grid the rectangle touches (vertices run row by row along z)
                let res = terrain.lodLevels[chunk.lod]
                let cellX = cw / Double(res), cellZ = cd / Double(res)
                func cell(_ value: Double, _ size: Double) -> Int { min(max(Int((value / size).rounded(.down)), 0), res - 1) }
                let col0 = cell(minX - (cx - cw / 2), cellX), col1 = cell(maxX - (cx - cw / 2), cellX)
                let row0 = cell(minZ - (cz - cd / 2), cellZ), row1 = cell(maxZ - (cz - cd / 2), cellZ)
                var draw = DrawUniforms(model: simd_float4x4(translation: (SIMD3<Double>(cx, 0, cz) - cam.position).float3),
                                        color: [0.012, 0.0015, 0, 0], emissive: .zero, flags: [1, 0, 0, 0])
                enc.setVertexBuffer(chunk.positions, offset: 0, index: 0)
                enc.setVertexBuffer(chunk.normals, offset: 0, index: 1)
                enc.setVertexBytes(&draw, length: MemoryLayout<DrawUniforms>.stride, index: 3)
                let window = blastWindow(resolution: res, cellSize: min(cellX, cellZ))
                let indexCount: Int
                if let window, col1 - col0 < window.cells, row1 - row0 < window.cells {
                    // A chunk is far wider than the sheet. The window's indices are those of the chunk's
                    // first cells; the base vertex slides it over the cells the rectangle touches.
                    let first = min(col0, res - window.cells)
                    indexCount = (row1 - row0 + 1) * window.cells * 6
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32,
                                              indexBuffer: window.buffer, indexBufferOffset: 0, instanceCount: 1,
                                              baseVertex: row0 * (res + 1) + first, baseInstance: 0)
                } else {
                    // The rectangle outgrew the window (a swept patch far from the lander): whole rows
                    indexCount = min((row1 - row0 + 1) * res * 6, chunk.indexCount - row0 * res * 6)
                    guard indexCount > 0 else { continue }
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32,
                                              indexBuffer: chunk.indexBuffer, indexBufferOffset: row0 * res * 6 * 4)
                }
                calls += 1
                triangles += indexCount / 3
            }
        }

        // Exhaust plume
        if let nozzle, plumePower > 0.003 {
            let radius = EngineBlast.nozzleRadius
            let reach = 13 * plumePower.squareRoot()
            let inverse = nozzle.orientation.inverse
            let camQ = cam.orientation
            func local(_ axis: SIMD3<Double>) -> SIMD4<Float> { SIMD4(inverse.act(camQ.act(axis)).float3, 0) }
            // Seen from inside (the belly camera looks straight down it) the gas would wash out the view
            var brightness = plumeBrightness
            let eye = inverse.act(cam.position - nozzle.position) / radius
            let aft = -eye.y
            if aft > 0 && aft < reach {
                let off = (eye.x * eye.x + eye.z * eye.z).squareRoot() / (0.69 + 0.27 * aft)
                brightness *= Float(0.2 + 0.8 * smoothstepD(0.6, 2.2, off))
            }
            var u = PlumeUniforms(
                model: simd_float4x4(translation: (nozzle.position - cam.position).float3) * simd_float4x4(nozzle.orientation.floatQuat),
                right: local([1, 0, 0]), up: local([0, 1, 0]), eye: local([0, 0, 1]),
                params: [Float(radius), Float(reach), Float(plumePower), Float(plumeFlow.truncatingRemainder(dividingBy: 2 * .pi * 1000))],
                look: [brightness, 0, 0, 0])
            enc.setRenderPipelineState(plumePipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<PlumeUniforms>.stride, index: 3)
            enc.setFragmentBytes(&u, length: MemoryLayout<PlumeUniforms>.stride, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 32 * 6)
            calls += 1
            triangles += 64
        }

        // Ballistic dust
        if dust.hasLiveGrains {
            let aspect = Float(viewportWidth) / Float(max(viewportHeight, 1))
            let yScale = cam.projection(aspect: aspect).columns.1.y
            let count = min(dust.emitted, dust.capacity)
            var u = GrainUniforms(anchor: SIMD4((dust.anchor - cam.position).float3, Float(dust.clock)),
                                  params: [yScale * Float(viewportHeight) * 0.5, Float(DustField.gravity), 0, 0])
            enc.setRenderPipelineState(grainPipeline)
            enc.setVertexBuffer(copies[current].grains, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<GrainUniforms>.stride, index: 3)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            calls += 1
            triangles += count * 2
        }
        return (calls, triangles)
    }
}
