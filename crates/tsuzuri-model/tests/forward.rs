//! The forward pass and the model file on the tiny random model (no packed model needed). Parity with
//! PyTorch on the real model is `tsuzuri parity` and `crates/tsuzuri-cli/tests/parity.rs`.

use tsuzuri_model::format::ModelFile;
use tsuzuri_model::testing::{tiny_config, tiny_model_bytes, tiny_vocab};
use tsuzuri_model::{Model, State};

fn model() -> Model {
    Model::load(ModelFile::from_bytes(tiny_model_bytes(7)).unwrap()).unwrap()
}

fn logits_of(m: &Model, st: &mut State, seq: &[u32]) -> Vec<f32> {
    for &t in seq {
        m.step(st, t);
    }
    m.logits(st);
    st.logits.clone()
}

#[test]
fn file_round_trip() {
    let f = ModelFile::from_bytes(tiny_model_bytes(7)).unwrap();
    assert_eq!(f.config, tiny_config());
    assert_eq!(f.vocab, tiny_vocab());
    assert_eq!(f.engram.total_rows(), 53 + 59 + 61 + 67);
    assert!(f.file_len() % 64 == 0);
}

#[test]
fn rejects_corrupt_files() {
    let good = tiny_model_bytes(7);
    let mut bad = good.clone();
    bad[0] = b'X';
    assert!(ModelFile::from_bytes(bad).is_err());
    let mut bad = good.clone();
    bad[4] = 99; // version
    assert!(ModelFile::from_bytes(bad).is_err());
    assert!(ModelFile::from_bytes(good[..good.len() / 2].to_vec()).is_err());
}

#[test]
fn truncating_and_refeeding_matches_a_fresh_row() {
    let m = model();
    let seq = [2, 14, 15, 3, 6, 7, 8, 4, 16, 17];
    let want = logits_of(&m, &mut State::new(&m, 64), &seq);
    let mut st = State::new(&m, 64);
    logits_of(&m, &mut st, &[2, 14, 15, 3, 6, 9, 10, 11, 12]);
    st.truncate(5);
    assert_eq!(st.tokens(), &seq[..5]);
    assert_eq!(logits_of(&m, &mut st, &seq[5..]), want);
}

#[test]
fn earlier_positions_do_not_see_later_ones() {
    let m = model();
    let mut a = State::new(&m, 64);
    let mut b = State::new(&m, 64);
    let la = logits_of(&m, &mut a, &[2, 14, 3, 6]);
    let lb = logits_of(&m, &mut b, &[2, 14, 3, 6]);
    assert_eq!(la, lb);
    logits_of(&m, &mut a, &[7, 8]);
    a.truncate(4);
    // position 3's output depends only on positions 0..=3: recompute it from the cache of a longer row
    a.truncate(3);
    assert_eq!(logits_of(&m, &mut a, &[6]), lb);
}

#[test]
fn greedy_stops_at_the_output_limit_or_eos() {
    let m = model();
    let mut st = State::new(&m, 64);
    for t in [2, 14, 3, 6, 7, 4] {
        m.step(&mut st, t);
    }
    let mut out = [0u32; 8];
    let n = m.greedy(&mut st, &mut out);
    assert!(n <= 8);
    assert!(out[..n].iter().all(|&t| t != tsuzuri_model::forward::EOS));
    assert_eq!(st.len(), 6 + n.saturating_sub(1).min(7));
}
