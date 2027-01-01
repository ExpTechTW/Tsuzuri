//! The int8 forward pass, one token at a time with a KV cache (the contract in `tsuzuri-kernels`).
//!
//! Per token at position `p` (positions count from the row's first token `<ctx>`):
//!
//! 1. `x = embed[tok]` (int8 row times its scale);
//! 2. before block `engram_layer`: the 12 Engram rows of the suffix n-grams ending at `p` are concatenated into
//!    `e` (384), `k = Wk e`, `v = Wv e`, `alpha = sigmoid(rms(x)·nh · rms(k)·nk / sqrt(d))`, `val = alpha v`,
//!    `z = rms(val)·nv`, `y = causal depthwise conv of z over positions p-3..=p`, `x += val + silu(y)`;
//! 3. each block: `x += Wo attn(RoPE(q), RoPE(k), v)` with `q, k, v = Wqkv (rms(x)·n1)`, causal softmax over
//!    positions 0..=p; then `x += W2 (silu(a) * b)` with `[a; b] = W1 (rms(x)·n2)`;
//! 4. logits (only when asked): `embed · rms(x)·nf`, the head's input kept in fp32.
//!
//! Every Linear quantises its input per vector to int8; norms, RoPE, attention, the gate and the conv are fp32.
//! The state keeps keys, values and the Engram conv input per position, so a row can be cut back to any
//! prefix ([`State::truncate`]) and continued: the engine reuses the context and keys typed so far.
//!
//! One step reads earlier positions through a cache ([`Cache`]): the [`State`] of one row, or the beam search
//! ([`crate::beam`]), where every hypothesis shares the row's prefix and keeps only its own output positions.

use std::path::Path;

use tsuzuri_kernels::scalar::{matvec_i8, quantize_row};

use crate::config::ModelConfig;
use crate::engram::EngramLayout;
use crate::format::{ModelFile, f16_to_f32};

pub const PAD: u32 = 0;
pub const UNK: u32 = 1;
pub const CTX: u32 = 2;
pub const KEY: u32 = 3;
pub const OUT: u32 = 4;
pub const EOS: u32 = 5;
/// Tokens before the first character: `<pad> <unk> <ctx> <key> <out> <eos>`.
pub const SPECIALS: usize = 6;

const EPS: f32 = 1e-6;

/// A slice of the mapped model file. Private: it is only dereferenced through the `Model` that owns the file.
#[derive(Clone, Copy)]
struct Span<T> {
    ptr: *const T,
    len: usize,
}

impl<T> Span<T> {
    fn of(s: &[T]) -> Self {
        Self { ptr: s.as_ptr(), len: s.len() }
    }
    #[inline]
    fn get(&self) -> &[T] {
        // SAFETY: built from a slice of the ModelFile that the owning Model keeps alive and never mutates;
        // the mapping does not move when the Model does.
        unsafe { std::slice::from_raw_parts(self.ptr, self.len) }
    }
}

/// An int8 Linear layer: row-major weights, one scale per output row.
struct Lin {
    w: Span<i8>,
    s: Span<f32>,
    rows: usize,
    cols: usize,
}

impl Lin {
    fn load(f: &ModelFile, name: &str, rows: usize, cols: usize) -> Result<Self, String> {
        let w = Span::of(f.i8s(name, &[rows, cols])?);
        let s = Span::of(f.f32s(&format!("{name}.scale"), &[rows])?);
        Ok(Self { w, s, rows, cols })
    }

    /// `y = W x` with `x` quantised per vector into the scratch `q`.
    #[inline]
    fn apply(&self, x: &[f32], q: &mut [i8], y: &mut [f32]) {
        let q = &mut q[..self.cols];
        let sx = quantize_row(&x[..self.cols], q);
        self.apply_q(q, sx, y);
    }

    #[inline]
    fn apply_q(&self, q: &[i8], sx: f32, y: &mut [f32]) {
        matvec_i8(self.w.get(), self.s.get(), &q[..self.cols], sx, &mut y[..self.rows]);
    }
}

struct Block {
    norm1: Span<f32>,
    qkv: Lin,
    o: Lin,
    norm2: Span<f32>,
    w1: Lin,
    w2: Lin,
}

