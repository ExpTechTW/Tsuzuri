// What is being typed, apart from InputMethodKit: the key presses, the conversion, the part the user fixed by
// choosing candidates, the cursor in the converted text and the open candidate list. The input controller maps
// key events onto it; the harness drives it headlessly to check the key flows.
//
// Candidates:
// - With the cursor at the end, the list holds whole outputs (beam search) after the fixed part. Choosing one
//   fixes all of it.
// - With the cursor inside the text, the list holds the likeliest characters at the cursor, each completed
//   greedily. Choosing one fixes the text before the cursor and that character; the model continues after it.
// - The whole-output list always ends with the keys as typed, unconverted ("原字": English the model converted,
//   a misspelt romaji word), unless a candidate already equals them; when the list is full it takes the last
//   candidate's place. Choosing it fixes that text like any whole output. The next-character list has no such
//   entry (move the cursor to the end for it). platform/linux and platform/windows follow the same rule.
// - Without the candidate window (a setting), the highlighted candidate stands in the marked text itself
//   (`highlighted`, `highlightedClause`) while the list is open.
// The fixed part stays until the text is committed or cancelled: further keys only extend the output after it.
// A whole output (or the keys as typed) chosen from the list is a choice for the keys typed so far
// (Engine.Choice): later keys are converted as new text after it, so nothing typed afterwards is swallowed.
// Backspace takes back one key press, or (a setting, on by default) the keys of the last character shown: a
// zhuyin syllable, a romaji kana, else one press (Engine.unitStart, the engine's rule). Backspace that removes
// a key typed before the last choice drops the fixed part (the keys no longer match it).
//
// The cursor is a real insertion point after the fixed part: keys typed there go in before the keys of the
// character after the cursor, and Backspace takes back the keys of the character before it. Where the cursor
// was put, the keys of each character are found by walking the units back from the end (Engine.unitStart);
// when they do not line up with the characters (or the cursor is inside the fixed part), Backspace only moves
// the cursor to the end and keys are added at the end. Once keys go in there, the composer keeps that press
// (`insertAt`) until the cursor is moved: an unfinished syllable has no character of its own, so the cursor is
// not found again from the characters but shown before the characters that followed it.
//
// After each conversion `hint` says whether the engine's row is near or past its length limit
// (Engine.Hint); the input controller commits then (InputController.swift).

import Foundation

struct Composer {
    typealias Key = (token: String, raw: String)

    /// One element per key press: its token(s) and its unconverted text.
    private(set) var typed: [Key] = []
    /// The conversion; starts with `fixed`. Empty without a model.
    private(set) var shown = ""
    /// Output the user chose; the model continues after it.
    private(set) var fixed = ""
    /// Key presses typed when `fixed` was chosen.
    private(set) var fixedKeys = 0
    /// The whole choice at the start of `fixed` (none after a next-character choice inside it).
    private(set) var choice = Engine.Choice()
    /// What the engine said after the last conversion.
    private(set) var hint = Engine.Hint.none
    /// Cursor in `shown`, in characters (Unicode scalars, as the model's characters are).
    private(set) var cursor = 0
    /// The text left of the insertion point, taken when the first key is typed.
    var context = ""
    /// While keys are typed inside the text: the press before which the next key goes, and the characters after
    /// the cursor when that began.
    private var insertAt: Int?
    private var tail = 0

    /// The open candidate list: whole outputs, each starting with `listBase` (but the raw entry).
    private(set) var list: [String] = []
    /// Index in `list` of the keys as typed, when the list has that entry.
    private(set) var rawIndex: Int?
    private(set) var listMode = Engine.Mode.sentence
    private(set) var listBase = ""
    /// The choice the open list was made with.
    private var listChoice = Engine.Choice()
    /// Characters at the start of every listed whole output that the window leaves out (the clauses before the
    /// one being chosen, at least the base).
    private(set) var listStrip = 0
    var pages = CandidatePages()
    /// After a whole-output choice, and until the next key, reopening lists the same outputs again.
    private var sentenceBase: (text: String, choice: Engine.Choice)?

