#!/usr/bin/env swift
// Play Store graphics from the FitMesh icon geometry (same 108-grid as the Android adaptive icon).
// Usage: swift mac/scripts/store_assets.swift OUT_DIR → icon-512.png, feature-1024x500.jpg
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
func rgb(_ h: UInt32) -> CGColor { NSColor(srgbRed: CGFloat((h >> 16) & 0xff)/255, green: CGFloat((h >> 8) & 0xff)/255, blue: CGFloat(h & 0xff)/255, alpha: 1).cgColor }

func draw(w: Int, h: Int, alpha: Bool, _ body: (CGContext) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    body(NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    // No-alpha assets (feature graphic) are saved as JPEG.
    return alpha ? rep.representation(using: .png, properties: [:])! : rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])!
}

func gradient(_ ctx: CGContext, _ r: CGRect) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0x2A78D6), rgb(0x1C5CAB)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
}

/// The mark: visible 18..90 window of the 108-grid mapped into `box` (y up).
func mark(_ ctx: CGContext, _ box: CGRect) {
    let k = box.width / 72
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: box.minX + (x - 18) * k, y: box.maxY - (y - 18) * k) }
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(NSColor(white: 1, alpha: 0.5).cgColor); ctx.setLineWidth(3 * k)
    ctx.move(to: p(30, 62)); ctx.addLine(to: p(54, 32)); ctx.addLine(to: p(78, 62)); ctx.strokePath()
    ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(5.5 * k)
    let pts: [(CGFloat, CGFloat)] = [(30, 62), (41, 62), (46, 51), (53, 74), (60, 44), (65, 62), (78, 62)]
    ctx.move(to: p(pts[0].0, pts[0].1)); for q in pts.dropFirst() { ctx.addLine(to: p(q.0, q.1)) }; ctx.strokePath()
    ctx.setFillColor(NSColor.white.cgColor)
    for (x, y) in [(30.0, 62.0), (78.0, 62.0), (54.0, 32.0)] as [(CGFloat, CGFloat)] {
        let c = p(x, y), r = 5.5 * k; ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }
}

// Icon: full-bleed square (Play applies its own mask).
let icon = draw(w: 512, h: 512, alpha: true) { ctx in
    let r = CGRect(x: 0, y: 0, width: 512, height: 512); gradient(ctx, r); mark(ctx, r.insetBy(dx: 40, dy: 40))
}
try! icon.write(to: out.appendingPathComponent("icon-512.png"))

// Feature graphic: 1024x500, no alpha.
let feature = draw(w: 1024, h: 500, alpha: false) { ctx in
    let r = CGRect(x: 0, y: 0, width: 1024, height: 500); gradient(ctx, r)
    mark(ctx, CGRect(x: 70, y: 90, width: 320, height: 320))
    let title = NSAttributedString(string: "FitMesh", attributes: [.font: NSFont.systemFont(ofSize: 96, weight: .bold), .foregroundColor: NSColor.white])
    let sub = NSAttributedString(string: "Family steps & sleep, shared simply", attributes: [.font: NSFont.systemFont(ofSize: 32, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.9)])
    title.draw(at: NSPoint(x: 430, y: 255)); sub.draw(at: NSPoint(x: 434, y: 195))
}
try! feature.write(to: out.appendingPathComponent("feature-1024x500.jpg"))
print("ok")
