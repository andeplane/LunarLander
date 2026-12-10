// The rover's instrument panel (port of src/rover/RoverPanel.ts): a printed
// aluminium faceplate with a velocity dial and heading and distance counters
// linked to the simulated traverse. The static dial work is painted once; the
// needle and the counters are painted over it whenever the reading changes,
// and the result is uploaded to the texture of the panel quad in the rover model.
//
// The web draws on a 768 × 440 canvas; this draws the same commands with
// Core Graphics. Canvas "sans-serif" and "monospace" become Helvetica and Menlo.
//
// The readouts (needle, dial ticks and numerals, counter digits) are also drawn
// white on a one-byte mask, which goes into the texture's alpha as a faint
// instrument backlight (RoverPanelBacklight; the rover shader adds it as emission).

import CoreGraphics
import CoreText
import Foundation
import Metal
import QuietMoonCore

/// Canvas-style drawing on a top-left origin, y down.
private struct PanelCanvas {
    let context: CGContext
    /// A backlight mask: one grey byte per pixel, and everything drawn on it is white.
    let mask: Bool

    init?(width: Int, height: Int, mask: Bool = false) {
        let made: CGContext?
        if mask {
            made = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        } else {
            made = CGColorSpace(name: CGColorSpace.sRGB).flatMap {
                CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: $0,
                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            }
        }
        guard let made else { return nil }
        context = made
        self.mask = mask
    }

    /// The bitmap's bytes, rows top to bottom.
    var bytes: [UInt8] {
        guard let data = context.data else { return [] }
        return Array(UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * context.height))
    }

    /// Draws an image over the whole bitmap.
    func cover(with image: CGImage) {
        context.saveGState()
        context.concatenate(context.ctm.inverted())
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.restoreGState()
    }

    /// Flips to canvas coordinates; call once before drawing with the methods below.
    func useCanvasCoordinates() {
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    }

    func color(_ hex: UInt32) -> CGColor {
        if mask { return CGColor(gray: 1, alpha: 1) }
        return CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    func fillRect(_ hex: UInt32, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        context.setFillColor(color(hex))
        context.fill(CGRect(x: x, y: y, width: w, height: h))
    }

    func strokeRect(_ hex: UInt32, _ x: Double, _ y: Double, _ w: Double, _ h: Double, width: Double) {
        context.setStrokeColor(color(hex))
        context.setLineWidth(width)
        context.stroke(CGRect(x: x, y: y, width: w, height: h))
    }

    func fillCircle(_ hex: UInt32, _ x: Double, _ y: Double, _ r: Double) {
        context.setFillColor(color(hex))
        context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    func line(_ hex: UInt32, from a: SIMD2<Double>, to b: SIMD2<Double>, width: Double) {
        context.setStrokeColor(color(hex))
        context.setLineWidth(width)
        context.setLineCap(.butt)
        context.move(to: CGPoint(x: a.x, y: a.y))
        context.addLine(to: CGPoint(x: b.x, y: b.y))
        context.strokePath()
    }

    /// Centred text on the alphabetic baseline (canvas textAlign = "center").
    func text(_ string: String, _ hex: UInt32, font name: String, size: Double, x: Double, y: Double) {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color(hex)]
        guard let attributed = CFAttributedStringCreate(nil, string as CFString, attributes as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: x - width / 2, y: y)
        CTLineDraw(line, context)
    }
}

public enum RoverPanelArt {
    static let sans = "Helvetica", sansBold = "Helvetica-Bold", mono = "Menlo-Bold"

    /// The printed faceplate without needle or counters.
    static func faceplate() -> CGImage? {
        guard let canvas = PanelCanvas(width: RoverPanelLayout.width, height: RoverPanelLayout.height) else { return nil }
        canvas.useCanvasCoordinates()
        let p = canvas
        p.fillRect(0xb4b3a9, 0, 0, 768, 440)
        p.text("LUNAR ROVING VEHICLE", 0x222421, font: sansBold, size: 19, x: 384, y: 29)
        p.strokeRect(0x474741, 19, 42, 730, 372, width: 1)
        for (x, label) in zip(RoverPanelLayout.windowCenters, RoverPanelLayout.windowTitles) {
            p.text(label, 0x222421, font: sansBold, size: 17, x: x, y: 71)
            p.fillRect(0x7f807a, x - 100, 84, 200, 181)
            p.fillRect(0x222524, x - 94, 89, 188, 170)
        }
        let c = RoverPanelLayout.dialCenter
        p.fillCircle(0x0f1212, c.x, c.y, RoverPanelLayout.dialRadius)
        dialMarks(on: p)
        p.text("KM/H", 0xebe7dd, font: sans, size: 11, x: c.x, y: 214)
        p.text("DEGREES", 0xebe7dd, font: sans, size: 14, x: 389, y: 228)
        p.text("METRES", 0xebe7dd, font: sans, size: 14, x: 614, y: 228)
        for (i, label) in RoverPanelLayout.switchLabels.enumerated() {
            let x = 77 + Double(i) * 101
            p.text(label, 0x24251f, font: sansBold, size: 13, x: x, y: 301)
            p.fillRect(0x686b63, x - 23, 312, 46, 68)
            p.fillRect(0x2b2e29, x - 15, 321, 30, 50)
            p.fillRect(i == 6 ? 0xc67954 : 0xe0ded1, x - 7, 325, 14, 28)
        }
        // Corner screws with a slot
        for x in [11.0, 757] {
            for y in [11.0, 428] {
                p.fillCircle(0x52554f, x, y, 6)
                p.line(0xc9c9bc, from: [x - 3, y + 2], to: [x + 3, y - 2], width: 3)
            }
        }
        return canvas.context.makeImage()
    }

