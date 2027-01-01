//! Prefix reuse gives the same conversions as computing every row from scratch, and costs less; clauses,
//! choices, key repairs and candidate lists behave as documented in the engine.

use tsuzuri_engine::{Candidates, Choice, Engine, Hint, MAX_CANDIDATES, Mode, OUT_BYTES, repair_keys};
use tsuzuri_model::Model;
use tsuzuri_model::format::ModelFile;
use tsuzuri_model::testing::tiny_model_bytes;

fn engine() -> Engine {
    Engine::new(Model::load(ModelFile::from_bytes(tiny_model_bytes(11)).unwrap()).unwrap())
}

#[test]
fn reuse_matches_fresh_rows() {
    let (mut warm, mut cold) = (engine(), engine());
    let (mut a, mut b) = (String::with_capacity(OUT_BYTES), String::with_capacity(OUT_BYTES));
    let typed = ["a", "ab", "abc", "ab", "abd", "abde<S>f", "g"];
    let (mut warm_cost, mut cold_cost) = (0, 0);
    for (i, k) in typed.iter().enumerate() {
        let ctx = if i < 5 { "12" } else { "123" };
        warm_cost += warm.convert(ctx, k, &mut a);
        cold.reset();
        cold_cost += cold.convert(ctx, k, &mut b);
        assert_eq!(a, b, "keys {k:?}");
    }
    assert!(warm_cost < cold_cost, "reuse fed {warm_cost} tokens, fresh rows {cold_cost}");
}

#[test]
fn long_input_is_cut_to_fit_the_longest_row() {
    let mut e = engine();
    let mut s = String::with_capacity(OUT_BYTES);
    let long_ctx: String = "0123456789".repeat(40);
    let long_keys: String = "abcdefgh".repeat(40);
    e.convert(&long_ctx, &long_keys, &mut s); // must not panic: keys past max_keys are dropped
    assert!(e.max_keys() < long_keys.len());
    e.set_context_chars(0);
    e.convert(&long_ctx, "ab", &mut s);
    assert_eq!(Engine::key_count("ab<S>c<，>"), 5);
}

#[test]
fn fixed_output_is_kept_and_continued() {
    let (mut a, mut b) = (engine(), engine());
    let mut s = String::with_capacity(OUT_BYTES);
    let mut t = String::with_capacity(OUT_BYTES);
    a.convert_fixed("12", "abcd", "98", &mut s);
    assert!(s.starts_with("98"), "{s:?}");
    // the same as converting with the fixed characters fed by hand after a fresh start
    b.reset();
    b.convert_fixed("12", "abcd", "98", &mut t);
    assert_eq!(s, t);
    // a fixed part longer than the output limit is cut
    let long = "1".repeat(40);
    a.convert_fixed("12", "abcd", &long, &mut s);
    assert_eq!(s.chars().take_while(|&c| c == '1').count().min(a.max_fixed()), a.max_fixed());
}

#[test]
fn candidates_do_not_disturb_conversion() {
    let (mut a, mut b) = (engine(), engine());
    let mut c = Candidates::new();
    let (mut s, mut t) = (String::with_capacity(OUT_BYTES), String::with_capacity(OUT_BYTES));
    for keys in ["ab", "abc", "abcd"] {
        a.convert("12", keys, &mut s);
        a.candidates("12", keys, "", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut c);
        a.candidates("12", keys, "3", Choice::NONE, Mode::NextChar, 5, &mut c);
        a.convert("12", keys, &mut s);
        b.reset();
        b.convert("12", keys, &mut t);
        assert_eq!(s, t, "keys {keys:?}");
    }
}

