import AppKit

// Draws the WattMeter icon: a rounded dark tile with a green battery and bolt.
func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.098
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGradient(colors: [NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.20, alpha: 1), NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.08, alpha: 1)])!.draw(in: tilePath, angle: -90)

    // Battery body
    let bw = tile.width * 0.60, bh = tile.height * 0.32
    let bx = tile.midX - bw / 2 - tile.width * 0.02, by = tile.midY - bh / 2
    let body = NSRect(x: bx, y: by, width: bw, height: bh)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: bh * 0.24, yRadius: bh * 0.24)
    bodyPath.lineWidth = s * 0.022
    NSColor(white: 1, alpha: 0.92).setStroke()
    bodyPath.stroke()
    let nub = NSRect(x: body.maxX + s * 0.016, y: body.midY - bh * 0.17, width: s * 0.03, height: bh * 0.34)
    NSColor(white: 1, alpha: 0.92).setFill()
    NSBezierPath(roundedRect: nub, xRadius: s * 0.012, yRadius: s * 0.012).fill()

    // Charge fill
    let pad = s * 0.03
    let fill = NSRect(x: body.minX + pad, y: body.minY + pad, width: (body.width - pad * 2) * 0.72, height: body.height - pad * 2)
    let fillPath = NSBezierPath(roundedRect: fill, xRadius: bh * 0.13, yRadius: bh * 0.13)
    NSGradient(colors: [NSColor(calibratedRed: 0.30, green: 0.90, blue: 0.48, alpha: 1), NSColor(calibratedRed: 0.13, green: 0.72, blue: 0.34, alpha: 1)])!.draw(in: fillPath, angle: -90)

    // Bolt
    let cx = body.midX, cy = body.midY, u = bh * 0.62
    let bolt = NSBezierPath()
    bolt.move(to: NSPoint(x: cx + u * 0.16, y: cy + u))
    bolt.line(to: NSPoint(x: cx - u * 0.52, y: cy - u * 0.08))
    bolt.line(to: NSPoint(x: cx + u * 0.02, y: cy - u * 0.08))
    bolt.line(to: NSPoint(x: cx - u * 0.16, y: cy - u))
    bolt.line(to: NSPoint(x: cx + u * 0.52, y: cy + u * 0.08))
    bolt.line(to: NSPoint(x: cx - u * 0.02, y: cy + u * 0.08))
    bolt.close()
    NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.08, alpha: 0.9).setStroke()
    bolt.lineWidth = s * 0.02
    bolt.stroke()
    NSColor.white.setFill()
    bolt.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    try! render(px).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
