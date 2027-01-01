//! Rules that keep junk out of the whole-output candidate list: beam hypotheses that differ from the first one
//! only in leftover keys, stray punctuation or simplified characters.
//!
//! Each rule looks at the part of a candidate that the list chooses among (one segment's text), next to the
//! first candidate kept:
//! - **Trailing junk**: punctuation, spaces and ー that no key asked for come off the end (and the rest may
//!   then repeat an earlier candidate, which the list drops).
//! - **Simplified characters**: a candidate with a simplified (or Japanese-form) character the first one does
//!   not have is dropped, unless the text around is Japanese (where 会 学 国 are the normal forms).
//! - **Leaked keys**: in Chinese or Japanese output, a candidate with more ASCII letters, digits or Dachen
//!   punctuation keys than the first one is showing keys the model did not convert (`怎ai7`, `su3好`).

use crate::tables::SIMPLIFIED;

/// What the last key press asked for at the end of the output.
#[derive(Clone, Copy, Default)]
pub(crate) struct LastPress {
    /// a full-width punctuation key (`<，>`)
    pub punct: bool,
    /// an ASCII punctuation or shifted key (`,` `.` `<S>1`)
    pub ascii_punct: bool,
    pub space: bool,
    pub dash: bool,
}

fn is_fw_punct(c: char) -> bool {
    "，。、！？；：「」『』（）《》〈〉【】…—～・‘’“”".contains(c)
}

fn is_ascii_punct(c: char) -> bool {
    c.is_ascii_punctuation()
}

/// Length in bytes of `s` without the trailing characters the last press did not ask for.
pub(crate) fn strip_junk(s: &str, last: LastPress) -> usize {
    let mut end = s.len();
    for (i, c) in s.char_indices().rev() {
        let junk = (is_fw_punct(c) && !last.punct)
            || (c == 'ー' && !last.dash)
            || (c == ' ' && !last.space)
            || (is_ascii_punct(c) && !last.ascii_punct && !last.dash);
        if !junk {
            break;
        }
        end = i;
    }
    end
}

fn is_kana(c: char) -> bool {
    matches!(c as u32, 0x3041..=0x309F | 0x30A0..=0x30FF | 0x31F0..=0x31FF)
}

fn is_han(c: char) -> bool {
    matches!(c as u32, 0x4E00..=0x9FFF | 0x3400..=0x4DBF | 0xF900..=0xFAFF | 0x20000..=0x3FFFF)
}

pub(crate) fn is_simplified(c: char) -> bool {
    SIMPLIFIED.binary_search(&(c as u32)).is_ok()
}

/// ASCII letters and digits, and the Dachen keys that are punctuation (`; , . / -`): keys left unconverted.
fn key_like(s: &str) -> usize {
    s.bytes().filter(|b| b.is_ascii_alphanumeric() || b";,./-".contains(b)).count()
}

/// Whether `cand` stays in a list whose first kept candidate is `first` (both the segment text only);
/// `japanese`: the context or the first candidate has kana.
pub(crate) fn keep(cand: &str, first: &str, japanese: bool) -> bool {
    if !japanese && cand.chars().any(|c| is_simplified(c) && !first.contains(c)) {
        return false;
    }
    let cjk = |s: &str| s.chars().any(|c| is_han(c) || is_kana(c));
    // a candidate all in ASCII is English, not keys left over (の / no)
    !(cjk(first) && cjk(cand) && key_like(cand) > key_like(first))
}

pub(crate) fn has_kana(s: &str) -> bool {
    s.chars().any(is_kana)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trailing_junk() {
        let none = LastPress::default();
        assert_eq!(&"怎麼、"[..strip_junk("怎麼、", none)], "怎麼");
        assert_eq!(&"怎麼（ "[..strip_junk("怎麼（ ", none)], "怎麼");
        assert_eq!(&"らー"[..strip_junk("らー", LastPress { dash: true, ..none })], "らー");
        assert_eq!(&"你好，"[..strip_junk("你好，", LastPress { punct: true, ..none })], "你好，");
        assert_eq!(&"hello "[..strip_junk("hello ", LastPress { space: true, ..none })], "hello ");
        assert_eq!(strip_junk("、", none), 0);
    }

    #[test]
    fn simplified_and_leaked_keys() {
        assert!(keep("怎麼", "怎麼", false));
        assert!(!keep("中国", "中國", false));
        assert!(keep("怎么", "怎麼", false)); // 么 is a Traditional character too
        assert!(keep("会社", "会社", true));
        assert!(keep("学校", "会社", true)); // Japanese: shinjitai are normal
        assert!(!keep("怎ai7", "怎麼", false));
        assert!(!keep("su3好", "你好", false));
        assert!(keep("iPhone 很好", "iPhone 很好", false));
        // English first candidate: no key rule; an English candidate after a Japanese first one stays
        assert!(keep("hello world", "hello word", false));
        assert!(keep("no", "の", true));
        // standard Traditional characters are not simplified
        assert!(keep("伙伴", "夥伴", false) && keep("新庄", "新莊", false) && keep("晒太陽", "曬太陽", false));
    }
}
