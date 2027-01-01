//! The `.tsz` model file: written once by `tsuzuri pack`, mapped read-only by the engine.
//!
//! Little-endian. A 128-byte header (magic, version, tile layout, then offset and length of six sections),
//! each section 64-byte aligned:
//!
//! | section | content |
//! | :--- | :--- |
//! | config | 12 u32 (vocab, d_model, layers, heads, ffn, engram layer, engram heads, engram dim, engram table size, conv kernel, max len, max out), f32 rope theta, u32 order count, u32 orders |
//! | source | UTF-8 text: `name <model name>`, `packer <packer version>` (not parsed by the engine) |
//! | vocab | u32 count, then per token u32 byte length and UTF-8 bytes |
//! | engram | u32 sub-table count, u32 max order, u64 sizes, u64 offsets, u64 multipliers (`n_tables x max_order`) |
//! | tensors | u32 count, then per tensor: u32 name length, name, u32 dtype, u32 rank, u64 dims, u64 file offset, u64 byte length |
//! | data | tensor bytes, each 64-byte aligned |

use std::collections::HashMap;
use std::path::Path;

use crate::config::ModelConfig;
use crate::engram::EngramLayout;
use crate::mmap::Mapping;

pub const MAGIC: &[u8; 4] = b"TSZM";
pub const VERSION: u32 = 1;
/// Row-major reference layout (every kernel reads plain rows).
pub const TILE_ROW_MAJOR: u32 = 0;
const ALIGN: usize = 64;
const HEADER: usize = 128;
const SECTIONS: usize = 6;

#[cfg(not(target_endian = "little"))]
compile_error!("the model file is little-endian and mapped as is");

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DType {
    F32,
    I8,
    /// IEEE half precision, stored as raw `u16` bits.
    F16,
}

impl DType {
    fn code(self) -> u32 {
        match self {
            DType::F32 => 0,
            DType::I8 => 1,
            DType::F16 => 2,
        }
    }
    fn from_code(c: u32) -> Result<Self, String> {
        match c {
            0 => Ok(DType::F32),
            1 => Ok(DType::I8),
            2 => Ok(DType::F16),
            _ => Err(format!("unknown dtype code {c}")),
        }
    }
    pub fn size(self) -> usize {
        match self {
            DType::F32 => 4,
            DType::I8 => 1,
            DType::F16 => 2,
        }
    }
}

#[derive(Clone, Debug)]
pub struct TensorInfo {
    pub dtype: DType,
    pub shape: Vec<usize>,
    pub offset: usize,
    pub len: usize,
}

/// f32 -> IEEE half, round to nearest even (what `torch.Tensor.half()` does); used by the packer.
pub fn f32_to_f16(x: f32) -> u16 {
    let b = x.to_bits();
    let sign = ((b >> 16) & 0x8000) as u16;
    let exp = ((b >> 23) & 0xff) as i32;
    let man = b & 0x7f_ffff;
    if exp == 0xff {
        return sign | 0x7c00 | if man != 0 { 0x200 } else { 0 };
    }
    let e = exp - 127 + 15;
    if e >= 0x1f {
        return sign | 0x7c00;
    }
    if e <= 0 {
        if e < -10 {
            return sign;
        }
        let m = man | 0x80_0000;
        let shift = (14 - e) as u32;
        let half = 1u32 << (shift - 1);
        let rest = m & ((1 << shift) - 1);
        let mut v = m >> shift;
        if rest > half || (rest == half && v & 1 == 1) {
            v += 1;
        }
        return sign | v as u16;
    }
    let mut v = ((e as u32) << 10) | (man >> 13);
    let rest = man & 0x1fff;
    if rest > 0x1000 || (rest == 0x1000 && v & 1 == 1) {
        v += 1; // may carry into the exponent, which is the correct rounding (up to infinity)
    }
    sign | v as u16
}

/// IEEE half bits -> f32 (exact).
#[inline]
pub fn f16_to_f32(h: u16) -> f32 {
    let sign = ((h as u32) & 0x8000) << 16;
    let exp = ((h >> 10) & 0x1f) as u32;
    let man = (h & 0x3ff) as u32;
    let bits = if exp == 0 {
        if man == 0 {
            sign
        } else {
            // subnormal: normalise
            let mut e = 127 - 15 + 1;
            let mut m = man;
            while m & 0x400 == 0 {
                m <<= 1;
                e -= 1;
            }
            sign | ((e as u32) << 23) | ((m & 0x3ff) << 13)
        }
    } else if exp == 0x1f {
        sign | 0x7f80_0000 | (man << 13)
    } else {
        sign | ((exp + 127 - 15) << 23) | (man << 13)
    };
    f32::from_bits(bits)
}