struct Engram {
    table: Span<i8>,
    /// fp16 bits, one per table row.
    scale: Span<u16>,
    wk: Lin,
    wv: Lin,
    norm_h: Span<f32>,
    norm_k: Span<f32>,
    norm_v: Span<f32>,
    /// `d x kernel`, row-major (PyTorch `[d, 1, kernel]`).
    conv: Span<f32>,
}

/// A loaded model: the mapped file plus pointers into it. Shared by any number of [`State`]s.
pub struct Model {
    file: ModelFile,
    pub config: ModelConfig,
    embed: Span<i8>,
    embed_scale: Span<f32>,
    blocks: Vec<Block>,
    engram: Engram,
    norm_f: Span<f32>,
    /// `max_len x head_dim/2`.
    rope_cos: Vec<f32>,
    rope_sin: Vec<f32>,
}

// SAFETY: the spans point into the read-only mapping owned by `file`; nothing is mutated after loading.
unsafe impl Send for Model {}
unsafe impl Sync for Model {}

/// Working buffers of one forward step. Allocated once.
pub(crate) struct Scratch {
    /// The residual stream; after a step, the last token's final hidden state.
    pub(crate) x: Vec<f32>,
    pub(crate) xn: Vec<f32>,
    xn2: Vec<f32>,
    q8: Vec<i8>,
    qkv: Vec<f32>,
    att: Vec<f32>,
    ao: Vec<f32>,
    h1: Vec<f32>,
    act: Vec<f32>,
    e: Vec<f32>,
    ek: Vec<f32>,
    ev: Vec<f32>,
    rows: Vec<u32>,
}

impl Scratch {
    pub(crate) fn new(c: &ModelConfig) -> Self {
        let d = c.d_model;
        let e_dim = c.engram_tables() * c.engram_dim;
        let widest = d.max(c.ffn_hidden).max(e_dim);
        Self {
            x: vec![0.0; d],
            xn: vec![0.0; d],
            xn2: vec![0.0; d],
            q8: vec![0; widest],
            qkv: vec![0.0; 3 * d],
            att: vec![0.0; c.max_len],
            ao: vec![0.0; d],
            h1: vec![0.0; 2 * c.ffn_hidden],
            act: vec![0.0; c.ffn_hidden],
            e: vec![0.0; e_dim],
            ek: vec![0.0; d],
            ev: vec![0.0; d],
            rows: vec![0; c.engram_tables()],
        }
    }

    pub(crate) fn bytes(&self) -> usize {
        4 * (self.x.len() * 3 + self.qkv.len() + self.att.len() + self.ao.len() + self.h1.len() + self.act.len())
            + 4 * (self.e.len() + self.ek.len() + self.ev.len() + self.rows.len())
            + self.q8.len()
    }
}

/// Where one step reads the keys, values and Engram conv inputs of earlier positions, and stores those of the
/// current one. `kv(layer, pos)` and `z(pos)` of the current position are valid after `put_kv` / `put_z`.
pub(crate) trait Cache {
    fn kv(&self, layer: usize, t: usize) -> (&[f32], &[f32]);
    fn z(&self, t: usize) -> &[f32];
    fn put_kv(&mut self, layer: usize, k: &[f32], v: &[f32]);
    fn put_z(&mut self, z: &[f32]);
}

/// One conversion row in progress: tokens so far, the caches, and scratch space. Allocated once.
pub struct State {
    pub(crate) cap: usize,
    pub(crate) len: usize,
    pub(crate) tokens: Vec<u32>,
    /// `layers x cap x d`.
    pub(crate) k: Vec<f32>,
    pub(crate) v: Vec<f32>,
    /// Engram conv input per position, `cap x d`.
    pub(crate) z: Vec<f32>,
    pub(crate) sc: Scratch,
    /// Logits of the last fed token, after [`Model::logits`].
    pub logits: Vec<f32>,
}

struct StateCache<'a> {
    k: &'a mut [f32],
    v: &'a mut [f32],
    z: &'a mut [f32],
    cap: usize,
    d: usize,
    pos: usize,
}

