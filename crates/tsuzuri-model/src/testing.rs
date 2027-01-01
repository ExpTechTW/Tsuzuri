//! A tiny random model in the real file format, for tests that must run without a packed model (CI, the
//! allocation tests). Not a real model: outputs are arbitrary but deterministic.

use crate::config::ModelConfig;
use crate::format::{DType, Writer, f32_to_f16};

/// Shape of the tiny model: the v1 structure at toy size.
pub fn tiny_config() -> ModelConfig {
    ModelConfig {
        vocab_size: 6 + 8 + 10,
        d_model: 16,
        n_layers: 2,
        n_heads: 2,
        ffn_hidden: 24,
        engram_layer: 1,
        engram_orders: vec![2, 3],
        engram_heads: 2,
        engram_dim: 4,
        engram_table_size: 50,
        conv_kernel: 4,
        rope_theta: 10_000.0,
        max_len: 64,
        max_out: 8,
    }
}

/// Vocabulary: the six specials, key tokens `k:a`..`k:h`, then the characters `0`..`9`.
pub fn tiny_vocab() -> Vec<String> {
    let mut v: Vec<String> = ["<pad>", "<unk>", "<ctx>", "<key>", "<out>", "<eos>"].map(String::from).to_vec();
    v.extend((b'a'..=b'h').map(|c| format!("k:{}", c as char)));
    v.extend((0..10).map(|i| i.to_string()));
    v
}

struct Lcg(u64);

impl Lcg {
    fn next(&mut self) -> f32 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((self.0 >> 40) as f32 / (1u64 << 24) as f32) * 2.0 - 1.0
    }
}

/// The tiny model's file bytes, from a fixed seed.
pub fn tiny_model_bytes(seed: u64) -> Vec<u8> {
    let c = tiny_config();
    let mut r = Lcg(seed);
    let sizes: Vec<u64> = vec![53, 59, 61, 67];
    let offsets: Vec<u64> = sizes.iter().scan(0, |a, &s| { let o = *a; *a += s; Some(o) }).collect();
    let max_order = 3;
    let mult: Vec<u64> = (0..sizes.len() * max_order).map(|i| 1_000_003 + 7919 * i as u64).collect();
    let rows: usize = sizes.iter().sum::<u64>() as usize;
    let mut w = Writer::new(c.clone(), "tiny test model".into(), tiny_vocab(), sizes, offsets, mult);
    let (d, v, ffn) = (c.d_model, c.vocab_size, c.ffn_hidden);
    let mut linear = |w: &mut Writer, name: &str, rows: usize, cols: usize| {
        let q: Vec<u8> = (0..rows * cols).map(|_| (r.next() * 127.0).round() as i8 as u8).collect();
        let s: Vec<u8> = (0..rows).flat_map(|_| (0.004f32 + 0.002 * r.next()).to_le_bytes()).collect();
        w.add(name, DType::I8, &[rows, cols], q);
        w.add(&format!("{name}.scale"), DType::F32, &[rows], s);
    };
    linear(&mut w, "embed", v, d);
    let ones: Vec<u8> = (0..d).flat_map(|_| 1.0f32.to_le_bytes()).collect();
    for i in 0..c.n_layers {
        w.add(&format!("blocks.{i}.norm1"), DType::F32, &[d], ones.clone());
        linear(&mut w, &format!("blocks.{i}.qkv"), 3 * d, d);
        linear(&mut w, &format!("blocks.{i}.o"), d, d);
        w.add(&format!("blocks.{i}.norm2"), DType::F32, &[d], ones.clone());
        linear(&mut w, &format!("blocks.{i}.w1"), 2 * ffn, d);
        linear(&mut w, &format!("blocks.{i}.w2"), d, ffn);
    }
    let mut r2 = Lcg(seed ^ 0x5eed);
    let table: Vec<u8> = (0..rows * c.engram_dim).map(|_| (r2.next() * 127.0).round() as i8 as u8).collect();
    let scales: Vec<u8> = (0..rows).flat_map(|_| f32_to_f16(0.01 + 0.005 * r2.next()).to_le_bytes()).collect();
    w.add("engram.table", DType::I8, &[rows, c.engram_dim], table);
    w.add("engram.table.scale", DType::F16, &[rows], scales);
    let e_dim = c.engram_tables() * c.engram_dim;
    linear(&mut w, "engram.wk", d, e_dim);
    linear(&mut w, "engram.wv", d, e_dim);
    for n in ["norm_h", "norm_k", "norm_v"] {
        w.add(&format!("engram.{n}"), DType::F32, &[d], ones.clone());
    }
    let conv: Vec<u8> = (0..d * c.conv_kernel).flat_map(|_| (0.5 * r2.next()).to_le_bytes()).collect();
    w.add("engram.conv", DType::F32, &[d, c.conv_kernel], conv);
    w.add("norm_f", DType::F32, &[d], ones);
    w.to_bytes()
}
