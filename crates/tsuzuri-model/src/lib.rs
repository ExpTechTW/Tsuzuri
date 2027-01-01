//! The Tsuzuri conversion model at inference time.
//!
//! The reference implementation of the model is in PyTorch and not part of this repository. A row is
//! `<ctx> left context <key> key tokens <out>`, and the model writes the converted text one character at a time
//! until `<eos>`. v1 is a dense attention stack with an Engram memory before the second layer:
//!
//! - token embedding, tied with the output head;
//! - `n_layers` pre-norm blocks: RMSNorm, attention with RoPE, RMSNorm, SwiGLU;
//! - Engram: hashed suffix n-gram rows ([`engram`]) gated into the hidden state, then a depthwise causal conv;
//! - final RMSNorm and the head.
//!
//! The model file ([`format`], `.tsz`) is mapped read-only ([`mmap`]); [`forward`] runs the int8 forward pass
//! with a KV cache and greedy decoding; [`beam`] searches n-best outputs sharing the row's prefix.
//!
//! This crate is the numeric contract on the Rust side. Each piece is checked against the PyTorch model: the
//! hash bit for bit ([`engram`]), the forward pass by logits and by identical greedy outputs.

pub mod beam;
pub mod config;
pub mod engram;
pub mod format;
pub mod forward;
pub mod mmap;
#[doc(hidden)]
pub mod testing;

pub use beam::Beam;
pub use forward::{Model, State};