// --- writing (the packer) ----------------------------------------------------------------------------------

/// Assembles a model file. Tensors are added as raw little-endian bytes in the order they should appear.
pub struct Writer {
    pub config: ModelConfig,
    pub source: String,
    pub vocab: Vec<String>,
    pub sizes: Vec<u64>,
    pub offsets: Vec<u64>,
    /// `n_tables x max_order`, row-major.
    pub mult: Vec<u64>,
    tensors: Vec<(String, DType, Vec<usize>, Vec<u8>)>,
}

fn pad_to(buf: &mut Vec<u8>, align: usize) {
    while buf.len() % align != 0 {
        buf.push(0);
    }
}

fn put_u32(b: &mut Vec<u8>, v: u32) {
    b.extend_from_slice(&v.to_le_bytes());
}

fn put_u64(b: &mut Vec<u8>, v: u64) {
    b.extend_from_slice(&v.to_le_bytes());
}

fn put_str(b: &mut Vec<u8>, s: &str) {
    put_u32(b, s.len() as u32);
    b.extend_from_slice(s.as_bytes());
}

impl Writer {
    pub fn new(config: ModelConfig, source: String, vocab: Vec<String>, sizes: Vec<u64>, offsets: Vec<u64>, mult: Vec<u64>) -> Self {
        Self { config, source, vocab, sizes, offsets, mult, tensors: Vec::new() }
    }

    pub fn add(&mut self, name: &str, dtype: DType, shape: &[usize], bytes: Vec<u8>) {
        assert_eq!(shape.iter().product::<usize>() * dtype.size(), bytes.len(), "{name}: shape and bytes disagree");
        self.tensors.push((name.to_string(), dtype, shape.to_vec(), bytes));
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        let c = &self.config;
        let mut config = Vec::new();
        for v in [c.vocab_size, c.d_model, c.n_layers, c.n_heads, c.ffn_hidden, c.engram_layer, c.engram_heads, c.engram_dim, c.engram_table_size, c.conv_kernel, c.max_len, c.max_out] {
            put_u32(&mut config, v as u32);
        }
        config.extend_from_slice(&c.rope_theta.to_le_bytes());
        put_u32(&mut config, c.engram_orders.len() as u32);
        for &o in &c.engram_orders {
            put_u32(&mut config, o as u32);
        }
        let mut vocab = Vec::new();
        put_u32(&mut vocab, self.vocab.len() as u32);
        for t in &self.vocab {
            put_str(&mut vocab, t);
        }
        let n_tables = self.sizes.len();
        let max_order = self.mult.len().checked_div(n_tables).unwrap_or(0);
        let mut engram = Vec::new();
        put_u32(&mut engram, n_tables as u32);
        put_u32(&mut engram, max_order as u32);
        for &v in self.sizes.iter().chain(&self.offsets).chain(&self.mult) {
            put_u64(&mut engram, v);
        }

        // lay out the file: header, the five small sections, then the data
        let small: [&[u8]; 4] = [&config, self.source.as_bytes(), &vocab, &engram];
        let mut pos = HEADER;
        let mut spans = Vec::new();
        for s in small {
            spans.push((pos, s.len()));
            pos = (pos + s.len()).div_ceil(ALIGN) * ALIGN;
        }
        // the directory's size does not depend on the offsets, so measure it first
        let dir_len = 4 + self.tensors.iter().map(|(n, _, s, _)| 4 + n.len() + 8 + 8 * s.len() + 16).sum::<usize>();
        let dir_at = pos;
        pos = (pos + dir_len).div_ceil(ALIGN) * ALIGN;
        let data_at = pos;
        let mut dir = Vec::new();
        put_u32(&mut dir, self.tensors.len() as u32);
        let mut at = data_at;
        for (name, dtype, shape, bytes) in &self.tensors {
            put_str(&mut dir, name);
            put_u32(&mut dir, dtype.code());
            put_u32(&mut dir, shape.len() as u32);
            for &d in shape {
                put_u64(&mut dir, d as u64);
            }
            put_u64(&mut dir, at as u64);
            put_u64(&mut dir, bytes.len() as u64);
            at = (at + bytes.len()).div_ceil(ALIGN) * ALIGN;
        }
        assert_eq!(dir.len(), dir_len);
        spans.push((dir_at, dir_len));
        spans.push((data_at, at - data_at));

        let mut out = Vec::with_capacity(at);
        out.extend_from_slice(MAGIC);
        put_u32(&mut out, VERSION);
        put_u32(&mut out, TILE_ROW_MAJOR);
        put_u32(&mut out, 0);
        for &(o, l) in &spans {
            put_u64(&mut out, o as u64);
            put_u64(&mut out, l as u64);
        }
        pad_to(&mut out, HEADER);
        for (s, &(o, _)) in small.iter().zip(&spans) {
            out.resize(o, 0);
            out.extend_from_slice(s);
        }
        out.resize(dir_at, 0);
        out.extend_from_slice(&dir);
        for (_, _, _, bytes) in &self.tensors {
            pad_to(&mut out, ALIGN);
            out.extend_from_slice(bytes);
        }
        pad_to(&mut out, ALIGN);
        assert_eq!(out.len(), at);
        out
    }

