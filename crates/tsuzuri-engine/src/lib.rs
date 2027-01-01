//! The Tsuzuri conversion engine: the text left of the cursor and the keys typed so far in, the converted text
//! out.
//!
//! A conversion row is `<ctx> context <key> key tokens <out>`, then the model writes characters until `<eos>`
//! (the same prefix as the reference implementation). Keys are split by the pattern `<[^<>]+>|.`: a bracketed
//! name such as `<S>` or `<，>` is one key, anything else one character per key.
//!
//! **Segments.** The model converts one clause per row and stops after the first clause punctuation
//! (，、；：。！？ and closing brackets after them; `! ? :` and a space in English). So the engine cuts the keys
//! after clause punctuation and converts clause by clause, each with the text before it (the context, then the
//! clauses already converted) as its left context. Key presses that are only punctuation (`<！><？>`) and spaces at the start of a clause
//! are written as they are. A clause's output always ends with its punctuation. Clauses before the last one
//! are kept from the previous call while their keys stay the same, so a keystroke costs one conversion.
//!
//! **Fixed output.** Text the user chose is `fixed`, a prefix of the output. A [`Choice`] says that its start
//! is a whole choice for the first keys (a whole output or the keys as typed picked from the list): those keys
//! are written as chosen and later keys start a new clause after it. The rest of `fixed` is split over the
//! clauses at their punctuation: whole clauses are written as fixed, and the model continues the clause where
//! it ends ([`Engine::convert_at`]).
//!
//! **Each row.** Each keystroke changes only the end of the last row, so the engine keeps the model state of
//! the previous call, cuts it back to the longest common prefix of token ids, and feeds only what is new.
//! Before the model, the keys get small repairs ([`zhuyin`]: Taiwan readings the model does not know, zhuyin
//! typed out of order, a doubled light tone), and a row with `n` complete zhuyin syllables writes at least `n`
//! characters before it may stop (a syllable never vanishes).
//!
//! **Length.** One row writes at most `max_out` (25) characters. [`Engine::status`] says when the last row
//! is near or past that, so that the input method commits at a word or syllable boundary before text is cut.
//!
//! Candidates come in two kinds ([`Mode`]): whole outputs of the last clause from a beam search, filtered
//! ([`filter`]), or the most likely next characters at the end of the fixed part, each completed greedily.
//!
//! Converting does not allocate once the engine is built (tested in `tests/alloc.rs`): the caller passes an
//! output `String` with room for [`OUT_BYTES`], and [`Candidates`] holds its own buffers.
//!
//! Backspace by unit ([`unit_start`]) says how many key presses the last character of the output took, so a
//! front end can take a whole syllable or kana back in one press.

use std::collections::HashMap;
use std::path::Path;

use tsuzuri_model::forward::{CTX, EOS, KEY, OUT, SPECIALS, UNK};
use tsuzuri_model::{Beam, Model, State};

mod filter;
mod tables;
mod units;
mod zhuyin;
pub use units::unit_start;

/// Longest row the model reads (tokens): prefix and output stay within it.
pub const MAX_ROW: usize = 192;
/// Context characters given to the model by default: the model reads at most 32 characters of left context, and
/// longer context makes conversions worse. `tsuzuri info` reports it as `context_chars`, which the macOS settings
/// app uses as the upper limit.
pub const CONTEXT_CHARS: usize = 32;
/// Bytes a whole conversion (all clauses) can take; longer output is cut at a character boundary.
pub const OUT_BYTES: usize = 1024;
/// Hypotheses the beam search keeps per step.
pub const BEAM_WIDTH: usize = 6;
/// Most candidates one call returns (one page of the candidate window).
pub const MAX_CANDIDATES: usize = 9;
/// Key tokens one call reads; later ones are ignored (the input methods commit long before).
pub const MAX_TOKENS: usize = 512;
/// Characters short of `max_out` at which the last row asks to be committed at the next boundary.
pub const SOFT_MARGIN: usize = 5;
/// Clauses one call splits the keys into; the last one takes the rest.
const MAX_SEGS: usize = 64;
/// Bytes of keys and text the clause memo keeps.
const MEMO_BYTES: usize = 8192;

/// What [`Engine::candidates`] lists.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    /// Whole outputs (after the fixed part), best first, from a beam search.
    Sentence,
    /// The most likely next characters after the fixed part, each followed by its greedy completion; all
    /// candidates differ in their first new character.
    NextChar,
}

/// A whole choice at the start of the fixed text ([`Engine::convert_at`]).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Choice {
    /// Bytes of the keys it covers; ignored unless they end at a key boundary.
    pub keys: usize,
    /// Bytes of the fixed text that it is; the rest of the fixed text continues the output after it.
    pub text: usize,
}

impl Choice {
    /// No whole choice: the fixed text is only a prefix of the output.
    pub const NONE: Choice = Choice { keys: 0, text: 0 };

    /// All of `fixed` chosen for the first `keys` bytes of the keys.
    pub fn whole(keys: usize, fixed: &str) -> Self {
        Choice { keys, text: fixed.len() }
    }
}

/// What the input method should do after a conversion ([`Engine::status`]).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Hint {
    /// Keep composing.
    None,
    /// The last row is near its length limit and the keys end at a boundary (a syllable, a space, a kana,
    /// punctuation): commit before the next key, which starts a new composition.
    CommitBeforeNext,
    /// A row ran out of room and its output is cut: take the last key press back, commit, and type it again
    /// into a new composition.
    Overflow,
}

/// Facts about the last conversion.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Status {
    /// Some row wrote `max_out` characters without finishing.
    pub truncated: bool,
    /// Characters of the last, still open clause.
    pub live_chars: usize,
    /// The keys end at a boundary where committing splits nothing.
    pub at_boundary: bool,
    /// Clauses the keys were cut into.
    pub segments: usize,
}

/// Candidate strings of one call, kept in one preallocated buffer.
pub struct Candidates {
    text: String,
    ends: Vec<usize>,
}

impl Default for Candidates {
    fn default() -> Self {
        Self::new()
    }
}

impl Candidates {
    pub fn new() -> Self {
        Self { text: String::with_capacity(MAX_CANDIDATES * OUT_BYTES), ends: Vec::with_capacity(MAX_CANDIDATES) }
    }

    pub fn len(&self) -> usize {
        self.ends.len()
    }

    pub fn is_empty(&self) -> bool {
        self.ends.is_empty()
    }

    pub fn get(&self, i: usize) -> &str {
        let start = if i == 0 { 0 } else { self.ends[i - 1] };
        &self.text[start..self.ends[i]]
    }

    pub fn iter(&self) -> impl Iterator<Item = &str> {
        (0..self.len()).map(|i| self.get(i))
    }

    pub fn clear(&mut self) {
        self.text.clear();
        self.ends.clear();
    }

    /// Adds `parts` joined as one candidate unless it is empty, already listed or does not fit.
    fn add(&mut self, parts: [&str; 3]) -> bool {
        let len: usize = parts.iter().map(|p| p.len()).sum();
        if len == 0 || self.text.len() + len > self.text.capacity() || self.ends.len() == self.ends.capacity() {
            return false;
        }
        let start = self.text.len();
        for p in parts {
            self.text.push_str(p);
        }
        let dup = (0..self.ends.len()).any(|i| self.get(i) == &self.text[start..]);
        if dup {
            self.text.truncate(start);
            return false;
        }
        self.ends.push(self.text.len());
        true
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq, Debug)]
enum Kind {
    /// Converted by the model.
    #[default]
    Model,
    /// Only punctuation keys (and spaces): written as they are.
    Literal,
    /// Keys a whole choice covers: written as the fixed text.
    Chosen,
}

