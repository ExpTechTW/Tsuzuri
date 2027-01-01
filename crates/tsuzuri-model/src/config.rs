//! Model shape: the inference fields of the reference implementation's `config.json`. The packer reads
//! `config.json` and writes these numbers into the model file header.

/// Longest Engram n-gram order the engine supports (v1 uses 2, 3, 4).
pub const MAX_ORDER: usize = 8;

/// Shape of a dense + Engram conversion model (v1). MoE, GDN and MTP are not part of v1 and are rejected
/// by the packer.
#[derive(Clone, Debug, PartialEq)]
pub struct ModelConfig {
    pub vocab_size: usize,
    pub d_model: usize,
    pub n_layers: usize,
    pub n_heads: usize,
    pub ffn_hidden: usize,
    /// 0-based block index the Engram output is added before (v1: 1, before the second block).
    pub engram_layer: usize,
    pub engram_orders: Vec<usize>,
    pub engram_heads: usize,
    pub engram_dim: usize,
    pub engram_table_size: usize,
    pub conv_kernel: usize,
    pub rope_theta: f32,
    /// Longest row the model reads (positions, RoPE table length).
    pub max_len: usize,
    /// Longest output including `<eos>`.
    pub max_out: usize,
}

impl ModelConfig {
    /// The shape of the v1 model, `models/tsuzuri-v1.tsz`.
    pub fn v1() -> Self {
        Self {
            vocab_size: 4864,
            d_model: 512,
            n_layers: 8,
            n_heads: 8,
            ffn_hidden: 1760,
            engram_layer: 1,
            engram_orders: vec![2, 3, 4],
            engram_heads: 4,
            engram_dim: 32,
            engram_table_size: 117_000,
            conv_kernel: 4,
            rope_theta: 10_000.0,
            max_len: 256,
            max_out: 25,
        }
    }

    pub fn head_dim(&self) -> usize {
        self.d_model / self.n_heads
    }

    /// Number of Engram sub-tables: one per (order, head).
    pub fn engram_tables(&self) -> usize {
        self.engram_orders.len() * self.engram_heads
    }

    /// Checks what the forward pass relies on.
    pub fn validate(&self) -> Result<(), String> {
        let bad = |m: &str| Err(m.to_string());
        if self.n_heads == 0 || self.d_model % self.n_heads != 0 {
            return bad("d_model must be a multiple of n_heads");
        }
        if self.head_dim() % 2 != 0 {
            return bad("RoPE needs an even head_dim");
        }
        if self.engram_layer >= self.n_layers {
            return bad("engram_layer must index a block");
        }
        if self.engram_orders.is_empty() || self.engram_orders.iter().any(|&n| n < 1) {
            return bad("engram_orders must be positive");
        }
        if self.engram_orders.iter().any(|&n| n > MAX_ORDER) {
            return bad("engram_orders above MAX_ORDER (the forward pass keeps that much token history on the stack)");
        }
        if self.max_out >= self.max_len {
            return bad("max_out must be shorter than max_len");
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn v1_shape_is_valid() {
        let c = ModelConfig::v1();
        c.validate().unwrap();
        assert_eq!(c.head_dim(), 64);
        assert_eq!(c.engram_tables(), 12);
    }
}
