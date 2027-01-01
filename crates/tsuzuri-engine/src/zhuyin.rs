//! Dachen zhuyin on the key stream, before the model sees it: which key presses form a syllable, whether a
//! syllable exists, and three small repairs of what people type.
//!
//! - **Reading aliases**: Taiwan readings the v1 model does not know, mapped to the reading it uses. The model
//!   knows one reading per character here, so 麼 is always ㄇㄜ˙ and 著 always ㄓㄨˋ. Only readings that belong
//!   to that one character are rewritten, with the key presses kept as typed for everything else.
//!   The list comes from the Ministry of Education readings and common Taiwan usage, not from any other input
//!   method's data.
//! - **Order**: zhuyin typed in the wrong order inside a syllable (ㄛㄨˇ for ㄨㄛˇ) is put in the order
//!   initial, medial, final, when only the reordered syllable exists.
//! - **Doubled light tone**: `77` right after a syllable drops the second `7` (a key pressed twice).
//!
//! A syllable is 1–3 zhuyin keys and a tone key (space 3 4 6 7) with nothing else since the last boundary
//! (the start, a tone key, or any key that is not Dachen). Letters of a longer run are English or romaji and
//! are left alone; only the syllable count looks at the last keys of such a run.

use crate::tables::SYLLABLES;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Class {
    Initial,
    Medial,
    Final,
    Tone,
}

/// Dachen key (US position) → bopomofo code point and class.
pub(crate) fn dachen(k: u8) -> Option<(u32, Class)> {
    const KEYS: &[u8] = b"1234567890-qwertyuiopasdfghjkl;zxcvbnm,./";
    const ZHUYIN: [char; 41] = [
        'ㄅ', 'ㄉ', 'ˇ', 'ˋ', 'ㄓ', 'ˊ', '˙', 'ㄚ', 'ㄞ', 'ㄢ', 'ㄦ', 'ㄆ', 'ㄊ', 'ㄍ', 'ㄐ', 'ㄔ', 'ㄗ', 'ㄧ', 'ㄛ', 'ㄟ', 'ㄣ', 'ㄇ', 'ㄋ',
        'ㄎ', 'ㄑ', 'ㄕ', 'ㄘ', 'ㄨ', 'ㄜ', 'ㄠ', 'ㄤ', 'ㄈ', 'ㄌ', 'ㄏ', 'ㄒ', 'ㄖ', 'ㄙ', 'ㄩ', 'ㄝ', 'ㄡ', 'ㄥ',
    ];
    let i = KEYS.iter().position(|&c| c == k)?;
    let z = ZHUYIN[i] as u32;
    let class = match z {
        0x3105..=0x3119 => Class::Initial,
        0x311A..=0x3126 => Class::Final,
        0x3127..=0x3129 => Class::Medial,
        _ => Class::Tone,
    };
    Some((z, class))
}

pub(crate) fn is_tone_key(k: u8) -> bool {
    matches!(k, b' ' | b'3' | b'4' | b'6' | b'7')
}

/// A zhuyin key that is part of a syllable body (not a tone).
pub(crate) fn is_body_key(k: u8) -> bool {
    matches!(dachen(k), Some((_, c)) if c != Class::Tone)
}

fn code(body: &[u8]) -> Option<u32> {
    let mut v = 0u32;
    for &k in body {
        let (z, c) = dachen(k)?;
        if c == Class::Tone {
            return None;
        }
        v = v * 64 + (z - 0x3104);
    }
    Some(v)
}

/// Whether the keys `body` (1–3 zhuyin keys, no tone) spell a Mandarin syllable.
pub(crate) fn valid(body: &[u8]) -> bool {
    !body.is_empty() && body.len() <= 3 && code(body).is_some_and(|c| SYLLABLES.binary_search(&c).is_ok())
}

/// The body in the order initial, medial, final, when that is a syllable and the typed order is not.
pub(crate) fn reorder(body: &[u8]) -> Option<[u8; 3]> {
    if body.len() < 2 || valid(body) {
        return None;
    }
    let mut b = [0u8; 3];
    b[..body.len()].copy_from_slice(body);
    let rank = |k: u8| match dachen(k) {
        Some((_, Class::Initial)) => 0,
        Some((_, Class::Medial)) => 1,
        _ => 2,
    };
    b[..body.len()].sort_by_key(|&k| rank(k));
    // two keys of one class cannot form a syllable in any order
    if b[..body.len()].windows(2).any(|w| rank(w[0]) == rank(w[1])) {
        return None;
    }
    valid(&b[..body.len()]).then_some(b)
}

