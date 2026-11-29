// Renders the Renamer app icon: a file-name field being edited, with a sparkle, on a violet tile.
//
// Usage: swift Tools/make-icon.swift <output-dir>
// Writes icon_<size>.png for 16…1024 (macOS, with the rounded tile and shadow) into <output-dir>.
import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// macOS-style continuous-corner tile (superellipse) inside the standard 824pt icon grid.
func tilePath() -> CGPath {
    let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGMutablePath()
    let n: CGFloat = 5
    let a = rect.width / 2, b = rect.height / 2
    for i in 0...720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = rect.midX + a * copysign(pow(abs(c), 2 / n), c)
        let y = rect.midY + b * copysign(pow(abs(s), 2 / n), s)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func fill(_ path: CGPath, in context: CGContext, gradient colors: [CGColor], locations: [CGFloat], from start: CGPoint, to end: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip(using: .winding)
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// A four-point sparkle with pinched waists.
func sparkle(center: CGPoint, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let pinch = radius * 0.16
    let tips = [CGPoint(x: 0, y: radius), CGPoint(x: radius, y: 0), CGPoint(x: 0, y: -radius), CGPoint(x: -radius, y: 0)]
    let waists = [CGPoint(x: pinch, y: pinch), CGPoint(x: pinch, y: -pinch), CGPoint(x: -pinch, y: -pinch), CGPoint(x: -pinch, y: pinch)]
    path.move(to: CGPoint(x: center.x + tips[0].x, y: center.y + tips[0].y))
    for i in 0..<4 {
        let next = tips[(i + 1) % 4]
        path.addQuadCurve(to: CGPoint(x: center.x + next.x, y: center.y + next.y),
                          control: CGPoint(x: center.x + waists[i].x, y: center.y + waists[i].y))
    }
    path.closeSubpath()
    return path
}

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    context.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    context.setShouldAntialias(true)

    let tile = tilePath()

    // Drop shadow under the tile, as on system icons.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    context.addPath(tile)
    context.setFillColor(color(0x4B34D0))
    context.fillPath()
    context.restoreGState()

    // Violet tile, lighter at the top.
    fill(tile, in: context, gradient: [color(0x8E7BFF), color(0x6248EA), color(0x3F27BE)], locations: [0, 0.55, 1],
         from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

    // Soft glow behind the field.
    context.saveGState()
    context.addPath(tile)
    context.clip()
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0xC9BEFF, 0.5), color(0xC9BEFF, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 500), startRadius: 0, endCenter: CGPoint(x: 512, y: 500), endRadius: 420, options: [])
    context.restoreGState()

    // The name field: a white pill, as when a file name is being edited in the Finder.
    let field = rounded(CGRect(x: 196, y: 396, width: 632, height: 208), 58)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x1B0E6B, 0.45))
    context.addPath(field)
    context.setFillColor(color(0xFFFFFF))
    context.fillPath()
    context.restoreGState()
    fill(field, in: context, gradient: [color(0xFFFFFF), color(0xECE8FF)], locations: [0, 1],
         from: CGPoint(x: 512, y: 604), to: CGPoint(x: 512, y: 396))

    // The selected name inside it, and the insertion point after it.
    let selection = rounded(CGRect(x: 238, y: 438, width: 380, height: 124), 30)
    context.addPath(selection)
    context.setFillColor(color(0xC8BCFF))
    context.fillPath()
    for bar in [CGRect(x: 268, y: 478, width: 150, height: 44), CGRect(x: 438, y: 478, width: 150, height: 44)] {
        context.addPath(rounded(bar, 22))
        context.setFillColor(color(0x4A32CF))
        context.fillPath()
    }
    context.addPath(rounded(CGRect(x: 652, y: 432, width: 22, height: 136), 11))
    context.setFillColor(color(0x4A32CF))
    context.fillPath()

    // Sparkles: the name comes from Apple Intelligence.
    for (center, radius) in [(CGPoint(x: 742, y: 706), CGFloat(118)), (CGPoint(x: 612, y: 762), CGFloat(50))] {
        let star = sparkle(center: center, radius: radius)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x1B0E6B, 0.4))
        context.addPath(star)
        context.setFillColor(color(0xFFFFFF))
        context.fillPath()
        context.restoreGState()
        fill(star, in: context, gradient: [color(0xFFFFFF), color(0xFFE9A8)], locations: [0, 1],
             from: CGPoint(x: center.x, y: center.y + radius), to: CGPoint(x: center.x, y: center.y - radius))
    }

    // Subtle inner rim on the tile.
    context.saveGState()
    context.addPath(tile)
    context.setStrokeColor(color(0xFFFFFF, 0.14))
    context.setLineWidth(3)
    context.strokePath()
    context.restoreGState()

    return rep.representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for size in [16, 32, 64, 128, 256, 512, 1024] {
    try render(size: size).write(to: output.appending(path: "icon_\(size).png"))
}
print("Wrote icons to \(output.path)")
