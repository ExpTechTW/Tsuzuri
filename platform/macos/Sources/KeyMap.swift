// Physical keys -> the model's key tokens. Dachen zhuyin is a position layout on the US keyboard, so keys are
// read by key code, whatever keyboard layout the user has selected.
//
// Tokens are the model's key vocabulary: a-z, 0-9, space (tone 1) and
// ` - = [ ] ; ' , . / as themselves; a shifted key is "<S>" then its base key (capitals, shifted symbols);
// Shift with , . / ; ' 1 [ ] 9 0 types full-width punctuation, which the model reads as one token "<，>"
// (a setting turns that off: those keys are then "<S>" and the base key, like other shifted keys).

enum KeyMap {
    static let base: [UInt16: Character] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q",
        13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
        24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i",
        35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".",
        49: " ", 50: "`",
    ]

    static let shiftedPunct: [Character: String] = [
        ",": "，", ".": "。", "/": "？", ";": "：", "'": "、", "1": "！", "[": "「", "]": "」", "9": "（", "0": "）",
    ]

    /// Tone keys: a zhuyin syllable ends at one of them (space is tone 1).
    static let tones: Set<Character> = [" ", "3", "4", "6", "7"]

    /// The key token(s) of one key press and the text to insert if it is committed unconverted,
    /// or nil when the key is not typed into the model.
    static func token(keyCode: UInt16, shift: Bool, characters: String?, fullWidthPunct: Bool = true) -> (token: String, raw: String)? {
        guard let b = base[keyCode] else { return nil }
        if !shift {
            return (String(b), String(b))
        }
        if b == " " {
            return (" ", " ")
        }
        if fullWidthPunct, let p = shiftedPunct[b] {
            return ("<\(p)>", p)
        }
        return ("<S>\(b)", characters ?? String(b).uppercased())
    }
}
