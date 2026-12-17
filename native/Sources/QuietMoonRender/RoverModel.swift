// The Apollo Lunar Roving Vehicle, baked from the web game's procedural model
// (src/rover/RoverModel.ts) by native/scripts/bake-rover.cjs into rover.json.
//
// Groups: the chassis (body), the seated astronaut (crew, hidden in the cab
// view), one wheel's rim and tyre (spin), one fender (moves with the steering
// pivot) and a unit suspension arm, posed per frame like RoverModel.sync.

import Foundation
import Metal
import MetalKit
import simd
import QuietMoonCore

/// Pose of the rover for one frame (from RoverBody).
public struct RoverPose {
    public var position: SIMD3<Double>
    public var orientation: simd_quatd
    public var lengths: [Double]
    public var angles: [Double]
    public var spins: [Double]
    /// False in the cab view: the driver's own suit is not drawn (it still casts a shadow).
    public var drawCrew = true
    /// False for a rover nobody is in: no crew drawn and none in its shadow.
    public var crewAboard = true
    /// What the instrument panel shows (velocity needle, heading and distance counters).
    public var panel = RoverPanelReading.zero
    public init(position: SIMD3<Double>, orientation: simd_quatd, lengths: [Double], angles: [Double], spins: [Double],
                drawCrew: Bool = true, panel: RoverPanelReading = .zero, crewAboard: Bool = true) {
        self.position = position
        self.orientation = orientation
        self.lengths = lengths
        self.angles = angles
        self.spins = spins
        self.drawCrew = drawCrew
        self.panel = panel
        self.crewAboard = crewAboard
    }
}

struct RoverMaterialUniforms {
    var pbr: SIMD4<Float>      // metalness, roughness, alphaTest, has alpha map
    var repeats: SIMD4<Float>  // map repeat xy, alpha map repeat zw
    var glow: SIMD4<Float> = .zero  // x = backlight radiance where the map's alpha is below 1 (the instrument panel)
}

struct RoverPart {
    let mesh: SimpleMesh
    let uvs: MTLBuffer
    let color: SIMD4<Float>
    let map: MTLTexture?
    let alphaMap: MTLTexture?
    let material: RoverMaterialUniforms
}

final class RoverModel {
    let body: [RoverPart]
    let crew: [RoverPart]
    let spin: [RoverPart]
    let fender: [RoverPart]
    let arm: [RoverPart]
    /// Live texture of the instrument panel quad (RoverPanel.swift); nil if the bake has no panel.
    let panel: RoverPanelTexture?
    /// Index of the panel quad in `body`; its map follows the panel's current texture.
    private let panelPart: Int?

    private struct File: Decodable {
        struct Mesh: Decodable { let material: Int; let matrix: [Float]; let positions, normals, uvs, indices: String }
        struct Material: Decodable {
            let color: [Float]; let metalness, roughness: Float; let map, alphaMap: Int; let alphaTest: Float
        }
        struct Texture: Decodable { let data: String; let mime: String; let `repeat`: [Float] }
        let body, crew, spin, fender, arm: [Mesh]
        let materials: [Material]
        let textures: [Texture]
    }

