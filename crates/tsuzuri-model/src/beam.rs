//! Beam search for whole-output candidates (n-best).
//!
//! Every hypothesis continues the same row: the prefix up to `<out>` (and any fixed output tokens) stays in the
//! row's [`State`] and is read by all of them. Each hypothesis keeps only its own output positions. Step `s`
//! writes one new slot per live hypothesis (keys and values of every layer, plus the Engram conv input), and a
//! hypothesis remembers which slot holds each of its earlier output positions. So a hypothesis that takes over
//! another's history copies a short list of slot numbers, never keys or values.
//!
//! Memory is `width x (max_out - 1)` slots of `layers x d x 2` floats plus `d` floats. For v1 (width 6, 24
//! output positions, 8 layers, d 512) that is 4.5 MiB of keys and values and 0.28 MiB of conv inputs, on top
//! of the row's state.
//!
//! Scores are sums of log-probabilities without a length penalty. Each step ranks all expansions of the live
//! hypotheses; an `<eos>` among the best `width` finishes its hypothesis, the best `width` others stay live
//! (the usual rule). With width 1 the best hypothesis is therefore exactly the greedy output: same forward
//! pass, same order of operations, ties broken toward the lower token id.

use crate::config::MAX_ORDER;
use crate::forward::{Cache, EOS, Model, Scratch, State};

/// Buffers of one beam search. Allocated once; searching does not allocate.
pub struct Beam {
    width: usize,
    /// Output positions a hypothesis can feed (`max_out - 1`: the last output token is never fed).
    rows: usize,
    /// Longest hypothesis (`max_out` ids).
    steps: usize,
    layers: usize,
    d: usize,
    /// `[slot][layer][d]`, slot = step * width + hypothesis.
    k: Vec<f32>,
    v: Vec<f32>,
    /// `[slot][d]`.
    z: Vec<f32>,
    sc: Scratch,
    logits: Vec<f32>,
    /// Live hypotheses, two buffers of `width` entries: output ids (`steps` each), slot history (`rows` each), score.
    tok: Vec<u32>,
    hist: Vec<u32>,
    score: Vec<f32>,
    cur: usize,
    live: usize,
    /// Expansions of one step: (score, parent, token).
    cand: Vec<(f32, u32, u32)>,
    /// Best next tokens of one hypothesis: (logit, token).
    top: Vec<(f32, u32)>,
    /// Finished hypotheses: storage slots, best first through `order`.
    fin_tok: Vec<u32>,
    fin_len: Vec<usize>,
    fin_score: Vec<f32>,
    order: Vec<usize>,
}

struct BeamCache<'a> {
    pk: &'a [f32],
    pv: &'a [f32],
    pz: &'a [f32],
    pcap: usize,
    plen: usize,
    k: &'a mut [f32],
    v: &'a mut [f32],
    z: &'a mut [f32],
    hist: &'a [u32],
    cur: usize,
    layers: usize,
    d: usize,
}

impl BeamCache<'_> {
    #[inline]
    fn slot(&self, t: usize) -> usize {
        let i = t - self.plen;
        if i < self.hist.len() { self.hist[i] as usize } else { self.cur }
    }
}

impl Cache for BeamCache<'_> {
    #[inline]
    fn kv(&self, layer: usize, t: usize) -> (&[f32], &[f32]) {
        let d = self.d;
        if t < self.plen {
            let b = (layer * self.pcap + t) * d;
            (&self.pk[b..b + d], &self.pv[b..b + d])
        } else {
            let b = (self.slot(t) * self.layers + layer) * d;
            (&self.k[b..b + d], &self.v[b..b + d])
        }
    }
    #[inline]
    fn z(&self, t: usize) -> &[f32] {
        let d = self.d;
        if t < self.plen { &self.pz[t * d..(t + 1) * d] } else { &self.z[self.slot(t) * d..(self.slot(t) + 1) * d] }
    }
    fn put_kv(&mut self, layer: usize, k: &[f32], v: &[f32]) {
        let b = (self.cur * self.layers + layer) * self.d;
        self.k[b..b + self.d].copy_from_slice(k);
        self.v[b..b + self.d].copy_from_slice(v);
    }
    fn put_z(&mut self, z: &[f32]) {
        self.z[self.cur * self.d..(self.cur + 1) * self.d].copy_from_slice(z);
    }
}

/// `top` receives the `k` largest values of `x` as (value, index), largest first; on ties the lower index
/// comes first (so the first entry is `argmax`).
fn top_k(x: &[f32], k: usize, top: &mut Vec<(f32, u32)>) {
    top.clear();
    for (i, &v) in x.iter().enumerate() {
        if top.len() == k && v <= top[k - 1].0 {
            continue;
        }
        let at = top.iter().position(|&(w, _)| v > w).unwrap_or(top.len());
        if top.len() == k {
            top.pop();
        }
        top.insert(at, (v, i as u32));
    }
}

