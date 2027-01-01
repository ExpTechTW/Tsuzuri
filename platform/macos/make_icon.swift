// Draws the input menu icon (a template image: black glyph on transparent) into a TIFF.
// Usage: xcrun swift make_icon.swift <out.tiff>

import AppKit

let out = CommandLine.arguments[1]
var reps: [NSBitmapImageRep] = []
for px in [16, 32] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px * 2, pixelsHigh: px * 2, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = NSAttributedString(string: "綴", attributes: [
        .font: NSFont.systemFont(ofSize: CGFloat(px) * 0.82, weight: .medium),
        .foregroundColor: NSColor.black,
    ])
    let size = s.size()
    s.draw(at: NSPoint(x: (CGFloat(px) - size.width) / 2, y: (CGFloat(px) - size.height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    reps.append(rep)
}
let data = NSBitmapImageRep.tiffRepresentationOfImageReps(in: reps, using: .lzw, factor: 0)!
try! data.write(to: URL(fileURLWithPath: out))
