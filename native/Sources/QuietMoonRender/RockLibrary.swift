// The rock prototype meshes, baked from the web game's RockBuilder by
// scripts/bake-rocks.ts (so both games draw the very same rocks). One shared
// vertex/index buffer; each (mesh tier, shape) is a range in it.

import Foundation
import Metal
import simd
import QuietMoonCore

final class RockLibrary {
    struct Entry {
        let vertexOffset: Int    // bytes into positions/normals
        let indexOffset: Int     // bytes into indices
        let indexCount: Int
    }

    let positions: MTLBuffer
    let normals: MTLBuffer
    let indices: MTLBuffer
    let librarySize: Int
    private var entries: [Int: Entry] = [:]

    func entry(tier: Int, shape: Int) -> Entry? { entries[tier * 1024 + shape] }

    init?(device: MTLDevice, url: URL) {
        guard let data = try? Data(contentsOf: url), data.count > 12 else { return nil }
        var cursor = 0
        func u32() -> Int {
            let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: UInt32.self) }
            cursor += 4
            return Int(UInt32(littleEndian: v))
        }
        guard data.prefix(4) == Data("QMRK".utf8) else { return nil }
        cursor = 4
        guard u32() == 1 else { return nil }
        let count = u32()
        var pos = Data(), nrm = Data(), idx = Data()
        var maxShape = 0
        for _ in 0..<count {
            let detail = u32(), shape = u32(), vertexCount = u32(), indexCount = u32()
            guard let tier = rockTiers.firstIndex(where: { $0.detail == detail }) else { return nil }
            let vb = vertexCount * 12, ib = indexCount * 4
            guard cursor + 2 * vb + ib <= data.count else { return nil }
            entries[tier * 1024 + shape] = Entry(vertexOffset: pos.count, indexOffset: idx.count, indexCount: indexCount)
            pos.append(data[cursor..<(cursor + vb)]); cursor += vb
            nrm.append(data[cursor..<(cursor + vb)]); cursor += vb
            idx.append(data[cursor..<(cursor + ib)]); cursor += ib
            maxShape = max(maxShape, shape)
        }
        librarySize = maxShape + 1
        func buffer(_ d: Data) -> MTLBuffer? {
            d.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        }
        guard let p = buffer(pos), let n = buffer(nrm), let i = buffer(idx) else { return nil }
        positions = p; normals = n; indices = i
    }
}

/// GPU layout of one rock instance (matches RockInstance in the shaders).
struct RockInstanceGPU {
    var model: simd_float4x4
    var color: SIMD4<Float>
}

/// Instances of one prototype within a chunk's instance buffer.
public struct RockGroup: Sendable {
    public let tier: Int
    public let shape: Int
    public let start: Int
    public let count: Int
}
