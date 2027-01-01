// One input session per client text field. Keys are converted on every press (greedy) and shown as marked
// text; ↓ opens the candidate window (Composer.swift has the rules). Settings come from Prefs and apply at once.
//
// With nothing typed, only the layout's own keys (letters, digits, punctuation) are taken; every other key goes
// to the app untouched: Tab, Return, Escape, the arrows, Page Up/Down, Home/End, Backspace (Discord and other
// Electron apps use them for their own completion). The candidate window never takes key focus.
//
// While typing: Return commits, Escape cancels, Backspace removes the last character's keys (a zhuyin syllable,
// a romaji kana, one English letter; the setting 「退格刪除整個字」 off: one key press), ←/→ (Home/End) move the cursor
// in the converted text (keys and Backspace then act there), ↓ opens candidates for the cursor position. Space
// with nothing typed inserts a space; while typing it is the tone-1 key. Command, Control and Option shortcuts
// and Tab commit first and pass through. With Caps Lock on, keys pass through unconverted (plain English)
// unless the setting says to keep converting. Held Backspace that empties the composition stops there: its
// repeats do not go on deleting committed text.
//
// Long input: the engine converts clause by clause and says when the open clause nears the model's 25
// characters (Engine.Hint). At a boundary (a tone key, a space, punctuation, a finished kana) the text is
// committed before the next typing key, which starts a new composition with the committed text as its
// context; a clause that ran out of room has its last key press taken back, the rest committed, and that
// press typed again. A composition longer than the engine's key limit is committed too.
//
// Shift punctuation is full-width (「，」「？」) when the setting is on, but half-width (`, ? ! ( )`) in terminals
// and after English: when the text before it on the line has letters or digits and no CJK characters. With
// nothing typed, such a half-width key goes to the app as it is.
//
// When the client ends the composition itself (a click elsewhere, a paste), it stops reporting marked text;
// the next key then starts afresh instead of bringing the old keys back.
//
// With the candidate window open: ↑/↓ move, ←/→ move in the horizontal layout and turn pages in the vertical
// one, Page Up/Page Down turn pages, 1–9 choose on the page, Return or Tab apply the highlighted one, Escape or
// Backspace close the window and keep what is typed (a second Escape cancels it). Any other key closes the
// window and is then handled as above.
//
// Without the window (「顯示候選窗」 off in the settings), ↓ opens the list in the marked text: ↑/↓ and ←/→
// step through the candidates in place, Return or Tab keep the one shown, Escape or Backspace go back to what
// was there; any other key keeps the one shown and is then handled as usual.

import Cocoa
import InputMethodKit

/// The settings, reloaded when the settings app saves and when an input session starts.
enum Prefs {
    private(set) static var current = TsuzuriSettings.load()

    static func start() {
        DistributedNotificationCenter.default().addObserver(forName: TsuzuriSettings.changed, object: nil, queue: .main) { _ in
            reload()
        }
    }

    static func reload() {
        current = TsuzuriSettings.load()
        Strings.use(current.language)
    }

    /// The list is shown in the marked text instead of the candidate window.
    static var inline: Bool { !current.candidatePanel }
}

