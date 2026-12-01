// Draws the app icon and writes an .iconset folder. Usage: swift make-icon.swift <out.iconset>
// A white paper tile with a pair of braces in slate ink (Avenir Next) around a petrol text cursor,
// matching the app's palette.
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let ink = NSColor(srgbRed: 0x22 / 255.0, green: 0x29 / 255.0, blue: 0x30 / 255.0, alpha: 1)
    let accent = NSColor(srgbRed: 0x0C / 255.0, green: 0x7A / 255.0, blue: 0x89 / 255.0, alpha: 1)

    // Tile
    let inset = s * 0.1
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let tile = NSBezierPath(roundedRect: body, xRadius: s * 0.185, yRadius: s * 0.185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = s * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSColor.white.setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor.white, ending: NSColor(srgbRed: 0.930, green: 0.945, blue: 0.955, alpha: 1))!
        .draw(in: tile, angle: -90)
    ink.withAlphaComponent(0.14).setStroke()
    tile.lineWidth = max(1, s * 0.006)
    tile.stroke()

    // "{ | }": braces with a text cursor between them
    let size = s * 0.46
    let font = NSFont(name: "AvenirNext-DemiBold", size: size) ?? NSFont.boldSystemFont(ofSize: size)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
    func width(_ c: String) -> CGFloat { NSAttributedString(string: c, attributes: attrs).size().width }
    let wL = width("{"), wR = width("}")
    let gap = size * 0.16, cursorW = max(1.5, s * 0.032)
    let total = wL + gap + cursorW + gap + wR
    var x = (s - total) / 2
    // Centre the braces vertically on the tile using their real outline, not the line box.
    let glyphBox = font.boundingRect(forCGGlyph: CTFontGetGlyphWithName(font, "braceleft" as CFString))
    let baseline = s * 0.5 - glyphBox.midY
    NSAttributedString(string: "{", attributes: attrs).draw(at: NSPoint(x: x, y: baseline + font.descender))
    x += wL + gap
    accent.setFill()
    let cursorH = glyphBox.height * 0.78
    NSBezierPath(roundedRect: NSRect(x: x, y: s * 0.5 - cursorH / 2, width: cursorW, height: cursorH),
                 xRadius: cursorW / 2, yRadius: cursorW / 2).fill()
    x += cursorW + gap
    NSAttributedString(string: "}", attributes: attrs).draw(at: NSPoint(x: x, y: baseline + font.descender))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
