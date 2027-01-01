// Draws the Windows icon (res/tsuzuri.ico): a rounded square in the Windows accent blue with a white 綴, at the
// sizes Windows asks for (16–256 px). The usual ICO layout: 32-bit DIB entries, PNG only for 256 px, which every
// reader (rc.exe, windres, Inno Setup, LoadImage) takes.
// Usage: xcrun swift res/make_icon.swift res/tsuzuri.ico
// The .ico is checked in, so building on Windows does not need this script.

import AppKit

let out = CommandLine.arguments[1]
let sizes = [16, 20, 24, 32, 40, 48, 64, 256]
var images: [Data] = []
for px in sizes {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // small sizes fill more of the square so the glyph stays legible
    let inset = px <= 24 ? 0.0 : s * 0.06
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = rect.width * 0.22
    NSColor(srgbRed: 0x00 / 255.0, green: 0x67 / 255.0, blue: 0xC0 / 255.0, alpha: 1).setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    let glyph = NSAttributedString(string: "綴", attributes: [
        .font: NSFont.systemFont(ofSize: rect.width * (px <= 24 ? 0.84 : 0.70), weight: px <= 24 ? .semibold : .medium),
        .foregroundColor: NSColor.white,
    ])
    let g = glyph.size()
    glyph.draw(at: NSPoint(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    images.append(px >= 256 ? rep.representation(using: .png, properties: [:])! : dib(rep, px))
}

// BITMAPINFOHEADER (height doubled for the AND mask), bottom-up BGRA with straight alpha, then an all-zero
// 1-bit AND mask (the alpha channel decides).
func dib(_ rep: NSBitmapImageRep, _ px: Int) -> Data {
    var d = Data()
    func put32(_ v: Int) { var x = UInt32(truncatingIfNeeded: v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func put16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    put32(40); put32(px); put32(px * 2); put16(1); put16(32); put32(0); put32(px * px * 4); put32(0); put32(0); put32(0); put32(0)
    let base = rep.bitmapData!
    let rowBytes = rep.bytesPerRow
    for y in stride(from: px - 1, through: 0, by: -1) {
        for x in 0..<px {
            let p = base + y * rowBytes + x * 4  // RGBA, premultiplied
            let a = Int(p[3])
            func straight(_ c: UInt8) -> UInt8 { a == 0 ? 0 : UInt8(min(255, (Int(c) * 255 + a / 2) / a)) }
            d.append(contentsOf: [straight(p[2]), straight(p[1]), straight(p[0]), UInt8(a)])
        }
    }
    let maskRow = ((px + 31) / 32) * 4
    d.append(Data(count: maskRow * px))
    return d
}

// ICO: ICONDIR, one ICONDIRENTRY per image, then the images.
var ico = Data()
func u16(_ v: Int) { var x = UInt16(v).littleEndian; ico.append(Data(bytes: &x, count: 2)) }
func u32(_ v: Int) { var x = UInt32(v).littleEndian; ico.append(Data(bytes: &x, count: 4)) }
u16(0); u16(1); u16(sizes.count)
var offset = 6 + 16 * sizes.count
for (px, image) in zip(sizes, images) {
    ico.append(UInt8(px >= 256 ? 0 : px)); ico.append(UInt8(px >= 256 ? 0 : px))
    ico.append(0); ico.append(0)  // no palette, reserved
    u16(1); u16(32)                // planes, bits per pixel
    u32(image.count); u32(offset)
    offset += image.count
}
for image in images { ico.append(image) }
try! ico.write(to: URL(fileURLWithPath: out))
print("wrote \(out): \(sizes.map(String.init).joined(separator: ", ")) px, \(ico.count) bytes")
