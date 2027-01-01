// UI harness for the input method, built by harness.sh from the same sources as Tsuzuri.app but as a plain
// executable: it has no bundle, starts no IMKServer and never talks to an installed Tsuzuri.
//
//   harness render  <dir> <model.tsz>                     candidate window PNGs with real candidates
//   harness flow    <model.tsz>                           drives Composer through the candidate key flows
//   harness list    <model.tsz> <keys>...                 the whole-output list for each key string
//   harness memtest <model.tsz> <rows.jsonl> [rows]       phys_footprint after typing (engine, candidates,
//                                                         the panel off screen); harness-swiftui adds the
//                                                         settings pages in the same process

import AppKit
#if WITH_SWIFTUI
import SwiftUI
#endif

/// Splits a key string into key presses the way the model tokenises it.
func splitKeys(_ keys: String) -> [Composer.Key] {
    var out: [Composer.Key] = []
    var rest = Substring(keys)
    while let first = rest.first {
        if rest.hasPrefix("<S>"), rest.count >= 4 {
            let k = rest.prefix(4)
            out.append((String(k), String(k.last!).uppercased()))
            rest = rest.dropFirst(4)
        } else if first == "<", rest.count >= 3, rest[rest.index(rest.startIndex, offsetBy: 2)] == ">" {
            let k = rest.prefix(3)
            out.append((String(k), String(k.dropFirst().first!)))
            rest = rest.dropFirst(3)
        } else {
            out.append((String(first), String(first)))
            rest = rest.dropFirst()
        }
    }
    return out
}

func typeKeys(_ c: inout Composer, _ keys: String, context: String = "") {
    c.reset()
    c.context = context
    for k in splitKeys(keys) {
        c.type(k)
    }
}

// MARK: - render

/// The text being typed (fixed part thick-underlined, caret at the cursor) with the candidate window under it;
/// without the window (`inline`), the highlighted candidate in the text with its chosen part thick-underlined.
final class Scene: NSView {
    let marked: String
    let thick: Range<Int>
    let cursorChars: Int
    let anchorChars: Int
    let candidates = CandidateView()
    let inline: Bool
    let textFont: NSFont
    let pad: CGFloat = 26

    init(composer c: Composer, style: CandidateStyle, inline: Bool = false) {
        self.inline = inline
        if inline, let h = c.highlighted {
            marked = h
            thick = c.highlightedClause
            cursorChars = c.highlightedClause.upperBound
        } else {
            marked = c.text
            thick = 0..<c.fixedLength
            cursorChars = c.cursor
        }
        anchorChars = c.listMode == .nextChar ? c.listBase.unicodeScalars.count : 0
        textFont = CandidateStyle.font(size: 15, weight: .regular)
        super.init(frame: .zero)
        candidates.style = style
        candidates.items = c.pages.visible
        candidates.highlighted = c.pages.highlightedOnPage
        candidates.pageText = c.pages.pageText
        candidates.drawsBackground = true
        let cs = inline ? .zero : candidates.preferredSize
        candidates.frame = NSRect(origin: .zero, size: cs)
        let w = max(cs.width + anchorX + pad, textWidth + 2 * pad, 260)
        frame = NSRect(x: 0, y: 0, width: ceil(w + pad), height: ceil(pad + lineHeight + 4 + cs.height + pad))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private var lineHeight: CGFloat { ceil(textFont.ascender - textFont.descender) + 4 }
    private func width(_ s: String) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: textFont]).size().width
    }
    private var textWidth: CGFloat { width(marked) }
    private var anchorX: CGFloat {
        return pad + width(Composer.prefix(marked, anchorChars)) - candidates.style.textInset
    }

    override func draw(_ dirtyRect: NSRect) {
        Render.backdrop(effectiveAppearance).setFill()
        bounds.fill()
        // a text field
        let field = NSRect(x: pad - 8, y: pad - 6, width: bounds.width - 2 * pad + 16, height: lineHeight + 12)
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: field, xRadius: 6, yRadius: 6).fill()
        let s = NSMutableAttributedString(string: marked, attributes: [.font: textFont, .foregroundColor: NSColor.labelColor,
                                                                       .underlineStyle: NSUnderlineStyle.single.rawValue])
        let lo = Composer.utf16Offset(marked, scalars: thick.lowerBound)
        let hi = Composer.utf16Offset(marked, scalars: thick.upperBound)
        if hi > lo {
            s.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: NSRange(location: lo, length: hi - lo))
        }
        s.draw(at: NSPoint(x: pad, y: pad))
        let cx = pad + width(Composer.prefix(marked, cursorChars))
        NSColor.controlAccentColor.setFill()
        NSRect(x: cx, y: pad - 1, width: 1.5, height: lineHeight).fill()
        // the panel with a shadow
        let cs = candidates.frame.size
        guard !inline else { return }
        candidates.appearance = effectiveAppearance
        guard let rep = Render.bitmap(of: candidates) else { return }
        let dst = NSRect(x: max(8, anchorX), y: pad + lineHeight + 4 + 6, width: cs.width, height: cs.height)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowBlurRadius = 16
        sh.shadowOffset = NSSize(width: 0, height: -5)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        sh.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.6 : 0.2)
        sh.set()
        rep.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
}

