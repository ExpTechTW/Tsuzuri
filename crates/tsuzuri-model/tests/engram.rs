//! The Rust hash against rows computed by the reference implementation for the v1 layout.

#[path = "engram_fixture.rs"]
mod fx;

use tsuzuri_model::config::ModelConfig;
use tsuzuri_model::engram::EngramLayout;

fn layout() -> EngramLayout {
    let c = ModelConfig::v1();
    let mult: Vec<u64> = fx::MULT.iter().flatten().copied().collect();
    EngramLayout::new(&c.engram_orders, c.engram_heads, &fx::SIZES, &fx::OFFSETS, &mult).unwrap()
}

#[test]
fn full_row_matches_python() {
    let l = layout();
    assert_eq!(l.total_rows(), 1_470_726); // 47,063,232 Engram parameters / 32 dims
    let mut got = vec![0u32; fx::TOKENS.len() * l.n_tables()];
    l.rows_all(&fx::TOKENS, &mut got);
    let want: Vec<u32> = fx::ROWS.iter().flatten().copied().collect();
    assert_eq!(got, want);
}

#[test]
fn incremental_rows_need_only_the_last_tokens() {
    let l = layout();
    let mut row = vec![0u32; l.n_tables()];
    for t in 0..fx::TOKENS.len() {
        let start = (t + 1).saturating_sub(l.max_order());
        l.rows_at(&fx::TOKENS[start..=t], &mut row);
        assert_eq!(row, fx::ROWS[t], "position {t}");
    }
}

#[test]
fn rejects_offsets_that_do_not_tile_the_table() {
    let c = ModelConfig::v1();
    let mult: Vec<u64> = fx::MULT.iter().flatten().copied().collect();
    let mut offsets = fx::OFFSETS;
    offsets[3] += 1;
    assert!(EngramLayout::new(&c.engram_orders, c.engram_heads, &fx::SIZES, &offsets, &mult).is_err());
}
