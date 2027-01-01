//! Engram n-gram rows: a port of the reference implementation's hash, bit for bit.
//!
//! For each order `n` and each of `heads` hash heads, the suffix n-gram ending at position `t` (tokens
//! `t-n+1 ..= t`; positions before the row start read as the pad id 0) is hashed as
//! `XOR_j (token[t-j] * mult[table][j])`, taken modulo the table's prime size, plus the table's offset in
//! the one concatenated embedding table. Tables are order-major: all heads of order 2, then order 3, ...
//!
//! The multipliers come from numpy's PCG64 with a fixed seed. The engine does not reproduce that generator:
//! the packer copies sizes, offsets and multipliers from Python into the model file, and this module only
//! evaluates the hash. Products stay below 2^44 (token < 2^13, multiplier < 2^31), so u64 matches numpy's int64.

/// Hash layout of one model's Engram table.
#[derive(Clone, Debug, PartialEq)]
pub struct EngramLayout {
    orders: Vec<usize>,
    heads: usize,
    sizes: Vec<u64>,
    offsets: Vec<u64>,
    /// `n_tables x max_order`, row-major.
    mult: Vec<u64>,
    max_order: usize,
}

impl EngramLayout {
    /// `mult` is `n_tables x max(orders)` row-major, as the reference implementation lays it out.
    pub fn new(orders: &[usize], heads: usize, sizes: &[u64], offsets: &[u64], mult: &[u64]) -> Result<Self, String> {
        let max_order = orders.iter().copied().max().ok_or("no orders")?;
        let n = orders.len() * heads;
        if orders.contains(&0) || heads == 0 {
            return Err("orders and heads must be positive".into());
        }
        if sizes.len() != n || offsets.len() != n || mult.len() != n * max_order {
            return Err(format!("layout arrays do not match {n} tables of max order {max_order}"));
        }
        if sizes.contains(&0) {
            return Err("a table size is zero".into());
        }
        let mut next = 0u64;
        for (i, (&s, &o)) in sizes.iter().zip(offsets).enumerate() {
            if o != next {
                return Err(format!("table {i} starts at {o}, expected {next}"));
            }
            next += s;
        }
        if next > u32::MAX as u64 {
            return Err("table too large for u32 row ids".into());
        }
        Ok(Self { orders: orders.to_vec(), heads, sizes: sizes.to_vec(), offsets: offsets.to_vec(), mult: mult.to_vec(), max_order })
    }

    pub fn n_tables(&self) -> usize {
        self.sizes.len()
    }

    /// Tokens of history one position needs (the longest order).
    pub fn max_order(&self) -> usize {
        self.max_order
    }

    /// Rows of the whole concatenated table.
    pub fn total_rows(&self) -> u64 {
        self.sizes.iter().sum()
    }

    /// Rows for one position. `recent` holds the tokens up to and including the current one, oldest first;
    /// only its last `max_order` entries are read, and missing history counts as the pad id 0. Allocation-free.
    pub fn rows_at(&self, recent: &[u32], out: &mut [u32]) {
        assert_eq!(out.len(), self.n_tables());
        let back = |j: usize| -> u64 { if j < recent.len() { recent[recent.len() - 1 - j] as u64 } else { 0 } };
        let mut i = 0;
        for &order in &self.orders {
            for _ in 0..self.heads {
                let m = &self.mult[i * self.max_order..i * self.max_order + order];
                let mut acc = 0u64;
                for (j, &mj) in m.iter().enumerate() {
                    acc ^= back(j).wrapping_mul(mj);
                }
                out[i] = (acc % self.sizes[i] + self.offsets[i]) as u32;
                i += 1;
            }
        }
    }

    /// Rows for every position of `tokens` (a full row), `tokens.len() x n_tables` row-major.
    pub fn rows_all(&self, tokens: &[u32], out: &mut [u32]) {
        let n = self.n_tables();
        assert_eq!(out.len(), tokens.len() * n);
        for (t, chunk) in out.chunks_exact_mut(n).enumerate() {
            self.rows_at(&tokens[..=t], chunk);
        }
    }
}