func render(dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var c = Composer()
    let shots: [(name: String, keys: String, cursor: Int?, perPage: Int, layout: CandidateLayout)] = [
        ("sentence-vertical", "rup wu0 wu0 fu4cp3cl3", nil, 9, .vertical),
        ("sentence-horizontal", "rup wu0 wu0 fu4cp3cl3", nil, 9, .horizontal),
        ("sentence-paged", "rup wu0 wu0 fu4cp3cl3", nil, 5, .vertical),
        ("nextchar-vertical", "rup wu0 wu0 fu4cp3cl3", 2, 9, .vertical),
        ("mixed-vertical", "hello arigadou", nil, 9, .vertical),
        ("raw-chosen-vertical", "arigadou", nil, 9, .vertical),
        ("inline", "rup wu0 wu0 fu4cp3cl3", nil, 9, .vertical),
    ]
    for shot in shots {
        typeKeys(&c, shot.keys)
        if let k = shot.cursor { c.moveCursor(to: k) }
        guard c.openList(perPage: shot.perPage) else { print("no candidates for \(shot.keys)"); continue }
        if shot.name == "sentence-paged" { c.pages.move(6) }
        if shot.name == "raw-chosen-vertical", let r = c.rawIndex {
            // the keys as typed chosen, then ↓ again: the raw entry is highlighted
            c.choose(r)
            guard c.openList(perPage: shot.perPage) else { continue }
        }
        if shot.name == "inline" { c.pages.move(1) }
        for (name, appearance) in [("light", Render.light), ("dark", Render.dark)] {
            let scene = Scene(composer: c, style: CandidateStyle(layout: shot.layout, fontSize: 17), inline: shot.name == "inline")
            let url = dir.appendingPathComponent("candidates-\(shot.name)-\(name).png")
            try Render.png(scene, appearance: appearance, to: url)
            print("wrote \(url.path)")
        }
    }
    // the raw entry's tag in the other interface languages
    for (language, suffix) in [(AppLanguage.japanese, "ja"), (.english, "en")] {
        Strings.use(language)
        typeKeys(&c, "arigadou")
        guard c.openList(perPage: 9), let r = c.rawIndex else { continue }
        c.choose(r)
        guard c.openList(perPage: 9) else { continue }
        let url = dir.appendingPathComponent("candidates-raw-chosen-vertical-light-\(suffix).png")
        try Render.png(Scene(composer: c, style: CandidateStyle()), appearance: Render.light, to: url)
        print("wrote \(url.path)")
    }
    Strings.use(.traditionalChinese)
}

// MARK: - flow

