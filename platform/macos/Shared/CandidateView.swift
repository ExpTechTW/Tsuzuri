// Drawing of the candidate list, shared by the input method's candidate panel and the settings app's preview.
//
// One page of candidates, vertical or horizontal. Each entry is a number (secondary colour, monospaced digits),
// the candidate, and optionally a hint in a lighter colour (the rest of the output after a chosen character)
// and a small outlined tag (「原字」 on the keys as typed).
// The view never gets wider than `maxWidth` (the screen, for the panel): candidate text that does not fit is
// cut at its start with "…", so the end, where candidates differ, stays.
// The highlighted entry sits on a rounded plate in the system accent colour. System fonts with PingFang TC for
// Han characters, so that traditional forms are used whatever the system language; light and dark appearances
// come from the dynamic system colours.

import AppKit

struct CandidateItem: Equatable {
    var text: String
    var hint: String = ""
    /// A small label after the text, such as 「原字」 on the unconverted entry.
    var tag: String = ""

    /// The keys as typed, unconverted: listed whole (not without the fixed part) with a 「原字」 tag
    /// (「原文」, "as typed" in the other interface languages).
    static func raw(_ text: String) -> CandidateItem {
        CandidateItem(text: text, tag: L("candidate.raw"))
    }
}

struct CandidateStyle: Equatable {
    var layout = CandidateLayout.vertical
    var fontSize: CGFloat = 17

    var textFont: NSFont { Self.font(size: fontSize, weight: .regular) }
    var hintFont: NSFont { Self.font(size: (fontSize * 0.8).rounded(), weight: .regular) }
    var numberFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: (fontSize * 0.72).rounded(), weight: .medium) }
    var pageFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: max(10, (fontSize * 0.62).rounded()), weight: .medium) }
    var tagFont: NSFont { Self.font(size: max(9, (fontSize * 0.6).rounded()), weight: .medium) }

    /// The system font with PingFang TC first for the characters it lacks (Han, kana, full-width punctuation).
    static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let cascade = [NSFontDescriptor(fontAttributes: [.name: "PingFangTC-Regular"])]
        let d = base.fontDescriptor.addingAttributes([.cascadeList: cascade])
        return NSFont(descriptor: d, size: size) ?? base
    }

    // metrics, in points
    var outer: CGFloat { 5 }
    var padX: CGFloat { (fontSize * 0.55).rounded() }
    var padY: CGFloat { (fontSize * 0.2).rounded() }
    var gap: CGFloat { (fontSize * 0.45).rounded() }
    var spacing: CGFloat { 2 }
    var radius: CGFloat { (fontSize * 0.38).rounded() }
    var panelRadius: CGFloat { (fontSize * 0.62).rounded() }
    var numberWidth: CGFloat { ceil(("8" as NSString).size(withAttributes: [.font: numberFont]).width) }
    /// From the panel's left edge to the candidate text, to line the text up under the caret.
    var textInset: CGFloat { outer + padX + numberWidth + gap }
}

final class CandidateView: NSView {
    var items: [CandidateItem] = [] { didSet { changed() } }
    var highlighted = 0 { didSet { needsDisplay = true } }
    var style = CandidateStyle() { didSet { changed() } }
    /// "1/3" when there is more than one page.
    var pageText: String? { didSet { changed() } }
    /// Offscreen renders and the settings preview draw an opaque stand-in for the panel's blurred material.
    var drawsBackground = false { didSet { needsDisplay = true } }
    /// Called with the index on the page of a clicked entry.
    var onClick: ((Int) -> Void)?
    /// The widest the view may be; longer candidate text is cut at its start.
    var maxWidth: CGFloat = .greatestFiniteMagnitude { didSet { changed() } }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize { preferredSize }

    private func changed() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseUp(with event: NSEvent) {
        if let i = index(at: convert(event.locationInWindow, from: nil)) {
            onClick?(i)
        }
    }

