// Tyre tracks: the path each rover wheel pressed into the regolith, kept as a
// ring of short ribbon segments (RoverTrail.ts keeps square stamps; ribbons
// join up through turns and carry a running distance for the tread pattern).
//
// Nothing erodes a track on the Moon, so segments stay until the ring wraps.
// A new segment replaces any older one under it: the rear wheels roll over
// the front wheels' prints, and a later pass crosses an earlier one.

import Foundation
import simd

/// One ribbon piece between two joints of a wheel's path.
public struct TrackSegment: Equatable, Sendable {
    /// Centre of the tread at each joint (world; y is the wheel contact height).
    public var start: SIMD3<Double>
    public var end: SIMD3<Double>
    /// Unit horizontal direction across the track at each joint (x, z), pointing to the wheel's right.
    public var startRight: SIMD2<Double>
    public var endRight: SIMD2<Double>
    /// Metres the wheel had rolled at each joint (drives the tread pattern).
    public var startAlong: Double
    public var endAlong: Double
    public var wheel: Int

    public var middle: SIMD3<Double> { (start + end) * 0.5 }
}

public final class WheelTracks {
    /// Half the tyre width (the LRV's wire-mesh tyres were 23 cm wide).
    public static let halfWidth = 0.125
    /// Distance between joints: short enough to follow the tightest turn smoothly.
    public static let jointSpacing = 0.12
    /// A wheel that moves further than this in one sample was teleported (recovery, new spawn).
    public static let maxStep = 1.2
    /// A new segment replaces older ones whose middle lies this close to its centre line.
    static let overlapRadius = 0.1
    /// ...or this close when the older print runs the same way: in a turn the rear wheel runs a
    /// little inside the front one, and two half-overlapping prints would show doubled chevrons.
    /// Prints that cross keep the narrower radius, so the older one is not cut wider than the new one.
    static let alongsideRadius = 0.2
    private static let cellSize = 0.3

    public let capacity: Int
    public private(set) var segments: [TrackSegment?]
    /// Next slot to write.
    public private(set) var head = 0
    public private(set) var liveCount = 0
    private var changed: Set<Int> = []
    private var cells: [SIMD2<Int32>: [Int32]] = [:]

    private struct Strip {
        var anchor: SIMD3<Double>?
        var anchorRight = SIMD2<Double>(1, 0)
        var anchorAlong = 0.0
        var pending: SIMD3<Double>?
        /// Slots of the last two segments this strip laid: its own neighbours never count as overlap.
        var recent: [Int] = []
    }
    private var strips: [Strip]

    public init(capacity: Int = 32768, wheels: Int = 4) {
        self.capacity = max(capacity, 4)
        segments = [TrackSegment?](repeating: nil, count: self.capacity)
        strips = [Strip](repeating: Strip(), count: wheels)
    }

    /// Slots whose content changed since the last call, for the GPU upload.
    public func drainChanged() -> [Int] {
        defer { changed.removeAll(keepingCapacity: true) }
        return Array(changed)
    }

    public func clear() {
        for i in 0..<capacity where segments[i] != nil {
            segments[i] = nil
            changed.insert(i)
        }
        cells.removeAll()
        liveCount = 0
        head = 0
        for i in strips.indices { strips[i] = Strip() }
    }

    /// Feeds one wheel's ground contact for this frame; nil when the wheel is in the air.
    public func record(wheel: Int, contact: SIMD3<Double>?) {
        guard strips.indices.contains(wheel) else { return }
        guard let p = contact else { finish(wheel); return }
        guard let anchor = strips[wheel].anchor else {
            strips[wheel].anchor = p
            strips[wheel].pending = nil
            return
        }
        let last = strips[wheel].pending ?? anchor
        let step = simd_length(p - last)
        if step > Self.maxStep {
            finish(wheel)
            strips[wheel].anchor = p
            return
        }
        guard step >= Self.jointSpacing else { return }
        guard let pending = strips[wheel].pending else {
            // First joint pair of a strip: the start faces the way the wheel set off
            strips[wheel].anchorRight = Self.right(of: p - anchor) ?? strips[wheel].anchorRight
            strips[wheel].pending = p
            return
        }
        // The wheel doubled back on itself: end this strip and start again from here
        if simd_length(p - anchor) < Self.jointSpacing {
            finish(wheel)
            strips[wheel].anchor = pending
            strips[wheel].pending = p
            strips[wheel].anchorRight = Self.right(of: p - pending) ?? strips[wheel].anchorRight
            return
        }
        // The joint in the middle turns half way between the pieces on either side of it
        let right = Self.right(of: p - anchor) ?? strips[wheel].anchorRight
        lay(wheel, to: pending, right: right)
        strips[wheel].pending = p
    }