/// `log(sum(exp(x)))`, computed stably.
fn log_sum_exp(x: &[f32]) -> f32 {
    let mx = x.iter().fold(f32::NEG_INFINITY, |m, &v| m.max(v));
    mx + x.iter().map(|&v| (v - mx).exp()).sum::<f32>().ln()
}

impl Beam {
    /// `width` hypotheses are kept per step; up to `keep` finished ones are remembered (the n-best list).
    pub fn new(m: &Model, width: usize, keep: usize) -> Self {
        let c = &m.config;
        let (width, keep) = (width.max(1), keep.max(1));
        let (steps, rows) = (c.max_out, c.max_out.saturating_sub(1).max(1));
        let slots = rows * width;
        let (layers, d) = (c.n_layers, c.d_model);
        Self {
            width,
            rows,
            steps,
            layers,
            d,
            k: vec![0.0; slots * layers * d],
            v: vec![0.0; slots * layers * d],
            z: vec![0.0; slots * d],
            sc: Scratch::new(c),
            logits: vec![0.0; c.vocab_size],
            tok: vec![0; 2 * width * steps],
            hist: vec![0; 2 * width * rows],
            score: vec![0.0; 2 * width],
            cur: 0,
            live: 0,
            cand: Vec::with_capacity(width * (width + 1)),
            top: Vec::with_capacity(width + 1),
            fin_tok: vec![0; keep * steps],
            fin_len: vec![0; keep],
            fin_score: vec![0.0; keep],
            order: Vec::with_capacity(keep),
        }
    }

    pub fn width(&self) -> usize {
        self.width
    }

    /// Finished hypotheses of the last search.
    pub fn len(&self) -> usize {
        self.order.len()
    }

    pub fn is_empty(&self) -> bool {
        self.order.is_empty()
    }

    /// Output ids (without `<eos>`) and score (sum of log-probabilities) of the `i`-th best hypothesis.
    pub fn get(&self, i: usize) -> (&[u32], f32) {
        let s = self.order[i];
        (&self.fin_tok[s * self.steps..s * self.steps + self.fin_len[s]], self.fin_score[s])
    }

    /// Bytes of the buffers.
    pub fn bytes(&self) -> usize {
        4 * (self.k.len() + self.v.len() + self.z.len() + self.logits.len() + self.tok.len() + self.hist.len())
            + 4 * (self.score.len() + self.fin_tok.len() + self.fin_score.len())
            + 8 * self.fin_len.len()
            + self.sc.bytes()
    }

    /// Remembers a finished hypothesis if it is among the best `keep`.
    fn finish(&mut self, buf: usize, j: usize, len: usize, score: f32) {
        let keep = self.fin_len.len();
        let slot = if self.order.len() < keep {
            self.order.len()
        } else {
            let worst = self.order[keep - 1];
            if score <= self.fin_score[worst] {
                return;
            }
            self.order.pop();
            worst
        };
        let src = (buf * self.width + j) * self.steps;
        for i in 0..len {
            self.fin_tok[slot * self.steps + i] = self.tok[src + i];
        }
        self.fin_len[slot] = len;
        self.fin_score[slot] = score;
        let at = self.order.iter().position(|&o| score > self.fin_score[o]).unwrap_or(self.order.len());
        self.order.insert(at, slot);
    }
}

/// Masks `<eos>` and `later` while a hypothesis is shorter than its floor.
fn hold_back(logits: &mut [f32], on: bool, later: &[u32]) {
    if on {
        logits[EOS as usize] = f32::NEG_INFINITY;
        for &t in later {
            logits[t as usize] = f32::NEG_INFINITY;
        }
    }
}

impl Model {
    /// Beam search after a row fed into `st` that ends with `<out>` (and any fixed output tokens). Finished
    /// hypotheses are in `bm`, best first, each at most `max_new` ids. The search stops when no hypothesis is
    /// live, or when `want` are finished and no live one can still beat the `want`-th. Allocation-free.
    pub fn beam_search(&self, st: &State, bm: &mut Beam, max_new: usize, want: usize) {
        self.beam_search_min(st, bm, max_new, want, 0, &[]);
    }