    /// The dial's ticks and numerals: printed on the faceplate, and backlit.
    fileprivate static func dialMarks(on p: PanelCanvas) {
        let c = RoverPanelLayout.dialCenter
        for i in 0...20 {
            let d = RoverPanelLayout.tickDirection(i)
            let major = i % 5 == 0
            p.line(0xebe7d8, from: c + d * (major ? 52 : 60), to: c + d * 66, width: major ? 3 : 1.4)
            if major { p.text(String(i), 0xf1ecdf, font: sans, size: 12, x: c.x + 40 * d.x, y: c.y + 40 * d.y + 4) }
        }
    }

    /// The backlit part of the faceplate, white on black.
    static func faceplateMask() -> CGImage? {
        guard let canvas = PanelCanvas(width: RoverPanelLayout.width, height: RoverPanelLayout.height, mask: true) else { return nil }
        canvas.useCanvasCoordinates()
        canvas.context.setFillColor(CGColor(gray: 0, alpha: 1))
        canvas.context.fill(CGRect(x: 0, y: 0, width: RoverPanelLayout.width, height: RoverPanelLayout.height))
        dialMarks(on: canvas)
        return canvas.context.makeImage()
    }

    /// Paints the faceplate (or its mask) with the needle and counters for `reading` into `canvas`.
    fileprivate static func paint(_ reading: RoverPanelReading, face: CGImage, on canvas: PanelCanvas) {
        canvas.cover(with: face)
        canvas.line(0xf4a369, from: RoverPanelLayout.dialCenter, to: reading.needleTip, width: 4)
        canvas.text(reading.headingText, 0xe2dfc9, font: mono, size: 42, x: 389, y: 188)
        canvas.text(reading.distanceText, 0xe2dfc9, font: mono, size: 42, x: 614, y: 188)
    }

    /// The whole panel for a reading (for checks outside the renderer).
    public static func image(_ reading: RoverPanelReading) -> CGImage? {
        guard let face = faceplate(), let canvas = PanelCanvas(width: RoverPanelLayout.width, height: RoverPanelLayout.height) else { return nil }
        canvas.useCanvasCoordinates()
        paint(reading, face: face, on: canvas)
        return canvas.context.makeImage()
    }

    /// What is backlit for a reading, white on black (for checks outside the renderer).
    public static func backlightMask(_ reading: RoverPanelReading) -> CGImage? {
        guard let face = faceplateMask(),
              let canvas = PanelCanvas(width: RoverPanelLayout.width, height: RoverPanelLayout.height, mask: true) else { return nil }
        canvas.useCanvasCoordinates()
        paint(reading, face: face, on: canvas)
        return canvas.context.makeImage()
    }
}

/// The panel's texture, repainted when the reading changes.
final class RoverPanelTexture {
    /// Three textures in turn: a repaint never writes the one a frame still in flight may be
    /// sampling (repaints come at most ten times a second, frames in flight are at most three).
    private let textures: [MTLTexture]
    private var current = 0
    var texture: MTLTexture { textures[current] }
    private let face: CGImage
    private let faceMask: CGImage
    private let canvas: PanelCanvas
    private let maskCanvas: PanelCanvas
    private var shown: RoverPanelReading?
    /// How many times the panel has been repainted (it should follow the reading, not the frame rate).
    private(set) var repaints = 0

    init?(device: MTLDevice) {
        let width = RoverPanelLayout.width, height = RoverPanelLayout.height
        guard let face = RoverPanelArt.faceplate(), let faceMask = RoverPanelArt.faceplateMask(),
              let canvas = PanelCanvas(width: width, height: height),
              let maskCanvas = PanelCanvas(width: width, height: height, mask: true) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: true)
        d.usage = [.shaderRead]
        let textures = (0..<3).compactMap { _ in device.makeTexture(descriptor: d) }
        guard textures.count == 3 else { return nil }
        for (i, t) in textures.enumerated() { t.label = "rover panel \(i)" }
        canvas.useCanvasCoordinates()
        maskCanvas.useCanvasCoordinates()
        self.textures = textures
        self.face = face
        self.faceMask = faceMask
        self.canvas = canvas
        self.maskCanvas = maskCanvas
        show(.zero)
    }

    func show(_ reading: RoverPanelReading) {
        if reading == shown { return }
        shown = reading
        repaints += 1
        current = (current + 1) % textures.count
        RoverPanelArt.paint(reading, face: face, on: canvas)
        RoverPanelArt.paint(reading, face: faceMask, on: maskCanvas)
        upload(canvas, maskCanvas, level: 0)
        // Mip chain on the CPU (ten small levels, at most ten times a second)
        guard texture.mipmapLevelCount > 1, let image = canvas.context.makeImage(), let maskImage = maskCanvas.context.makeImage() else { return }
        for level in 1..<texture.mipmapLevelCount {
            let w = max(1, texture.width >> level), h = max(1, texture.height >> level)
            guard let small = PanelCanvas(width: w, height: h), let smallMask = PanelCanvas(width: w, height: h, mask: true) else { return }
            small.context.interpolationQuality = .high
            smallMask.context.interpolationQuality = .high
            small.cover(with: image)
            smallMask.cover(with: maskImage)
            upload(small, smallMask, level: level)
        }
    }

    /// Colour with the backlight mask in its alpha. Bitmap rows run top to bottom, which is how
    /// the rover shader reads its maps.
    private func upload(_ color: PanelCanvas, _ mask: PanelCanvas, level: Int) {
        guard let pixels = RoverPanelBacklight.encode(pixels: color.bytes, mask: mask.bytes) else { return }
        texture.replace(region: MTLRegionMake2D(0, 0, color.context.width, color.context.height), mipmapLevel: level,
                        withBytes: pixels, bytesPerRow: color.context.bytesPerRow)
    }
}
