//! Backspace by unit: the keys of the last thing the output shows, not one key press, so that a wrong character
//! goes away in one press and is typed again (the front ends make it a setting, on by default).
//!
//! The keys carry no alignment to the output, so the unit is read from the last output character and the key
//! presses before it:
//! - a Han character (or zhuyin) typed in zhuyin: one Dachen syllable, the tone key (space 3 4 6 7) and the
//!   longest run of up to three keys before it that spells a syllable (in any order, as the engine repairs it);
//!   with no tone key yet, the unfinished syllable the same way. Keys before the syllable (English, digits,
//!   punctuation) stay;
//! - a Han character typed in romaji (the last key ends a kana and no tone key is among the last presses): the
//!   kanji's reading, one kana, or two when the last is a long vowel (`ou`, `uu`, `ei`, `ai`, `ii`) or ん
//!   (`toukyou` 東京 → `tou`, `nihonn` 日本 → `ni`); a doubled consonant before it goes too, as the kanji before
//!   is left without its っ (`gakkou` 学校 → `ga`);
//! - a kana: one kana's romaji (`a`, `ka`, `shi`, `tsu`, `kya`, `kwa`, `xka`, `xtsu`, `nn`; the first of a
//!   doubled consonant is a kana of its own, っ). ん is `nn`, so a vowel after an even run of `n` stands alone
//!   (`sennenn` せんえん 千円 → `senn`);
//! - anything else (English, digits, punctuation, nothing converted): one key press.
//!
//! A key press is a shifted key (`<S>` and its base key), a bracketed key (`<，>`) or one character; a press of
//! more than one token is always a unit by itself. Nothing here allocates.

use crate::split_keys;
use crate::zhuyin;

/// Key presses looked at from the end: a unit is at most four.
const LOOK: usize = 8;

/// Byte offset in `keys` where the last unit begins: Backspace by unit keeps `keys[..unit_start(keys, output)]`.
/// `output` is what the keys show now (the conversion; the keys themselves when there is none). 0 for no keys.
pub fn unit_start(keys: &str, output: &str) -> usize {
    // the last LOOK presses as byte ranges, oldest first once unrolled
    let mut ring = [(0usize, 0usize); LOOK];
    let mut n = 0usize;
    let mut pos = 0usize;
    let mut shifted = false;
    split_keys(keys, |k| {
        if shifted {
            // the base key of `<S>` belongs to the same press
            ring[(n - 1) % LOOK].1 = pos + k.len();
            shifted = false;
        } else {
            ring[n % LOOK] = (pos, pos + k.len());
            n += 1;
            shifted = k == "<S>";
        }
        pos += k.len();
    });
    if n == 0 {
        return 0;
    }
    let avail = n.min(LOOK);
    // the i-th press from the end, as its single ASCII character (None for longer presses)
    let press = |i: usize| -> Option<u8> {
        let (a, b) = ring[(n - 1 - i) % LOOK];
        (b - a == 1).then(|| keys.as_bytes()[a])
    };
    let start = |count: usize| ring[(n - count) % LOOK].0;
    let Some(last) = press(0) else { return start(1) };
    let romaji = !is_tone(last) && (is_vowel(last) || last == b'n') && (1..avail).all(|i| press(i).is_none_or(|k| !is_tone(k)));
    let count = match output.chars().next_back().map(script) {
        Some(Script::Han) if romaji => reading(&press, avail),
        Some(Script::Han) => syllable(&press, avail, last),
        Some(Script::Kana) => kana(&press, avail, 0),
        _ => 1,
    };
    start(count.clamp(1, avail))
}

#[derive(Clone, Copy, PartialEq)]
enum Script {
    Han,
    Kana,
    Other,
}

fn script(c: char) -> Script {
    match c as u32 {
        // CJK ideographs (unified, extension A, compatibility, the supplementary planes), 〇, zhuyin
        0x4E00..=0x9FFF | 0x3400..=0x4DBF | 0xF900..=0xFAFF | 0x20000..=0x3FFFF | 0x3007 | 0x3100..=0x312F | 0x31A0..=0x31BF => {
            Script::Han
        }
        // hiragana, katakana (ー included), phonetic extensions, half-width katakana
        0x3041..=0x309F | 0x30A0..=0x30FF | 0x31F0..=0x31FF | 0xFF66..=0xFF9F => Script::Kana,
        _ => Script::Other,
    }
}

fn is_tone(k: u8) -> bool {
    matches!(k, b' ' | b'3' | b'4' | b'6' | b'7')
}

