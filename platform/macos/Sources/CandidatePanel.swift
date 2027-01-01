// The candidate window: a borderless, non-activating panel with the system's popover material, rounded
// corners and the window server's shadow, drawn by CandidateView. It sits under the caret (above it when there
// is no room below) and never leaves the screen's visible area. It never becomes the key or main window, so the
// app being typed into keeps its focus and its keys (a click on an entry chooses it without activating anything).

import AppKit

/// A panel that cannot take key focus or become main, whatever AppKit would otherwise decide on a click.
private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class CandidatePanel {
    private let panel: NSPanel
    private let effect = NSVisualEffectView()
    let view = CandidateView()
    private var maskRadius: CGFloat = -1
    /// The harness puts the panel here, off every screen, instead of at the caret.
    static var testOrigin: NSPoint?

    init() {
        panel = NonActivatingPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        view.autoresizingMask = [.width, .height]
        effect.addSubview(view)
        panel.contentView = effect
    }

    var isVisible: Bool { panel.isVisible }

    /// Shows one page of candidates next to `caret` (screen coordinates; .zero when the client gives none).
    func show(_ pages: CandidatePages, style: CandidateStyle, caret: NSRect) {
        view.style = style
        view.items = pages.visible
        view.highlighted = pages.highlightedOnPage
        view.pageText = pages.pageText
        if maskRadius != style.panelRadius {
            maskRadius = style.panelRadius
            effect.maskImage = Self.mask(radius: maskRadius)
        }
        view.maxWidth = Self.visible(near: caret).width - 16
        let size = view.preferredSize
        var frame = Self.frame(size: size, caret: caret, style: style)
        if let o = Self.testOrigin {
            frame.origin = o
        }
        panel.setFrame(frame, display: false)
        view.frame = effect.bounds
        view.display()
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func hide() {
        panel.orderOut(nil)
    }

    private static func anchor(_ caret: NSRect) -> NSRect {
        caret == .zero ? NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 1, height: 18)) : caret
    }

    /// The visible frame of the screen with the caret (the pointer without one).
    static func visible(near caret: NSRect) -> NSRect {
        let a = anchor(caret)
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: a.midX, y: a.midY)) } ?? NSScreen.main
        return screen?.visibleFrame ?? NSRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
    }

    /// Below the caret with the candidate text roughly under it; above when there is no room below. Inside the
    /// screen's visible frame: its left edge wins over the right when the panel is wider (it is sized to fit).
    static func frame(size: NSSize, caret: NSRect, style: CandidateStyle) -> NSRect {
        let anchor = anchor(caret)
        let visible = visible(near: caret)
        var x = anchor.minX - style.textInset
        var y = anchor.minY - 4 - size.height
        if y < visible.minY {
            y = anchor.maxY + 4
        }
        x = max(min(x, visible.maxX - size.width), visible.minX)
        y = max(min(y, visible.maxY - size.height), visible.minY)
        return NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    /// A stretchable rounded-rectangle mask for the material.
    private static func mask(radius: CGFloat) -> NSImage {
        let edge = 2 * radius + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