    /// Roughly the colour of the popover material over a neutral background.
    static let standInFill = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.19, green: 0.19, blue: 0.2, alpha: 1) : NSColor(srgbRed: 0.97, green: 0.97, blue: 0.975, alpha: 1)
    }

    static let edge = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.10)
    }

    private func attributed(_ s: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    }

    private func width(_ s: String, _ font: NSFont) -> CGFloat {
        ceil(attributed(s, font, .labelColor).size().width)
    }

    private var lineHeight: CGFloat {
        let f = style.textFont
        return ceil(f.ascender - f.descender + f.leading) + 2
    }

    private var rowHeight: CGFloat { lineHeight + 2 * style.padY }

    private var numberWidth: CGFloat { style.numberWidth }

    /// Everything of an entry but its text.
    private func entryExtra(_ item: CandidateItem) -> CGFloat {
        var w = style.padX * 2 + numberWidth + style.gap
        if !item.hint.isEmpty {
            w += 4 + width(item.hint, style.hintFont)
        }
        if !item.tag.isEmpty {
            w += 6 + tagSize(item.tag).width
        }
        return w
    }

    /// The widest candidate text drawn, so that the view fits `maxWidth`: a vertical list gives every entry the
    /// width left; a horizontal one shortens the longest texts first.
    private var textCap: CGFloat {
        let o = style.outer
        let room = maxWidth - 2 * o
        guard room < .greatestFiniteMagnitude / 2, !items.isEmpty else { return .greatestFiniteMagnitude }
        let widths = items.map { width($0.text, style.textFont) }
        switch style.layout {
        case .vertical:
            let extra = items.map(entryExtra).max() ?? 0
            return max(24, room - extra)
        case .horizontal:
            let fixed = items.map(entryExtra).reduce(0, +) + CGFloat(max(0, items.count - 1)) * style.spacing
                + (pageText == nil ? 0 : pageSize.width + 4)
            var budget = room - fixed
            if widths.reduce(0, +) <= budget { return .greatestFiniteMagnitude }
            // water-filling: the narrow texts keep their width, the rest share what is left equally
            var left = widths.sorted()
            var n = CGFloat(left.count)
            while let w = left.first, w * n <= budget {
                budget -= w
                left.removeFirst()
                n -= 1
            }
            return max(24, n > 0 ? floor(budget / n) : budget)
        }
    }

    private func textWidth(_ item: CandidateItem, cap: CGFloat) -> CGFloat {
        min(width(item.text, style.textFont), cap)
    }

    private func entryWidth(_ item: CandidateItem, cap: CGFloat) -> CGFloat {
        var w = style.padX * 2 + numberWidth + style.gap + textWidth(item, cap: cap)
        if !item.hint.isEmpty {
            w += 4 + width(item.hint, style.hintFont)
        }
        if !item.tag.isEmpty {
            w += 6 + tagSize(item.tag).width
        }
        return w
    }

    /// The tag's outlined capsule.
    private func tagSize(_ tag: String) -> NSSize {
        let f = style.tagFont
        return NSSize(width: width(tag, f) + 8, height: ceil(f.ascender - f.descender) + 2)
    }

    private var pageSize: NSSize {
        guard let p = pageText else { return .zero }
        return NSSize(width: width(p, style.pageFont) + style.padX * 2, height: ceil(style.pageFont.ascender - style.pageFont.descender) + 6)
    }

    /// The size the view wants for its items.
    var preferredSize: NSSize {
        let o = style.outer
        switch style.layout {
        case .vertical:
            let cap = textCap
            let w = max(items.map { entryWidth($0, cap: cap) }.max() ?? 0, pageSize.width, 96)
            let h = CGFloat(items.count) * rowHeight + CGFloat(max(0, items.count - 1)) * style.spacing + (pageText == nil ? 0 : pageSize.height)
            return NSSize(width: ceil(w + 2 * o), height: ceil(h + 2 * o))
        case .horizontal:
            let cap = textCap
            let w = items.map { entryWidth($0, cap: cap) }.reduce(0, +) + CGFloat(max(0, items.count - 1)) * style.spacing + (pageText == nil ? 0 : pageSize.width + 4)
            return NSSize(width: ceil(max(w, 96) + 2 * o), height: ceil(rowHeight + 2 * o))
        }
    }

    /// Entry rectangles in view coordinates.
    private func frames() -> [NSRect] {
        let o = style.outer
        var out: [NSRect] = []
        switch style.layout {
        case .vertical:
            let w = bounds.width - 2 * o
            var y = o
            for _ in items {
                out.append(NSRect(x: o, y: y, width: w, height: rowHeight))
                y += rowHeight + style.spacing
            }
        case .horizontal:
            var x = o
            let cap = textCap
            for item in items {
                let w = entryWidth(item, cap: cap)
                out.append(NSRect(x: x, y: o, width: w, height: rowHeight))
                x += w + style.spacing
            }
        }
        return out
    }

    /// Index of the entry at a point (view coordinates), for mouse selection.
    func index(at p: NSPoint) -> Int? {
        frames().firstIndex { $0.contains(p) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: style.panelRadius - 0.5, yRadius: style.panelRadius - 0.5)
        if drawsBackground {
            Self.standInFill.setFill()
            outline.fill()
        }
        // a hairline keeps the edge visible on backgrounds of the panel's own colour
        Self.edge.setStroke()
        outline.lineWidth = 1
        outline.stroke()
        let numberW = numberWidth
        let lineTop = (rowHeight - lineHeight) / 2
        let cap = textCap
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingHead
        for (i, (item, f)) in zip(items, frames()).enumerated() {
            let on = i == highlighted
            if on {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: f, xRadius: style.radius, yRadius: style.radius).fill()
            }
            let textColor: NSColor = on ? .white : .labelColor
            let numberColor: NSColor = on ? NSColor.white.withAlphaComponent(0.78) : .secondaryLabelColor
            let hintColor: NSColor = on ? NSColor.white.withAlphaComponent(0.65) : .tertiaryLabelColor
            let text = attributed(item.text, style.textFont, textColor)
            let baseline = f.minY + lineTop + ceil(style.textFont.ascender) + 1
            // the number shares the text's baseline
            let num = attributed("\(i + 1)", style.numberFont, numberColor)
            num.draw(at: NSPoint(x: f.minX + style.padX + (numberW - num.size().width) / 2, y: baseline - style.numberFont.ascender))
            let tx = f.minX + style.padX + numberW + style.gap
            let tw = textWidth(item, cap: cap)
            if tw < text.size().width {
                let shortened = NSAttributedString(string: item.text, attributes: [.font: style.textFont, .foregroundColor: textColor, .paragraphStyle: cut])
                shortened.draw(with: NSRect(x: tx, y: baseline - style.textFont.ascender, width: tw, height: lineHeight),
                               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } else {
                text.draw(at: NSPoint(x: tx, y: baseline - style.textFont.ascender))
            }
            var end = tx + tw
            if !item.hint.isEmpty {
                let hint = attributed(item.hint, style.hintFont, hintColor)
                hint.draw(at: NSPoint(x: end + 4, y: baseline - style.hintFont.ascender))
                end += 4 + hint.size().width
            }
            if !item.tag.isEmpty {
                let tf = style.tagFont
                let size = tagSize(item.tag)
                // centred on the text's x-height band, so it sits level with Latin and Han text alike
                let mid = baseline - style.textFont.xHeight / 2 - 1
                let box = NSRect(x: end + 6, y: (mid - size.height / 2).rounded(), width: size.width, height: size.height)
                let capsule = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: size.height / 2 - 0.5, yRadius: size.height / 2 - 0.5)
                capsule.lineWidth = 1
                (on ? NSColor.white.withAlphaComponent(0.7) : NSColor.tertiaryLabelColor).setStroke()
                capsule.stroke()
                let label = attributed(item.tag, tf, on ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor)
                label.draw(at: NSPoint(x: box.minX + 4, y: box.minY + (size.height - label.size().height) / 2))
            }
        }
        if let p = pageText {
            let s = attributed(p, style.pageFont, .tertiaryLabelColor)
            let size = s.size()
            let o = style.outer
            switch style.layout {
            case .vertical:
                s.draw(at: NSPoint(x: bounds.maxX - o - style.padX - size.width, y: bounds.maxY - o - pageSize.height + (pageSize.height - size.height) / 2))
            case .horizontal:
                s.draw(at: NSPoint(x: bounds.maxX - o - style.padX - size.width, y: (bounds.height - size.height) / 2))
            }
        }
    }
}

/// Splits candidates into pages and keeps the highlight; shared by the panel and the preview.
struct CandidatePages {
    var all: [CandidateItem] = []
    var perPage = 9
    var selected = 0

    var page: Int { perPage > 0 ? selected / perPage : 0 }
    var pages: Int { max(1, (all.count + perPage - 1) / max(perPage, 1)) }
    var visible: [CandidateItem] { Array(all[min(all.count, page * perPage)..<min(all.count, (page + 1) * perPage)]) }
    var highlightedOnPage: Int { selected - page * perPage }
    var pageText: String? { pages > 1 ? "\(page + 1)/\(pages)" : nil }

    mutating func move(_ by: Int) {
        guard !all.isEmpty else { return }
        selected = min(max(0, selected + by), all.count - 1)
    }

    mutating func movePage(_ by: Int) {
        guard !all.isEmpty else { return }
        let p = min(max(0, page + by), pages - 1)
        selected = min(p * perPage + highlightedOnPage, all.count - 1)
    }

    /// Index in `all` of the n-th entry (1-based) on the current page.
    func indexOnPage(_ n: Int) -> Int? {
        let i = page * perPage + n - 1
        return n >= 1 && n <= perPage && i < all.count ? i : nil
    }
}