/// Presses of the last Dachen syllable: the tone (if typed) and the longest body of up to three keys before it
/// that spells a syllable as typed or reordered; only the tone (or one key) when none does.
fn syllable(press: &impl Fn(usize) -> Option<u8>, avail: usize, last: u8) -> usize {
    // a light tone typed again is dropped by the engine's repair: it goes with the syllable
    let mut tone = usize::from(is_tone(last));
    if last == b'7' {
        while tone < avail && press(tone) == Some(b'7') {
            tone += 1;
        }
    }
    let mut body = [0u8; 3];
    let mut n = 0;
    while n < 3 && tone + n < avail {
        match press(tone + n) {
            Some(k) if zhuyin::is_body_key(k) => {
                body[2 - n] = k;
                n += 1;
            }
            _ => break,
        }
    }
    for len in (1..=n).rev() {
        let b = &body[3 - len..];
        if zhuyin::valid(b) || zhuyin::reorder(b).is_some() {
            return tone + len;
        }
    }
    1
}

fn is_vowel(k: u8) -> bool {
    matches!(k, b'a' | b'i' | b'u' | b'e' | b'o')
}

fn is_consonant(k: u8) -> bool {
    k.is_ascii_lowercase() && !is_vowel(k)
}

/// Presses of the kana whose romaji ends `from` presses before the last one.
fn kana(press: &impl Fn(usize) -> Option<u8>, avail: usize, from: usize) -> usize {
    let at = |i: usize| if from + i < avail { press(from + i) } else { None };
    // ん is typed `nn`: after an even run of n a vowel is a kana by itself (`nne` is んえ, `nnne` んね)
    let n_run = (1..).take_while(|&i| at(i) == Some(b'n')).count();
    match at(0) {
        Some(b'n') if at(1) == Some(b'n') => 2,
        Some(k) if is_vowel(k) && n_run > 0 && n_run % 2 == 0 => 1,
        Some(k) if is_vowel(k) => match (at(1), at(2), at(3)) {
            // xtsu, ltsu
            (Some(b's'), Some(b't'), Some(b'x' | b'l')) if k == b'u' => 4,
            // kya, nya, xya (after ん's nn, ya alone); shi, chi, thi, whi; tsu, tsa; xtu, xka, xwa; kwa, twu, gwa
            (Some(b'y'), Some(b'n'), _) if (2..).take_while(|&i| at(i) == Some(b'n')).count() % 2 == 0 => 2,
            (Some(b'y'), Some(c), _) if is_consonant(c) && c != b'y' => 3,
            (Some(b'h'), Some(b's' | b'c' | b't' | b'd' | b'w'), _) => 3,
            (Some(b's'), Some(b't'), _) => 3,
            (Some(c), Some(b'x' | b'l'), _) if is_consonant(c) => 3,
            (Some(b'w'), Some(c), _) if is_consonant(c) && c != b'w' => 3,
            (Some(c), ..) if is_consonant(c) => 2,
            _ => 1,
        },
        _ => 1,
    }
}

/// Presses of a kanji's reading typed in romaji: the last kana, and the one before it when the last lengthens
/// it (a long vowel) or is ん.
fn reading(press: &impl Fn(usize) -> Option<u8>, avail: usize) -> usize {
    let last = kana(press, avail, 0);
    if last >= avail {
        return last;
    }
    let before = kana(press, avail, last);
    let lengthens = match (press(0), press(last)) {
        (Some(b'n'), _) => true,
        (Some(b'u'), Some(b'o' | b'u')) | (Some(b'i'), Some(b'e' | b'a' | b'i')) => last == 1,
        _ => false,
    };
    let count = if lengthens && press(last).is_some_and(|k| is_vowel(k) || k == b'n') {
        (last + before).min(avail)
    } else {
        last
    };
    // the first of a doubled consonant (っ) is the end of the kanji before: without this one it is a stray key
    match (press(count - 1), count < avail) {
        (Some(c), true) if is_consonant(c) && c != b'n' && press(count) == Some(c) => count + 1,
        _ => count,
    }
}

#[cfg(test)]
mod tests {
    use super::unit_start;