    init?(device: MTLDevice, url: URL) {
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        let loader = MTKTextureLoader(device: device)
        var cache: [String: MTLTexture] = [:]
        func texture(_ index: Int, srgb: Bool) -> MTLTexture? {
            guard index >= 0, index < file.textures.count else { return nil }
            let key = "\(index)/\(srgb)"
            if let t = cache[key] { return t }
            guard let bytes = Data(base64Encoded: file.textures[index].data) else { return nil }
            let t = try? loader.newTexture(data: bytes, options: [.SRGB: srgb, .generateMipmaps: true,
                                                                  .textureStorageMode: MTLStorageMode.private.rawValue])
            if let t { cache[key] = t } else { print("rover: could not decode texture \(index) (\(file.textures[index].mime))") }
            return t
        }
        func floats(_ s: String) -> [Float] {
            guard let d = Data(base64Encoded: s) else { return [] }
            return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        func parts(_ meshes: [File.Mesh]) -> [RoverPart] {
            meshes.compactMap { m in
                let matrix = simd_float4x4(columns: (SIMD4(m.matrix[0], m.matrix[1], m.matrix[2], m.matrix[3]),
                                                     SIMD4(m.matrix[4], m.matrix[5], m.matrix[6], m.matrix[7]),
                                                     SIMD4(m.matrix[8], m.matrix[9], m.matrix[10], m.matrix[11]),
                                                     SIMD4(m.matrix[12], m.matrix[13], m.matrix[14], m.matrix[15])))
                func xyz(_ c: SIMD4<Float>) -> SIMD3<Float> { SIMD3(c.x, c.y, c.z) }
                let normalMatrix = simd_float3x3(columns: (xyz(matrix.columns.0), xyz(matrix.columns.1), xyz(matrix.columns.2))).inverse.transpose
                var p = floats(m.positions), n = floats(m.normals)
                let count = p.count / 3
                guard count > 0, n.count == p.count else { return nil }
                for i in 0..<count {
                    let v = matrix * SIMD4(p[i * 3], p[i * 3 + 1], p[i * 3 + 2], 1)
                    p[i * 3] = v.x; p[i * 3 + 1] = v.y; p[i * 3 + 2] = v.z
                    let w = simd_normalize(normalMatrix * SIMD3(n[i * 3], n[i * 3 + 1], n[i * 3 + 2]))
                    n[i * 3] = w.x; n[i * 3 + 1] = w.y; n[i * 3 + 2] = w.z
                }
                var uv = floats(m.uvs)
                if uv.count != count * 2 { uv = [Float](repeating: 0, count: count * 2) }
                let indices: [UInt32] = Data(base64Encoded: m.indices).map { d in d.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) } } ?? []
                guard !indices.isEmpty, let uvs = device.makeBuffer(bytes: uv, length: uv.count * 4, options: .storageModeShared) else { return nil }
                let mat = file.materials[m.material]
                let map = texture(mat.map, srgb: true)
                let alpha = texture(mat.alphaMap, srgb: false)
                let mapRepeat = mat.map >= 0 ? file.textures[mat.map].`repeat` : [1, 1]
                let alphaRepeat = mat.alphaMap >= 0 ? file.textures[mat.alphaMap].`repeat` : [1, 1]
                return RoverPart(
                    mesh: SimpleMesh(device: device, packedPositions: p, packedNormals: n, indices: indices),
                    uvs: uvs,
                    color: SIMD4(mat.color[0], mat.color[1], mat.color[2], 1),
                    map: map, alphaMap: alpha,
                    material: RoverMaterialUniforms(
                        pbr: [mat.metalness, mat.roughness, mat.alphaTest, alpha == nil ? 0 : 1],
                        repeats: [mapRepeat[0], mapRepeat[1], alphaRepeat[0], alphaRepeat[1]]))
            }
        }
        var bodyParts = parts(file.body)
        // The panel is the body's one quad carrying the 768 x 440 canvas of RoverPanel.ts: swap the
        // baked (static) image for a texture that follows the drive.
        let live = RoverPanelTexture(device: device)
        if let live, let index = bodyParts.firstIndex(where: {
            $0.mesh.indexCount == 6 && $0.map?.width == RoverPanelLayout.width && $0.map?.height == RoverPanelLayout.height
        }) {
            let baked = bodyParts[index]
            var material = baked.material
            material.glow.x = RoverPanelBacklight.radiance(sunIntensity: Lighting().sunIntensity)
            bodyParts[index] = RoverPart(mesh: baked.mesh, uvs: baked.uvs, color: baked.color, map: live.texture,
                                         alphaMap: baked.alphaMap, material: material)
            panel = live
            panelPart = index
        } else {
            panel = nil
            panelPart = nil
        }
        body = bodyParts
        crew = parts(file.crew)
        spin = parts(file.spin)
        fender = parts(file.fender)
        arm = parts(file.arm)
        guard !body.isEmpty else { return nil }
    }

    /// Every part with its rover-local transform for this pose (RoverModel.sync).
    func instances(_ pose: RoverPose, includeCrew: Bool) -> [(RoverPart, simd_float4x4)] {
        // Repaints only when the reading has changed
        panel?.show(pose.panel)
        var out: [(RoverPart, simd_float4x4)] = body.map { ($0, matrix_identity_float4x4) }
        // The panel paints into a new texture each time (RoverPanelTexture): draw the latest one
        if let panel, let i = panelPart {
            let p = body[i]
            out[i].0 = RoverPart(mesh: p.mesh, uvs: p.uvs, color: p.color, map: panel.texture, alphaMap: p.alphaMap, material: p.material)
        }
        if includeCrew { out += crew.map { ($0, matrix_identity_float4x4) } }
        for i in 0..<4 {
            let w = RoverConfig.wheels[i].float3
            let length = Float(pose.lengths[i])
            let pivot = simd_float4x4(translation: [w.x, -length, w.z]) * simd_float4x4(rotationY: Float(pose.angles[i]))
            let spinning = pivot * simd_float4x4(rotationX: Float(pose.spins[i]))
            out += spin.map { ($0, spinning) }
            out += fender.map { ($0, pivot) }
            for j in 0..<4 {
                let h: Float = j < 2 ? -0.075 : 0.055
                let start = SIMD3<Float>(w.x < 0 ? -0.49 : 0.49, h, w.z + (j % 2 == 0 ? -0.23 : 0.23))
                let direction = SIMD3<Float>(w.x * 0.91, -length + h, w.z) - start
                let len = simd_length(direction)
                let rotation = simd_float4x4(simd_quatf(from: [0, 1, 0], to: direction / len))
                let model = simd_float4x4(translation: start + direction * 0.5) * rotation * simd_float4x4(scale: [1, len, 1])
                out += arm.map { ($0, model) }
            }
        }
        return out
    }
}