    /// Ends a wheel's strip (it left the ground): the piece still waiting for its far joint is laid as it is.
    private func finish(_ wheel: Int) {
        if let anchor = strips[wheel].anchor, let pending = strips[wheel].pending {
            lay(wheel, to: pending, right: Self.right(of: pending - anchor) ?? strips[wheel].anchorRight)
        }
        strips[wheel].anchor = nil
        strips[wheel].pending = nil
        strips[wheel].recent.removeAll()
    }

    private func lay(_ wheel: Int, to end: SIMD3<Double>, right: SIMD2<Double>) {
        guard let start = strips[wheel].anchor else { return }
        let along = strips[wheel].anchorAlong + simd_length(end - start)
        let segment = TrackSegment(start: start, end: end, startRight: strips[wheel].anchorRight, endRight: right,
                                   startAlong: strips[wheel].anchorAlong, endAlong: along, wheel: wheel)
        let slot = store(segment, keeping: strips[wheel].recent)
        strips[wheel].recent.append(slot)
        if strips[wheel].recent.count > 2 { strips[wheel].recent.removeFirst() }
        strips[wheel].anchor = end
        strips[wheel].anchorRight = right
        strips[wheel].anchorAlong = along
    }

    private static func right(of direction: SIMD3<Double>) -> SIMD2<Double>? {
        let length = (direction.x * direction.x + direction.z * direction.z).squareRoot()
        guard length > 1e-6 else { return nil }
        // cross(forward, up) on the ground plane
        return SIMD2(-direction.z / length, direction.x / length)
    }

    /// Unit horizontal direction of a segment (x, z).
    private static func heading(_ s: TrackSegment) -> SIMD2<Double> {
        let d = SIMD2(s.end.x - s.start.x, s.end.z - s.start.z)
        let length = simd_length(d)
        return length > 1e-9 ? d / length : .zero
    }

    /// Horizontal distance from `p` to the piece of line between `a` and `b`.
    private static func distance(from p: SIMD3<Double>, toLineFrom a: SIMD3<Double>, to b: SIMD3<Double>) -> Double {
        let ab = SIMD2(b.x - a.x, b.z - a.z), ap = SIMD2(p.x - a.x, p.z - a.z)
        let lengthSquared = simd_length_squared(ab)
        let t = lengthSquared > 1e-12 ? min(max(simd_dot(ap, ab) / lengthSquared, 0), 1) : 0
        return simd_length(ap - ab * t)
    }

    private static func cell(_ p: SIMD3<Double>) -> SIMD2<Int32> {
        SIMD2(Int32(truncatingIfNeeded: Int((p.x / cellSize).rounded(.down))),
              Int32(truncatingIfNeeded: Int((p.z / cellSize).rounded(.down))))
    }

    private func remove(slot: Int) {
        guard let old = segments[slot] else { return }
        let key = Self.cell(old.middle)
        if var list = cells[key] {
            list.removeAll { $0 == Int32(slot) }
            cells[key] = list.isEmpty ? nil : list
        }
        segments[slot] = nil
        liveCount -= 1
        changed.insert(slot)
    }

    private func store(_ segment: TrackSegment, keeping neighbours: [Int]) -> Int {
        // The newest print wins: clear older segments under this one
        let home = Self.cell(segment.middle)
        let heading = Self.heading(segment)
        // Every cell an older middle within reach of any part of this segment can sit in
        let reach = Self.alongsideRadius
        let low = Self.cell(SIMD3(min(segment.start.x, segment.end.x) - reach, 0, min(segment.start.z, segment.end.z) - reach))
        let high = Self.cell(SIMD3(max(segment.start.x, segment.end.x) + reach, 0, max(segment.start.z, segment.end.z) + reach))
        for cz in low.y...high.y {
            for cx in low.x...high.x {
                let key = SIMD2(cx, cz)
                guard let list = cells[key] else { continue }
                for other in list where !neighbours.contains(Int(other)) {
                    guard let old = segments[Int(other)] else { continue }
                    let alongside = abs(simd_dot(Self.heading(old), heading)) > 0.8
                    let radius = alongside ? Self.alongsideRadius : Self.overlapRadius
                    if Self.distance(from: old.middle, toLineFrom: segment.start, to: segment.end) < radius {
                        remove(slot: Int(other))
                    }
                }
            }
        }
        let slot = head
        remove(slot: slot)
        segments[slot] = segment
        cells[home, default: []].append(Int32(slot))
        liveCount += 1
        changed.insert(slot)
        head = (head + 1) % capacity
        return slot
    }
}
