//! Numeric kernels of the Tsuzuri engine.
//!
//! The int8 contract of the `.tsz` format, the same one the reference implementation uses for the quantised
//! model, so both compute the same numbers:
//!
//! - weights: symmetric int8, one fp32 scale per output row (`scale = max|w| / 127`, at least 1e-12);
//! - activations: symmetric int8, one fp32 scale per input vector, quantised at the input of every matvec;
//! - rounding: half to even (`torch.round`), then clamped to −127..=127 (−128 is never produced).
//!
//! [`scalar`] is the portable reference every SIMD path is tested against. SIMD paths (aarch64 NEON
//! dotprod and SME, x86_64 AVX2 and AVX-VNNI) are chosen at run time from the CPU's features, never by
//! `target-cpu=native`: the input method has to run on every Mac, PC and Linux machine it is installed on.

pub mod scalar;

/// Largest magnitude of an int8 value in this contract (−128 is never used).
pub const Q_MAX: f32 = 127.0;
/// Smallest scale, so that an all-zero row or vector stays finite.
pub const MIN_SCALE: f32 = 1e-12;