    var isEmpty: Bool { typed.isEmpty }
    var isListOpen: Bool { !list.isEmpty }
    var keys: String { typed.map(\.token).joined() }
    var raw: String { typed.map(\.raw).joined() }
    /// The marked text.
    var text: String { shown.isEmpty ? raw : shown }
    var length: Int { shown.unicodeScalars.count }
    /// Characters of `fixed` at the start of `shown`.
    var fixedLength: Int { shown.isEmpty ? 0 : fixed.unicodeScalars.count }

    /// The highlighted candidate of the open list; nil when no list is open.
    var highlighted: String? { list.indices.contains(pages.selected) ? list[pages.selected] : nil }

    /// The characters of the highlighted candidate that the list chooses among: from the list's base to the end
    /// (whole outputs; all of the raw entry), or the one character after the base (next characters).
    var highlightedClause: Range<Int> {
        guard let h = highlighted else { return 0..<0 }
        let n = h.unicodeScalars.count
        if pages.selected == rawIndex { return 0..<n }
        let base = min(listBase.unicodeScalars.count, n)
        return listMode == .sentence ? min(listStrip, n)..<n : base..<min(base + 1, n)
    }

    static func prefix(_ s: String, _ n: Int) -> String {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: s.unicodeScalars.prefix(n))
        return String(v)
    }

    static func utf16Offset(_ s: String, scalars n: Int) -> Int {
        s.unicodeScalars.prefix(n).reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
    }

    /// Adds a key press at the cursor (at the end when the cursor is there or the keys do not line up).
    mutating func type(_ key: Key) {
        sentenceBase = nil
        if let at = insertAt ?? (cursor < length ? pressIndex(before: cursor) ?? pressEnding(chars: cursor) : nil) {
            if insertAt == nil {
                tail = length - cursor
            }
            typed.insert(key, at: at)
            convert(cursorAtPress: at + 1)
        } else {
            typed.append(key)
            convert()
        }
    }

    /// Takes back the keys of the character before the cursor (`byUnit`), or the last key press before it.
    mutating func backspace(byUnit: Bool = false) {
        guard !typed.isEmpty else { return }
        sentenceBase = nil
        if let at = insertAt, at > fixedKeys {
            var start = at - 1
            if byUnit {
                let offsets = pressOffsets
                let keep = Engine.unitStart(keys: String(decoding: Array(keys.utf8)[..<offsets[at]], as: UTF8.self),
                                            output: Self.prefix(shown, cursor))
                start = max(fixedKeys, min(at - 1, offsets.firstIndex { $0 >= keep } ?? at - 1))
            }
            typed.removeSubrange(start..<at)
            convert(cursorAtPress: start)
            return
        }
        if cursor < length {
            guard cursor > 0 else { return } // nothing before the cursor: nothing to take back
            tail = length - cursor
            guard cursor > fixedLength, let end = alignedPress(chars: cursor) else {
                // the characters do not line up with units: the keys before the cursor come from conversions
                if cursor > fixedLength, let end = pressEnding(chars: cursor), end > fixedKeys {
                    let offsets = pressOffsets
                    let keep = Engine.unitStart(keys: String(decoding: Array(keys.utf8)[..<offsets[end]], as: UTF8.self),
                                                output: Self.prefix(shown, cursor))
                    let start = byUnit ? max(fixedKeys, min(end - 1, offsets.firstIndex { $0 >= keep } ?? end - 1)) : end - 1
                    typed.removeSubrange(start..<end)
                    dropStaleChoice()
                    convert(cursorAtPress: start)
                    return
                }
                // right after the fixed part, or no press found: the cursor goes to the end, so that the next
                // press deletes there and Backspace never does nothing
                cursor = length
                insertAt = nil
                return
            }
            let start = byUnit ? (alignedPress(chars: cursor - 1) ?? end - 1) : end - 1
            guard start >= 0, start < end else { return }
            typed.removeSubrange(start..<end)
            dropStaleChoice()
            convert(cursorAtPress: start)
            return
        }
        let before = keys
        if byUnit {
            let keep = Engine.unitStart(keys: keys, output: text)
            var n = keys.utf8.count
            repeat {
                n -= typed.removeLast().token.utf8.count
            } while n > keep && !typed.isEmpty
        } else {
            typed.removeLast()
        }
        shrinkChoice(keysBefore: before)
        convert()
    }

    /// Backspace into the keys of a whole choice: it loses its last character and that character's keys, and
    /// the keys left after them are converted after it; any other choice the keys no longer match is dropped.
    private mutating func shrinkChoice(keysBefore: String) {
        guard typed.count < fixedKeys else { return }
        if choice.keys > 0, choice.text == fixed.utf8.count, choice.keys <= keysBefore.utf8.count {
            let chosen = String(decoding: keysBefore.utf8.prefix(choice.keys), as: UTF8.self)
            let u = Engine.unitStart(keys: chosen, output: fixed)
            var scalars = fixed.unicodeScalars
            scalars.removeLast()
            let rest = String(scalars)
            // the presses that make up the u bytes (u falls between presses)
            var bytes = 0
            var presses = 0
            while presses < typed.count && bytes < u {
                bytes += typed[presses].token.utf8.count
                presses += 1
            }
            if u > 0, !rest.isEmpty, bytes == u {
                fixed = rest
                choice = Engine.Choice(keys: u, text: rest.utf8.count)
                fixedKeys = presses
                return
            }
        }
        dropStaleChoice()
    }

    /// Backspace over a key typed before the last choice drops it (the keys no longer match it); a whole choice
    /// under the characters chosen after it stays while its keys do.
    private mutating func dropStaleChoice() {
        guard typed.count < fixedKeys else { return }
        let offsets = pressOffsets
        if choice.keys > 0, choice.text < fixed.utf8.count, let p = offsets.firstIndex(of: choice.keys), p <= typed.count {
            fixed = String(decoding: fixed.utf8.prefix(choice.text), as: UTF8.self)
            fixedKeys = p
            return
        }
        fixed = ""
        fixedKeys = 0
        choice = Engine.Choice()
    }

    /// Converts the keys; the cursor goes to the end, or stays inside the text with the next key going in
    /// before press `p` (in front of the `tail` characters that followed it).
    private mutating func convert(cursorAtPress p: Int? = nil) {
        insertAt = p
        if typed.isEmpty {
            shown = ""
            hint = .none
            cursor = 0
            insertAt = nil
            return
        }
        shown = Engine.convert(context: context, keys: keys, fixed: fixed, choice: fixed.isEmpty ? Engine.Choice() : choice)
        hint = Engine.hint
        cursor = p == nil ? length : min(max(fixedLength, length - tail), length)
    }

    /// Takes back the keys of the last character shown (Engine.unitStart) and returns them, so the text before
    /// them can be committed when the engine's row is full; [] when they are all the keys.
    mutating func takeLastUnit() -> [Key] {
        let keep = Engine.unitStart(keys: keys, output: text)
        let offsets = pressOffsets
        guard let u = offsets.firstIndex(where: { $0 >= keep }) else { return [] }
        let p = withOpenSyllable(u, end: typed.count, floor: max(fixedKeys, 1))
        guard p > 0, p < typed.count else { return [] }
        let unit = Array(typed[p...])
        typed.removeSubrange(p...)
        dropStaleChoice()
        convert()
        return unit
    }

    /// Takes back the keys of the last `n` characters shown (fewer when the keys run out: at least one press
    /// stays) and returns them in typing order.
    mutating func takeLastUnits(_ n: Int) -> [Key] {
        // walk the units back from the end on the text shown, as charStarts does: one conversion at the end
        let offsets = pressOffsets
        let all = Array(keys.utf8)
        var scalars = Array(text.unicodeScalars)
        var presses = typed.count
        for _ in 0..<n where scalars.count > fixedLength && presses > 1 {
            var out = String.UnicodeScalarView()
            out.append(contentsOf: scalars)
            let keep = Engine.unitStart(keys: String(decoding: all[..<offsets[presses]], as: UTF8.self), output: String(out))
            guard let p = offsets.firstIndex(where: { $0 >= keep }), p > 0, p < presses, p >= fixedKeys else { break }
            presses = p
            scalars.removeLast()
        }
        guard presses < typed.count else { return [] }
        let back = Array(typed[presses...])
        typed.removeSubrange(presses...)
        dropStaleChoice()
        convert()
        return back
    }

    /// Types `keys` at the end with one conversion.
    mutating func typeAll(_ keys: [Key]) {
        guard !keys.isEmpty else { return }
        sentenceBase = nil
        typed.append(contentsOf: keys)
        convert()
    }

    /// Takes back the keys typed since the last tone, space or punctuation (up to three: an unfinished
    /// syllable) and returns them; [] when the keys end at such a key or they are all the keys.
    mutating func takeOpenSyllable() -> [Key] {
        var n = 0
        while n < 3 && n + 1 < typed.count {
            let t = typed[typed.count - 1 - n].token
            guard t.count == 1, let ch = t.first, !KeyMap.tones.contains(ch) else { break }
            n += 1
        }
        guard n > 0 else { return [] }
        let open = Array(typed.suffix(n))
        typed.removeLast(n)
        dropStaleChoice()
        convert()
        return open
    }

    /// With keys going in inside the text: takes back the keys of the character before the cursor and returns
    /// the text before it and those keys; the keys after the cursor stay, with the cursor at their start. The
    /// caller commits the text and types the keys again, so a full row splits at the cursor and nothing after
    /// it is lost. Nil when the cursor is not after the fixed part or nothing comes before the keys.
    mutating func splitAtCursor() -> (text: String, keys: [Key])? {
        guard let at = insertAt, at > fixedKeys, cursor >= fixedLength else { return nil }
        // the keys before the cursor on their own: the full row's text can be cut or garbled there
        let before = typed[..<at].map(\.token).joined()
        let offsets = pressOffsets
        let keep = Engine.unitStart(keys: before, output: String(String.UnicodeScalarView(prefixText(at))))
        let start = withOpenSyllable(max(fixedKeys, min(at - 1, offsets.firstIndex { $0 >= keep } ?? at - 1)), end: at,
                                     floor: max(fixedKeys, 1))
        guard start > 0 else { return nil }
        let head = String(String.UnicodeScalarView(prefixText(start)))
        guard !head.isEmpty else { return nil }
        let unit = Array(typed[start..<at])
        tail = length - cursor
        typed.removeSubrange(0..<at)
        fixed = ""
        fixedKeys = 0
        choice = Engine.Choice()
        convert(cursorAtPress: 0)
        return (head, unit)
    }

    /// `start`, or earlier when the presses before `end` are an unfinished syllable (one key each, no tone key, up
    /// to three, not before `floor`): a full row gives back the keys of a syllable whole, also before the model
    /// shows it converted (`你好你cl` → `cl`).
    private func withOpenSyllable(_ start: Int, end: Int, floor: Int) -> Int {
        var s = end
        while s > floor && end - s < 3 {
            let t = typed[s - 1].token
            guard t.count == 1, let ch = t.first, !KeyMap.tones.contains(ch) else { break }
            s -= 1
        }
        return min(start, s)
    }

    /// The text before the cursor and the first press after it, when the composition can be split there for a
    /// key the application types at the cursor: the cursor inside the text and not in the fixed part.
    func splitPointAtCursor() -> (text: String, press: Int)? {
        guard cursor > 0, cursor < length, cursor >= fixedLength,
              let at = insertAt ?? pressIndex(before: cursor) ?? pressEnding(chars: cursor), at >= fixedKeys, at < typed.count
        else { return nil }
        return (Self.prefix(shown, cursor), at)
    }

    /// Drops the keys before press `at` (their text was written) and converts the rest after `context`, with the
    /// cursor at their start.
    mutating func dropKeys(before at: Int, context newContext: String) {
        tail = length - cursor
        typed.removeSubrange(0..<at)
        fixed = ""
        fixedKeys = 0
        choice = Engine.Choice()
        sentenceBase = nil
        context = newContext
        convert(cursorAtPress: 0)
    }

    /// Byte offsets in `keys` where each press starts, and the end.
    private var pressOffsets: [Int] {
        var o = [0]
        for k in typed { o.append(o[o.count - 1] + k.token.utf8.count) }
        return o
    }

    /// The press where the keys of each character after the fixed part start, found by walking the units back
    /// from the end (Engine.unitStart); nil when they do not line up with the characters.
    private func charStarts() -> [Int]? {
        let scalars = Array(shown.unicodeScalars)
        let from = fixedLength
        guard !shown.isEmpty, from <= scalars.count else { return nil }
        let offsets = pressOffsets
        let all = Array(keys.utf8)
        var presses = typed.count
        var starts: [Int] = []
        var n = scalars.count
        while n > from {
            guard presses > fixedKeys else { return nil }
            var out = String.UnicodeScalarView()
            out.append(contentsOf: scalars[..<n])
            let keep = Engine.unitStart(keys: String(decoding: all[..<offsets[presses]], as: UTF8.self), output: String(out))
            guard let p = offsets.firstIndex(of: keep), p < presses, p >= fixedKeys else { return nil }
            starts.append(p)
            presses = p
            n -= 1
        }
        return starts.reversed()
    }

    /// Where the keys of the first `chars` characters end when the characters do not line up with units: the
    /// fewest leading presses whose conversion has that many characters (a few conversions); nil when even all
    /// the keys have fewer.
    private func pressEnding(chars: Int) -> Int? {
        guard chars >= fixedLength, !typed.isEmpty else { return nil }
        let offsets = pressOffsets
        let all = Array(keys.utf8)
        func count(_ p: Int) -> Int {
            let k = String(decoding: all[..<offsets[p]], as: UTF8.self)
            return Engine.convert(context: context, keys: k, fixed: fixed, choice: fixed.isEmpty ? Engine.Choice() : choice).unicodeScalars.count
        }
        var lo = max(fixedKeys, 1)
        var hi = typed.count
        guard count(hi) >= chars else { return nil }
        while lo < hi {
            let mid = (lo + hi) / 2
            if count(mid) >= chars { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    /// The press before which keys typed with the cursor in front of character `i` go.
    private func pressIndex(before i: Int) -> Int? {
        alignedPress(chars: i)
    }

    /// The press where the keys of the first `chars` characters end, from the unit walk (charStarts); nil when the
    /// walk fails. The walk counts one kana for a kanji typed in romaji (two with a long vowel or ん), so a kanji
    /// of more kana (学 gaku) shifts it: a press whose keys alone convert to another count of characters is
    /// replaced by convertedEnding. Keys that end halfway through a kana (the first of a doubled consonant) show
    /// as typed and cannot be judged that way.
    private func alignedPress(chars: Int) -> Int? {
        guard chars >= fixedLength else { return nil }
        if chars == fixedLength {
            return fixedKeys
        }
        guard let starts = charStarts() else { return nil }
        let k = chars - fixedLength
        guard k < starts.count else { return typed.count }
        let p = starts[k]
        if p <= fixedKeys {
            return p
        }
        let t = prefixText(p)
        if t.count == chars || t.last.map({ $0.isASCII && $0.properties.isAlphabetic }) == true {
            return p
        }
        return convertedEnding(chars: chars) ?? p
    }

    /// The last press (from the first with that many) whose keys alone convert to exactly `chars` characters, the
    /// last of them converted; nil when there is none.
    private func convertedEnding(chars: Int) -> Int? {
        guard let lo = pressEnding(chars: chars) else { return nil }
        var best: Int?
        for p in lo...typed.count {
            let t = prefixText(p)
            if t.count == chars && t.last.map({ !$0.isASCII }) == true {
                best = p
            } else if best != nil && t.count > chars {
                break
            }
        }
        return best
    }

    /// The conversion of the first `p` presses alone (with the fixed part).
    private func prefixText(_ p: Int) -> [Unicode.Scalar] {
        let k = typed[..<p].map(\.token).joined()
        return Array(Engine.convert(context: context, keys: k, fixed: fixed, choice: fixed.isEmpty ? Engine.Choice() : choice).unicodeScalars)
    }

    mutating func moveCursor(by n: Int) {
        cursor = min(max(0, cursor + n), length)
        insertAt = nil
    }

    mutating func moveCursor(to n: Int) {
        cursor = min(max(0, n), length)
        insertAt = nil
    }

    /// Opens the candidates for the cursor position; false when there are none.
    mutating func openList(perPage: Int) -> Bool {
        guard !shown.isEmpty else { return false }
        let mode: Engine.Mode
        let base: String
        var ch = fixed.isEmpty ? Engine.Choice() : choice
        if cursor >= length {
            mode = .sentence
            base = sentenceBase?.text ?? fixed
            ch = sentenceBase?.choice ?? ch
        } else {
            mode = .nextChar
            base = Self.prefix(shown, cursor)
            // the choice holds when the base takes all of it
            if base.utf8.count < ch.text { ch = Engine.Choice() }
            // the engine keeps at most maxFixed characters of the base's last clause: a longer one (inside a long
            // raw choice) would be cut, so there is no next-character list there
            if Self.lastClause(base) > Engine.maxFixed { return false }
        }
        let limit = Int(tsz_max_candidates())
        var found = Engine.candidates(context: context, keys: keys, fixed: base, choice: ch, mode: mode, n: limit)
        guard !found.isEmpty else { return false }
        let rawAt = mode == .sentence ? Self.addRaw(raw, to: &found, max: limit) : nil
        list = found
        rawIndex = rawAt
        listMode = mode
        listBase = base
        listChoice = ch
        let n = base.unicodeScalars.count
        listStrip = mode == .sentence ? Self.sharedClauses(found.enumerated().filter { $0.offset != rawAt }.map(\.element), atLeast: n) : n
        // highlight what is shown now
        var selected = 0
        switch mode {
        case .sentence:
            selected = found.firstIndex(of: shown) ?? 0
        case .nextChar:
            let here = Array(shown.unicodeScalars).dropFirst(n).first
            selected = found.firstIndex { Array($0.unicodeScalars).dropFirst(n).first == here } ?? 0
        }
        let strip = listStrip
        let items = found.enumerated().map { i, c in i == rawAt ? CandidateItem.raw(c) : Self.item(c, base: mode == .sentence ? strip : n, mode: mode) }
        pages = CandidatePages(all: items, perPage: max(1, perPage), selected: selected)
        return true
    }

    /// Characters after the last clause punctuation of `s`.
    static func lastClause(_ s: String) -> Int {
        let marks: Set<Unicode.Scalar> = ["，", "。", "、", "！", "？", "；", "："]
        return s.unicodeScalars.reversed().prefix { !marks.contains($0) }.count
    }

    /// Characters that every whole output starts with up to the end of a clause (its punctuation): the window
    /// lists only what differs. At least `n`, and never a whole candidate.
    static func sharedClauses(_ list: [String], atLeast n: Int) -> Int {
        let all = list.map { Array($0.unicodeScalars) }
        guard let first = all.first, all.count > 1 else { return n }
        var common = first.count
        for c in all.dropFirst() {
            common = min(common, zip(first, c).prefix { $0 == $1 }.count)
        }
        common = min(common, (all.map(\.count).min() ?? 1) - 1)
        let ends: Set<Unicode.Scalar> = ["，", "、", "；", "：", "。", "！", "？", "」", "』", "）", "》", "〉", "】", "”", "’", "!", "?", ":", " "]
        var cut = n
        var i = n
        while i < common {
            if ends.contains(first[i]) { cut = i + 1 }
            i += 1
        }
        return cut
    }

    /// Puts the keys as typed at the end of a whole-output list (moved there when the engine listed them), in
    /// place of the last candidate when the list already has `max` entries. Returns the entry's index, nil when
    /// not added. (The highlight follows what the composition shows, wherever it is.)
    static func addRaw(_ raw: String, to list: inout [String], max: Int) -> Int? {
        guard !raw.isEmpty, max > 0 else { return nil }
        list.removeAll { $0 == raw }
        if list.count >= max {
            list[list.count - 1] = raw
        } else {
            list.append(raw)
        }
        return list.count - 1
    }

    /// How a candidate is listed: whole outputs without the common fixed part; next characters with the
    /// greedy rest as a hint.
    static func item(_ candidate: String, base n: Int, mode: Engine.Mode) -> CandidateItem {
        let rest = Array(candidate.unicodeScalars.dropFirst(n))
        func string(_ s: ArraySlice<Unicode.Scalar>) -> String {
            var v = String.UnicodeScalarView()
            v.append(contentsOf: s)
            return String(v)
        }
        switch mode {
        case .sentence:
            return CandidateItem(text: rest.isEmpty ? candidate : string(rest[...]))
        case .nextChar:
            guard let first = rest.first else { return CandidateItem(text: candidate) }
            let more = rest.dropFirst()
            let hint = more.count > 10 ? string(more.prefix(9)) + "…" : string(more)
            return CandidateItem(text: String(first), hint: hint)
        }
    }

    /// Chooses candidate `i` of the open list and closes it.
    mutating func choose(_ i: Int) {
        guard list.indices.contains(i) else { return }
        let c = list[i]
        switch listMode {
        case .sentence:
            // a whole choice for every key typed so far
            fixed = c
            choice = Engine.Choice(keys: keys.utf8.count, text: c.utf8.count)
            sentenceBase = (listBase, listChoice)
            shown = c
            cursor = length
        case .nextChar:
            // the text through the chosen character, or through the first character that differs from what was
            // shown when the one at the cursor is the same (inside punctuation)
            let old = Array(shown.unicodeScalars)
            let new = Array(c.unicodeScalars)
            let base = listBase.unicodeScalars.count
            let differs = (base..<min(old.count, new.count)).first { old[$0] != new[$0] } ?? base
            let n = min(max(base, differs) + 1, new.count)
            // the keys of the fixed characters: the ones after them stay free to edit
            let starts = charStarts()
            fixedKeys = starts.map { (0..<$0.count).contains(n - fixedLength) ? $0[n - fixedLength] : typed.count } ?? typed.count
            fixed = Self.prefix(c, n)
            choice = listChoice
            sentenceBase = nil
            shown = c
            cursor = min(n, length)
            insertAt = nil
            closeList()
            return
        }
        fixedKeys = typed.count
        insertAt = nil
        closeList()
    }

    mutating func closeList() {
        list = []
        rawIndex = nil
        listStrip = 0
        pages = CandidatePages()
    }

    mutating func reset() {
        typed = []
        shown = ""
        fixed = ""
        fixedKeys = 0
        choice = Engine.Choice()
        hint = .none
        cursor = 0
        insertAt = nil
        tail = 0
        sentenceBase = nil
        closeList()
    }
}