/// Taiwan readings the model does not know → the keys of the reading it uses (body and tone).
/// Each typed reading belongs to one character only, so the rewrite cannot pick another word. `english`: the
/// keys are also an English word or code (`ai7 chip`, `p4 sync`, `sk telecom`), so the caller rewrites them only
/// next to Chinese. 欸 (ㄟ) has no entry: the model has no reading for it, and ㄞ came out as the digit 9.
const ALIASES: &[(&[u8], &[u8], bool)] = &[
    (b"ai7", b"ak7", true),    // 麼 ㄇㄛ˙ → ㄇㄜ˙
    (b"5k7", b"5j4", false),   // 著 ㄓㄜ˙ → ㄓㄨˋ (v1 reads every 著 as ㄓㄨˋ)
    (b"5l6", b"5j4", false),   // 著 ㄓㄠˊ (著急, 睡著) → ㄓㄨˋ
    (b"go6", b"gjo6", false),  // 誰 ㄕㄟˊ → ㄕㄨㄟˊ
    (b"g.6", b"gj6", false),   // 熟 ㄕㄡˊ → ㄕㄨˊ
    (b"sk ", b"sk7", true),    // 呢 ㄋㄜ → ˙ㄋㄜ
    (b"p4", b"p6", true),      // 嗯 ㄣˋ → ㄣˊ
    (b"2o3", b"2k6", false),   // 得 ㄉㄟˇ → ㄉㄜˊ
    (b"5o4", b"5k4", false),   // 這 ㄓㄟˋ → ㄓㄜˋ
];

/// The reading the model uses for a typed one.
#[derive(Clone, Copy)]
pub(crate) struct Alias {
    pub keys: &'static [u8],
    pub english: bool,
}

/// The model's keys for a typed syllable (body keys and tone key), if it is a known Taiwan reading.
pub(crate) fn alias(syllable: &[u8]) -> Option<Alias> {
    ALIASES.iter().find(|a| a.0 == syllable).map(|a| Alias { keys: a.1, english: a.2 })
}

/// Whether the last keys of a run (English letters or zhuyin) end in a syllable: the count of syllables a
/// conversion must at least write looks at runs longer than three keys this way.
pub(crate) fn ends_in_syllable(run: &[u8]) -> bool {
    (1..=run.len().min(3)).any(|n| valid(&run[run.len() - n..]))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn syllables() {
        assert!(valid(b"su")); // ㄋㄧ
        assert!(valid(b"cl")); // ㄏㄠ
        assert!(valid(b"jo")); // ㄨㄟ
        assert!(valid(b"g")); // ㄕ alone
        assert!(!valid(b"d")); // ㄎ alone
        assert!(!valid(b"ok")); // ㄟㄜ
        assert!(!valid(b"abcd"));
        assert!(!valid(b""));
        assert!(!valid(b"s3")); // a tone inside
    }

    #[test]
    fn reorders_inside_a_syllable() {
        assert_eq!(reorder(b"ij"), Some(*b"ji\0")); // ㄛㄨ → ㄨㄛ
        assert_eq!(reorder(b"us"), Some(*b"su\0")); // ㄧㄋ → ㄋㄧ
        assert_eq!(reorder(b"su"), None); // already valid
        assert_eq!(reorder(b"ab"), None); // ㄇㄖ: two initials
    }

    #[test]
    fn aliases_and_runs() {
        assert_eq!(alias(b"ai7").map(|a| (a.keys, a.english)), Some((&b"ak7"[..], true)));
        assert_eq!(alias(b"go6").map(|a| a.english), Some(false));
        assert!(alias(b"ak7").is_none() && alias(b"o4").is_none());
        assert!(ends_in_syllable(b"hellosu"));
        assert!(ends_in_syllable(b"ok")); // ㄜ alone
        assert!(!ends_in_syllable(b"dd")); // ㄎㄎ, ㄎ
    }
}