#[test]
fn candidate_lists_are_distinct_and_start_with_the_fixed_part() {
    let mut e = engine();
    let mut c = Candidates::new();
    let mut g = String::with_capacity(OUT_BYTES);
    for fixed in ["", "4", "45"] {
        let n = e.candidates("12", "abcde", fixed, Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut c);
        assert!((1..=MAX_CANDIDATES).contains(&n));
        let all: Vec<&str> = c.iter().collect();
        for (i, x) in all.iter().enumerate() {
            assert!(x.starts_with(fixed));
            assert!(!all[..i].contains(x), "duplicate {x:?}");
        }
        let n = e.candidates("12", "abcde", fixed, Choice::NONE, Mode::NextChar, 5, &mut c);
        assert!((1..=5).contains(&n));
        let firsts: Vec<char> = c.iter().map(|x| x[fixed.len()..].chars().next().unwrap()).collect();
        for (i, f) in firsts.iter().enumerate() {
            assert!(!firsts[..i].contains(f), "first characters repeat: {firsts:?}");
        }
        // choosing a candidate fixes its first new character; converting with that fixed part gives it back
        let listed: Vec<String> = c.iter().map(String::from).collect();
        for (cand, f) in listed.iter().zip(&firsts) {
            let mut chosen = fixed.to_string();
            chosen.push(*f);
            e.convert_fixed("12", "abcde", &chosen, &mut g);
            assert_eq!(&g, cand);
        }
    }
}

fn conv(e: &mut Engine, ctx: &str, keys: &str) -> String {
    let mut s = String::with_capacity(OUT_BYTES);
    e.convert(ctx, keys, &mut s);
    s
}

#[test]
fn clauses_are_converted_one_by_one_with_the_earlier_ones_as_context() {
    let (mut a, mut b) = (engine(), engine());
    for keys in ["ab<，>cd", "abc<。>de<？>fg", "ab<！><？>cd", "a<。><」>bc", "abc<，>"] {
        let whole = conv(&mut a, "12", keys);
        // by hand: each clause after the context and what came before
        let mut want = String::new();
        let mut rest = keys;
        while !rest.is_empty() {
            // the clause ends after its punctuation and the punctuation and brackets right after it
            let mut end = rest.len();
            let mut i = 0;
            let mut seen = false;
            while i < rest.len() {
                let t = if rest[i..].starts_with('<') { &rest[i..i + rest[i..].find('>').unwrap() + 1] } else { &rest[i..i + 1] };
                let punct = ["<，>", "<。>", "<？>", "<！>", "<」>"].contains(&t);
                if seen && !punct {
                    end = i;
                    break;
                }
                seen |= punct;
                i += t.len();
            }
            let (clause, tail) = rest.split_at(end);
            b.reset();
            let ctx = format!("12{want}");
            let part = conv(&mut b, &ctx, clause);
            want.push_str(&part);
            rest = tail;
        }
        assert_eq!(whole, want, "keys {keys:?}");
        // a clause ends with its punctuation
        assert!(conv(&mut b, "12", "ab<，>").ends_with('，'));
    }
}

#[test]
fn punctuation_alone_is_written_as_typed() {
    let mut e = engine();
    assert_eq!(conv(&mut e, "12", "<！><？>"), "！？");
    assert_eq!(conv(&mut e, "12", "<。><。><。>"), "。。。");
    let s = conv(&mut e, "12", "ab<！><？>cd");
    assert!(s.contains("！？"), "{s:?}");
}

#[test]
fn leading_spaces_of_a_clause_are_kept() {
    let mut e = engine();
    // `!` and a space end an English clause; the space starts the next one
    let s = conv(&mut e, "12", "ab<S>1 cd");
    let first = conv(&mut engine(), "12", "ab<S>1 ");
    assert!(first.ends_with("! "), "{first:?}");
    assert!(s.starts_with(&first), "{s:?} vs {first:?}");
    // without the space it is not the end of a clause
    assert_eq!(e.status().segments, 2);
    conv(&mut e, "12", "ab<S>1c");
    assert_eq!(e.status().segments, 1);
}