    pub fn write(&self, path: &Path) -> std::io::Result<()> {
        let tmp = path.with_extension("tsz.partial");
        std::fs::write(&tmp, self.to_bytes())?;
        std::fs::rename(tmp, path)
    }
}

// --- reading (the engine) -----------------------------------------------------------------------------------

/// A mapped model file: header sections parsed, tensors located (not copied).
pub struct ModelFile {
    map: Mapping,
    pub config: ModelConfig,
    pub source: String,
    pub vocab: Vec<String>,
    pub engram: EngramLayout,
    pub tensors: HashMap<String, TensorInfo>,
}

struct Cursor<'a> {
    b: &'a [u8],
    at: usize,
}

impl<'a> Cursor<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], String> {
        let s = self.b.get(self.at..self.at + n).ok_or("model file: section ends early")?;
        self.at += n;
        Ok(s)
    }
    fn u32(&mut self) -> Result<u32, String> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    fn u64(&mut self) -> Result<u64, String> {
        Ok(u64::from_le_bytes(self.take(8)?.try_into().unwrap()))
    }
    fn f32(&mut self) -> Result<f32, String> {
        Ok(f32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    fn str(&mut self) -> Result<String, String> {
        let n = self.u32()? as usize;
        String::from_utf8(self.take(n)?.to_vec()).map_err(|_| "model file: a string is not UTF-8".to_string())
    }
}

impl ModelFile {
    pub fn open(path: &Path) -> Result<Self, String> {
        let map = Mapping::open(path).map_err(|e| format!("{}: {e}", path.display()))?;
        Self::parse(map)
    }

    pub fn from_bytes(bytes: Vec<u8>) -> Result<Self, String> {
        Self::parse(Mapping::from_vec(bytes))
    }

    fn parse(map: Mapping) -> Result<Self, String> {
        let b = map.bytes();
        if b.len() < HEADER || &b[..4] != MAGIC {
            return Err("not a Tsuzuri model file (magic TSZM)".into());
        }
        let mut h = Cursor { b, at: 4 };
        let version = h.u32()?;
        if version != VERSION {
            return Err(format!("model file version {version}, this engine reads {VERSION}: repack it"));
        }
        let tile = h.u32()?;
        if tile != TILE_ROW_MAJOR {
            return Err(format!("tile layout {tile} is not supported by this engine"));
        }
        h.u32()?;
        let mut spans = [(0usize, 0usize); SECTIONS];
        for s in spans.iter_mut() {
            *s = (h.u64()? as usize, h.u64()? as usize);
        }
        let section = |i: usize| -> Result<&[u8], String> {
            let (o, l) = spans[i];
            b.get(o..o + l).ok_or_else(|| format!("model file: section {i} is past the end (truncated file?)"))
        };

        let mut c = Cursor { b: section(0)?, at: 0 };
        let mut v = [0usize; 12];
        for x in v.iter_mut() {
            *x = c.u32()? as usize;
        }
        let rope_theta = c.f32()?;
        let n_orders = c.u32()? as usize;
        let mut engram_orders = Vec::with_capacity(n_orders);
        for _ in 0..n_orders {
            engram_orders.push(c.u32()? as usize);
        }
        let config = ModelConfig {
            vocab_size: v[0],
            d_model: v[1],
            n_layers: v[2],
            n_heads: v[3],
            ffn_hidden: v[4],
            engram_layer: v[5],
            engram_orders,
            engram_heads: v[6],
            engram_dim: v[7],
            engram_table_size: v[8],
            conv_kernel: v[9],
            rope_theta,
            max_len: v[10],
            max_out: v[11],
        };
        config.validate()?;
        let source = String::from_utf8_lossy(section(1)?).into_owned();

        let mut c = Cursor { b: section(2)?, at: 0 };
        let n = c.u32()? as usize;
        let mut vocab = Vec::with_capacity(n);
        for _ in 0..n {
            vocab.push(c.str()?);
        }
        if vocab.len() != config.vocab_size {
            return Err(format!("vocab has {} tokens, config says {}", vocab.len(), config.vocab_size));
        }

        let mut c = Cursor { b: section(3)?, at: 0 };
        let n_tables = c.u32()? as usize;
        let max_order = c.u32()? as usize;
        let mut read = |n: usize| -> Result<Vec<u64>, String> { (0..n).map(|_| c.u64()).collect() };
        let sizes = read(n_tables)?;
        let offsets = read(n_tables)?;
        let mult = read(n_tables * max_order)?;
        let engram = EngramLayout::new(&config.engram_orders, config.engram_heads, &sizes, &offsets, &mult)?;

        let mut c = Cursor { b: section(4)?, at: 0 };
        let n = c.u32()? as usize;
        let mut tensors = HashMap::with_capacity(n);
        for _ in 0..n {
            let name = c.str()?;
            let dtype = DType::from_code(c.u32()?)?;
            let rank = c.u32()? as usize;
            let shape = (0..rank).map(|_| c.u64().map(|d| d as usize)).collect::<Result<Vec<_>, _>>()?;
            let offset = c.u64()? as usize;
            let len = c.u64()? as usize;
            if offset % ALIGN != 0 || offset + len > b.len() || shape.iter().product::<usize>() * dtype.size() != len {
                return Err(format!("tensor {name}: bad offset, length or shape"));
            }
            tensors.insert(name, TensorInfo { dtype, shape, offset, len });
        }
        Ok(Self { map, config, source, vocab, engram, tensors })
    }

    fn get(&self, name: &str, dtype: DType, shape: &[usize]) -> Result<&TensorInfo, String> {
        let t = self.tensors.get(name).ok_or_else(|| format!("model file has no tensor {name}"))?;
        if t.dtype != dtype || t.shape != shape {
            return Err(format!("tensor {name}: {:?} {:?}, expected {dtype:?} {shape:?}", t.dtype, t.shape));
        }
        Ok(t)
    }

    /// The bytes stay mapped for as long as this `ModelFile` lives.
    pub fn f32s(&self, name: &str, shape: &[usize]) -> Result<&[f32], String> {
        let t = self.get(name, DType::F32, shape)?;
        // SAFETY: the offset is 64-byte aligned inside a page-aligned (or u64-aligned) mapping, in bounds
        // (checked in parse), and the mapping is read-only and lives as long as `self`.
        Ok(unsafe { std::slice::from_raw_parts(self.map.bytes().as_ptr().add(t.offset) as *const f32, t.len / 4) })
    }

    pub fn i8s(&self, name: &str, shape: &[usize]) -> Result<&[i8], String> {
        let t = self.get(name, DType::I8, shape)?;
        // SAFETY: as in f32s; i8 has no alignment requirement.
        Ok(unsafe { std::slice::from_raw_parts(self.map.bytes().as_ptr().add(t.offset) as *const i8, t.len) })
    }

    pub fn f16s(&self, name: &str, shape: &[usize]) -> Result<&[u16], String> {
        let t = self.get(name, DType::F16, shape)?;
        // SAFETY: as in f32s.
        Ok(unsafe { std::slice::from_raw_parts(self.map.bytes().as_ptr().add(t.offset) as *const u16, t.len / 2) })
    }

    /// Size of the file (the mapped bytes).
    pub fn file_len(&self) -> usize {
        self.map.bytes().len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn f16_round_trip_matches_ieee() {
        for (x, bits) in [(1.0f32, 0x3c00u16), (-2.0, 0xc000), (0.5, 0x3800), (65504.0, 0x7bff), (1e-8, 0x0000), (6.1035156e-5, 0x0400)] {
            assert_eq!(f32_to_f16(x), bits, "{x}");
            if bits != 0 {
                assert_eq!(f16_to_f32(bits), x);
            }
        }
        // round to nearest even at the halfway point between 1.0 and the next half
        assert_eq!(f32_to_f16(1.0 + 1.0 / 2048.0), 0x3c00);
        assert_eq!(f32_to_f16(1.0 + 3.0 / 2048.0), 0x3c02);
        // every half value survives f16 -> f32 -> f16
        for h in 0..=0x7bffu16 {
            assert_eq!(f32_to_f16(f16_to_f32(h)), h, "{h:#x}");
        }
    }
}
