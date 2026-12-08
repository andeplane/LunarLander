// Loads the procedural detail maps of the web game (regolith, stone), baked
// by scripts/bake-detail.ts: "QMDT", version, size, raw-deflated RGBA8.

import Foundation
import Metal

func loadDetailMap(device: MTLDevice, queue: MTLCommandQueue, url: URL) -> MTLTexture? {
    guard let data = try? Data(contentsOf: url), data.count > 12, data.prefix(4) == Data("QMDT".utf8) else { return nil }
    let size = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
    // Apple's "zlib" algorithm is raw DEFLATE (RFC 1951), which is what the bake script writes.
    guard let texels = try? (data.subdata(in: 12..<data.count) as NSData).decompressed(using: .zlib) as Data,
          texels.count == size * size * 4 else { return nil }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: true)
    d.usage = [.shaderRead]
    guard let texture = device.makeTexture(descriptor: d) else { return nil }
    texels.withUnsafeBytes {
        texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: size * 4)
    }
    if let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
    }
    return texture
}
