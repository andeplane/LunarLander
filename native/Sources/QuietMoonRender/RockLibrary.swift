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
    /// Icosphere details available, coarsest first (ROCK_DETAIL_LADDER up to the baked maximum).
    let ladder: [Int]
    private var entries: [Int: Entry] = [:]

    /// The chunk mesh of a size tier (rockTiers).
    func entry(tier: Int, shape: Int) -> Entry? { entries[rockTiers[tier].detail * 1024 + shape] }
    func entry(detail: Int, shape: Int) -> Entry? { entries[detail * 1024 + shape] }

    init?(device: MTLDevice, url: URL) {
        guard let file = try? Data(contentsOf: url), file.count > 12,
              file.prefix(4) == Data("QMRK".utf8) else { return nil }
        func header(_ at: Int) -> Int {
            Int(UInt32(littleEndian: file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }))
        }
        guard header(4) == 2 else { return nil }
        let count = header(8)
        // Apple's "zlib" algorithm is raw DEFLATE (RFC 1951), which is what the bake script writes.
        guard let data = try? (file.subdata(in: 12..<file.count) as NSData).decompressed(using: .zlib) as Data else { return nil }
        var cursor = 0
        func u32() -> Int {
            let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: UInt32.self) }
            cursor += 4
            return Int(UInt32(littleEndian: v))
        }
        var pos: [Float] = [], nrm: [Float] = [], idx: [UInt32] = []
        var maxShape = 0
        var details = Set<Int>()
        for _ in 0..<count {
            let detail = u32(), shape = u32(), vertexCount = u32(), indexCount = u32()
            let size = vertexCount * 6 + vertexCount * 3 + indexCount * 2
            guard cursor + size <= data.count else { return nil }
            entries[detail * 1024 + shape] = Entry(vertexOffset: pos.count * 4, indexOffset: idx.count * 4, indexCount: indexCount)
            data.withUnsafeBytes { raw in
                for i in 0..<(vertexCount * 3) {
                    let bits = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: cursor + i * 2, as: UInt16.self))
                    pos.append(halfToFloat(bits))
                }
                let n0 = cursor + vertexCount * 6
                for i in 0..<(vertexCount * 3) {
                    nrm.append(Float(raw.load(fromByteOffset: n0 + i, as: Int8.self)) / 127)
                }
                let i0 = n0 + vertexCount * 3
                for i in 0..<indexCount {
                    idx.append(UInt32(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: i0 + i * 2, as: UInt16.self))))
                }
            }
            cursor += size
            cursor += (4 - cursor % 4) % 4
            maxShape = max(maxShape, shape)
            details.insert(detail)
        }
        librarySize = maxShape + 1
        ladder = details.sorted()
        guard rockTiers.allSatisfy({ details.contains($0.detail) }),
              let p = pos.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let n = nrm.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let i = idx.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
        else { return nil }
        positions = p; normals = n; indices = i
    }
}

/// IEEE 754 half to float (Float16 is unavailable on Intel Macs).
@inline(__always) func halfToFloat(_ h: UInt16) -> Float {
    let sign: Float = (h & 0x8000) != 0 ? -1 : 1
    let exponent = Int((h >> 10) & 0x1f), mantissa = Float(h & 0x3ff)
    if exponent == 0 { return sign * mantissa * 0x1p-24 }
    if exponent == 31 { return mantissa == 0 ? sign * .infinity : .nan }
    return sign * (1 + mantissa / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
}

/// GPU layout of one rock instance (matches RockInstance in the shaders).
struct RockInstanceGPU {
    var model: simd_float4x4
    /// rgb tint; w = how deep the rock sits in the soil, in prototype y units.
    var color: SIMD4<Float>
}

/// Instances of one prototype within a chunk's instance buffer.
public struct RockGroup: Sendable {
    public let tier: Int
    public let shape: Int
    public let start: Int
    public let count: Int
}