impl Cache for StateCache<'_> {
    #[inline]
    fn kv(&self, layer: usize, t: usize) -> (&[f32], &[f32]) {
        let b = (layer * self.cap + t) * self.d;
        (&self.k[b..b + self.d], &self.v[b..b + self.d])
    }
    #[inline]
    fn z(&self, t: usize) -> &[f32] {
        &self.z[t * self.d..(t + 1) * self.d]
    }
    fn put_kv(&mut self, layer: usize, k: &[f32], v: &[f32]) {
        let b = (layer * self.cap + self.pos) * self.d;
        self.k[b..b + self.d].copy_from_slice(k);
        self.v[b..b + self.d].copy_from_slice(v);
    }
    fn put_z(&mut self, z: &[f32]) {
        self.z[self.pos * self.d..(self.pos + 1) * self.d].copy_from_slice(z);
    }
}

impl State {
    pub fn new(m: &Model, cap: usize) -> Self {
        let c = &m.config;
        let d = c.d_model;
        let cap = cap.min(c.max_len);
        Self {
            cap,
            len: 0,
            tokens: vec![0; cap],
            k: vec![0.0; c.n_layers * cap * d],
            v: vec![0.0; c.n_layers * cap * d],
            z: vec![0.0; cap * d],
            sc: Scratch::new(c),
            logits: vec![0.0; c.vocab_size],
        }
    }

    /// Positions held.
    pub fn len(&self) -> usize {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Longest row this state can hold.
    pub fn capacity(&self) -> usize {
        self.cap
    }

    /// Tokens fed so far.
    pub fn tokens(&self) -> &[u32] {
        &self.tokens[..self.len]
    }

    /// Forgets every position from `n` on; the next token is fed at position `n`.
    pub fn truncate(&mut self, n: usize) {
        self.len = self.len.min(n);
    }

    /// Bytes of the caches and scratch (what one open conversion costs on top of the mapped model).
    pub fn bytes(&self) -> usize {
        4 * (self.tokens.len() + self.k.len() + self.v.len() + self.z.len() + self.logits.len()) + self.sc.bytes()
    }
}

#[inline]
fn dot(a: &[f32], b: &[f32]) -> f32 {
    // eight partial sums, so that the compiler can keep them in vector registers
    let mut acc = [0.0f32; 8];
    let (ca, cb) = (a.chunks_exact(8), b.chunks_exact(8));
    let (ra, rb) = (ca.remainder(), cb.remainder());
    for (x, y) in ca.zip(cb) {
        for i in 0..8 {
            acc[i] += x[i] * y[i];
        }
    }
    let mut s = acc.iter().sum::<f32>();
    for (x, y) in ra.iter().zip(rb) {
        s += x * y;
    }
    s
}

#[inline]
fn dot_i8(a: &[i8], b: &[f32]) -> f32 {
    let mut acc = [0.0f32; 8];
    let (ca, cb) = (a.chunks_exact(8), b.chunks_exact(8));
    let (ra, rb) = (ca.remainder(), cb.remainder());
    for (x, y) in ca.zip(cb) {
        for i in 0..8 {
            acc[i] += x[i] as f32 * y[i];
        }
    }
    let mut s = acc.iter().sum::<f32>();
    for (x, y) in ra.iter().zip(rb) {
        s += *x as f32 * y;
    }
    s
}

/// `out = x / sqrt(mean(x^2) + eps) * w` (PyTorch: `x * rsqrt(...)`, then `* weight`).
#[inline]
fn rmsnorm(x: &[f32], w: &[f32], out: &mut [f32]) {
    let ms = x.iter().map(|v| v * v).sum::<f32>() / x.len() as f32;
    let r = 1.0 / (ms + EPS).sqrt();
    for ((o, &v), &g) in out.iter_mut().zip(x).zip(w) {
        *o = v * r * g;
    }
}

#[inline]
fn silu(x: f32) -> f32 {
    x / (1.0 + (-x).exp())
}

/// Non-interleaved rotary embedding of one head: the first half pairs with the second half.
#[inline]
fn rope(h: &mut [f32], cos: &[f32], sin: &[f32]) {
    let half = h.len() / 2;
    let (a, b) = h.split_at_mut(half);
    for i in 0..half {
        let (x1, x2) = (a[i], b[i]);
        a[i] = x1 * cos[i] - x2 * sin[i];
        b[i] = x1 * sin[i] + x2 * cos[i];
    }
}

impl Model {
    pub fn open(path: &Path) -> Result<Self, String> {
        Self::load(ModelFile::open(path)?)
    }