/// One clause of the keys.
#[derive(Clone, Copy, Default, Debug)]
struct Seg {
    /// Key tokens [a, b) of `toks`; the first `lead` are spaces written as they are.
    a: usize,
    b: usize,
    lead: usize,
    /// Tokens [tail, b) are the clause punctuation (and closing brackets) that end it; `b` when open.
    tail: usize,
    kind: Kind,
    /// Bytes [fa, fb) of `fixed` that belong to it, after `fixed_lead` of its lead spaces.
    fa: usize,
    fb: usize,
    fixed_lead: usize,
    /// Bytes [out_a, out_b) of the output; the text after the lead spaces starts at `text_a`.
    out_a: usize,
    text_a: usize,
    out_b: usize,
    /// It went through the model (not written as fixed or as punctuation).
    converted: bool,
    truncated: bool,
    /// Converted without the caller's context (it made the model write the keys out).
    no_ctx: bool,
}

impl Seg {
    fn closed(&self) -> bool {
        self.tail < self.b
    }
}

/// A clause kept from an earlier call: its keys and fixed text, and what it wrote.
#[derive(Clone, Copy, Default)]
struct Memo {
    kind: Kind,
    keys: (usize, usize),
    fixed: (usize, usize),
    out: (usize, usize),
    truncated: bool,
    no_ctx: bool,
}

pub struct Engine {
    model: Model,
    state: State,
    beam: Beam,
    chars: HashMap<String, u32>,
    keys: HashMap<String, u32>,
    /// Vocabulary entries that are characters (not specials, not key tokens).
    is_char: Vec<bool>,
    ids: Vec<u32>,
    key_ids: Vec<u32>,
    out_ids: Vec<u32>,
    top: Vec<(f32, u32)>,
    /// Bytes of the fixed text that the current row holds (it may be cut to `max_out - 1` characters).
    fixed_bytes: usize,
    fixed_len: usize,
    /// Complete zhuyin syllables in the current row's keys: the least characters it writes.
    min_chars: usize,
    /// Upper estimate of the characters the current row's keys can write (a syllable that is surely Chinese one,
    /// every other key press one): a cut output the keys cannot fill is the model running on, not an overflow.
    key_chars: usize,
    /// The caller's context ends in a letter or digit (before white space is trimmed), and the value the memo
    /// was made with; the clause whose context it is reads a short run of letters as English.
    ctx_ascii: bool,
    memo_ascii: bool,
    after_ascii: bool,
    /// Ids never written before `min_chars`: everything that is not a character, then the current row's
    /// closing punctuation (after the first `n_base`).
    later: Vec<u32>,
    n_base: usize,
    context_chars: usize,
    toks: Vec<(usize, usize)>,
    segs: Vec<Seg>,
    memo: Vec<Memo>,
    memo_keys: String,
    memo_text: String,
    memo_ctx: String,
    ctx_buf: String,
    kbuf: String,
    comp: String,
    seg_buf: String,
    first_buf: String,
    status: Status,
}

/// Splits a key string by the pattern `<[^<>]+>|.` and calls `f` with each key's text.
pub fn split_keys(keys: &str, mut f: impl FnMut(&str)) {
    let b = keys.as_bytes();
    let mut i = 0;
    while i < b.len() {
        let len = if b[i] == b'<' {
            // `<` + at least one character that is neither `<` nor `>` + `>`
            match b[i + 1..].iter().position(|&c| c == b'<' || c == b'>') {
                Some(j) if j > 0 && b[i + 1 + j] == b'>' => j + 2,
                _ => 1,
            }
        } else {
            utf8_len(b[i])
        };
        f(&keys[i..i + len]);
        i += len;
    }
}

fn utf8_len(first: u8) -> usize {
    match first {
        0x00..=0x7f => 1,
        0xc0..=0xdf => 2,
        0xe0..=0xef => 3,
        _ => 4,
    }
}

/// A bracketed punctuation key such as `<，>` (not `<S>`).
fn is_punct_key(t: &str) -> bool {
    t.len() > 2 && t.starts_with('<') && t.ends_with('>') && t != "<S>"
}

fn is_delim_key(t: &str) -> bool {
    matches!(t, "<，>" | "<、>" | "<；>" | "<：>" | "<。>" | "<！>" | "<？>")
}

fn is_closer_key(t: &str) -> bool {
    matches!(t, "<」>" | "<』>" | "<）>" | "<》>" | "<〉>" | "<】>" | "<”>" | "<’>")
}

/// The character a punctuation key writes: `<，>` → `，`, a shifted `1 / ;` → `! ? :`.
fn key_text(t: &str) -> &str {
    if is_punct_key(t) {
        &t[1..t.len() - 1]
    } else {
        match t {
            "1" => "!",
            "/" => "?",
            ";" => ":",
            _ => t,
        }
    }
}

/// Appends `s` to `out` unless that would pass `OUT_BYTES` (then what fits, at a character boundary).
fn push_capped(out: &mut String, s: &str) {
    let room = OUT_BYTES.saturating_sub(out.len());
    if s.len() <= room {
        out.push_str(s);
    } else {
        let mut n = room;
        while !s.is_char_boundary(n) {
            n -= 1;
        }
        out.push_str(&s[..n]);
    }
}

/// Whether a conversion starts with its own keys, typed out, before converted text (`ji3晚一點`,
/// `mouバスに`): a short lowercase prefix that the keys start with, then something that is not ASCII.
fn leaked(text: &str, keys: &str) -> bool {
    // zhuyin read as romaji after a Japanese context: a kana, then the tone digit left as typed ("ji3" → じ3)
    let mut chars = text.chars();
    if let (Some(k), Some(d)) = (chars.next(), chars.next())
        && matches!(k as u32, 0x3041..=0x30FF)
        && matches!(d, '3' | '4' | '6' | '7')
        && keys.contains(d)
    {
        return true;
    }
    let b = text.as_bytes();
    let ascii = b.iter().take_while(|c| c.is_ascii()).count();
    if ascii == 0 || ascii == b.len() || ascii > 8 || !keys.as_bytes().starts_with(&b[..ascii]) {
        return false;
    }
    let lead = &b[..ascii];
    // keys, not a word: whole syllables, a letter with a tone key at the end and a Dachen key that is not a
    // letter (ji3, ru , 5k4); or romaji left before kana (mouバスに). Lowercase English before Han (ai權利,
    // mac電腦) is text, and so is a number or code copied up to a syllable the model did convert (.5/1.8kw之)
    let letter = lead.iter().any(|c| c.is_ascii_lowercase());
    let syllable_end = matches!(lead.last(), Some(b'3' | b'4' | b'6' | b'7' | b' '));
    let zhuyin = syllable_end
        && (lead.iter().any(|c| b"34670125890;,./-".contains(c)) || (lead.contains(&b' ') && lead.len() <= 4));
    let kana_after = text[ascii..].chars().next().is_some_and(|c| matches!(c as u32, 0x3041..=0x30FF));
    letter && (zhuyin || (kana_after && lead.iter().all(|c| c.is_ascii_lowercase())))
}