#[test]
fn a_whole_choice_keeps_its_keys_and_later_keys_follow_it() {
    let (mut a, mut b) = (engine(), engine());
    let mut s = String::with_capacity(OUT_BYTES);
    a.convert_at("12", "abcd", "98", Choice::whole(2, "98"), &mut s);
    let rest = conv(&mut b, "1298", "cd");
    assert_eq!(s, format!("98{rest}"));
    // the choice may be longer or shorter than what the model would write for its keys
    a.convert_at("12", "abcd", "9876", Choice::whole(2, "9876"), &mut s);
    b.reset();
    assert_eq!(s, format!("9876{}", conv(&mut b, "129876", "cd")));
    // fixed text after the choice starts the output of the later keys
    a.convert_at("12", "abcd", "987", Choice { keys: 2, text: 2 }, &mut s);
    let mut t = String::with_capacity(OUT_BYTES);
    b.convert_fixed("1298", "cd", "7", &mut t);
    assert_eq!(s, format!("98{t}"));
    // a choice for every key is the whole output
    a.convert_at("12", "abcd", "5", Choice::whole(4, "5"), &mut s);
    assert_eq!(s, "5");
    // a choice that ends inside a bracketed key is ignored (the fixed text is a prefix as with convert_fixed)
    a.convert_at("12", "a<，>b", "5", Choice::whole(2, "5"), &mut s);
    assert!(s.starts_with('5'));
}

#[test]
fn fixed_text_is_split_over_clauses_at_their_punctuation() {
    let (mut a, mut b) = (engine(), engine());
    let first = conv(&mut a, "12", "ab<，>");
    let mut s = String::with_capacity(OUT_BYTES);
    // the whole first clause and one character of the second are fixed
    let fixed = format!("{first}7");
    a.convert_fixed("12", "ab<，>cd", &fixed, &mut s);
    assert!(s.starts_with(&fixed), "{s:?}");
    let mut t = String::with_capacity(OUT_BYTES);
    b.convert_fixed(&format!("12{first}"), "cd", "7", &mut t);
    assert_eq!(s, format!("{first}{t}"));
    // a first clause chosen differently (ending with its punctuation) is kept as chosen
    a.convert_fixed("12", "ab<，>cd", "55，", &mut s);
    b.reset();
    assert_eq!(s, format!("55，{}", conv(&mut b, "1255，", "cd")));
}

#[test]
fn earlier_clauses_are_reused_while_their_keys_stay() {
    let (mut warm, mut cold) = (engine(), engine());
    let (mut a, mut b) = (String::with_capacity(OUT_BYTES), String::with_capacity(OUT_BYTES));
    let mut typed = String::new();
    let (mut warm_cost, mut cold_cost) = (0, 0);
    for k in ["a", "b", "c", "<，>", "d", "e", "<。>", "f", "g", "h"] {
        typed.push_str(k);
        warm_cost += warm.convert("12", &typed, &mut a);
        cold.reset();
        cold_cost += cold.convert("12", &typed, &mut b);
        assert_eq!(a, b, "keys {typed:?}");
    }
    assert!(warm_cost * 2 < cold_cost, "reuse fed {warm_cost} tokens, fresh rows {cold_cost}");
    // backspace over punctuation and a new context give the same as fresh rows
    for (ctx, keys) in [("12", "abc<，>d"), ("12", "abc<，>"), ("12", "abc"), ("34", "abc<，>de")] {
        warm.convert(ctx, keys, &mut a);
        cold.reset();
        cold.convert(ctx, keys, &mut b);
        assert_eq!(a, b, "keys {keys:?}");
    }
}

