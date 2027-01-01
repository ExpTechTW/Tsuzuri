//! Portable reference kernels. Slow on purpose: plain loops, no unsafe. Every SIMD kernel must give the
//! same int32 sums as these (the int8 products are exact), and the same fp32 results up to summation order.

use crate::{MIN_SCALE, Q_MAX};

/// Quantises `x` into `q` with one symmetric scale; returns the scale.
pub fn quantize_row(x: &[f32], q: &mut [i8]) -> f32 {
    assert_eq!(x.len(), q.len());
    let amax = x.iter().fold(0.0f32, |m, v| m.max(v.abs()));
    let scale = (amax / Q_MAX).max(MIN_SCALE);
    for (d, v) in q.iter_mut().zip(x) {
        *d = (v / scale).round_ties_even().clamp(-Q_MAX, Q_MAX) as i8;
    }
    scale
}

/// Quantises a row-major `rows x cols` matrix row by row (the packer's weight rule); fills one scale per row.
pub fn quantize_matrix(w: &[f32], cols: usize, q: &mut [i8], scales: &mut [f32]) {
    assert_eq!(w.len(), q.len());
    assert_eq!(w.len(), scales.len() * cols);
    for ((row, qrow), s) in w.chunks_exact(cols).zip(q.chunks_exact_mut(cols)).zip(scales.iter_mut()) {
        *s = quantize_row(row, qrow);
    }
}

/// `y[r] = w_scales[r] * x_scale * sum_k w[r][k] * xq[k]` for a row-major int8 matrix.
pub fn matvec_i8(w: &[i8], w_scales: &[f32], xq: &[i8], x_scale: f32, y: &mut [f32]) {
    let cols = xq.len();
    assert_eq!(w.len(), y.len() * cols);
    assert_eq!(w_scales.len(), y.len());
    for ((row, s), out) in w.chunks_exact(cols).zip(w_scales).zip(y.iter_mut()) {
        let acc: i32 = row.iter().zip(xq).map(|(&a, &b)| a as i32 * b as i32).sum();
        *out = acc as f32 * s * x_scale;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rounds_half_to_even_and_never_uses_minus_128() {
        // scale = 127/127 = 1, so the values are quantised as they are
        let x = [127.0, -127.0, 0.5, 1.5, -2.5, 3.49];
        let mut q = [0i8; 6];
        let s = quantize_row(&x, &mut q);
        assert_eq!(s, 1.0);
        assert_eq!(q, [127, -127, 0, 2, -2, 3]);
    }

    #[test]
    fn zero_vector_stays_finite() {
        let mut q = [1i8; 4];
        let s = quantize_row(&[0.0; 4], &mut q);
        assert!(s > 0.0 && s.is_finite());
        assert_eq!(q, [0; 4]);
    }

    #[test]
    fn int8_matvec_tracks_the_fp32_product() {
        let (rows, cols) = (5, 64);
        let w: Vec<f32> = (0..rows * cols).map(|i| ((i * 37 % 101) as f32 - 50.0) / 97.0).collect();
        let x: Vec<f32> = (0..cols).map(|i| ((i * 13 % 29) as f32 - 14.0) / 11.0).collect();
        let (mut wq, mut ws) = (vec![0i8; rows * cols], vec![0f32; rows]);
        quantize_matrix(&w, cols, &mut wq, &mut ws);
        let mut xq = vec![0i8; cols];
        let xs = quantize_row(&x, &mut xq);
        let mut y = vec![0f32; rows];
        matvec_i8(&wq, &ws, &xq, xs, &mut y);
        for r in 0..rows {
            let exact: f32 = (0..cols).map(|k| w[r * cols + k] * x[k]).sum();
            assert!((y[r] - exact).abs() < 0.05 * exact.abs().max(1.0), "row {r}: {} vs {exact}", y[r]);
        }
    }
}