    pub fn load(file: ModelFile) -> Result<Self, String> {
        let c = file.config.clone();
        let (d, v, ffn) = (c.d_model, c.vocab_size, c.ffn_hidden);
        let embed = Span::of(file.i8s("embed", &[v, d])?);
        let embed_scale = Span::of(file.f32s("embed.scale", &[v])?);
        let mut blocks = Vec::with_capacity(c.n_layers);
        for i in 0..c.n_layers {
            let n = |s: &str| format!("blocks.{i}.{s}");
            blocks.push(Block {
                norm1: Span::of(file.f32s(&n("norm1"), &[d])?),
                qkv: Lin::load(&file, &n("qkv"), 3 * d, d)?,
                o: Lin::load(&file, &n("o"), d, d)?,
                norm2: Span::of(file.f32s(&n("norm2"), &[d])?),
                w1: Lin::load(&file, &n("w1"), 2 * ffn, d)?,
                w2: Lin::load(&file, &n("w2"), d, ffn)?,
            });
        }
        let rows = file.engram.total_rows() as usize;
        let e_dim = c.engram_tables() * c.engram_dim;
        let engram = Engram {
            table: Span::of(file.i8s("engram.table", &[rows, c.engram_dim])?),
            scale: Span::of(file.f16s("engram.table.scale", &[rows])?),
            wk: Lin::load(&file, "engram.wk", d, e_dim)?,
            wv: Lin::load(&file, "engram.wv", d, e_dim)?,
            norm_h: Span::of(file.f32s("engram.norm_h", &[d])?),
            norm_k: Span::of(file.f32s("engram.norm_k", &[d])?),
            norm_v: Span::of(file.f32s("engram.norm_v", &[d])?),
            conv: Span::of(file.f32s("engram.conv", &[d, c.conv_kernel])?),
        };
        let norm_f = Span::of(file.f32s("norm_f", &[d])?);
        // as rope_tables() in PyTorch: inv = 1 / theta^(2i/hd), angle = position * inv, all in f32
        let half = c.head_dim() / 2;
        let inv: Vec<f32> = (0..half).map(|i| 1.0 / c.rope_theta.powf((2 * i) as f32 / c.head_dim() as f32)).collect();
        let (mut rope_cos, mut rope_sin) = (Vec::with_capacity(c.max_len * half), Vec::with_capacity(c.max_len * half));
        for p in 0..c.max_len {
            for &f in &inv {
                let a = p as f32 * f;
                rope_cos.push(a.cos());
                rope_sin.push(a.sin());
            }
        }
        Ok(Self { file, config: c, embed, embed_scale, blocks, engram, norm_f, rope_cos, rope_sin })
    }

    pub fn vocab(&self) -> &[String] {
        &self.file.vocab
    }

    pub fn engram_layout(&self) -> &EngramLayout {
        &self.file.engram
    }

    /// Provenance text written by the packer.
    pub fn source(&self) -> &str {
        &self.file.source
    }

    pub fn file_len(&self) -> usize {
        self.file.file_len()
    }

    /// Feeds `tok` at position `st.len()`. Allocation-free. Panics if the state is full or the id is out of
    /// range (the engine never lets either happen).
    pub fn step(&self, st: &mut State, tok: u32) {
        let p = st.len;
        assert!(p < st.cap, "state full ({} positions)", st.cap);
        st.tokens[p] = tok;
        let start = (p + 1).saturating_sub(self.file.engram.max_order());
        let mut cache = StateCache { k: &mut st.k, v: &mut st.v, z: &mut st.z, cap: st.cap, d: self.config.d_model, pos: p };
        self.forward(&mut st.sc, &mut cache, tok, p, &st.tokens[start..=p]);
        st.len = p + 1;
    }