@objc(TsuzuriInputController)
final class TsuzuriInputController: IMKInputController {
    private var c = Composer()
    /// What this session committed last, for clients that do not give their text.
    private var committedTail = ""
    /// The client reported the marked text at least once in this composition (so an empty report means it
    /// ended the composition itself).
    private var markedSeen = false
    /// Backspace emptied the composition: its key repeats are eaten until the key is released.
    private var eatRepeatBackspace = false
    /// Terminals get half-width punctuation.
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty",
        "com.github.wez.wezterm", "dev.warp.Warp-Stable", "co.zeit.hyper", "com.mitchellh.ghostty",
    ]
    /// One candidate window per process, created when first needed.
    private static var panel: CandidatePanel?
    /// Number keys 1–9 by key code (US positions).
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue)
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        Prefs.reload()
        c.reset()
    }

    override func deactivateServer(_ sender: Any!) {
        commitComposition(sender)
        hidePanel()
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        commit(client)
    }

    override func menu() -> NSMenu! {
        let m = NSMenu(title: "Tsuzuri")
        let settings = NSMenuItem(title: L("menu.settings"), action: #selector(showSettings(_:)), keyEquivalent: "")
        settings.target = self
        m.addItem(settings)
        let about = NSMenuItem(title: L("menu.about"), action: #selector(showAbout(_:)), keyEquivalent: "")
        about.target = self
        m.addItem(about)
        return m
    }

    @objc func showSettings(_ sender: Any?) {
        Self.openSettings(tab: "general")
    }

    @objc func showAbout(_ sender: Any?) {
        Self.openSettings(tab: "about")
    }

    /// The settings are a separate small app (Contents/Helpers), so SwiftUI never loads into this process.
    private static func openSettings(tab: String) {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Tsuzuri 設定.app")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ["--tab", tab]
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
            if let error {
                NSLog("Tsuzuri: cannot open the settings app: \(error.localizedDescription)")
                return
            }
            // an instance that was already running did not get the arguments
            DistributedNotificationCenter.default().postNotificationName(TsuzuriSettings.showTab, object: tab, userInfo: nil,
                                                                         deliverImmediately: true)
        }
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, event.type == .keyDown, let client = sender as? IMKTextInput else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let prefs = Prefs.current
        if !event.isARepeat {
            eatRepeatBackspace = false
        }
        if !c.isEmpty && markedSeen {
            let r = client.markedRange()
            if r.location == NSNotFound || r.length == 0 {
                // the client committed or dropped the marked text without telling us
                hidePanel()
                c.reset()
                markedSeen = false
            }
        }
        if c.isListOpen {
            if let handled = handleList(event, flags: flags, client: client) {
                return handled
            }
            if Prefs.inline {
                // what the marked text shows is kept
                c.choose(c.pages.selected)
            } else {
                closeList(client)
            }
        }
        let composing = !c.isEmpty
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
            || (flags.contains(.capsLock) && prefs.capsLock == .english && Self.capsLockPasses(event.keyCode)) {
            commit(client)
            return false
        }
        switch event.keyCode {
        case 51: // backspace
            guard composing else { return event.isARepeat && eatRepeatBackspace }
            c.backspace(byUnit: prefs.backspaceUnit)
            eatRepeatBackspace = c.isEmpty
            update(client)
            return true
        case 36, 76: // return, keypad enter
            guard composing else { return false }
            commit(client)
            return true
        case 53: // escape
            guard composing else { return false }
            cancel(client)
            return true
        case 125: // down: candidates
            guard composing else { return false }
            if c.openList(perPage: prefs.candidateCount) {
                showList(client)
            }
            return true
        case 126: // up
            return composing
        case 123, 124: // left, right
            guard composing else { return false }
            c.moveCursor(by: event.keyCode == 123 ? -1 : 1)
            showMarked(client)
            return true
        case 115, 119: // home, end
            guard composing else { return false }
            c.moveCursor(to: event.keyCode == 115 ? 0 : c.length)
            showMarked(client)
            return true
        default:
            break
        }
        let shift = flags.contains(.shift)
        let half = shift && prefs.shiftPunctuation && prefs.halfWidthAfterEnglish
            && KeyMap.base[event.keyCode].map { KeyMap.shiftedPunct[$0] != nil && halfWidthPunctuation(client, key: $0) } == true
        guard !flags.contains(.numericPad), !flags.contains(.function),
              let key = KeyMap.token(keyCode: event.keyCode, shift: shift, characters: event.characters,
                                     fullWidthPunct: prefs.shiftPunctuation && !half) else {
            commit(client)
            return false
        }
        if half {
            if composing, let split = c.splitPointAtCursor() {
                // inside the text: the text before the cursor and the key's character are written there, and the
                // keys after the cursor stay composing
                let written = split.text + key.raw
                let before = c.context
                client.insertText(written, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
                committedTail = String((committedTail + written).suffix(TsuzuriSettings.maxContextChars * 8))
                c.dropKeys(before: split.press, context: Self.clean(before + written, chars: prefs.contextChars))
                update(client)
                return true
            }
            // the app types the key's own character: after what is composed, which goes first
            commit(client)
            return false
        }
        if !composing && key.token == " " {
            return false
        }
        var carried: String?
        if composing && c.cursor >= c.length && (c.hint == .commitBeforeNext || mustCommitBefore(key.token)) {
            // The last characters' keys stay composing: near the length limit the last few (a word or compound
            // can run across the cut, 予約 / 注意), at the key limit an unfinished syllable's keys.
            let keep = c.hint == .commitBeforeNext ? c.takeLastUnits(Self.keptUnits) : c.takeOpenSyllable()
            carried = commitKeepingContext(client)
            if !keep.isEmpty, let ctx = carried {
                c.context = ctx
                c.typeAll(keep)
            }
            if c.isEmpty && key.token == " " {
                return false
            }
        }
        if c.isEmpty {
            c.context = carried ?? leftContext(client, chars: prefs.contextChars)
        }
        let atEnd = c.cursor >= c.length
        c.type(key)
        if c.hint == .overflow {
            overflow(client, atEnd: atEnd)
        }
        update(client)
        return true
    }

    /// The engine's row is full. At the end: commit what came before the last character's keys (a whole
    /// syllable, a kana, else one press) and type them again, so no syllable is cut. Inside the text: commit the
    /// text before the cursor and keep the rest composing, so nothing after the cursor drops. At the start of
    /// the composition nothing can go first: the key is refused with the alert sound (as a full text field
    /// does), and Return commits the composition so typing can go on.
    private func overflow(_ client: IMKTextInput, atEnd: Bool) {
        if atEnd {
            let unit = c.takeLastUnit()
            guard !unit.isEmpty else { return }
            c.context = commitKeepingContext(client)
            for k in unit { c.type(k) }
        } else if let split = c.splitAtCursor() {
            let before = c.context
            client.insertText(split.text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
            committedTail = String((committedTail + split.text).suffix(TsuzuriSettings.maxContextChars * 8))
            c.context = Self.clean(before + split.text, chars: Prefs.current.contextChars)
            for k in split.keys { c.type(k) }
        } else {
            c.backspace(byUnit: false)
            NSSound.beep()
        }
    }

    /// Commits, and returns the context for the next composition: the old context and the committed text (the
    /// client may not show the committed text yet).
    private func commitKeepingContext(_ client: IMKTextInput) -> String {
        let before = c.context
        let text = commit(client)
        return Self.clean(before + text, chars: Prefs.current.contextChars)
    }

    /// Half-width punctuation for the shifted `key` here: a terminal, else halfWidth(key:before:).
    private func halfWidthPunctuation(_ client: IMKTextInput, key: Character) -> Bool {
        if let id = client.bundleIdentifier(), Self.terminals.contains(id) {
            return true
        }
        return Self.halfWidth(key: key, before: c.isEmpty ? leftContext(client, chars: 32) : c.context + c.text)
    }

    /// Whether the shifted `key` (its base key) types half-width punctuation after `before`: a closing bracket
    /// takes the width of the one it closes; an opening bracket right after a letter or digit is code (`f(x)`,
    /// `foo{`), after a space it opens Chinese text (`hello 「你好」`); a colon right after a digit is a time or a
    /// ratio (`12:30`); else English before the insertion point (englishBefore).
    static func halfWidth(key: Character, before: String) -> Bool {
        if let closing = halfWidthBracket(closing: key, after: before) {
            return closing
        }
        let last = before.unicodeScalars.last
        if key == "9" || key == "[" {
            return last.map { $0.isASCII && $0.properties.isAlphabetic || ("0"..."9").contains($0) } == true
        }
        if key == ";", let last, ("0"..."9").contains(last) {
            return true
        }
        return englishBefore(before)
    }

    /// For a closing bracket key (Shift+0, Shift+]): whether the bracket it closes in `s` is half-width; nil for
    /// other keys or when none is open (`hello (你好)`, not `hello (你好）`).
    static func halfWidthBracket(closing key: Character, after s: String) -> Bool? {
        let pairs: [Character: (open: Set<Character>, close: Set<Character>, half: Character)] = [
            "0": (["(", "（"], [")", "）"], "("),
            "]": (["{", "「"], ["}", "」"], "{"),
        ]
        guard let p = pairs[key] else { return nil }
        var depth = 0
        for ch in s.reversed() {
            if p.close.contains(ch) {
                depth += 1
            } else if p.open.contains(ch) {
                if depth == 0 {
                    return ch == p.half
                }
                depth -= 1
            } else if ch == "\n" {
                return nil
            }
        }
        return nil
    }

    /// Caps Lock (English) lets typing keys through; Esc, Return, Backspace, Tab and the arrows keep acting on
    /// the composition.
    static func capsLockPasses(_ keyCode: UInt16) -> Bool {
        ![36, 48, 51, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126].contains(keyCode)
    }

    /// English before the insertion point: the text back to the last CJK, kana, full-width character, emoji or
    /// line break (at most 32 characters) has a letter of Latin (accents included), Greek or Cyrillic script.
    /// `我喜歡Python`, `這是 func`, `iPhone 15`, `café` and `“ok”` are English; `1` at the start of a list item and
    /// `你好 123` are not.
    static func englishBefore(_ s: String) -> Bool {
        for u in s.unicodeScalars.reversed().prefix(32) {
            if u == "\n" || u == "\r" || u.value >= 0x2E80 {
                return false
            }
            if westernLetter(u.value) {
                return true
            }
        }
        return false
    }

    static func westernLetter(_ v: UInt32) -> Bool {
        switch v {
        case 0x41...0x5A, 0x61...0x7A, 0x391...0x3C9, 0x400...0x4FF: return true
        case 0xC0...0x24F: return v != 0xD7 && v != 0xF7
        default: return false
        }
    }

    /// Keys while the candidate list is open; nil for keys that close it and then act as usual.
    private func handleList(_ event: NSEvent, flags: NSEvent.ModifierFlags, client: IMKTextInput) -> Bool? {
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
            return nil
        }
        let inline = Prefs.inline
        let horizontal = inline || Prefs.current.layout == .horizontal
        switch event.keyCode {
        case 125: c.pages.move(1)
        case 126: c.pages.move(-1)
        case 123: horizontal ? c.pages.move(-1) : c.pages.movePage(-1)
        case 124: horizontal ? c.pages.move(1) : c.pages.movePage(1)
        case 116: c.pages.movePage(-1)
        case 121: c.pages.movePage(1)
        case 36, 76, 48: // return, keypad enter, tab: apply the highlighted one
            choose(c.pages.selected, client)
            return true
        case 53, 51: // escape, backspace: close, keep what is typed
            closeList(client)
            return true
        default:
            // without the window there are no numbers to choose by: digits are keys again
            guard !inline, let n = Self.digitKeys[event.keyCode], !flags.contains(.shift) else { return nil }
            if let i = c.pages.indexOnPage(n) {
                choose(i, client)
            }
            return true
        }
        showList(client)
        return true
    }

    private func showList(_ client: IMKTextInput) {
        if Prefs.inline {
            hidePanel() // the setting may have changed while the window was open
            showMarked(client)
        } else {
            showPanel(client)
        }
    }

    private func choose(_ i: Int, _ client: IMKTextInput) {
        c.choose(i)
        hidePanel()
        showMarked(client)
    }

    private func closeList(_ client: IMKTextInput) {
        let shownInline = Prefs.inline
        c.closeList()
        hidePanel()
        if shownInline {
            showMarked(client)
        }
    }

    private func showPanel(_ client: IMKTextInput) {
        let prefs = Prefs.current
        let panel = Self.panel ?? CandidatePanel()
        Self.panel = panel
        panel.view.onClick = { [weak self] i in
            guard let self, let client = self.client(), let index = self.c.pages.indexOnPage(i + 1) else { return }
            self.choose(index, client)
        }
        let at = c.listMode == .nextChar ? Composer.utf16Offset(c.text, scalars: c.listBase.unicodeScalars.count) : 0
        panel.show(c.pages, style: CandidateStyle(layout: prefs.layout, fontSize: CGFloat(prefs.fontSize)), caret: caretRect(client, at: at))
    }

    /// The line box of marked-text character `at` in screen coordinates; .zero when the client gives nothing
    /// usable (the panel then goes to the pointer). attributes(forCharacterIndex:) first, as most input methods do;
    /// clients that leave it empty or put it at the screen's corner (reported for some Chromium and Electron
    /// builds) get a second try with firstRect, which every client has to answer for the system's own input.
    private func caretRect(_ client: IMKTextInput, at: Int) -> NSRect {
        var rect = NSRect.zero
        _ = client.attributes(forCharacterIndex: at, lineHeightRectangle: &rect)
        if Self.onScreen(rect) {
            return rect
        }
        let marked = client.markedRange()
        let start = marked.location != NSNotFound ? marked.location + at : client.selectedRange().location
        guard start != NSNotFound else { return .zero }
        rect = client.firstRect(forCharacterRange: NSRange(location: start, length: 0), actualRange: nil)
        return Self.onScreen(rect) ? rect : .zero
    }

    static func onScreen(_ r: NSRect) -> Bool {
        guard r.origin != .zero, r.minX.isFinite, r.minY.isFinite else { return false }
        return NSScreen.screens.contains { $0.frame.insetBy(dx: -2, dy: -2).contains(r.origin) }
    }

    private func hidePanel() {
        Self.panel?.hide()
    }

    /// Characters whose keys stay composing when the engine asks for a commit near its length limit.
    static let keptUnits = 3

    /// Commit before the composition outgrows the engine's key limit (the output length is the engine's hint).
    private func mustCommitBefore(_ token: String) -> Bool {
        let n = c.typed.reduce(0) { $0 + ($1.token.hasPrefix("<S>") ? 2 : 1) }
        return n + 2 > Engine.maxKeys
    }

    /// The last `chars` characters before the insertion point. A new or emptied field (insertion point 0) has
    /// none; clients that do not give their text get what this session committed.
    private func leftContext(_ client: IMKTextInput, chars: Int) -> String {
        guard chars > 0 else { return "" }
        let sel = client.selectedRange()
        if sel.location != NSNotFound {
            if sel.location == 0 {
                return ""
            }
            // twice as many UTF-16 units, so that surrogate pairs (emoji) still leave `chars` characters
            let start = max(0, sel.location - 2 * chars)
            if let s = client.attributedSubstring(from: NSRange(location: start, length: sel.location - start))?.string, !s.isEmpty {
                var t = Substring(s)
                if start > 0, t.first == "\u{FFFD}" {
                    t = t.dropFirst()
                }
                return Self.clean(String(t), chars: chars)
            }
        }
        return Self.clean(committedTail, chars: chars)
    }

    /// The last `chars` characters without NULs (a C string would end at one).
    static func clean(_ s: String, chars: Int) -> String {
        guard chars > 0 else { return "" }
        return String(s.replacingOccurrences(of: "\u{0}", with: "").suffix(chars))
    }

    private func update(_ client: IMKTextInput) {
        if c.isEmpty {
            cancel(client)
            return
        }
        showMarked(client)
    }

    /// The fixed part is underlined thick, the rest single; the caret sits at the cursor. Without the candidate
    /// window an open list shows its highlighted candidate instead, the part being chosen underlined thick.
    private func showMarked(_ client: IMKTextInput) {
        if Prefs.inline, let h = c.highlighted {
            let clause = c.highlightedClause
            let lo = Composer.utf16Offset(h, scalars: clause.lowerBound)
            let hi = Composer.utf16Offset(h, scalars: clause.upperBound)
            let end = (h as NSString).length
            let s = NSMutableAttributedString(string: h, attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue, .markedClauseSegment: 0])
            if hi > lo {
                s.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .markedClauseSegment: 1], range: NSRange(location: lo, length: hi - lo))
            }
            if end > hi {
                s.addAttribute(.markedClauseSegment, value: 2, range: NSRange(location: hi, length: end - hi))
            }
            client.setMarkedText(s, selectionRange: NSRange(location: hi, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
            noteMarked(client)
            return
        }
        let text = c.text
        let s = NSMutableAttributedString(string: text, attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue, .markedClauseSegment: 1])
        let fixed = Composer.utf16Offset(text, scalars: c.fixedLength)
        if fixed > 0 {
            s.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .markedClauseSegment: 0], range: NSRange(location: 0, length: fixed))
        }
        let caret = c.shown.isEmpty ? (text as NSString).length : Composer.utf16Offset(text, scalars: c.cursor)
        client.setMarkedText(s, selectionRange: NSRange(location: caret, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        noteMarked(client)
    }

    private func noteMarked(_ client: IMKTextInput) {
        let r = client.markedRange()
        if r.location != NSNotFound && r.length > 0 {
            markedSeen = true
        }
    }

    @discardableResult
    private func commit(_ client: IMKTextInput) -> String {
        hidePanel()
        markedSeen = false
        guard !c.isEmpty else { return "" }
        if Prefs.inline && c.isListOpen {
            // the marked text shows the highlighted candidate
            c.choose(c.pages.selected)
        }
        let text = c.text
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
        committedTail = String((committedTail + text).suffix(TsuzuriSettings.maxContextChars * 8))
        c.reset()
        return text
    }

    private func cancel(_ client: IMKTextInput) {
        hidePanel()
        markedSeen = false
        c.reset()
        client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: NSNotFound))
    }
}
