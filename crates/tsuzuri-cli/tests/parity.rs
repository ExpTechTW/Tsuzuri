//! The packed model against the PyTorch reference: greedy outputs must equal the
//! reference's int8 simulation on every fixture row.
//!
//! The fixture is made by the reference implementation, which is not in this repository,
//! so the test reads it from the path in `TSUZURI_PARITY_FIXTURE` and skips without it. The model is
//! `models/tsuzuri-v1.tsz`, or the path in `TSUZURI_PARITY_MODEL`.

use std::path::PathBuf;

use tsuzuri_model::{Model, State};

#[test]
fn greedy_outputs_equal_pytorch_int8() {
    let Some(fixture) = std::env::var_os("TSUZURI_PARITY_FIXTURE").map(PathBuf::from) else {
        eprintln!("skipped: set TSUZURI_PARITY_FIXTURE to a parity fixture to run this test");
        return;
    };
    let model = std::env::var_os("TSUZURI_PARITY_MODEL")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../models/tsuzuri-v1.tsz"));
    assert!(fixture.is_file(), "TSUZURI_PARITY_FIXTURE: {} is not a file", fixture.display());
    assert!(model.is_file(), "model {} is missing (TSUZURI_PARITY_MODEL sets another)", model.display());
    let m = Model::open(&model).unwrap();
    let fx: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&fixture).unwrap()).unwrap();
    let ids = |v: &serde_json::Value| -> Vec<u32> { v.as_array().unwrap().iter().map(|x| x.as_u64().unwrap() as u32).collect() };
    let mut st = State::new(&m, m.config.max_len);
    let mut out = vec![0u32; m.config.max_out];
    let mut differ = Vec::new();
    let rows = fx["rows"].as_array().unwrap();
    assert!(!rows.is_empty(), "the fixture has no rows");
    for (i, r) in rows.iter().enumerate() {
        st.truncate(0);
        for t in ids(&r["prefix"]) {
            m.step(&mut st, t);
        }
        let n = m.greedy(&mut st, &mut out);
        if out[..n] != ids(&r["int8"])[..] {
            differ.push(i);
        }
    }
    assert!(differ.is_empty(), "rows {differ:?} of {} differ from PyTorch int8", rows.len());
    eprintln!("{} fixture rows equal PyTorch int8", rows.len());
}