/// Whether `s` ends in an ASCII letter or digit.
fn ends_ascii(s: &str) -> bool {
    s.chars().next_back().is_some_and(|c| c.is_ascii_alphanumeric())
}

/// The last `n` characters of `s`.
fn tail_chars(s: &str, n: usize) -> &str {
    if n == 0 {
        return "";
    }
    match s.char_indices().rev().nth(n - 1) {
        Some((i, _)) => &s[i..],
        None => s,
    }
}

/// What [`repair`] found in a row's keys.
#[derive(Clone, Copy, Default)]
struct Repaired {
    /// complete syllables: the least characters the row writes
    syllables: usize,
    /// complete syllables and the other key presses: about the most characters the keys can write
    chars: usize,
}

/// The keys of tokens `toks` (spans of `keys`) with the zhuyin repairs into `out` ([`zhuyin`]). `after_ascii`:
/// the text before ends in a letter or digit, so a short run of letters may be English and is not reordered
/// or rewritten until a syllable with a tone digit comes. The repairs:
/// - a body of letters in the wrong order with a medial (ㄧ ㄨ ㄩ) among them is reordered when a tone digit
///   (3 4 6 7) ends it (`us3` → `su3`, `ij3` → `ji3`). Letters before a space may be an English word (`os `,
///   `god `, `plus `); a body with a digit or a symbol key is part of a number, a file name or a path (`6/27`,
///   `1960s`, `N95 `, `.c `, `0x3`, `813`); two consonant-like keys are an abbreviation (`py3`, `ps4`, `pc3`):
///   those stay;
/// - a light tone typed again right after a syllable's light tone is dropped (`xk77` → `xk7`), when the
///   syllable had two keys or more with a letter among them and no other digit follows. Other tone digits
///   after a syllable are digits of a number (`u.33ek4` 有3個, `d043.14` 看3.14, `1977`), so they stay;
/// - Taiwan readings the model lacks are rewritten ([`zhuyin::alias`]), also after English (`iphone 5o4ek4`
///   iphone 這個); the ones that are also English (`ai7`, `p4`, `sk `) only next to Chinese and not in English: right after a syllable with a tone digit or with a digit or
///   symbol key (`2ji ai7` 多麼), or right before a syllable (`p4cl3` 嗯好). Alone they stay English (`ai7`).
///   After a Chinese syllable an English `ai7` is still read as 麼 (`這是ai7` → 這是麼): the keys cannot tell;
/// - a light tone on a syllable of two keys or more typed again right after itself takes that syllable's tone:
///   the model writes reduplications with both tones alike (`vu,4vu,7` 謝謝, `a8 a87` 媽媽, `ek ek7` 哥哥); the
///   light particles 的 了 們 呢 麼 著 keep theirs (`2k62k7` 得的).
fn repair(keys: &str, toks: &[(usize, usize)], after_ascii: bool, out: &mut String) -> Repaired {
    let mut r = Repaired::default();
    let mut presses = 0usize;
    let mut in_syllables = 0usize;
    // the current run of zhuyin body keys since the last boundary: its length, last three keys and start in `out`
    let (mut run, mut run_len, mut run_at) = ([0u8; 3], 0usize, 0usize);
    let (mut prev_tone, mut prev_valid, mut prev_letters, mut shifted) = (0u8, false, false, false);
    // the last syllable was surely Chinese: a tone digit, or a body with a digit or symbol key
    let mut prev_chinese = false;
    // the last complete syllable: its body, tone and where it ends in `out`
    let (mut last_body, mut last_len, mut last_tone, mut last_end) = ([0u8; 3], 0usize, 0u8, usize::MAX);
    // English is likely: a run longer than a syllable was seen, and no syllable with a tone digit since
    let mut english = after_ascii;
    for (i, &(s, e)) in toks.iter().enumerate() {
        let t = &keys[s..e];
        let k = if t.len() == 1 && !shifted { t.as_bytes()[0] } else { 0 };
        if t != "<S>" {
            presses += 1;
        }
        shifted = t == "<S>";
        if k != 0 && zhuyin::is_tone_key(k) {
            if k == b'7' && run_len == 0 && prev_tone == b'7' && prev_valid && prev_letters && !english && !digit_after(keys, toks, i) {
                // a second light tone: a slip; the first one stays
                out.pop();
                push_key(out, t);
                prev_tone = k;
                in_syllables += 1;
                continue;
            }
            let mut valid = false;
            let mut rewritten = false;
            if (1..=3).contains(&run_len) {
                let body = &run[..run_len];
                let mut syl = [0u8; 4];
                syl[..run_len].copy_from_slice(body);
                syl[run_len] = k;
                let chinese_near = (prev_valid && prev_chinese) || syllable_next(keys, toks, i + 1);
                // a reading that is also English only next to Chinese and not in English; the others always
                let known =
                    zhuyin::alias(&syl[..=run_len]).filter(|a| !a.english || (!english && chinese_near)).map(|a| a.keys);
                let letters_only = body.iter().all(|c| c.is_ascii_lowercase());
                // not for one-key bodies (資子) or the light particles after their own syllable (值得的, 快樂了)
                let particle = matches!(body, b"2k" | b"xk" | b"ap" | b"sk" | b"ak" | b"5k");
                let redup = k == b'7' && !english && run_len >= 2 && !particle && run_at == last_end && last_len == run_len
                    && last_body[..run_len] == *body;
                let tone = if redup { tone_key(last_tone) } else { t };
                if let Some(known) = known {
                    out.truncate(run_at);
                    push_key_bytes(out, known);
                    valid = true;
                    rewritten = true;
                } else if zhuyin::valid(body) {
                    push_key(out, tone);
                    valid = true;
                } else if let Some(order) = zhuyin::reorder(body).filter(|_| {
                    !english && k != b' ' && letters_only && body.iter().any(|c| matches!(c, b'u' | b'j' | b'm'))
                }) {
                    out.truncate(run_at);
                    push_key_bytes(out, &order[..run_len]);
                    push_key(out, t);
                    valid = true;
                } else {
                    push_key(out, t);
                }
                // one character for the keys only when the syllable is surely Chinese (the estimate stays high)
                if valid && !english && (k != b' ' || !letters_only) {
                    in_syllables += run_len + 1;
                }
                if valid && k != b' ' {
                    english = false;
                }
                prev_letters = valid && !rewritten && run_len >= 2 && body.iter().any(|c| c.is_ascii_lowercase());
                prev_chinese = valid && (k != b' ' || !letters_only);
                if valid {
                    last_body[..run_len].copy_from_slice(body);
                    (last_len, last_tone, last_end) = (run_len, tone.as_bytes()[0], out.len());
                } else {
                    last_end = usize::MAX;
                }
            } else {
                if run_len > 3 {
                    valid = zhuyin::ends_in_syllable(&run);
                    english = true;
                }
                prev_letters = false;
                push_key(out, t);
            }
            r.syllables += usize::from(valid);
            prev_tone = k;
            prev_valid = valid;
            run_len = 0;
            continue;
        }
        if k != 0 && zhuyin::is_body_key(k) {
            if run_len == 0 {
                run_at = out.len();
            }
            if run_len < 3 {
                run[run_len] = k;
            } else {
                run = [run[1], run[2], k];
            }
            run_len += 1;
        } else {
            if run_len > 3 {
                english = true;
            }
            run_len = 0;
        }
        prev_tone = 0;
        push_key(out, t);
    }
    r.chars = r.syllables + presses.saturating_sub(in_syllables);
    r
}

