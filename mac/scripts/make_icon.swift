#!/usr/bin/env swift
// Generates the FitMesh app icon iconset (pulse line through three linked mesh nodes on a blue
// tile). Geometry is defined on the same 108-unit grid as the Android adaptive icon
// (android/app/src/main/res/drawable/ic_launcher_foreground.xml); the visible 18..90 window is
// mapped onto a macOS-style rounded tile.
// Usage: swift mac/scripts/make_icon.swift OUT_DIR   → writes OUT_DIR/FitMesh.iconset/*.png
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let iconset = URL(fileURLWithPath: outDir).appendingPathComponent("FitMesh.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px)

    // macOS icon grid: ~10% margin, continuous-ish rounded tile.
    let inset = s * 0.098
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = tile.width * 0.2237

    // Soft drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                  color: NSColor(white: 0, alpha: 0.28).cgColor)
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(NSColor(srgbRed: 0.11, green: 0.36, blue: 0.67, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient fill: palette blue 450 (#2A78D6) → 550 (#1C5CAB), top-left to bottom-right.
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    let colors = [NSColor(srgbRed: 0x2A / 255, green: 0x78 / 255, blue: 0xD6 / 255, alpha: 1).cgColor,
                  NSColor(srgbRed: 0x1C / 255, green: 0x5C / 255, blue: 0xAB / 255, alpha: 1).cgColor]
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])

    // Map the Android grid's visible window (18..90, y down) onto the tile (y up).
    let k = tile.width / 72
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: tile.minX + (x - 18) * k, y: tile.maxY - (y - 18) * k) }

    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    // Mesh links.
    ctx.setStrokeColor(NSColor(white: 1, alpha: 0.5).cgColor)
    ctx.setLineWidth(3 * k)
    ctx.move(to: p(30, 62)); ctx.addLine(to: p(54, 32)); ctx.addLine(to: p(78, 62))
    ctx.strokePath()
    // Pulse.
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(5.5 * k)
    let pulse: [(CGFloat, CGFloat)] = [(30, 62), (41, 62), (46, 51), (53, 74), (60, 44), (65, 62), (78, 62)]
    ctx.move(to: p(pulse[0].0, pulse[0].1))
    for pt in pulse.dropFirst() { ctx.addLine(to: p(pt.0, pt.1)) }
    ctx.strokePath()
    // Nodes.
    ctx.setFillColor(NSColor.white.cgColor)
    for (x, y) in [(30.0, 62.0), (78.0, 62.0), (54.0, 32.0)] as [(CGFloat, CGFloat)] {
        let c = p(x, y), r = 5.5 * k
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print(iconset.path)
