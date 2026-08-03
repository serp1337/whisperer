#!/usr/bin/env swift
// Generates Resources/AppIcon.icns: a mic glyph on a squircle gradient.
// Run once (or after tweaking the design): swift tools/make-icon.swift

import AppKit
import Foundation

// SF Symbol lookup needs an initialised app object even in a script.
_ = NSApplication.shared

let sizes = [16, 32, 64, 128, 256, 512, 1024]
let iconset = URL(fileURLWithPath: "build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

/// Draws into an offscreen bitmap. `NSImage.lockFocus` needs a window server surface
/// and fails in a plain command-line process, so go straight to a bitmap rep.
func makeBitmap(side: Int, _ draw: (CGContext) -> Void) -> NSBitmapImageRep? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: side, pixelsHigh: side,
        bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }

    guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.setShouldAntialias(true)
    draw(context.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

func render(size: Int) -> Data? {
    let side = CGFloat(size)
    let bitmap = makeBitmap(side: size) { context in
        // macOS icon art sits inside ~80% of the canvas.
        let inset = side * 0.10
        let rect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
        let radius = rect.width * 0.225
        let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

        context.saveGState()
        squircle.addClip()
        NSGradient(colors: [
            NSColor(calibratedRed: 0.45, green: 0.34, blue: 0.95, alpha: 1),
            NSColor(calibratedRed: 0.24, green: 0.56, blue: 0.98, alpha: 1),
        ])?.draw(in: rect, angle: -90)
        context.restoreGState()

        let config = NSImage.SymbolConfiguration(pointSize: rect.width * 0.5, weight: .semibold)
        guard let symbol = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }

        // Tint in a scratch bitmap: `.sourceAtop` over the gradient would flood the whole
        // squircle, since every pixel under the glyph is already opaque.
        let glyphSide = Int(max(symbol.size.width, symbol.size.height).rounded(.up))
        guard let glyph = makeBitmap(side: glyphSide, { glyphContext in
            let bounds = NSRect(x: 0, y: 0, width: CGFloat(glyphSide), height: CGFloat(glyphSide))
            symbol.draw(in: bounds)
            glyphContext.setBlendMode(.sourceAtop)
            NSColor.white.setFill()
            bounds.fill()
        }) else { return }

        let side = CGFloat(glyphSide)
        NSImage(cgImage: glyph.cgImage!, size: NSSize(width: side, height: side))
            .draw(in: NSRect(
                x: rect.midX - side / 2,
                y: rect.midY - side / 2,
                width: side,
                height: side
            ))
    }
    return bitmap?.representation(using: .png, properties: [:])
}

for size in sizes {
    guard let data = render(size: size) else {
        print("не удалось нарисовать \(size)px")
        continue
    }
    try data.write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    if size >= 32 {
        // The @2x slot of the half-size icon uses the same pixels.
        let half = size / 2
        try data.write(to: iconset.appendingPathComponent("icon_\(half)x\(half)@2x.png"))
    }
}

let convert = Process()
convert.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
convert.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try convert.run()
convert.waitUntilExit()

print(convert.terminationStatus == 0 ? "Готово: Resources/AppIcon.icns" : "iconutil упал")