#[test]
fn every_complete_syllable_writes_a_character() {
    let mut e = engine();
    // ㄕ ㄘˇ ㄖˋ … are syllables on their own (tiny model keys a..h: ㄇㄖㄏㄎㄍㄑㄕㄘ)
    for keys in ["g ", "g h3", "g h3b4", "g h3b4g h3", "ab<，>g h3"] {
        let mut r = String::new();
        let syllables = repair_keys(keys, false, &mut r);
        let s = conv(&mut e, "12", keys);
        let after = s.rsplit('，').next().unwrap();
        let want = repair_keys(keys.rsplit("<，>").next().unwrap(), false, &mut r);
        assert!(after.chars().count() >= want.min(e.max_out()), "{keys:?} → {s:?} ({syllables} syllables)");
    }
}

#[test]
fn zhuyin_repairs() {
    let mut r = String::new();
    // reading aliases, at syllable starts only
    assert_eq!(repair_keys("yp3ai7", false, &mut r), 2);
    assert_eq!(r, "yp3ak7");
    repair_keys("hai7", false, &mut r);
    assert_eq!(r, "hai7"); // ㄘㄞㄛ: not the alias ㄇㄛ˙
    // order inside a syllable
    repair_keys("ij3", false, &mut r);
    assert_eq!(r, "ji3");
    // English words are not rewritten
    repair_keys("tell us more", false, &mut r);
    assert_eq!(r, "tell us more");
    repair_keys("us ", true, &mut r);
    assert_eq!(r, "us ");
    // letters-only with the first tone may be an English word ("us government"): only other tones reorder
    repair_keys("us ", false, &mut r);
    assert_eq!(r, "us ");
    repair_keys("us3", false, &mut r);
    assert_eq!(r, "su3");
    // a doubled light tone is dropped; other tone digits after a syllable are a number (有3個, 看3.14, 第4名)
    repair_keys("2k77", false, &mut r);
    assert_eq!(r, "2k7");
    repair_keys("xk777", false, &mut r);
    assert_eq!(r, "xk7");
    repair_keys("<S>c<S>y<S>b<S>e<S>r<S>p<S>u<S>n<S>k 2077", false, &mut r);
    assert!(r.ends_with(" 2077"), "{r}");
    // numbers, file names, paths, abbreviations and short English words stay as typed (1977 is not 197, 6/27
    // is not 62/7, God is not Gdo, .c is not c.)
    for keys in [
        "u.33ek4", "u.34ek4", "a934ek4", "2u434au/6", "ul4300m06", "j03g;462u03", "ej/4365wu0 ", "2l44x.6", "su34",
        "rup wu0 d043.14<，>", ".c ", ".h ", "/c ", "/g ", "/s ", "0x ", "0x3", "0x4", "py3", "ps4", "pc3", "os4", "813",
        "1977nenn", "ru440m6", "545m,430b4", "6/27debyu-", "<S>i<S>s<S>b<S>n 9571345164", "<S>n95 d9 ", "1960s and ",
        "3602j4", "12<S>v/24<S>v", "01428-", "<S>981 mg", "2705 ", "<S>kiha40vu4", "<S>r8vu4", "96/u 1u/4", ".y4ru3",
        "<S>god ", "<S>how people", "<S>our data", "<S>one<S>plus 5", "<S>spa ", "23kg ", "<S>joe <S>hart", "<S>to ",
        "<S>no one", "and <S>god has",
    ] {
        repair_keys(keys, false, &mut r);
        assert_eq!(r, keys);
    }
    // readings that are also English are rewritten next to Chinese only
    repair_keys("2ji ai7cl3", false, &mut r);
    assert_eq!(r, "2ji ak7cl3");
    repair_keys("p4cl3", false, &mut r);
    assert_eq!(r, "p6cl3");
    repair_keys("w8 sk ji3", false, &mut r);
    assert_eq!(r, "w8 sk7ji3");
    for keys in ["ai7", "p4", "ai7 chip", "<S>s<S>k telecom", "hello p4cl3", "hello ai7"] {
        repair_keys(keys, false, &mut r);
        assert_eq!(r, keys);
    }
    // the others also after English, or after text that ends in a letter
    repair_keys("iphone 5o4ek4", false, &mut r);
    assert_eq!(r, "iphone 5k4ek4");
    repair_keys("5o4ek4", true, &mut r);
    assert_eq!(r, "5k4ek4");
    // a light-tone reduplication takes the first syllable's tone
    repair_keys("vu,4vu,7", false, &mut r);
    assert_eq!(r, "vu,4vu,4");
    repair_keys("a8 a87", false, &mut r);
    assert_eq!(r, "a8 a8 ");
    repair_keys("a8 ek7", false, &mut r);
    assert_eq!(r, "a8 ek7");
    for keys in ["y y7", "2k62k7", "xk4xk7"] {
        repair_keys(keys, false, &mut r);
        assert_eq!(r, keys);
    }
    // shifted keys are not zhuyin
    assert_eq!(repair_keys("<S>ai7", false, &mut r), 1); // A, then ㄛ˙
    assert_eq!(r, "<S>ai7");
}

