// Composes the marketing images: the beard.fm hero and the Mac App Store screenshots.
//
// Usage: swift Tools/make-art.swift <out-dir>
// Reads the window pictures in AppStore/windows/ (2x snapshots written by a debug build's
// `--snapshot`, see Renamer/DebugSupport.swift) and writes into <out-dir>:
//   hero.jpg                      1600 × 1000, for the landing page
//   mac-01-rename.png … mac-04-…  2880 × 1800, for the App Store
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func background(_ rect: NSRect) {
    NSGradient(colors: [color(0x8E7BFF), color(0x6248EA), color(0x3F27BE)], atLocations: [0, 0.6, 1], colorSpace: .sRGB)!.draw(in: rect, angle: -90)
}

func render(size: NSSize, _ draw: (NSRect) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// A window snapshot with the selected pane's toolbar segment drawn back in. The snapshot is
/// AppKit's own 2x rendering of the views, which leaves out the glass the window server lays
/// over the selected segment, so that one label comes out blank.
func window(_ name: String, selected: Int) -> NSImage {
    let source = NSImage(contentsOfFile: "AppStore/windows/\(name).png")!
    let pixels = NSSize(width: source.representations[0].pixelsWide, height: source.representations[0].pixelsHigh)
    let rep = render(size: pixels) { rect in
        source.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        // Toolbar geometry in 2x pixels from the top-left: four 226-wide segments from x = 192, 72 tall from y = 16.
        let segment = NSRect(x: 192 + 226 * CGFloat(selected) + 8, y: rect.height - 16 - 72 + 8, width: 226 - 16, height: 72 - 16)
        color(0xE3E3E6).setFill()
        NSBezierPath(roundedRect: segment, xRadius: segment.height / 2, yRadius: segment.height / 2).fill()
        let label = ["Rename Folder", "Watch Folders", "Naming", "Settings"][selected] as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26, weight: .medium), .foregroundColor: color(0x000000, 0.85)]
        let size = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: segment.midX - size.width / 2, y: segment.midY - size.height / 2 + 1), withAttributes: attrs)
    }
    let image = NSImage(size: pixels)
    image.addRepresentation(rep)
    return image
}

func drawWindow(_ image: NSImage, in frame: NSRect) {
    let radius = frame.width * 0.042
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -frame.height * 0.02)
    shadow.shadowBlurRadius = frame.height * 0.04
    shadow.shadowColor = color(0x14083F, 0.55)
    shadow.set()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    NSGraphicsContext.current?.saveGraphicsState()
    NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).addClip()
    // The snapshot's own background is transparent where the window material would be.
    color(0xFFFFFF).setFill()
    frame.fill()
    image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    NSGraphicsContext.current?.restoreGraphicsState()
}

func headline(_ title: String, _ subtitle: String, at origin: NSPoint, width: CGFloat, titleSize: CGFloat) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineHeightMultiple = 0.95
    let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: titleSize, weight: .bold), .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
    let subAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: titleSize * 0.42, weight: .medium), .foregroundColor: color(0xFFFFFF, 0.88)]
    let lines = CGFloat(title.components(separatedBy: "\n").count)
    let titleRect = NSRect(x: origin.x, y: origin.y - titleSize * 1.2 * lines, width: width, height: titleSize * 1.2 * lines)
    (title as NSString).draw(in: titleRect, withAttributes: titleAttrs)
    let subHeight = titleSize * 0.42 * 1.3 * 3
    (subtitle as NSString).draw(in: NSRect(x: origin.x, y: titleRect.minY - titleSize * 0.25 - subHeight, width: width, height: subHeight), withAttributes: subAttrs)
}

func shot(_ picture: NSImage, title: String, subtitle: String) -> NSBitmapImageRep {
    render(size: NSSize(width: 2880, height: 1800)) { rect in
        background(rect)
        headline(title, subtitle, at: NSPoint(x: 180, y: 1300), width: 1080, titleSize: 122)
        let icon = NSImage(contentsOfFile: "Renamer/Assets.xcassets/AppIcon.appiconset/icon_1024.png")!
        icon.draw(in: NSRect(x: 150, y: 150, width: 520, height: 520))
        let fit = 1520 / picture.size.height
        let scaled = NSSize(width: picture.size.width * fit, height: picture.size.height * fit)
        drawWindow(picture, in: NSRect(x: rect.maxX - scaled.width - 200, y: (rect.height - scaled.height) / 2, width: scaled.width, height: scaled.height))
    }
}

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "AppStore/screenshots")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let rename = window("rename", selected: 0), watch = window("watch", selected: 1), naming = window("naming", selected: 2), number = window("number", selected: 0)

let shots: [(String, NSImage, String, String)] = [
    ("mac-01-rename", rename, "Names that say\nwhat's inside.", "Renamer reads each file with Apple Intelligence and names it for you. Nothing leaves your Mac."),
    ("mac-02-watch", watch, "Watch a folder.\nForget about it.", "New downloads, screenshots and recordings are renamed as they arrive."),
    ("mac-03-naming", naming, "Named the way\nyou like.", "Choose the style and length, add the date, and give your own instructions."),
    ("mac-04-number", number, "Numbered,\nin order.", "Sort by name, date created or date taken. Skipped files leave no gaps."),
]
for (name, picture, title, subtitle) in shots {
    // The App Store rejects screenshots with an alpha channel.
    let rep = shot(picture, title: title, subtitle: subtitle)
    let opaque = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2880, pixelsHigh: 1800, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: opaque)
    rep.draw(in: NSRect(x: 0, y: 0, width: 2880, height: 1800))
    NSGraphicsContext.restoreGraphicsState()
    try opaque.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
}

let hero = render(size: NSSize(width: 1600, height: 1000)) { rect in
    background(rect)
    let fit = 860 / rename.size.height
    let scaled = NSSize(width: rename.size.width * fit, height: rename.size.height * fit)
    drawWindow(rename, in: NSRect(x: rect.maxX - scaled.width - 110, y: (rect.height - scaled.height) / 2, width: scaled.width, height: scaled.height))
    headline("Names that say\nwhat's inside.", "Renamed on your Mac by Apple Intelligence.", at: NSPoint(x: 100, y: 720), width: 700, titleSize: 72)
    let icon = NSImage(contentsOfFile: "Renamer/Assets.xcassets/AppIcon.appiconset/icon_512.png")!
    icon.draw(in: NSRect(x: 84, y: 110, width: 280, height: 280))
}
try hero.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!.write(to: out.appendingPathComponent("hero.jpg"))
print("Wrote hero and \(shots.count) screenshots to \(out.path)")