/// Whether the tokens from `i` on start with a zhuyin syllable: up to three body keys that spell one and a
/// tone key.
fn syllable_next(keys: &str, toks: &[(usize, usize)], i: usize) -> bool {
    let key = |j: usize| toks.get(j).and_then(|&(a, b)| (b - a == 1).then(|| keys.as_bytes()[a]));
    let mut body = [0u8; 3];
    let mut n = 0;
    while n < 3 && key(i + n).is_some_and(zhuyin::is_body_key) {
        body[n] = key(i + n).unwrap_or(0);
        n += 1;
    }
    n > 0 && key(i + n).is_some_and(zhuyin::is_tone_key) && zhuyin::valid(&body[..n])
}

/// Whether an ASCII digit other than a tone digit follows the tone digits from token `i` on: they are part of a
/// number then.
fn digit_after(keys: &str, toks: &[(usize, usize)], i: usize) -> bool {
    let key = |j: usize| toks.get(j).map(|&(a, b)| &keys[a..b]);
    let mut j = i + 1;
    while key(j).is_some_and(|t| matches!(t, "3" | "4" | "6" | "7")) {
        j += 1;
    }
    key(j).is_some_and(|t| t.len() == 1 && t.as_bytes()[0].is_ascii_digit())
}

/// The key of a tone, as a key string.
fn tone_key(k: u8) -> &'static str {
    match k {
        b'3' => "3",
        b'4' => "4",
        b'6' => "6",
        b'7' => "7",
        _ => " ",
    }
}

fn push_key(out: &mut String, t: &str) {
    if out.len() + t.len() <= out.capacity() {
        out.push_str(t);
    }
}

fn push_key_bytes(out: &mut String, keys: &[u8]) {
    for &c in keys {
        if out.len() < out.capacity() {
            out.push(c as char);
        }
    }
}

/// The key string `keys` as the model reads it, after the zhuyin repairs (aliases, order, a doubled light
/// tone); returns the complete syllables, the least characters a conversion writes. For tests and tools.
pub fn repair_keys(keys: &str, after_ascii: bool, out: &mut String) -> usize {
    let mut toks = Vec::new();
    let mut pos = 0;
    split_keys(keys, |k| {
        toks.push((pos, pos + k.len()));
        pos += k.len();
    });
    out.clear();
    out.reserve(keys.len() * 2 + 8);
    repair(keys, &toks, after_ascii, out).syllables
}

impl Engine {
    pub fn open(path: &Path) -> Result<Self, String> {
        Ok(Self::new(Model::open(path)?))
    }

    pub fn new(model: Model) -> Self {
        let mut chars = HashMap::new();
        let mut keys = HashMap::new();
        let mut is_char = vec![false; model.vocab().len()];
        for (i, t) in model.vocab().iter().enumerate().skip(SPECIALS) {
            match t.strip_prefix("k:") {
                Some(k) => keys.insert(k.to_string(), i as u32),
                None => {
                    is_char[i] = true;
                    chars.insert(t.clone(), i as u32)
                }
            };
        }
        let cap = MAX_ROW.min(model.config.max_len);
        let state = State::new(&model, cap);
        let beam = Beam::new(&model, BEAM_WIDTH, MAX_CANDIDATES);
        let max_out = model.config.max_out;
        let mut later: Vec<u32> = (0..is_char.len() as u32).filter(|&i| !is_char[i as usize] && i != EOS).collect();
        let n_base = later.len();
        later.reserve(8);
        Self {
            model,
            state,
            beam,
            chars,
            keys,
            is_char,
            ids: Vec::with_capacity(cap),
            key_ids: Vec::with_capacity(cap + 1),
            out_ids: vec![0; max_out],
            top: Vec::with_capacity(MAX_CANDIDATES + 1),
            fixed_bytes: 0,
            fixed_len: 0,
            min_chars: 0,
            key_chars: 0,
            ctx_ascii: false,
            memo_ascii: false,
            after_ascii: false,
            later,
            n_base,
            context_chars: CONTEXT_CHARS,
            toks: Vec::with_capacity(MAX_TOKENS),
            segs: Vec::with_capacity(MAX_SEGS),
            memo: Vec::with_capacity(MAX_SEGS),
            memo_keys: String::with_capacity(MEMO_BYTES),
            memo_text: String::with_capacity(MEMO_BYTES),
            memo_ctx: String::with_capacity(CONTEXT_CHARS * 4),
            ctx_buf: String::with_capacity(CONTEXT_CHARS * 8),
            kbuf: String::with_capacity(MAX_TOKENS * 8),
            comp: String::with_capacity(OUT_BYTES),
            seg_buf: String::with_capacity(OUT_BYTES),
            first_buf: String::with_capacity(OUT_BYTES),
            status: Status::default(),
        }
    }

    pub fn model(&self) -> &Model {
        &self.model
    }

    /// Bytes of the per-conversion buffers: the row's state (caches and scratch) and the beam search.
    pub fn state_bytes(&self) -> usize {
        self.state.bytes() + self.beam.bytes()
    }

    pub fn set_context_chars(&mut self, n: usize) {
        self.context_chars = n;
        self.clear_memo();
        let need = n * 8;
        if self.ctx_buf.capacity() < need {
            self.ctx_buf.reserve(need - self.ctx_buf.len());
        }
        if self.memo_ctx.capacity() < n * 4 {
            self.memo_ctx.reserve(n * 4 - self.memo_ctx.len());
        }
    }

    /// Forgets the cached row and clauses (the next call recomputes them from the start).
    pub fn reset(&mut self) {
        self.state.truncate(0);
        self.clear_memo();
    }

    fn clear_memo(&mut self) {
        self.memo.clear();
        self.memo_keys.clear();
        self.memo_text.clear();
        self.memo_ctx.clear();
    }

    /// Key tokens the engine would read from `keys` (the input method commits before the row gets too long).
    pub fn key_count(keys: &str) -> usize {
        let mut n = 0;
        split_keys(keys, |_| n += 1);
        n
    }

    /// Longest key sequence a row can take: `<ctx> <key>` and `<out>` plus the longest output fit the longest row.
    pub fn max_keys(&self) -> usize {
        self.state.capacity() - self.model.config.max_out - 3
    }

    /// Longest fixed output (characters) inside one row: one output position is always left to the model.
    pub fn max_fixed(&self) -> usize {
        self.model.config.max_out - 1
    }

    /// Most characters one row writes.
    pub fn max_out(&self) -> usize {
        self.model.config.max_out
    }

    /// Facts about the last [`Engine::convert`] / [`Engine::convert_fixed`] / [`Engine::convert_at`].
    pub fn status(&self) -> Status {
        self.status
    }

    /// What the input method should do after the last conversion.
    pub fn hint(&self) -> Hint {
        // a row is cut only when its keys can fill max_out (convert_seg); the input method then takes back the
        // last unit (a whole syllable at a tone key), commits the rest and types the unit again
        if self.status.truncated {
            Hint::Overflow
        } else if self.status.at_boundary && self.status.live_chars + SOFT_MARGIN >= self.max_out() {
            Hint::CommitBeforeNext
        } else {
            Hint::None
        }
    }