    /// One token at position `pos` through every layer; the final hidden state is left in `sc.x`. `recent` holds
    /// the tokens up to and including `tok`, oldest first (only the last `max_order` are read, for the Engram).
    pub(crate) fn forward(&self, sc: &mut Scratch, cache: &mut impl Cache, tok: u32, pos: usize, recent: &[u32]) {
        let c = &self.config;
        let d = c.d_model;
        assert!((tok as usize) < c.vocab_size, "token {tok} out of range");
        assert!(pos < c.max_len, "position {pos} past max_len");
        let t = tok as usize;
        let s = self.embed_scale.get()[t];
        for (x, &q) in sc.x.iter_mut().zip(&self.embed.get()[t * d..(t + 1) * d]) {
            *x = q as f32 * s;
        }
        for (i, b) in self.blocks.iter().enumerate() {
            if i == c.engram_layer {
                self.engram_step(sc, cache, pos, recent);
            }
            self.block_step(i, b, sc, cache, pos);
        }
    }

    fn engram_step(&self, sc: &mut Scratch, cache: &mut impl Cache, p: usize, recent: &[u32]) {
        let c = &self.config;
        let (d, ed, kernel) = (c.d_model, c.engram_dim, c.conv_kernel);
        let g = &self.engram;
        self.file.engram.rows_at(recent, &mut sc.rows);
        let (table, scale) = (g.table.get(), g.scale.get());
        for (j, &r) in sc.rows.iter().enumerate() {
            let r = r as usize;
            let s = f16_to_f32(scale[r]);
            for (e, &q) in sc.e[j * ed..(j + 1) * ed].iter_mut().zip(&table[r * ed..(r + 1) * ed]) {
                *e = q as f32 * s;
            }
        }
        // Wk and Wv read the same input: quantise it once
        let n = sc.e.len();
        let se = quantize_row(&sc.e, &mut sc.q8[..n]);
        g.wk.apply_q(&sc.q8, se, &mut sc.ek);
        g.wv.apply_q(&sc.q8, se, &mut sc.ev);
        rmsnorm(&sc.x, g.norm_h.get(), &mut sc.xn);
        rmsnorm(&sc.ek, g.norm_k.get(), &mut sc.xn2);
        let gate = dot(&sc.xn, &sc.xn2) * (d as f32).powf(-0.5);
        let alpha = 1.0 / (1.0 + (-gate).exp());
        for v in sc.ev.iter_mut() {
            *v *= alpha;
        }
        rmsnorm(&sc.ev, g.norm_v.get(), &mut sc.xn2);
        cache.put_z(&sc.xn2);
        // y[p] = sum_j w[j] z[p - (kernel-1) + j] per channel, j ascending; positions before the row start are zero
        let w = g.conv.get();
        let y = &mut sc.ek;
        y.fill(0.0);
        for j in 0..kernel {
            if let Some(t) = (p + j).checked_sub(kernel - 1) {
                let z = cache.z(t);
                for ch in 0..d {
                    y[ch] += w[ch * kernel + j] * z[ch];
                }
            }
        }
        for ch in 0..d {
            sc.x[ch] += sc.ev[ch] + silu(y[ch]);
        }
    }