#[test]
fn status_reports_the_open_clause() {
    let mut e = engine();
    let s = conv(&mut e, "12", "ab<，>cd");
    let st = e.status();
    assert_eq!(st.segments, 2);
    assert_eq!(st.live_chars, s.rsplit('，').next().unwrap().chars().count());
    assert!(!st.at_boundary);
    conv(&mut e, "12", "g h3");
    assert!(e.status().at_boundary);
    conv(&mut e, "12", "ab<，>");
    assert!(e.status().at_boundary);
    assert_eq!(e.status().live_chars, 0);
    conv(&mut e, "12", "ab<S>");
    assert!(!e.status().at_boundary);
    // a row that fills max_out without finishing is cut: the input method must commit before the last key
    let long: String = "g ".repeat(12);
    let s = conv(&mut e, "12", &long);
    assert!(s.chars().count() >= e.max_out());
    assert!(e.status().truncated);
    assert_eq!(e.hint(), Hint::Overflow);
    // also when the full clause is not the last one (keys typed inside an earlier clause)
    let earlier = format!("{}<，>su3cl3", "su3cl3".repeat(13));
    conv(&mut e, "", &earlier);
    assert!(e.status().segments >= 2);
    assert_eq!(e.hint(), Hint::Overflow);
    // near the limit at a boundary: commit before the next key
    let near: String = "g ".repeat(e.max_out() - 3);
    conv(&mut e, "12", &near);
    if !e.status().truncated {
        assert_eq!(e.hint(), Hint::CommitBeforeNext);
    }
    // candidate calls leave the hint of the last conversion
    let hint = e.hint();
    let mut c = Candidates::new();
    e.candidates("12", "ab", "", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut c);
    e.candidates("12", "ab", "a", Choice::NONE, Mode::NextChar, 3, &mut c);
    assert_eq!(e.hint(), hint);
}

#[test]
fn fixed_text_stays_the_start_of_the_output() {
    let mut e = engine();
    let mut s = String::with_capacity(OUT_BYTES);
    // fewer spaces in the fixed text than typed: the output still starts with it
    e.convert_fixed("12", "ab<，>   cd", "ab，  c", &mut s);
    assert!(s.starts_with("ab，  c"), "{s:?}");
    // a choice that ends between <S> and its key is not taken
    e.convert_at("", "<S>a<S>b", "X", Choice { keys: 3, text: 1 }, &mut s);
    assert!(!s.starts_with('X') || !s[1..].starts_with('a'), "{s:?}");
}

#[test]
fn context_white_space_at_the_end_and_unknown_keys_are_ignored() {
    let mut e = engine();
    let plain = conv(&mut e, "12", "abc");
    for ctx in ["12 ", "12\n", "12\t  ", "12\u{3000}"] {
        assert_eq!(conv(&mut e, ctx, "abc"), plain, "context {ctx:?}");
    }
    // keys the model does not know write nothing (as UNK they wrote a stray character)
    assert_eq!(conv(&mut e, "12", "a中b<foo>c"), plain);
}