func flow() -> Bool {
    var ok = true
    func check(_ cond: Bool, _ what: String) {
        print("\(cond ? "ok  " : "FAIL") \(what)")
        ok = ok && cond
    }
    var c = Composer()
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    check(c.shown == "今天天氣很好", "greedy preedit: \(c.shown)")
    check(c.openList(perPage: 9) && c.listMode == .sentence, "↓ at the end lists whole outputs: \(c.list)")
    check(c.list.first == c.shown, "the best whole output equals the preedit")
    check(Set(c.list).count == c.list.count, "no duplicates")
    let second = c.list.count > 1 ? c.list[1] : c.list[0]
    c.choose(1)
    check(c.shown == second && c.fixed == second && !c.isListOpen, "choosing 2 puts it in the preedit and fixes it: \(c.shown)")
    check(c.openList(perPage: 9) && c.list.contains(second) && c.list[c.pages.selected] == second,
          "↓ again lists the same outputs with the chosen one highlighted")
    c.closeList()
    c.type(("<，>", "，"))
    check(c.shown.hasPrefix(second), "a further key keeps the chosen part: \(c.shown)")
    c.backspace()
    check(c.shown == second, "backspace of that key goes back to the choice: \(c.shown)")

    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    c.moveCursor(by: -100)
    c.moveCursor(by: 2)
    check(c.cursor == 2, "← → move the cursor")
    check(c.openList(perPage: 9) && c.listMode == .nextChar && c.listBase == "今天", "↓ inside lists next characters after 「今天」")
    let items = c.pages.visible.map { $0.text + "·" + $0.hint }
    print("     next characters: \(items.joined(separator: " "))")
    let pick = min(1, c.list.count - 1)
    let chosen = c.list[pick]
    c.choose(pick)
    check(c.shown == chosen && c.fixed == Composer.prefix(chosen, 3) && c.cursor == 3,
          "choosing fixes 「今天」 and the character; the rest is completed: \(c.shown)")
    check(Engine.convert(context: "", keys: c.keys, fixed: c.fixed) == c.shown, "the preedit equals a conversion with that fixed part")
    let fixedBefore = c.fixed
    c.type(("<。>", "。"))
    check(c.shown.hasPrefix(fixedBefore), "later keys do not change the fixed part: \(c.shown)")
    c.backspace()
    c.backspace()
    check(c.fixed == fixedBefore, "⌫ over keys after the chosen characters keeps them: \(c.shown)")
    let chosenKeys = c.fixedKeys
    var bsPresses = 0
    while c.typed.count >= chosenKeys && !c.typed.isEmpty && bsPresses < 200 { c.backspace(); bsPresses += 1 }
    check(bsPresses < 200, "⌫ always makes progress")
    check(c.fixed.isEmpty, "⌫ into the chosen characters' keys drops them")

    typeKeys(&c, "hello arigadou")
    check(c.shown == "hello arigadou" || !c.shown.isEmpty, "mixed input converts: \(c.shown)")

    // the keys as typed, unconverted, are the last whole output
    let limit = Int(tsz_max_candidates())
    var full = (1...limit).map { "c\($0)" }
    check(Composer.addRaw("raw", to: &full, max: limit) == limit - 1 && full.count == limit && full.last == "raw",
          "a full list gives its last place to the raw entry")
    var short = ["a", "raw"]
    check(Composer.addRaw("raw", to: &short, max: limit) == 1 && short == ["a", "raw"], "a listed raw text at the end is listed once")
    var early = ["a", "raw", "b"]
    check(Composer.addRaw("raw", to: &early, max: limit) == 2 && early == ["a", "b", "raw"], "a listed raw text moves to the end")
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    check(c.openList(perPage: 9) && c.list.last == c.raw && c.rawIndex == c.list.count - 1 && c.list.count <= limit,
          "zhuyin: the whole-output list ends with the keys as typed: \(c.list.last ?? "")")
    c.closeList()
    c.moveCursor(to: 2)
    check(c.openList(perPage: 9) && c.rawIndex == nil && !c.list.contains(c.raw), "the next-character list has no raw entry")
    typeKeys(&c, "<S>arigatou<，>")
    check(c.raw == "Arigatou，", "raw text: Shift gives capitals, Shift+, full-width punctuation: \(c.raw)")
    let shifted = c.raw
    check(c.openList(perPage: 9) && c.list.filter { $0 == shifted }.count == 1, "the raw text is listed once: \(c.list)")
    typeKeys(&c, "arigadou")
    let raw = c.raw
    check(c.shown != raw && c.openList(perPage: 9) && c.list.last == raw && c.pages.all.last == CandidateItem.raw(raw),
          "romaji 「\(c.shown)」: 「\(raw)」 is last, tagged 原字: \(c.list)")
    c.choose(c.list.count - 1)
    check(c.shown == raw && c.fixed == raw && c.text == raw && !c.isListOpen, "choosing it puts the keys as typed in the preedit: \(c.shown)")
    check(c.openList(perPage: 9) && c.list[c.pages.selected] == raw && c.rawIndex == c.pages.selected, "↓ again highlights the raw entry")
    c.closeList()
    c.type(("<。>", "。"))
    check(c.shown.hasPrefix(raw), "a further key keeps the raw choice: \(c.shown)")
    c.backspace()
    check(c.shown == raw, "backspace of that key goes back to the raw choice: \(c.shown)")
    // Backspace by unit: the last character's keys
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    c.backspace(byUnit: true)
    check(c.keys == "rup wu0 wu0 fu4cp3" && c.shown == "今天天氣很", "⌫ by unit takes back 「好」's syllable: \(c.keys) → \(c.shown)")
    c.backspace(byUnit: false)
    check(c.keys == "rup wu0 wu0 fu4cp", "⌫ by key takes back one key: \(c.keys)")
    typeKeys(&c, "arigatou")
    c.backspace(byUnit: true)
    check(c.keys == "arigato", "⌫ by unit after kana takes back one kana's romaji: \(c.keys) → \(c.shown)")
    typeKeys(&c, "su3<S>a")
    c.backspace(byUnit: true)
    check(c.keys == "su3", "⌫ by unit takes a shifted key as one press: \(c.keys)")
    typeKeys(&c, "hello")
    c.backspace(byUnit: true)
    check(c.keys == "hell", "⌫ by unit in English is one letter: \(c.keys)")
    typeKeys(&c, "gakkou")
    let gakkou = c.shown
    c.backspace(byUnit: true)
    check(gakkou == "学校" && c.keys == "ga", "⌫ by unit after 学校 takes the doubled consonant too: \(gakkou) → \(c.keys)")
    typeKeys(&c, "sennenn")
    let sennenn = c.shown
    c.backspace(byUnit: true)
    check(sennenn == "千円" && c.keys == "senn", "⌫ by unit after 千円 keeps 千's nn: \(sennenn) → \(c.keys)")
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    _ = c.openList(perPage: 9)
    let pickedOne = c.list[1]
    c.choose(1)
    c.backspace(byUnit: true)
    check(c.fixed == String(pickedOne.unicodeScalars.dropLast()) && c.keys == "rup wu0 wu0 fu4cp3",
          "⌫ by unit over the chosen part takes its last character: \(pickedOne) → \(c.shown)")

    // without the window: the highlighted candidate stands in the text
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    _ = c.openList(perPage: 9)
    c.pages.move(1)
    check(c.highlighted == c.list[1] && c.highlightedClause == 0..<c.list[1].unicodeScalars.count,
          "inline: ↓ shows the second whole output in place: \(c.highlighted ?? "")")
    c.closeList()
    c.moveCursor(to: 2)
    _ = c.openList(perPage: 9)
    c.pages.move(1)
    check(c.highlightedClause == 2..<3, "inline: next characters underline the one character: \(c.highlighted ?? "")")
    c.choose(c.pages.selected)
    check(c.highlighted == nil && c.fixed == Composer.prefix(c.shown, 3), "applying (Tab or Return) fixes it: \(c.shown)")

    typeKeys(&c, "hello")
    check(c.openList(perPage: 9) && c.list.filter { $0 == "hello" }.count == 1,
          "English the model keeps is listed once (\(c.rawIndex == nil ? "as a candidate" : "as the raw entry")): \(c.list)")

    // a whole choice, then more keys: they are converted after it, none swallowed
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    _ = c.openList(perPage: 9)
    c.choose(min(1, c.list.count - 1))
    let picked = c.shown
    for k in splitKeys("ji3u.3vu;3") { c.type(k) }
    check(c.shown.hasPrefix(picked) && c.shown.unicodeScalars.count >= picked.unicodeScalars.count + 3,
          "keys after a whole choice come out after it: \(c.shown)")
    check(c.openList(perPage: 9) && c.list.enumerated().allSatisfy { $0.offset == c.rawIndex || $0.element.hasPrefix(picked) } && c.listStrip >= picked.unicodeScalars.count,
          "their candidates keep the choice, and the window lists only the new part: \(c.pages.visible.map(\.text))")
    c.closeList()

    // full-width clause punctuation: the text after it stays
    typeKeys(&c, "su3cl3<，>rup wu0 wu0 fu4cp3cl3<。>")
    check(c.shown.hasPrefix("你好，") && c.shown.hasSuffix("。") && c.shown.unicodeScalars.count >= 10, "clauses: \(c.shown)")
    check(Composer.sharedClauses(["你好，今天", "你好，明天", "你好，金田"], atLeast: 0) == 3, "the window leaves out the shared first clause")

    // the cursor is an insertion point
    typeKeys(&c, "rup wu0 wu0 fu4cp3cl3")
    c.moveCursor(to: 2)
    c.backspace(byUnit: true)
    check(c.keys == "rup wu0 fu4cp3cl3" && c.cursor == 1, "⌫ inside takes back the character before the cursor: \(c.keys) → \(c.shown), cursor \(c.cursor)")
    c.moveCursor(to: 0)
    for k in splitKeys("su3") { c.type(k) }
    check(c.keys == "su3rup wu0 fu4cp3cl3" && c.shown.hasPrefix("你"), "keys typed at the cursor go in there: \(c.keys) → \(c.shown)")
    // the cursor stays where keys go in, also over unfinished syllables
    typeKeys(&c, "su3cl3")
    c.moveCursor(to: 1)
    for k in splitKeys("cp3") { c.type(k) }
    check(c.keys == "su3cp3cl3" && c.cursor == c.length - 1, "a syllable typed inside stays there: \(c.keys) → \(c.shown), cursor \(c.cursor)")
    typeKeys(&c, "vu,4vu,7su3ap7")
    c.moveCursor(to: c.length - 2)
    for k in splitKeys("284ru8 ") { c.type(k) }
    check(c.keys == "vu,4vu,7284ru8 su3ap7" && c.cursor == c.length - 2, "two syllables typed inside stay there: \(c.keys) → \(c.shown), cursor \(c.cursor)")
    c.backspace(byUnit: true)
    check(c.keys == "vu,4vu,7284su3ap7" && c.cursor == c.length - 2, "⌫ there takes back the syllable before the cursor: \(c.keys), cursor \(c.cursor)")

    // ⌫ after a choice takes its last character only: 妳好 → 妳, and more keys follow the rest
    typeKeys(&c, "su3cl3")
    if c.openList(perPage: 9), let pick = c.list.firstIndex(where: { $0 != c.shown && $0.unicodeScalars.count == 2 }) {
        let chosen = c.list[pick]
        c.choose(pick)
        c.backspace(byUnit: true)
        let first = String(chosen.unicodeScalars.prefix(1))
        check(c.keys == "su3" && c.shown == first, "⌫ after choosing \(chosen) keeps \(first): \(c.shown)")
        for k in splitKeys("cl3") { c.type(k) }
        check(c.shown.hasPrefix(first) && c.shown.unicodeScalars.count == 2, "keys after it follow the kept part: \(c.shown)")
        c.backspace(byUnit: false)
        check(c.keys == "su3cl" && c.shown.hasPrefix(first), "one key press back keeps it too: \(c.shown)")
    } else {
        check(false, "a two-character alternative for su3cl3: \(c.list)")
    }

    // a next-character choice fixes only its characters' keys: the rest stays editable
    typeKeys(&c, "su3cl3ji3")
    c.moveCursor(to: 0)
    if c.openList(perPage: 9), let alt = c.list.firstIndex(where: { $0.unicodeScalars.first != c.shown.unicodeScalars.first }) {
        let first = String(c.list[alt].unicodeScalars.prefix(1))
        c.choose(alt)
        c.moveCursor(to: 2)
        c.backspace(byUnit: true)
        check(c.keys == "su3ji3" && c.shown.hasPrefix(first), "⌫ inside after a next-character choice: \(c.keys) → \(c.shown)")
        c.moveCursor(to: c.length)
        c.backspace(byUnit: true)
        check(c.keys == "su3" && c.shown == first, "⌫ at the end keeps the chosen character: \(c.shown)")
    } else {
        check(false, "a next character for su3: \(c.list)")
    }
    // inside leading punctuation the choice fixes through the first character that differs
    typeKeys(&c, "<！><？>su3cl3")
    c.moveCursor(to: 1)
    if c.openList(perPage: 9), let alt = c.list.firstIndex(where: { $0 != c.shown }) {
        let pick = c.list[alt]
        c.choose(alt)
        c.moveCursor(to: c.length)
        for k in splitKeys("ji3") { c.type(k) }
        let same = zip(pick.unicodeScalars, c.shown.unicodeScalars).prefix { $0 == $1 }.count
        check(same >= min(3, pick.unicodeScalars.count), "a choice inside punctuation stays when typing on: \(pick) → \(c.shown)")
    } else {
        check(c.list.isEmpty || c.list.allSatisfy { $0 == c.shown }, "no different next character inside punctuation: \(c.list)")
    }

    // near the length limit the last characters' keys stay composing after the commit (a word across the cut)
    typeKeys(&c, "su3cl3ji3")
    let lastTwo = c.takeLastUnits(2)
    check(lastTwo.map(\.token).joined() == "cl3ji3" && c.keys == "su3", "the last two characters' keys are taken back: \(lastTwo.map(\.token))")
    c.typeAll(lastTwo)
    check(c.keys == "su3cl3ji3" && c.shown.unicodeScalars.count == 3, "and typed again in one go: \(c.shown)")
    // at the key limit an unfinished syllable's keys are taken back to stay composing
    typeKeys(&c, "su3cl")
    let open = c.takeOpenSyllable()
    check(open.map(\.token).joined() == "cl" && c.keys == "su3", "the open syllable is taken back whole: \(open.map(\.token))")
    // ⌫ inside text whose characters do not line up with units still takes back the keys before the cursor
    typeKeys(&c, "chottomatte")
    let wasLength = c.length
    c.moveCursor(by: -1)
    c.backspace(byUnit: true)
    check(c.keys != "chottomatte" && c.cursor < c.length && c.length < wasLength, "⌫ inside kana text: \(c.keys) → \(c.shown), cursor \(c.cursor)")
    // no next-character list past the engine's fixed limit inside a long raw choice
    typeKeys(&c, "abcdefghijklmnopqrstuvwxyz")
    if c.openList(perPage: 9), let raw = c.rawIndex {
        c.choose(raw)
        c.moveCursor(to: c.length - 1)
        check(!c.openList(perPage: 9) && c.shown == "abcdefghijklmnopqrstuvwxyz", "no next-character list that would cut a long choice")
        c.closeList()
    } else {
        check(false, "a raw entry for 26 letters")
    }

    // a full row at the end: the last character's keys are typed again after the rest is committed, a whole
    // syllable at a tone; as InputController.overflow does
    func overflowAtEnd(_ keys: String) -> String {
        var sent = ""
        typeKeys(&c, "")
        for k in splitKeys(keys) {
            c.type(k)
            if c.hint == .overflow {
                let unit = c.takeLastUnit()
                if !unit.isEmpty {
                    sent += c.text
                    let ctx = c.context + c.text
                    c.reset()
                    c.context = ctx
                    for u in unit { c.type(u) }
                }
            }
        }
        return sent + c.text
    }
    let long = overflowAtEnd(String(repeating: "rup wu0 wu0 fu4cp3cl3", count: 5))
    check(long.unicodeScalars.count == 30 && !long.unicodeScalars.contains { $0.isASCII }, "a long sentence over the limit keeps every syllable: \(long)")
    // a full row with the cursor inside: the text before the cursor is committed, nothing after it drops
    typeKeys(&c, "abcdefghijklmnopqrstuvwx")
    c.moveCursor(to: c.length - 2)
    var sent = ""
    for k in splitKeys("12345") {
        c.type(k)
        if c.hint == .overflow, let split = c.splitAtCursor() {
            sent += split.text
            c.context += split.text
            for u in split.keys { c.type(u) }
        }
    }
    check((sent + c.text).hasSuffix("wx") && (sent + c.text).unicodeScalars.count >= 27 && c.hint != .overflow,
          "a full row splits at the cursor: \(sent) | \(c.text)")
    // typing inside the text until the row is full, as InputController.overflow does
    func overflowInside(_ start: String, at position: Int, _ keys: String) -> String {
        typeKeys(&c, start)
        c.moveCursor(to: position)
        var sent = ""
        for k in splitKeys(keys) {
            c.type(k)
            if c.hint == .overflow, let split = c.splitAtCursor() {
                sent += split.text
                c.context += split.text
                for u in split.keys { c.type(u) }
            }
        }
        return sent + c.text
    }
    let earlier = overflowInside("su3cl3<，>su3cl3", at: 0, String(repeating: "su3cl3", count: 13))
    check(earlier == String(repeating: "你好", count: 14) + "，你好", "an earlier clause that fills up loses nothing: \(earlier)")
    let beforeEnglish = overflowInside("abcdefghijklmnopqrstu", at: 0, "su3cl3su3cl3")
    check(beforeEnglish == "你好你好abcdefghijklmnopqrstu", "a split inside the text keeps an unfinished syllable whole: \(beforeEnglish)")
    // Backspace at the start does nothing; inside romaji kanji it takes the character before the cursor
    typeKeys(&c, "su3cl3")
    c.moveCursor(to: 0)
    c.backspace(byUnit: true)
    check(c.shown == "你好" && c.cursor == 0, "⌫ at the start changes nothing: \(c.shown) \(c.cursor)")
    typeKeys(&c, "toukyoudaigaku")
    let tokyo = c.shown
    c.moveCursor(to: 1)
    c.backspace(byUnit: true)
    check(tokyo == "東京大学" && c.keys == "kyoudaigaku", "⌫ after 東 in 東京大学 takes its keys: \(tokyo) → \(c.keys)")
    // a key the application types inside the text: the text before the cursor goes first, the rest stays
    typeKeys(&c, "hello world")
    c.moveCursor(by: -5)
    if let split = c.splitPointAtCursor() {
        c.dropKeys(before: split.press, context: split.text + ":")
        check(split.text == "hello " && c.text == "world" && c.cursor == 0, "half-width punctuation inside the text splits there: \(split.text)|\(c.text)")
    } else {
        check(false, "half-width punctuation inside the text splits there")
    }

    // long input: the engine asks for a commit near its 25 characters, at a boundary
    typeKeys(&c, "")
    var asked = false
    for k in splitKeys("this is a test of the input method and it keeps going ") {
        c.type(k)
        if c.hint == .commitBeforeNext { asked = true; break }
        if c.hint == .overflow { break }
    }
    check(asked && c.shown.unicodeScalars.count >= 20 && c.shown.hasSuffix(" "), "commit asked at a space near the limit: \(c.shown)")
    check(TsuzuriInputController.englishBefore("are you ok") && TsuzuriInputController.englishBefore("我買了iPhone")
          && TsuzuriInputController.englishBefore("這是 func") && TsuzuriInputController.englishBefore("iPhone 15 ")
          && !TsuzuriInputController.englishBefore("1") && !TsuzuriInputController.englishBefore("你好 123")
          && !TsuzuriInputController.englishBefore("hello\n") && !TsuzuriInputController.englishBefore(""),
          "half-width punctuation after an English word only, digits alone are not English")
    check(TsuzuriInputController.halfWidthBracket(closing: "0", after: "hello (你好") == true
          && TsuzuriInputController.halfWidthBracket(closing: "0", after: "hello （你好") == false
          && TsuzuriInputController.halfWidthBracket(closing: "]", after: "hello 「a」 {你好") == true
          && TsuzuriInputController.halfWidthBracket(closing: "0", after: "(a) 你好") == nil
          && TsuzuriInputController.halfWidthBracket(closing: ",", after: "(") == nil,
          "a closing bracket takes the width of the one it closes")
    typealias IC = TsuzuriInputController
    check(IC.halfWidth(key: "9", before: "這是 func") && !IC.halfWidth(key: "9", before: "hello ")
          && IC.halfWidth(key: "[", before: "foo") && !IC.halfWidth(key: "[", before: "hello ")
          && IC.halfWidth(key: ";", before: "12") && !IC.halfWidth(key: "'", before: "1")
          && IC.halfWidth(key: "/", before: "are you ok") && !IC.halfWidth(key: "/", before: "你好"),
          "an opening bracket is half-width after a letter, full-width after a space; 12:30 keeps its colon")
check(IC.englishBefore("café") && IC.englishBefore("I said “ok”") && IC.englishBefore("abc…") && IC.englishBefore("Привет ")
      && !IC.englishBefore("你好 “") && !IC.englishBefore("12") && !IC.englishBefore("中文 ×"),
      "accented Latin, Greek, Cyrillic and typographic quotes count as English; digits alone do not")
    check(!TsuzuriInputController.capsLockPasses(53) && !TsuzuriInputController.capsLockPasses(36)
          && !TsuzuriInputController.capsLockPasses(123) && TsuzuriInputController.capsLockPasses(0),
          "Caps Lock lets letters through, but Esc, Return and the arrows still act on the composition")
    check(TsuzuriSettings().halfWidthAfterEnglish && TsuzuriSettings().shiftPunctuation,
          "half-width after English is a setting, on by default")
    return ok
}