    /// What Backspace by unit leaves.
    fn left<'a>(keys: &'a str, output: &str) -> &'a str {
        &keys[..unit_start(keys, output)]
    }

    #[test]
    fn zhuyin_syllables() {
        assert_eq!(left("rup wu0 wu0 fu4cp3cl3", "今天天氣很好"), "rup wu0 wu0 fu4cp3");
        assert_eq!(left("rup wu0 ", "今天"), "rup ");
        assert_eq!(left("rup ", "今"), "");
        // one key, a tone after a tone
        assert_eq!(left("su3", "你"), "");
        assert_eq!(left("a83", "嗎"), "");
        // an unfinished syllable goes as a whole
        assert_eq!(left("rup wu0 fu", "今天氣"), "rup wu0 ");
        // English before the syllable stays
        assert_eq!(left("hellosu3cl3", "hello你好"), "hellosu3");
        // the keys before the tone that spell a syllable; the rest stays
        assert_eq!(left("2ek4", "2個"), "2");
        assert_eq!(left("hellosu3", "hello你"), "hello");
        assert_eq!(left("a.cl3", "a.好"), "a.");
        assert_eq!(left("abcdefg3", "好"), "abcdef");
        // a body typed out of order, as the engine repairs it
        assert_eq!(left("su3us3", "你你"), "su3");
        // an unfinished syllable after English
        assert_eq!(left("okfu", "ok氣"), "ok");
        // a light tone typed again goes with the syllable; another tone digit after it is a digit of its own
        assert_eq!(left("ji35 2l4xk77", "我知道了"), "ji35 2l4");
        assert_eq!(left("su34", "你4"), "su3");
    }

    #[test]
    fn kanji_typed_in_romaji() {
        // the reading, not a Dachen syllable
        assert_eq!(left("toukyou", "東京"), "tou");
        assert_eq!(left("nihonn", "日本"), "ni");
        assert_eq!(left("nihonngo", "日本語"), "nihonn");
        assert_eq!(left("sennsei", "先生"), "senn");
        assert_eq!(left("yama", "山"), "ya");
        // the doubled consonant of the kanji before goes with the reading; ん is nn before a vowel
        assert_eq!(left("gakkou", "学校"), "ga");
        assert_eq!(left("kitte", "切手"), "ki");
        assert_eq!(left("sennenn", "千円"), "senn");
        assert_eq!(left("sennnenn", "千年"), "senn");
        assert_eq!(left("konnya", "今夜"), "konn");
    }

    #[test]
    fn kana_romaji() {
        assert_eq!(left("arigatou", "ありがとう"), "arigato");
        assert_eq!(left("arigato", "ありがと"), "ariga");
        assert_eq!(left("sushi", "すし"), "su");
        assert_eq!(left("tsu", "つ"), "");
        assert_eq!(left("kyou", "きょう"), "kyo");
        assert_eq!(left("kyo", "きょ"), "");
        assert_eq!(left("kitte", "きって"), "kit");
        assert_eq!(left("konn", "こん"), "ko");
        assert_eq!(left("konne", "こんえ"), "konn");
        assert_eq!(left("kone", "こね"), "ko");
        assert_eq!(left("konnne", "こんね"), "konn");
        assert_eq!(left("konnya", "こんや"), "konn");
        assert_eq!(left("nya", "にゃ"), "");
        assert_eq!(left("konnnya", "こんにゃ"), "konn");
        assert_eq!(left("kon", "こん"), "ko");
        assert_eq!(left("ra-", "らー"), "ra");
        assert_eq!(left("xtu", "っ"), "");
        assert_eq!(left("a", "あ"), "");
        // w as the second consonant, small kana with x / l
        for (keys, out) in [
            ("atwu", "アトゥ"), ("adwu", "アドゥ"), ("akwa", "アクァ"), ("agwa", "アグァ"), ("aswi", "アスィ"),
            ("azwi", "アズィ"), ("axka", "アヵ"), ("axke", "アヶ"), ("axwa", "アゎ"), ("alwa", "アゎ"),
            ("axtsu", "アっ"), ("altsu", "アっ"), ("akwi", "アクィ"), ("akwe", "アクェ"), ("akwo", "アクォ"),
        ] {
            assert_eq!(left(keys, out), "a", "{keys}");
        }
    }

    #[test]
    fn one_press_otherwise() {
        assert_eq!(left("hello", "hello"), "hell");
        assert_eq!(left("hello ", "hello "), "hello");
        assert_eq!(left("arigadou", ""), "arigado");
        // a shifted key and a bracketed key are one press each, whatever the output
        assert_eq!(left("su3<S>a", "你A"), "su3");
        assert_eq!(left("su3cl3<，>", "你好，"), "su3cl3");
        assert_eq!(left("<S>h<S>i", "HI"), "<S>h");
        // a shifted key before a syllable is not part of it
        assert_eq!(left("<S>acl3", "A好"), "<S>a");
        assert_eq!(left("", "x"), "");
    }

    #[test]
    fn long_rows() {
        // more presses than the look-back keeps
        let keys = "rup wu0 wu0 fu4cp3cl3rup wu0 wu0 fu4cp3cl3";
        assert_eq!(left(keys, "今天天氣很好今天天氣很好"), &keys[..keys.len() - 3]);
    }
}
