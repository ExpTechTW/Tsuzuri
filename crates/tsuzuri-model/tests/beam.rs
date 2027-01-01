//! Beam search on the tiny random model: width 1 is greedy, and every hypothesis's score is the sum of
//! log-probabilities that feeding it into a fresh row gives (so the shared-prefix slots hold the right keys).

use tsuzuri_model::format::ModelFile;
use tsuzuri_model::forward::EOS;
use tsuzuri_model::testing::tiny_model_bytes;
use tsuzuri_model::{Beam, Model, State};

fn model(seed: u64) -> Model {
    Model::load(ModelFile::from_bytes(tiny_model_bytes(seed)).unwrap()).unwrap()
}

const ROWS: [&[u32]; 4] = [&[2, 14, 3, 6, 7, 4], &[2, 3, 8, 9, 10, 4], &[2, 15, 16, 17, 3, 6, 4], &[2, 3, 13, 4, 18]];

fn prefix(m: &Model, row: &[u32]) -> State {
    let mut st = State::new(m, 64);
    for &t in row {
        m.step(&mut st, t);
    }
    st
}

/// Sum of log-softmax of `out` (then `<eos>` if it is shorter than `max_new`) after `row`.
fn score_of(m: &Model, row: &[u32], out: &[u32], max_new: usize) -> f32 {
    let mut st = prefix(m, row);
    let mut total = 0.0;
    let lp = |st: &mut State, t: u32| {
        m.logits(st);
        let mx = st.logits.iter().fold(f32::NEG_INFINITY, |a, &b| a.max(b));
        let lse = mx + st.logits.iter().map(|&v| (v - mx).exp()).sum::<f32>().ln();
        st.logits[t as usize] - lse
    };
    for &t in out {
        total += lp(&mut st, t);
        m.step(&mut st, t);
    }
    if out.len() < max_new {
        total += lp(&mut st, EOS);
    }
    total
}

#[test]
fn width_one_is_greedy() {
    for seed in [1, 2, 3] {
        let m = model(seed);
        let mut bm = Beam::new(&m, 1, 4);
        for row in ROWS {
            let st = prefix(&m, row);
            m.beam_search(&st, &mut bm, 8, 1);
            let mut g = prefix(&m, row);
            let mut out = [0u32; 8];
            let n = m.greedy(&mut g, &mut out);
            assert_eq!(bm.get(0).0, &out[..n], "seed {seed} row {row:?}");
        }
    }
}

#[test]
fn hypotheses_are_distinct_sorted_and_scored_right() {
    let m = model(7);
    let mut bm = Beam::new(&m, 4, 9);
    for row in ROWS {
        for max_new in [1, 3, 8] {
            let st = prefix(&m, row);
            m.beam_search(&st, &mut bm, max_new, 9);
            assert!(!bm.is_empty());
            for i in 0..bm.len() {
                let (ids, s) = bm.get(i);
                assert!(ids.len() <= max_new && !ids.contains(&EOS));
                if i > 0 {
                    assert!(bm.get(i - 1).1 >= s);
                }
                for j in 0..i {
                    assert_ne!(bm.get(j).0, ids, "duplicate hypothesis");
                }
                let want = score_of(&m, row, ids, max_new);
                assert!((want - s).abs() < 1e-4, "row {row:?} hyp {ids:?}: beam {s}, recomputed {want}");
            }
        }
    }
}

#[test]
fn the_row_state_is_left_untouched() {
    let m = model(5);
    let mut bm = Beam::new(&m, 3, 5);
    let st = prefix(&m, ROWS[0]);
    let before = st.tokens().to_vec();
    m.beam_search(&st, &mut bm, 8, 5);
    assert_eq!(st.tokens(), &before[..]);
    let mut a = prefix(&m, ROWS[0]);
    let mut b = st;
    let (mut oa, mut ob) = ([0u32; 8], [0u32; 8]);
    assert_eq!(m.greedy(&mut a, &mut oa), m.greedy(&mut b, &mut ob));
    assert_eq!(oa, ob);
}
