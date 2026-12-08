// The Apollo Lunar Module exterior (public/models/apollo-lm.glb, from
// nasa/NASA-3D-Resources), loaded the way src/lander/LanderVisuals.ts does:
// scaled so the foot pads sit at the collider gear height, turned to face
// -Z, glossy studio materials made matte and darker.
//
// A minimal glTF 2.0 binary reader: the model has a flat node tree with no
// transforms, interleaved float attributes and 16-bit indices. Primitives
// are merged per material, so the whole craft is a dozen draws.

import Foundation
import Metal
import MetalKit
import simd
import QuietMoonCore

struct LanderModelPart {
    let mesh: SimpleMesh
    let uvs: MTLBuffer
    let texture: MTLTexture?
    let color: SIMD4<Float>
}

final class LanderModel {
    static let footY: Float = 0.1
    static let height: Float = 5.0
    static let albedoScale: Float = 0.62

    let parts: [LanderModelPart]
    /// Model space -> lander body space.
    let mount: simd_float4x4

    init?(device: MTLDevice, url: URL) {
        guard let data = try? Data(contentsOf: url), data.count > 20,
              data.prefix(4) == Data("glTF".utf8) else { return nil }
        func u32(_ at: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) } }
        let jsonLength = u32(12)
        guard u32(16) == 0x4E4F_534A,
              let json = try? JSONSerialization.jsonObject(with: data.subdata(in: 20..<(20 + jsonLength))) as? [String: Any]
        else { return nil }
        let binStart = 20 + jsonLength
        guard data.count >= binStart + 8, u32(binStart + 4) == 0x004E_4942 else { return nil }
        let bin = data.subdata(in: (binStart + 8)..<(binStart + 8 + u32(binStart)))

        let accessors = json["accessors"] as? [[String: Any]] ?? []
        let views = json["bufferViews"] as? [[String: Any]] ?? []
        let materials = json["materials"] as? [[String: Any]] ?? []
        let meshes = json["meshes"] as? [[String: Any]] ?? []
        let images = json["images"] as? [[String: Any]] ?? []
        let textures = json["textures"] as? [[String: Any]] ?? []

        func floats(_ index: Int, components: Int) -> [Float] {
            let a = accessors[index]
            let view = views[a["bufferView"] as! Int]
            let count = a["count"] as! Int
            let base = (view["byteOffset"] as? Int ?? 0) + (a["byteOffset"] as? Int ?? 0)
            let stride = view["byteStride"] as? Int ?? components * 4
            var out = [Float](repeating: 0, count: count * components)
            bin.withUnsafeBytes { raw in
                for i in 0..<count {
                    for c in 0..<components {
                        out[i * components + c] = raw.loadUnaligned(fromByteOffset: base + i * stride + c * 4, as: Float.self)
                    }
                }
            }
            return out
        }
        func indices(_ index: Int) -> [UInt32] {
            let a = accessors[index]
            let view = views[a["bufferView"] as! Int]
            let count = a["count"] as! Int
            let base = (view["byteOffset"] as? Int ?? 0) + (a["byteOffset"] as? Int ?? 0)
            let type = a["componentType"] as! Int
            return bin.withUnsafeBytes { raw in
                (0..<count).map { i in
                    type == 5125 ? raw.loadUnaligned(fromByteOffset: base + i * 4, as: UInt32.self)
                        : UInt32(raw.loadUnaligned(fromByteOffset: base + i * 2, as: UInt16.self))
                }
            }
        }

        // Textures: prefer the PNG fallback stored next to each WebP image (same name).
        let loader = MTKTextureLoader(device: device)
        var textureCache: [Int: MTLTexture] = [:]
        func texture(_ index: Int) -> MTLTexture? {
            if let t = textureCache[index] { return t }
            let t = textures[index]
            var source = t["source"] as? Int
            if source == nil, let ext = (t["extensions"] as? [String: Any])?["EXT_texture_webp"] as? [String: Any],
               let webp = ext["source"] as? Int {
                let name = images[webp]["name"] as? String
                source = images.firstIndex { ($0["name"] as? String) == name && ($0["mimeType"] as? String) == "image/png" } ?? webp
            }
            guard let source, let viewIndex = images[source]["bufferView"] as? Int else { return nil }
            let view = views[viewIndex]
            let start = view["byteOffset"] as? Int ?? 0
            let bytes = bin.subdata(in: start..<(start + (view["byteLength"] as! Int)))
            let tex = try? loader.newTexture(data: bytes, options: [.SRGB: true, .generateMipmaps: true,
                                                                   .textureStorageMode: MTLStorageMode.private.rawValue])
            if let tex { textureCache[index] = tex }
            return tex
        }

        struct Batch { var p: [Float] = []; var n: [Float] = []; var uv: [Float] = []; var idx: [UInt32] = [] }
        var batches: [Int: Batch] = [:]
        for mesh in meshes {
            for prim in mesh["primitives"] as? [[String: Any]] ?? [] {
                guard (prim["mode"] as? Int ?? 4) == 4, let attrs = prim["attributes"] as? [String: Int],
                      let pi = attrs["POSITION"], let ni = attrs["NORMAL"], let ii = prim["indices"] as? Int else { continue }
                let m = prim["material"] as? Int ?? -1
                var b = batches[m] ?? Batch()
                let base = UInt32(b.p.count / 3)
                let p = floats(pi, components: 3)
                b.p += p
                b.n += floats(ni, components: 3)
                b.uv += attrs["TEXCOORD_0"].map { floats($0, components: 2) } ?? [Float](repeating: 0, count: p.count / 3 * 2)
                b.idx += indices(ii).map { $0 + base }
                batches[m] = b
            }
        }

        var parts: [LanderModelPart] = []
        for (m, b) in batches.sorted(by: { $0.key < $1.key }) where !b.idx.isEmpty {
            let pbr = m >= 0 ? materials[m]["pbrMetallicRoughness"] as? [String: Any] : nil
            let factor = (pbr?["baseColorFactor"] as? [Double]) ?? [1, 1, 1, 1]
            let tex = ((pbr?["baseColorTexture"] as? [String: Any])?["index"] as? Int).flatMap(texture)
            let color = SIMD4<Float>(Float(factor[0]) * Self.albedoScale, Float(factor[1]) * Self.albedoScale,
                                     Float(factor[2]) * Self.albedoScale, 1)
            let mesh = SimpleMesh(device: device, packedPositions: b.p, packedNormals: b.n, indices: b.idx)
            guard let uvs = device.makeBuffer(bytes: b.uv, length: max(4, b.uv.count * 4), options: .storageModeShared) else { continue }
            parts.append(LanderModelPart(mesh: mesh, uvs: uvs, texture: tex, color: color))
        }
        guard !parts.isEmpty else { return nil }
        self.parts = parts

        let scale = Float((LanderConfig.gearHeight + LanderConfig.bodyHalfExtents.y + 0.3)) / Self.height
        mount = simd_float4x4(translation: [0, Float(-LanderConfig.gearHeight) - Self.footY * scale, 0])
            * simd_float4x4(rotationY: .pi)
            * simd_float4x4(scale: [scale, scale, scale])
    }
}