    fn tok<'k>(&self, keys: &'k str, i: usize) -> &'k str {
        let (a, b) = self.toks[i];
        &keys[a..b]
    }

    /// Builds the row `<ctx> context <key> keys <out> fixed` in `self.ids` from key tokens [a, b), with the
    /// zhuyin repairs; false without keys.
    fn build_row(&mut self, context: &str, keys: &str, a: usize, b: usize, fixed: &str) -> bool {
        let _ = context;
        let mut kbuf = std::mem::take(&mut self.kbuf);
        kbuf.clear();
        let r = repair(keys, &self.toks[a..b], self.after_ascii, &mut kbuf);
        (self.min_chars, self.key_chars) = (r.syllables, r.chars);
        let max_keys = self.max_keys();
        self.key_ids.clear();
        {
            let (ids, map) = (&mut self.key_ids, &self.keys);
            split_keys(&kbuf, |t| {
                // a key the model does not know is left out (as UNK it writes a stray character)
                if let Some(&id) = map.get(t) {
                    if ids.len() < max_keys {
                        ids.push(id);
                    }
                }
            });
        }
        self.kbuf = kbuf;
        if self.key_ids.is_empty() {
            return false;
        }
        // the last characters of the context, as many as fit
        let room = max_keys - self.key_ids.len();
        let n_ctx = self.context_chars.min(room);
        let ctx = tail_chars(context, n_ctx);
        self.ids.clear();
        self.ids.push(CTX);
        let mut buf = [0u8; 4];
        for c in ctx.chars() {
            self.ids.push(self.chars.get(c.encode_utf8(&mut buf) as &str).copied().unwrap_or(UNK));
        }
        self.ids.push(KEY);
        self.ids.extend_from_slice(&self.key_ids);
        self.ids.push(OUT);
        self.fixed_len = 0;
        self.fixed_bytes = 0;
        for (i, c) in fixed.char_indices().take(self.max_fixed()) {
            self.ids.push(self.chars.get(c.encode_utf8(&mut buf) as &str).copied().unwrap_or(UNK));
            self.fixed_len += 1;
            self.fixed_bytes = i + c.len_utf8();
        }
        true
    }

    /// Feeds `self.ids`, reusing the longest common prefix of the cached row; at least the last token is fed,
    /// so that the state's hidden state belongs to it. Returns the tokens fed.
    fn feed_row(&mut self) -> usize {
        let same = self.state.tokens().iter().zip(&self.ids).take_while(|(a, b)| a == b).count();
        let same = same.min(self.ids.len() - 1);
        self.state.truncate(same);
        for &t in &self.ids[same..] {
            self.model.step(&mut self.state, t);
        }
        self.ids.len() - same
    }

    fn push_text(vocab: &[String], is_char: &[bool], ids: &[u32], out: &mut String) {
        for &id in ids {
            if is_char[id as usize] {
                push_capped(out, &vocab[id as usize]);
            }
        }
    }

    /// Converts `keys` given the text left of the cursor. `out` is cleared and receives the result; it should
    /// hold [`OUT_BYTES`] so that nothing is allocated. Returns the number of tokens fed to the model (what
    /// this call cost).
    pub fn convert(&mut self, context: &str, keys: &str, out: &mut String) -> usize {
        self.convert_at(context, keys, "", Choice::NONE, out)
    }

    /// Like [`Engine::convert`], with the output starting with `fixed`: the model continues after it.
    pub fn convert_fixed(&mut self, context: &str, keys: &str, fixed: &str, out: &mut String) -> usize {
        self.convert_at(context, keys, fixed, Choice::NONE, out)
    }

    /// Like [`Engine::convert_fixed`], with the start of `fixed` a whole choice for the first keys: those keys
    /// are written as chosen and later keys are converted after it (the rest of `fixed` starts their output).
    pub fn convert_at(&mut self, context: &str, keys: &str, fixed: &str, choice: Choice, out: &mut String) -> usize {
        out.clear();
        self.ctx_ascii = ends_ascii(context);
        let context = context.trim_end();
        self.compose(context, keys, fixed, choice, out)
    }

    /// Cuts the keys into clauses (`self.segs`) and writes every clause's output into `out`.
    fn compose(&mut self, context: &str, keys: &str, fixed: &str, choice: Choice, out: &mut String) -> usize {
        self.status = Status::default();
        self.toks.clear();
        {
            let toks = &mut self.toks;
            let mut pos = 0;
            split_keys(keys, |k| {
                if toks.len() < MAX_TOKENS {
                    toks.push((pos, pos + k.len()));
                }
                pos += k.len();
            });
        }
        self.segs.clear();
        // a whole choice: its keys, if they end at a token boundary
        let (mut start, mut rest) = (0, 0);
        if choice.keys > 0 && choice.text > 0 && choice.text <= fixed.len() && fixed.is_char_boundary(choice.text) {
            let n = self.toks.len();
            let end = (0..=n).find(|&i| if i == n { choice.keys == keys.len() } else { self.toks[i].0 == choice.keys });
            // a choice that ends between `<S>` and its key is not one
            if let Some(c) = end.filter(|&c| c > 0 && self.tok(keys, c - 1) != "<S>") {
                self.segs.push(Seg { a: 0, b: c, tail: c, kind: Kind::Chosen, fa: 0, fb: choice.text, ..Seg::default() });
                (start, rest) = (c, choice.text);
            }
        }
        let first = self.segs.len();
        self.segment(keys, start);
        self.align_fixed(keys, fixed, rest, first);
        // the memo holds for the same context only
        let ctx_tail = tail_chars(context, self.context_chars);
        if self.memo_ctx != ctx_tail || self.memo_ascii != self.ctx_ascii {
            self.clear_memo();
            self.memo_ascii = self.ctx_ascii;
            if ctx_tail.len() <= self.memo_ctx.capacity() {
                self.memo_ctx.push_str(ctx_tail);
            }
        }
        let mut fed = 0;
        let mut reusing = true;
        for j in 0..self.segs.len() {
            let mut seg = self.segs[j];
            seg.out_a = out.len();
            let seg_keys = &keys[self.toks.get(seg.a).map_or(keys.len(), |t| t.0)..self.toks.get(seg.b.wrapping_sub(1)).filter(|_| seg.b > seg.a).map_or(keys.len(), |t| t.1)];
            let piece = &fixed[seg.fa..seg.fb];
            // a clause kept from the last call
            if reusing {
                let m = self.memo.get(j).copied();
                match m {
                    Some(m) if m.kind == seg.kind && &self.memo_keys[m.keys.0..m.keys.1] == seg_keys && &self.memo_text[m.fixed.0..m.fixed.1] == piece => {
                        push_capped(out, &self.memo_text[m.out.0..m.out.1]);
                        seg.text_a = seg.out_a + self.segs[j].lead.min(out.len() - seg.out_a);
                        seg.out_b = out.len();
                        seg.truncated = m.truncated;
                        seg.no_ctx = m.no_ctx;
                        seg.converted = seg.kind == Kind::Model && !self.verbatim(keys, &seg, piece);
                        self.segs[j] = seg;
                        continue;
                    }
                    _ => {
                        reusing = false;
                        self.forget_from(j);
                    }
                }
            }
            match seg.kind {
                Kind::Chosen => {
                    push_capped(out, piece);
                    seg.text_a = seg.out_a;
                }
                Kind::Literal => {
                    for i in seg.a..seg.b {
                        let t = self.tok(keys, i);
                        push_capped(out, key_text(t));
                    }
                    seg.text_a = seg.out_a;
                }
                Kind::Model => {
                    // a fixed start keeps the spaces it had: the output starts with `fixed`
                    let lead = if piece.is_empty() { seg.lead } else { seg.fixed_lead.min(seg.lead) };
                    for _ in 0..lead {
                        push_capped(out, " ");
                    }
                    seg.text_a = out.len();
                    if self.verbatim(keys, &seg, piece) {
                        push_capped(out, piece);
                    } else {
                        let (f, truncated, no_ctx) = self.convert_seg(context, keys, &seg, piece, out);
                        fed += f;
                        seg.converted = true;
                        seg.truncated = truncated;
                        seg.no_ctx = no_ctx;
                    }
                }
            }
            seg.out_b = out.len();
            self.segs[j] = seg;
            // keep closed clauses for the next call
            if seg.kind != Kind::Model || seg.closed() {
                self.remember(&seg, seg_keys, piece, &out[seg.out_a..seg.out_b]);
            }
        }
        // the last, open clause
        self.status.segments = self.segs.len();
        if let Some(last) = self.segs.last().copied() {
            if last.kind == Kind::Model && !last.closed() {
                self.status.live_chars = out[last.text_a..last.out_b].chars().count();
            }
            // any clause cut: typing inside an earlier clause can fill its row too (the input method then commits
            // the text before the cursor)
            self.status.truncated = self.segs.iter().any(|s| s.truncated);
            self.status.at_boundary = self.at_boundary(keys, out);
        }
        fed
    }

    /// A closed clause whose fixed text already ends with its punctuation is written as it is.
    fn verbatim(&self, keys: &str, seg: &Seg, piece: &str) -> bool {
        if !seg.closed() || piece.is_empty() {
            return false;
        }
        let mut t = [0u8; 32];
        let n = self.tail_text(keys, seg, &mut t);
        n > 0 && piece.as_bytes().ends_with(&t[..n])
    }

    /// The text of a clause's closing punctuation into `buf`; its length.
    fn tail_text(&self, keys: &str, seg: &Seg, buf: &mut [u8; 32]) -> usize {
        let mut n = 0;
        for i in seg.tail..seg.b {
            let t = self.tok(keys, i);
            if t == "<S>" {
                continue;
            }
            let s = key_text(t).as_bytes();
            if n + s.len() > buf.len() {
                break;
            }
            buf[n..n + s.len()].copy_from_slice(s);
            n += s.len();
        }
        n
    }

    fn forget_from(&mut self, j: usize) {
        if j < self.memo.len() {
            let m = self.memo[j];
            self.memo_keys.truncate(m.keys.0);
            self.memo_text.truncate(m.fixed.0);
            self.memo.truncate(j);
        }
    }

    fn remember(&mut self, seg: &Seg, keys: &str, fixed: &str, out: &str) {
        if self.memo.len() == self.memo.capacity()
            || self.memo_keys.len() + keys.len() > self.memo_keys.capacity()
            || self.memo_text.len() + fixed.len() + out.len() > self.memo_text.capacity()
        {
            return;
        }
        let k0 = self.memo_keys.len();
        self.memo_keys.push_str(keys);
        let f0 = self.memo_text.len();
        self.memo_text.push_str(fixed);
        let o0 = self.memo_text.len();
        self.memo_text.push_str(out);
        let (kind, truncated, no_ctx) = (seg.kind, seg.truncated, seg.no_ctx);
        self.memo.push(Memo { kind, keys: (k0, self.memo_keys.len()), fixed: (f0, o0), out: (o0, self.memo_text.len()), truncated, no_ctx });
    }

    /// The context of a clause: the caller's context, then everything written before it.
    fn clause_context(&mut self, context: &str, before: &str, no_ctx: bool) {
        self.ctx_buf.clear();
        // English right before the keys, with no white space or line break between
        self.after_ascii = if before.is_empty() { !no_ctx && self.ctx_ascii } else { ends_ascii(before) };
        // the model reads context without trailing white space
        let before = before.trim_end();
        let context = if no_ctx { "" } else { context };
        let need = self.context_chars;
        let have = before.chars().count();
        if have < need {
            let c = tail_chars(context, need - have);
            if self.ctx_buf.len() + c.len() <= self.ctx_buf.capacity() {
                self.ctx_buf.push_str(c);
            }
        }
        let b = tail_chars(before, need);
        if self.ctx_buf.len() + b.len() <= self.ctx_buf.capacity() {
            self.ctx_buf.push_str(b);
        }
    }

    /// Builds and feeds the row of a clause (after what `out[..seg.out_a]` holds); false without keys.
    fn clause_row(&mut self, context: &str, keys: &str, seg: &Seg, piece: &str, before: &str, no_ctx: bool) -> bool {
        self.clause_context(context, before, no_ctx);
        let ctx = std::mem::take(&mut self.ctx_buf);
        let ok = self.build_row(&ctx, keys, seg.a + seg.lead, seg.b, piece);
        self.ctx_buf = ctx;
        ok
    }

    /// Converts one model clause after what `out` holds; returns the tokens fed, whether it was cut, and
    /// whether the caller's context was left out.
    fn convert_seg(&mut self, context: &str, keys: &str, seg: &Seg, piece: &str, out: &mut String) -> (usize, bool, bool) {
        let start = out.len();
        let mut fed = 0;
        let mut no_ctx = false;
        loop {
            if !self.clause_row(context, keys, seg, piece, &out[..seg.out_a], no_ctx) {
                return (fed, false, no_ctx);
            }
            self.set_later(keys, seg);
            fed += self.feed_row();
            let max_new = self.model.config.max_out - self.fixed_len;
            let min_new = self.min_chars.saturating_sub(self.fixed_len).min(max_new);
            let n = self.model.greedy_min(&mut self.state, &mut self.out_ids[..max_new], min_new, &self.later);
            fed += n.saturating_sub(1);
            // keep the row (up to <out> and the fixed part) for the next keystroke
            self.state.truncate(self.ids.len());
            push_capped(out, &piece[..self.fixed_bytes]);
            Self::push_text(self.model.vocab(), &self.is_char, &self.out_ids[..n], out);
            // the first clause wrote its own keys before converted text: the context pulled the row off (the
            // model does not handle a context in another script well); once more without it
            let seg_keys = &keys[self.toks[seg.a + seg.lead.min(seg.b - seg.a - 1)].0..];
            if !no_ctx && !context.is_empty() && out[..seg.out_a].trim_end().is_empty() && self.fixed_bytes == 0 && leaked(&out[start..], seg_keys) {
                out.truncate(start);
                no_ctx = true;
                continue;
            }
            if seg.closed() {
                self.close_clause(keys, seg, out, start);
            }
            // cut, and not the model running on: the keys can write that much
            let cut = max_new > 0 && n == max_new && self.key_chars > self.model.config.max_out;
            return (fed, cut, no_ctx);
        }
    }

    /// The ids of a clause's closing punctuation, held back (with everything that is not a character) until
    /// its syllables are written.
    fn set_later(&mut self, keys: &str, seg: &Seg) {
        self.later.truncate(self.n_base);
        if !seg.closed() {
            return;
        }
        let mut buf = [0u8; 4];
        for i in seg.tail..seg.b {
            let t = self.tok(keys, i);
            if t == "<S>" {
                continue;
            }
            for c in key_text(t).chars() {
                if let Some(&id) = self.chars.get(c.encode_utf8(&mut buf) as &str) {
                    if self.later.len() < self.later.capacity() {
                        self.later.push(id);
                    }
                }
            }
        }
    }

    /// Makes a clause's output (from byte `start` of `out`) end with its punctuation: punctuation the model
    /// wrote instead comes off first.
    fn close_clause(&self, keys: &str, seg: &Seg, out: &mut String, start: usize) {
        let mut t = [0u8; 32];
        let n = self.tail_text(keys, seg, &mut t);
        let tail = std::str::from_utf8(&t[..n]).unwrap_or("");
        if tail.is_empty() || out[start..].ends_with(tail) {
            return;
        }
        // the model may have written the start of the tail (！ of ！？): the rest follows it
        let written = |out: &str| {
            let mut k = tail.len();
            while k > 0 && !(tail.is_char_boundary(k) && out[start..].ends_with(&tail[..k])) {
                k -= 1;
            }
            k
        };
        let mut have = written(out);
        if have == 0 {
            // other full-width clause punctuation the model wrote in its place comes off; brackets, ASCII
            // symbols (C++ 100% e.g.) and closing quotes are text
            while out.len() > start && out[start..].chars().next_back().is_some_and(|c| "，。、！？；：".contains(c)) {
                out.pop();
            }
            have = written(out);
        }
        push_capped(out, &tail[have..]);
    }

    /// How many times the keys of a clause type its tail's first key before the tail.
    fn tail_repeats(&self, keys: &str, seg: &Seg) -> usize {
        let first = self.tok(keys, seg.tail);
        let shifted = first == "<S>" && seg.tail + 1 < seg.b;
        let base = if shifted { self.tok(keys, seg.tail + 1) } else { first };
        (seg.a + seg.lead..seg.tail)
            .filter(|&i| if shifted { self.tok(keys, i) == "<S>" && i + 1 < seg.tail && self.tok(keys, i + 1) == base } else { self.tok(keys, i) == first && (i == 0 || self.tok(keys, i - 1) != "<S>") })
            .count()
    }

    /// Whether the keys end where committing splits no syllable, word or kana.
    fn at_boundary(&self, keys: &str, out: &str) -> bool {
        let n = self.toks.len();
        if n == 0 {
            return false;
        }
        let last = self.tok(keys, n - 1);
        if n >= 2 && self.tok(keys, n - 2) == "<S>" {
            return false;
        }
        if is_punct_key(last) || last == " " || matches!(last, "3" | "4" | "6" | "7") {
            return true;
        }
        let kana = out.chars().next_back().is_some_and(|c| matches!(c as u32, 0x3041..=0x30FF));
        kana && (matches!(last, "a" | "i" | "u" | "e" | "o") || (last == "n" && n >= 2 && self.tok(keys, n - 2) == "n"))
    }

    /// Cuts key tokens from `start` into clauses after their punctuation.
    fn segment(&mut self, keys: &str, start: usize) {
        let n = self.toks.len();
        let mut i = start;
        while i < n {
            let a = i;
            while i < n && self.tok(keys, i) == " " {
                i += 1;
            }
            let lead = i - a;
            let mut tail = usize::MAX;
            let last_seg = self.segs.len() + 1 >= MAX_SEGS;
            while i < n {
                let t = self.tok(keys, i);
                if !last_seg && is_delim_key(t) {
                    tail = i;
                    i += 1;
                } else if !last_seg && t == "<S>" && i + 2 < n && matches!(self.tok(keys, i + 1), "1" | "/" | ";") && self.tok(keys, i + 2) == " " {
                    tail = i;
                    i += 2;
                } else {
                    i += 1;
                    continue;
                }
                // repeated punctuation (！？, 。。。) and closing brackets stay with the clause
                while i < n && (is_closer_key(self.tok(keys, i)) || is_delim_key(self.tok(keys, i))) {
                    i += 1;
                }
                break;
            }
            let b = i;
            let tail = if tail == usize::MAX { b } else { tail };
            let literal = (a + lead..b).all(|j| is_punct_key(self.tok(keys, j)));
            let kind = if literal { Kind::Literal } else { Kind::Model };
            self.segs.push(Seg { a, b, lead, tail, kind, ..Seg::default() });
        }
    }

    /// Splits `fixed` from byte `from` over the clauses from `first` on: up to each clause's punctuation, the
    /// rest to the clause where it ends.
    fn align_fixed(&mut self, keys: &str, fixed: &str, from: usize, first: usize) {
        let mut rem = from;
        for j in first..self.segs.len() {
            let mut seg = self.segs[j];
            if rem < fixed.len() {
                let f = &fixed[rem..];
                match seg.kind {
                    Kind::Literal => {
                        let mut at = 0;
                        let mut same = true;
                        for i in seg.a..seg.b {
                            let s = key_text(self.tok(keys, i));
                            if same && f[at..].starts_with(s) {
                                at += s.len();
                            } else {
                                same = false;
                            }
                        }
                        rem = if same { rem + at } else { fixed.len() };
                        seg.fa = rem;
                        seg.fb = rem;
                    }
                    _ => {
                        let spaces = f.bytes().take(seg.lead).take_while(|&b| b == b' ').count();
                        seg.fa = rem + spaces;
                        seg.fixed_lead = spaces;
                        let f = &fixed[seg.fa..];
                        let mut t = [0u8; 32];
                        let n = if seg.closed() { self.tail_text(keys, &seg, &mut t) } else { 0 };
                        // the clause's keys may type its tail's text earlier too (12:30: , http://a: ): skip as
                        // many occurrences
                        let skip = if n > 0 { self.tail_repeats(keys, &seg) } else { 0 };
                        let end = if n > 0 {
                            std::str::from_utf8(&t[..n]).ok().and_then(|tail| f.match_indices(tail).nth(skip).map(|(p, _)| p + n))
                        } else {
                            None
                        };
                        seg.fb = seg.fa + end.unwrap_or(f.len());
                        rem = seg.fb;
                    }
                }
            } else {
                seg.fa = fixed.len();
                seg.fb = fixed.len();
            }
            self.segs[j] = seg;
        }
    }

    /// Lists up to `n` (at most [`MAX_CANDIDATES`]) candidates for `keys` after `context`, each a whole output
    /// that starts with `fixed` (`choice` as in [`Engine::convert_at`]). Sentence lists choose among
    /// outputs of the last clause, next-character lists at the end of `fixed`. Returns how many.
    /// Allocation-free.
    #[allow(clippy::too_many_arguments)]
    pub fn candidates(&mut self, context: &str, keys: &str, fixed: &str, choice: Choice, mode: Mode, n: usize, out: &mut Candidates) -> usize {
        out.clear();
        let n = n.min(MAX_CANDIDATES);
        if n == 0 {
            return 0;
        }
        self.ctx_ascii = ends_ascii(context);
        let context = context.trim_end();
        // candidate calls leave the last conversion's status and hint as they were
        let status = self.status;
        let mut comp = std::mem::take(&mut self.comp);
        comp.clear();
        self.compose(context, keys, fixed, choice, &mut comp);
        let target = match mode {
            Mode::Sentence => self.segs.iter().rposition(|s| s.converted),
            Mode::NextChar => self.segs.iter().position(|s| s.converted),
        };
        if let Some(j) = target {
            let seg = self.segs[j];
            let piece = &fixed[seg.fa..seg.fb];
            if self.clause_row(context, keys, &seg, piece, &comp[..seg.out_a], seg.no_ctx) {
                self.set_later(keys, &seg);
                self.feed_row();
                let (prefix, suffix) = (&comp[..seg.text_a], &comp[seg.out_b..]);
                match mode {
                    Mode::Sentence => self.sentence_list(keys, &seg, piece, prefix, suffix, context, n, out),
                    Mode::NextChar => self.next_char_list(keys, &seg, piece, prefix, suffix, n, out),
                }
            }
        }
        self.comp = comp;
        self.status = status;
        out.len()
    }

    #[allow(clippy::too_many_arguments)]
    fn sentence_list(&mut self, keys: &str, seg: &Seg, piece: &str, prefix: &str, suffix: &str, context: &str, n: usize, out: &mut Candidates) {
        let plen = self.ids.len();
        let max_new = self.model.config.max_out - self.fixed_len;
        let min_new = self.min_chars.saturating_sub(self.fixed_len).min(max_new);
        // as many characters as the syllables, closing punctuation last, as the greedy conversion
        self.model.beam_search_min(&self.state, &mut self.beam, max_new, MAX_CANDIDATES, min_new, &self.later);
        let last = self.last_press(keys, seg);
        let mut seg_buf = std::mem::take(&mut self.seg_buf);
        let mut first = std::mem::take(&mut self.first_buf);
        first.clear();
        // Japanese when the context, the fixed part or any hypothesis has kana: shinjitai are normal
        let vocab = self.model.vocab();
        let japanese = filter::has_kana(context)
            || filter::has_kana(prefix)
            || (0..self.beam.len()).any(|i| self.beam.get(i).0.iter().any(|&t| filter::has_kana(&vocab[t as usize])));
        for i in 0..self.beam.len() {
            if out.len() == n {
                break;
            }
            seg_buf.clear();
            push_capped(&mut seg_buf, &piece[..self.fixed_bytes]);
            Self::push_text(self.model.vocab(), &self.is_char, self.beam.get(i).0, &mut seg_buf);
            if seg.closed() {
                self.close_clause(keys, seg, &mut seg_buf, 0);
            } else {
                seg_buf.truncate(filter::strip_junk(&seg_buf, last).max(self.fixed_bytes));
            }
            if first.is_empty() {
                first.push_str(&seg_buf);
            } else if !filter::keep(&seg_buf, &first, japanese || filter::has_kana(&first)) {
                continue;
            }
            out.add([prefix, &seg_buf, suffix]);
        }
        self.seg_buf = seg_buf;
        self.first_buf = first;
        self.state.truncate(plen);
    }

    #[allow(clippy::too_many_arguments)]
    fn next_char_list(&mut self, keys: &str, seg: &Seg, piece: &str, prefix: &str, suffix: &str, n: usize, out: &mut Candidates) {
        let plen = self.ids.len();
        let max_new = self.model.config.max_out - self.fixed_len;
        // the best next characters from the row's last position, then a greedy completion of each
        self.model.logits(&mut self.state);
        self.top.clear();
        for (i, &l) in self.state.logits.iter().enumerate() {
            if !self.is_char[i] || (self.top.len() == n && l <= self.top[n - 1].0) {
                continue;
            }
            let at = self.top.iter().position(|&(w, _)| l > w).unwrap_or(self.top.len());
            if self.top.len() == n {
                self.top.pop();
            }
            self.top.insert(at, (l, i as u32));
        }
        let min_rest = self.min_chars.saturating_sub(self.fixed_len + 1);
        let mut seg_buf = std::mem::take(&mut self.seg_buf);
        let mut first = std::mem::take(&mut self.first_buf);
        first.clear();
        for i in 0..self.top.len() {
            let t = self.top[i].1;
            self.state.truncate(plen);
            self.model.step(&mut self.state, t);
            let rest = max_new.saturating_sub(1);
            let k = self.model.greedy_min(&mut self.state, &mut self.out_ids[..rest], min_rest.min(rest), &self.later);
            seg_buf.clear();
            push_capped(&mut seg_buf, &piece[..self.fixed_bytes]);
            let vocab = self.model.vocab();
            push_capped(&mut seg_buf, &vocab[t as usize]);
            Self::push_text(vocab, &self.is_char, &self.out_ids[..k], &mut seg_buf);
            if seg.closed() {
                self.close_clause(keys, seg, &mut seg_buf, 0);
            }
            if first.is_empty() {
                first.push_str(&seg_buf);
            } else if !filter::keep(&seg_buf, &first, true) {
                // next-character lists keep simplified forms (the character is what is chosen); leaked keys go
                continue;
            }
            out.add([prefix, &seg_buf, suffix]);
        }
        self.seg_buf = seg_buf;
        self.first_buf = first;
        self.state.truncate(plen);
    }

    /// What the last key press of a clause asks for at its end.
    fn last_press(&self, keys: &str, seg: &Seg) -> filter::LastPress {
        let mut p = filter::LastPress::default();
        if seg.b == 0 || seg.b <= seg.a {
            return p;
        }
        let t = self.tok(keys, seg.b - 1);
        let shifted = seg.b >= 2 && self.tok(keys, seg.b - 2) == "<S>";
        p.punct = is_punct_key(t);
        p.space = t == " ";
        p.dash = t == "-";
        p.ascii_punct = shifted || (t.len() == 1 && t.as_bytes()[0].is_ascii_punctuation() && t != "-");
        p
    }
}