    /// [`Model::beam_search`] where no hypothesis ends, or takes a token of `later`, before it holds `min` ids
    /// (as [`Model::greedy_min`]). Allocation-free.
    pub fn beam_search_min(&self, st: &State, bm: &mut Beam, max_new: usize, want: usize, min: usize, later: &[u32]) {
        bm.order.clear();
        bm.live = 0;
        bm.cur = 0;
        let max_new = max_new.min(bm.steps);
        let plen = st.len;
        if max_new == 0 || plen == 0 {
            return;
        }
        let (w, steps, rows) = (bm.width, bm.steps, bm.rows);
        let want = want.clamp(1, bm.fin_len.len());
        let max_order = self.engram_layout().max_order();

        // first output token: from the hidden state of the row's last token
        self.head(&st.sc.x, &mut bm.sc.xn, &mut bm.logits);
        hold_back(&mut bm.logits, min > 0, later);
        let lse = log_sum_exp(&bm.logits);
        top_k(&bm.logits, w + 1, &mut bm.top);
        for i in 0..bm.top.len() {
            let (l, t) = bm.top[i];
            if t == EOS {
                if i < w {
                    bm.finish(0, 0, 0, l - lse);
                }
            } else if bm.live < w {
                bm.tok[bm.live * steps] = t;
                bm.score[bm.live] = l - lse;
                bm.live += 1;
            }
        }

        let mut s = 0; // live hypotheses hold s + 1 ids, of which s are fed
        while bm.live > 0 {
            let (cur, live) = (bm.cur, bm.live);
            if bm.order.len() >= want && bm.score[cur * w] <= bm.fin_score[bm.order[want - 1]] {
                break;
            }
            if s + 1 >= max_new || s >= rows {
                for j in 0..live {
                    bm.finish(cur, j, s + 1, bm.score[cur * w + j]);
                }
                break;
            }
            bm.cand.clear();
            for j in 0..live {
                let h = cur * w + j;
                let tok = bm.tok[h * steps + s];
                // the last `max_order` tokens up to this one: the prefix's tail, then the hypothesis
                let mut recent = [0u32; MAX_ORDER];
                let n = max_order.min(plen + s + 1);
                for (i, r) in recent[..n].iter_mut().enumerate() {
                    let t = plen + s + 1 - n + i; // absolute position
                    *r = if t < plen { st.tokens[t] } else { bm.tok[h * steps + (t - plen)] };
                }
                let mut cache = BeamCache {
                    pk: &st.k,
                    pv: &st.v,
                    pz: &st.z,
                    pcap: st.cap,
                    plen,
                    k: &mut bm.k,
                    v: &mut bm.v,
                    z: &mut bm.z,
                    hist: &bm.hist[h * rows..h * rows + s],
                    cur: s * w + j,
                    layers: bm.layers,
                    d: bm.d,
                };
                self.forward(&mut bm.sc, &mut cache, tok, plen + s, &recent[..n]);
                self.head(&bm.sc.x, &mut bm.sc.xn, &mut bm.logits);
                hold_back(&mut bm.logits, s + 1 < min, later);
                let lse = log_sum_exp(&bm.logits);
                top_k(&bm.logits, w + 1, &mut bm.top);
                for &(l, t) in &bm.top {
                    bm.cand.push((bm.score[h] + l - lse, j as u32, t));
                }
            }
            // stable insertion sort, best first (at most width x (width + 1) entries)
            for i in 1..bm.cand.len() {
                let mut k = i;
                while k > 0 && bm.cand[k].0 > bm.cand[k - 1].0 {
                    bm.cand.swap(k, k - 1);
                    k -= 1;
                }
            }
            let nxt = 1 - cur;
            let mut n = 0;
            for i in 0..bm.cand.len() {
                let (sc, parent, t) = bm.cand[i];
                let p = parent as usize;
                if t == EOS {
                    // an ending counts only among the best `w` expansions, as a live hypothesis would
                    if i < w {
                        bm.finish(cur, p, s + 1, sc);
                    }
                } else if n < w {
                    let (src, dst) = ((cur * w + p) * steps, (nxt * w + n) * steps);
                    bm.tok.copy_within(src..src + s + 1, dst);
                    bm.tok[dst + s + 1] = t;
                    let (hs, hd) = ((cur * w + p) * rows, (nxt * w + n) * rows);
                    bm.hist.copy_within(hs..hs + s, hd);
                    bm.hist[hd + s] = (s * w + p) as u32;
                    bm.score[nxt * w + n] = sc;
                    n += 1;
                }
            }
            bm.cur = nxt;
            bm.live = n;
            s += 1;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::top_k;

    #[test]
    fn top_k_orders_and_breaks_ties_toward_lower_ids() {
        let mut t = Vec::with_capacity(4);
        top_k(&[1.0, 3.0, 3.0, -1.0, 2.0], 3, &mut t);
        assert_eq!(t, [(3.0, 1), (3.0, 2), (2.0, 4)]);
        top_k(&[5.0], 3, &mut t);
        assert_eq!(t, [(5.0, 0)]);
    }
}