    fn block_step(&self, layer: usize, b: &Block, sc: &mut Scratch, cache: &mut impl Cache, p: usize) {
        let c = &self.config;
        let (d, nh, hd, ffn) = (c.d_model, c.n_heads, c.head_dim(), c.ffn_hidden);
        rmsnorm(&sc.x, b.norm1.get(), &mut sc.xn);
        b.qkv.apply(&sc.xn, &mut sc.q8, &mut sc.qkv);
        let half = hd / 2;
        let (cos, sin) = (&self.rope_cos[p * half..(p + 1) * half], &self.rope_sin[p * half..(p + 1) * half]);
        let (q, kv) = sc.qkv.split_at_mut(d);
        let (k, v) = kv.split_at_mut(d);
        for h in 0..nh {
            rope(&mut q[h * hd..(h + 1) * hd], cos, sin);
            rope(&mut k[h * hd..(h + 1) * hd], cos, sin);
        }
        cache.put_kv(layer, k, v);
        let scale = 1.0 / (hd as f32).sqrt();
        for h in 0..nh {
            let qh = &q[h * hd..(h + 1) * hd];
            let mut mx = f32::NEG_INFINITY;
            for (t, a) in sc.att[..=p].iter_mut().enumerate() {
                let s = dot(qh, &cache.kv(layer, t).0[h * hd..(h + 1) * hd]) * scale;
                *a = s;
                mx = mx.max(s);
            }
            let mut sum = 0.0f32;
            for a in &mut sc.att[..=p] {
                *a = (*a - mx).exp();
                sum += *a;
            }
            let out = &mut sc.ao[h * hd..(h + 1) * hd];
            out.fill(0.0);
            for (t, &a) in sc.att[..=p].iter().enumerate() {
                let w = a / sum;
                for (o, &vv) in out.iter_mut().zip(&cache.kv(layer, t).1[h * hd..(h + 1) * hd]) {
                    *o += w * vv;
                }
            }
        }
        b.o.apply(&sc.ao, &mut sc.q8, &mut sc.xn2);
        for (x, &y) in sc.x.iter_mut().zip(&sc.xn2) {
            *x += y;
        }
        rmsnorm(&sc.x, b.norm2.get(), &mut sc.xn);
        b.w1.apply(&sc.xn, &mut sc.q8, &mut sc.h1);
        for j in 0..ffn {
            sc.act[j] = silu(sc.h1[j]) * sc.h1[ffn + j];
        }
        b.w2.apply(&sc.act, &mut sc.q8, &mut sc.xn2);
        for (x, &y) in sc.x.iter_mut().zip(&sc.xn2) {
            *x += y;
        }
    }

    /// Logits of the hidden state `x` (the head: `embed · rms(x)·nf`, input in fp32). `xn` is scratch.
    pub(crate) fn head(&self, x: &[f32], xn: &mut [f32], logits: &mut [f32]) {
        let d = self.config.d_model;
        rmsnorm(x, self.norm_f.get(), xn);
        let (e, s) = (self.embed.get(), self.embed_scale.get());
        for (v, l) in logits.iter_mut().enumerate() {
            *l = s[v] * dot_i8(&e[v * d..(v + 1) * d], xn);
        }
    }

    /// Logits of the last fed token into `st.logits`. Allocation-free.
    pub fn logits(&self, st: &mut State) {
        self.head(&st.sc.x, &mut st.sc.xn, &mut st.logits);
    }

    /// Greedy decoding after a prefix that ends with `<out>` (already fed): writes output ids (without `<eos>`)
    /// into `out` and returns how many; at most `out.len()` ids, the same ids as the reference implementation's
    /// greedy decoding with `out.len()` new tokens at most. Leaves the generated tokens in the state except the last. Allocation-free.
    pub fn greedy(&self, st: &mut State, out: &mut [u32]) -> usize {
        self.greedy_min(st, out, 0, &[])
    }

    /// [`Model::greedy`] that writes at least `min` ids: until then `<eos>` and the ids in `later` (at most
    /// the ones that should close the output, such as its final punctuation) are never chosen. With `min` 0
    /// it is exactly `greedy`. Allocation-free.
    pub fn greedy_min(&self, st: &mut State, out: &mut [u32], min: usize, later: &[u32]) -> usize {
        let mut n = 0;
        while n < out.len() {
            self.logits(st);
            if n < min {
                st.logits[EOS as usize] = f32::NEG_INFINITY;
                for &t in later {
                    st.logits[t as usize] = f32::NEG_INFINITY;
                }
            }
            let t = argmax(&st.logits);
            if t == EOS {
                break;
            }
            out[n] = t;
            n += 1;
            if n == out.len() || st.len == st.cap {
                break;
            }
            self.step(st, t);
        }
        n
    }
}

/// Index of the largest value; the first one on ties (as `torch.argmax`).
pub fn argmax(x: &[f32]) -> u32 {
    let mut best = 0;
    for (i, &v) in x.iter().enumerate() {
        if v > x[best] {
            best = i;
        }
    }
    best as u32
}