#[cfg(test)]
mod tests {
    use super::{leaked, split_keys};

    #[test]
    fn leaked_keys_at_the_start() {
        assert!(leaked("ji3晚一點", "ji3xu4"));
        assert!(leaked("ru 票要早點訂", "ru vu"));
        assert!(leaked("mouバスに", "moubasuni"));
        assert!(leaked("じ3", "ji3"));
        assert!(!leaked("じゃ", "ja"));
        // English, converted text, keys spelled differently, a long English word before CJK
        assert!(!leaked("hello world", "hello world"));
        assert!(!leaked("我晚一點", "ji3xu4"));
        assert!(!leaked("iPhone很好用", "i<S>phonecl3"));
        assert!(!leaked("marketing的問題", "marketing"));
        assert!(!leaked("", "ji3"));
        // a number or code typed as it is, then the syllable after it converted
        assert!(!leaked(".5/1.8kw之馬力，", ".5/1.8kw5 a83xu4<，>"));
    }

    fn split(s: &str) -> Vec<String> {
        let mut v = Vec::new();
        split_keys(s, |k| v.push(k.to_string()));
        v
    }

    #[test]
    fn splits_bracketed_names_and_characters() {
        assert_eq!(split("rup wu0"), ["r", "u", "p", " ", "w", "u", "0"]);
        assert_eq!(split("<S>a<，>b"), ["<S>", "a", "<，>", "b"]);
        // not a bracketed name: `<` alone, `<>`, `<<x>`
        assert_eq!(split("<>"), ["<", ">"]);
        assert_eq!(split("a<"), ["a", "<"]);
        assert_eq!(split("<<x>"), ["<", "<x>"]);
        assert_eq!(split("中<"), ["中", "<"]);
    }
}
