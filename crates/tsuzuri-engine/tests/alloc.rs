//! Typing does not allocate: after the engine is built, `convert` runs on preallocated buffers
//! (the rule: the hot loop of key, generate and backspace allocates nothing). One test per binary, and only
//! allocations on the test's own thread are counted.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::sync::atomic::{AtomicUsize, Ordering};

use tsuzuri_engine::{Candidates, Choice, Engine, MAX_CANDIDATES, Mode, OUT_BYTES, unit_start};
use tsuzuri_model::Model;
use tsuzuri_model::format::ModelFile;
use tsuzuri_model::testing::tiny_model_bytes;

struct Counting;

static ALLOCS: AtomicUsize = AtomicUsize::new(0);

thread_local! {
    static COUNT: Cell<bool> = const { Cell::new(false) };
}

fn note() {
    if COUNT.with(Cell::get) {
        ALLOCS.fetch_add(1, Ordering::Relaxed);
    }
}

unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        note();
        unsafe { System.alloc(l) }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        unsafe { System.dealloc(p, l) }
    }
    unsafe fn realloc(&self, p: *mut u8, l: Layout, n: usize) -> *mut u8 {
        note();
        unsafe { System.realloc(p, l, n) }
    }
}

#[global_allocator]
static A: Counting = Counting;

#[test]
fn typing_and_backspace_do_not_allocate() {
    let mut e = Engine::new(Model::load(ModelFile::from_bytes(tiny_model_bytes(3)).unwrap()).unwrap());
    let mut out = String::with_capacity(OUT_BYTES);
    let mut cands = Candidates::new();
    e.convert("12", "a", &mut out);
    COUNT.with(|c| c.set(true));
    // candidate lists (the candidate window) and fixed output (chosen segments)
    e.candidates("0123", "abc", "", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut cands);
    e.candidates("0123", "abc", "5", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut cands);
    e.candidates("0123", "abc", "56", Choice::NONE, Mode::NextChar, MAX_CANDIDATES, &mut cands);
    e.convert_fixed("0123", "abcd", "567", &mut out);
    // clauses, punctuation alone, whole choices, fixed text over clauses, candidates of a later clause
    e.candidates("0123", "ab<，>cd", "", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut cands);
    e.candidates("0123", "ab<，>cd", "57", Choice { keys: 2, text: 1 }, Mode::NextChar, MAX_CANDIDATES, &mut cands);
    e.convert_at("0123", "abcd", "98", Choice::whole(2, "98"), &mut out);
    e.convert_at("0123", "abcd", "987", Choice { keys: 2, text: 2 }, &mut out);
    e.convert_fixed("0123", "ab<，>cd<。>", "55，7", &mut out);
    for keys in ["a", "ab", "abc", "abcd", "abc", "ab<S>c", "hgfe", "h<，>x中", "h<，>x中<！><？>", "<！><？>", "ab<S>1 cd"] {
        e.convert("0123", keys, &mut out);
        let _ = (e.status(), e.hint());
    }
    // zhuyin repairs (aliases, order, a doubled light tone) and the least characters
    for keys in ["yp3ai7", "ij3su377", "g h3b4g h3", "us cl3", "tell us more"] {
        e.convert("0123", keys, &mut out);
    }
    // a long row, cut at max_out
    e.convert("0123", "g g g g g g g g g g g g ", &mut out);
    // Backspace by unit: where the last unit starts, then the shorter row
    for (keys, shown) in [("rup wu0 wu0 fu4cp3cl3", "今天天氣很好"), ("arigatou", "ありがとう"), ("su3<S>a", "你A"), ("hello", "hello")] {
        let keep = unit_start(keys, shown);
        e.convert("0123", &keys[..keep], &mut out);
    }
    e.reset();
    e.convert("98765432109876543210987654321098765", "abcdefgh", &mut out);
    e.convert("", "", &mut out);
    COUNT.with(|c| c.set(false));
    assert_eq!(ALLOCS.load(Ordering::Relaxed), 0);
    // the counter itself sees allocations
    COUNT.with(|c| c.set(true));
    drop(std::hint::black_box(Box::new(1u8)));
    COUNT.with(|c| c.set(false));
    assert_eq!(ALLOCS.load(Ordering::Relaxed), 1);
}
