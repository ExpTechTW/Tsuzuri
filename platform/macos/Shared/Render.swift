// Offscreen PNG renders of views, for checking the look without showing windows (harness and settings app
// `--render-ui`). Views are drawn with cacheDisplay; nothing is ordered on screen and the app is never
// activated. Memory tests that need a real window put it outside every screen (offscreenOrigin). Nothing here
// runs in normal use, but the settings app draws its candidate window preview with `bitmap(of:)`.

import AppKit

enum Render {
    static let light = NSAppearance(named: .aqua)!
    static let dark = NSAppearance(named: .darkAqua)!

    /// Draws `view` (laid out at its current frame size) in `appearance` at 2x, on a backdrop, optionally with
    /// a soft shadow like the one the window server gives a panel, and writes a PNG.
    /// `fill` paints the view's area first (windows: text on an opaque background is drawn as on screen) and
    /// `cornerRadius` rounds it off (windows: the server rounds their corners).
    static func png(_ view: NSView, appearance: NSAppearance, to url: URL, margin: CGFloat = 0, shadowRadius: CGFloat = 0,
                    backdrop: NSColor? = nil, fill: NSColor? = nil, cornerRadius: CGFloat = 0) throws {
        view.appearance = appearance
        view.layoutSubtreeIfNeeded()
        let size = view.frame.size
        let scale: CGFloat = 2
        var fillIn: NSColor?
        appearance.performAsCurrentDrawingAppearance { fillIn = fill?.usingColorSpace(.deviceRGB) }
        guard var inner = bitmap(of: view, scale: scale, fill: fillIn) else { throw err("bitmap") }
        if cornerRadius > 0, let rounded = round(inner, radius: cornerRadius) {
            inner = rounded
        }
        // composed on the backdrop
        let total = NSSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
        guard let outer = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(total.width * scale), pixelsHigh: Int(total.height * scale),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw err("bitmap") }
        outer.size = total
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: outer)
        appearance.performAsCurrentDrawingAppearance {
            if let backdrop {
                backdrop.setFill()
                NSRect(origin: .zero, size: total).fill()
            }
            let dst = NSRect(x: margin, y: margin, width: size.width, height: size.height)
            if shadowRadius > 0 {
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let sh = NSShadow()
                sh.shadowBlurRadius = shadowRadius
                sh.shadowOffset = NSSize(width: 0, height: -shadowRadius / 3)
                sh.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.55 : 0.22)
                NSGraphicsContext.saveGraphicsState()
                sh.set()
                // NSImageRep.draw(in:) copies (clearing what is under transparent pixels): composite instead
                inner.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            inner.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let data = outer.representation(using: .png, properties: [:]) else { throw err("png") }
        try data.write(to: url)
    }

    /// The view drawn into a bitmap at `scale` pixels per point.
    static func bitmap(of view: NSView, scale: CGFloat = 2, fill: NSColor? = nil) -> NSBitmapImageRep? {
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1, let rep = blank(size, scale: scale) else { return nil }
        if let fill {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            fill.setFill()
            NSRect(origin: .zero, size: size).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func blank(_ size: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)), pixelsHigh: Int(ceil(size.height * scale)),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = size
        // the buffer is not initialised
        if let rep, let data = rep.bitmapData {
            memset(data, 0, rep.bytesPerRow * rep.pixelsHigh)
        }
        return rep
    }

    private static func round(_ rep: NSBitmapImageRep, radius: CGFloat) -> NSBitmapImageRep? {
        guard let out = blank(rep.size, scale: CGFloat(rep.pixelsWide) / rep.size.width) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: rep.size), xRadius: radius, yRadius: radius).addClip()
        rep.draw(in: NSRect(origin: .zero, size: rep.size))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    /// A window origin outside the union of all screens, so that a window ordered in for a measurement is never
    /// seen. Only for borderless windows: AppKit pulls titled windows back onto a screen.
    static func offscreenOrigin(for size: NSSize) -> NSPoint {
        let all = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
        let u = all.isNull ? NSRect.zero : all
        return NSPoint(x: u.minX - size.width - 4000, y: u.minY - size.height - 4000)
    }

    /// A desktop-like backdrop for panel renders.
    static func backdrop(_ appearance: NSAppearance) -> NSColor {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1) : NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1)
    }

    private static func err(_ what: String) -> NSError {
        NSError(domain: "Render", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot make \(what)"])
    }
}