// MARK: - memtest

func memtest(rows path: String, limit: Int) throws {
    let start = Footprint.now()
    guard Engine.shared != nil else { throw NSError(domain: "harness", code: 1, userInfo: [NSLocalizedDescriptionKey: "no model"]) }
    let opened = Footprint.now()
    let text = try String(contentsOfFile: path, encoding: .utf8)
    var rows: [(ctx: String, keys: String)] = []
    for line in text.split(separator: "\n") {
        guard rows.count < limit, let d = line.data(using: .utf8),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let keys = j["keys"] as? String else { continue }
        rows.append((j["ctx"] as? String ?? "", keys))
    }
    // the borderless panel outside every screen: shown for the measurement, never seen
    CandidatePanel.testOrigin = Render.offscreenOrigin(for: NSSize(width: 4000, height: 4000))
    var c = Composer()
    let t0 = Date()
    var presses = 0
    // 1. the engine alone: a conversion per key press, then both kinds of candidates and a choice
    func typeRows(_ panel: CandidatePanel?) {
        for (i, r) in rows.enumerated() {
            autoreleasepool {
                typeKeys(&c, r.keys, context: String(r.ctx.suffix(32)))
                presses += c.typed.count
                if c.openList(perPage: 9) {
                    panel?.show(c.pages, style: CandidateStyle(layout: i % 2 == 0 ? .vertical : .horizontal), caret: .zero)
                    c.choose(min(1, c.list.count - 1))
                }
                c.moveCursor(to: c.length / 2)
                if c.openList(perPage: 9) {
                    panel?.show(c.pages, style: CandidateStyle(), caret: .zero)
                    c.choose(0)
                }
                panel?.hide()
                RunLoop.main.run(until: Date())
            }
        }
    }
    typeRows(nil)
    let engineOnly = Footprint.now()
    // 2. again with the candidate window (off screen)
    typeRows(CandidatePanel())
    let typed = Footprint.now()
    var out = """
    {"rows": \(rows.count), "key_presses": \(presses), "seconds": \(String(format: "%.1f", Date().timeIntervalSince(t0))), \
    "footprint_start_mib": \(Footprint.mib(start.current)), "footprint_engine_open_mib": \(Footprint.mib(opened.current)), \
    "footprint_after_typing_engine_only_mib": \(Footprint.mib(engineOnly.current)), \
    "footprint_after_typing_with_panel_mib": \(Footprint.mib(typed.current)), "peak_after_typing_mib": \(Footprint.mib(typed.peak))
    """
    #if WITH_SWIFTUI
    let s = SettingsWindow(model: SettingsModel(info: nil, autosave: false), offscreen: true)
    s.window.orderFrontRegardless()
    for p in SettingsWindow.pages {
        s.select(p.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }
    let ui = Footprint.now()
    out += """
    , "footprint_with_swiftui_settings_mib": \(Footprint.mib(ui.current)), "peak_with_swiftui_settings_mib": \(Footprint.mib(ui.peak))
    """
    #endif
    print(out + "}")
}

// MARK: - main

let args = CommandLine.arguments
let app = NSApplication.shared
// strings from the source tree, in 繁體中文 unless TSUZURI_LANGUAGE says otherwise (zh-Hant, ja, en)
if let dir = ProcessInfo.processInfo.environment["TSUZURI_RESOURCES"], let b = Bundle(path: dir) {
    Strings.bundle = b
}
Strings.use(AppLanguage(rawValue: ProcessInfo.processInfo.environment["TSUZURI_LANGUAGE"] ?? "") ?? .traditionalChinese)
app.setActivationPolicy(.prohibited)
guard args.count >= 3 else {
    print("usage: harness render <dir> <model.tsz> | flow <model.tsz> | list <model.tsz> <keys>... | memtest <model.tsz> <rows.jsonl> [rows]")
    exit(2)
}
do {
    switch args[1] {
    case "render" where args.count == 4:
        Engine.modelPath = args[3]
        try render(dir: URL(fileURLWithPath: args[2]))
    case "flow":
        Engine.modelPath = args[2]
        exit(flow() ? 0 : 1)
    case "list" where args.count >= 4:
        Engine.modelPath = args[2]
        var c = Composer()
        for keys in args[3...] {
            typeKeys(&c, keys)
            _ = c.openList(perPage: 9)
            print("\(keys) → \(c.shown) | raw \(c.rawIndex.map(String.init) ?? "listed"): \(c.list)")
        }
    case "memtest" where args.count >= 4:
        Engine.modelPath = args[2]
        try memtest(rows: args[3], limit: args.count > 4 ? Int(args[4]) ?? 200 : 200)
    default:
        print("bad arguments")
        exit(2)
    }
} catch {
    print("harness: \(error.localizedDescription)")
    exit(1)
}
