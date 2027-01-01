//! `tsuzuri pack`: a PyTorch export directory (`model.safetensors`, `config.json`, `vocab.json`) plus the
//! Engram hash layout (`layout.json`) into one `.tsz` model file (the format is in `tsuzuri-model`'s `format`).
//!
//! The file's source section holds only the model name (default: the output file's stem) and the packer
//! version. `--provenance <file>` writes the SHA-256 of the inputs and of the packed file to a separate file the
//! caller chooses; nothing of it goes into the `.tsz`.
//!
//! Quantisation follows the int8 contract exactly as the reference implementation quantises the model:
//! `scale = max(max|row|, 1e-12) / 127`, `q = round_half_even(w / scale)` clamped to ±127, per output row of
//! every Linear and per row of the embedding; the Engram table's scale is rounded to fp16 first and the row is
//! quantised with the rounded scale (the parity fixture's reference does the same).

use std::collections::BTreeMap;
use std::path::Path;

use serde_json::Value;
use sha2::{Digest, Sha256};
use tsuzuri_model::config::ModelConfig;
use tsuzuri_model::format::{DType, Writer, f16_to_f32, f32_to_f16};
use tsuzuri_model::Model;

/// Takes a tensor out of the safetensors map by name, checking its shape.
type Take<'a> = dyn FnMut(&str, &[usize]) -> Result<Vec<f32>, String> + 'a;

struct Tensor {
    shape: Vec<usize>,
    data: Vec<f32>,
}

/// Minimal safetensors reader: an 8-byte header length, a JSON header, the raw little-endian data. F32 only.
fn read_safetensors(bytes: &[u8]) -> Result<BTreeMap<String, Tensor>, String> {
    let n = u64::from_le_bytes(bytes.get(..8).ok_or("safetensors: short file")?.try_into().unwrap()) as usize;
    let header: Value = serde_json::from_slice(bytes.get(8..8 + n).ok_or("safetensors: short header")?).map_err(|e| e.to_string())?;
    let data = &bytes[8 + n..];
    let mut out = BTreeMap::new();
    for (name, v) in header.as_object().ok_or("safetensors: header is not an object")? {
        if name == "__metadata__" {
            continue;
        }
        if v["dtype"] != "F32" {
            return Err(format!("{name}: dtype {} (the packer reads F32 exports)", v["dtype"]));
        }
        let shape: Vec<usize> = v["shape"].as_array().ok_or("shape")?.iter().map(|d| d.as_u64().unwrap_or(0) as usize).collect();
        let off = v["data_offsets"].as_array().ok_or("data_offsets")?;
        let (a, b) = (off[0].as_u64().unwrap_or(0) as usize, off[1].as_u64().unwrap_or(0) as usize);
        let raw = data.get(a..b).ok_or_else(|| format!("{name}: data out of range"))?;
        if raw.len() != shape.iter().product::<usize>() * 4 {
            return Err(format!("{name}: {} bytes for shape {shape:?}", raw.len()));
        }
        let data = raw.chunks_exact(4).map(|c| f32::from_le_bytes(c.try_into().unwrap())).collect();
        out.insert(name.clone(), Tensor { shape, data });
    }
    Ok(out)
}

fn config_from(v: &Value) -> Result<ModelConfig, String> {
    let u = |k: &str| v[k].as_u64().map(|x| x as usize).ok_or_else(|| format!("config.json: no {k}"));
    if v["moe"].as_bool() != Some(false) || v["mtp"].as_bool() != Some(false) || v["engram"].as_bool() != Some(true) {
        return Err("config.json: the engine runs dense + Engram models without MoE or MTP (v1)".into());
    }
    if v["layer_types"].as_array().is_none_or(|a| a.iter().any(|t| t != "attn")) {
        return Err("config.json: every layer must be attention (GDN layers are not in the v1 engine)".into());
    }
    let c = ModelConfig {
        vocab_size: u("vocab_size")?,
        d_model: u("d_model")?,
        n_layers: u("n_layers")?,
        n_heads: u("n_heads")?,
        ffn_hidden: u("ffn_hidden")?,
        engram_layer: u("engram_layer")?,
        engram_orders: v["engram_orders"].as_array().ok_or("config.json: engram_orders")?.iter().map(|x| x.as_u64().unwrap_or(0) as usize).collect(),
        engram_heads: u("engram_heads")?,
        engram_dim: u("engram_dim")?,
        engram_table_size: u("engram_table_size")?,
        conv_kernel: u("conv_kernel")?,
        rope_theta: v["rope_theta"].as_f64().ok_or("config.json: rope_theta")? as f32,
        max_len: u("max_len")?,
        max_out: u("max_out")?,
    };
    c.validate()?;
    Ok(c)
}

/// Per-row symmetric int8 with PyTorch's formula; `fp16` rounds each scale to half precision first.
fn quantize_rows(w: &[f32], cols: usize, fp16: bool) -> (Vec<i8>, Vec<f32>, Vec<u16>) {
    let rows = w.len() / cols;
    let (mut q, mut s32, mut s16) = (vec![0i8; w.len()], Vec::with_capacity(rows), Vec::with_capacity(rows));
    for (row, qr) in w.chunks_exact(cols).zip(q.chunks_exact_mut(cols)) {
        let amax = row.iter().fold(0.0f32, |m, v| m.max(v.abs()));
        let mut s = amax.max(1e-12) / 127.0;
        if fp16 {
            let h = f32_to_f16(s);
            s16.push(h);
            s = f16_to_f32(h);
        }
        s32.push(s);
        if s > 0.0 {
            for (d, v) in qr.iter_mut().zip(row) {
                *d = (v / s).round_ties_even().clamp(-127.0, 127.0) as i8;
            }
        }
    }
    (q, s32, s16)
}

fn f32_bytes(v: &[f32]) -> Vec<u8> {
    v.iter().flat_map(|x| x.to_le_bytes()).collect()
}

fn i8_bytes(v: Vec<i8>) -> Vec<u8> {
    v.into_iter().map(|x| x as u8).collect()
}

fn sha256(path: &Path) -> Result<String, String> {
    let b = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(Sha256::digest(&b).iter().map(|x| format!("{x:02x}")).collect())
}

/// Options after the three paths: `--name <model name>`, `--provenance <file>`.
#[derive(Debug, Default, PartialEq)]
pub struct Options {
    pub name: Option<String>,
    pub provenance: Option<std::path::PathBuf>,
}

impl Options {
    pub fn parse(args: &[String]) -> Result<Self, String> {
        let mut o = Options::default();
        let mut it = args.iter();
        while let Some(a) = it.next() {
            let mut value = || it.next().cloned().ok_or_else(|| format!("{a} needs a value"));
            match a.as_str() {
                "--name" => o.name = Some(value()?),
                "--provenance" => o.provenance = Some(value()?.into()),
                _ => return Err(format!("unknown option {a}")),
            }
        }
        if o.name.as_deref().is_some_and(|n| n.trim().is_empty() || n.contains('\n')) {
            return Err("--name must be one non-empty line".into());
        }
        Ok(o)
    }
}

/// The `.tsz` source section: model name and packer version, nothing about where the weights came from.
fn source_text(name: &str) -> String {
    format!("name {name}\npacker tsuzuri-cli {}\n", env!("CARGO_PKG_VERSION"))
}

/// The model name: `--name`, else the output file's stem.
fn model_name(opts: &Options, out: &Path) -> String {
    opts.name.clone().unwrap_or_else(|| out.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default())
}

pub fn pack(export: &Path, layout_path: &Path, out: &Path, opts: &Options) -> Result<(), String> {
    let t0 = std::time::Instant::now();
    let cfg_v = super::read_json(&export.join("config.json"))?;
    let c = config_from(&cfg_v)?;
    let vocab: Vec<String> = super::read_json(&export.join("vocab.json"))?["tokens"]
        .as_array()
        .ok_or("vocab.json: no tokens")?
        .iter()
        .map(|t| t.as_str().unwrap_or("").to_string())
        .collect();
    let lay = super::read_json(layout_path)?;
    let list = |k: &str| -> Vec<u64> { lay[k].as_array().into_iter().flatten().filter_map(Value::as_u64).collect() };
    let orders: Vec<usize> = list("orders").into_iter().map(|x| x as usize).collect();
    if orders != c.engram_orders || lay["heads"].as_u64() != Some(c.engram_heads as u64) || lay["table_size"].as_u64() != Some(c.engram_table_size as u64) {
        return Err(format!("{}: layout is for another Engram shape than config.json", layout_path.display()));
    }
    let (sizes, offsets) = (list("sizes"), list("offsets"));
    let mult: Vec<u64> = lay["mult"].as_array().into_iter().flatten().flat_map(|r| r.as_array().into_iter().flatten().filter_map(Value::as_u64)).collect();

    let st_path = export.join("model.safetensors");
    let bytes = std::fs::read(&st_path).map_err(|e| format!("{}: {e}", st_path.display()))?;
    let mut t = read_safetensors(&bytes)?;
    drop(bytes);
    let mut take = |name: &str, shape: &[usize]| -> Result<Vec<f32>, String> {
        let x = t.remove(name).ok_or_else(|| format!("model.safetensors has no {name}"))?;
        if x.shape != shape {
            return Err(format!("{name}: shape {:?}, expected {shape:?}", x.shape));
        }
        Ok(x.data)
    };
    let (d, v, ffn) = (c.d_model, c.vocab_size, c.ffn_hidden);
    if vocab.len() != v {
        return Err(format!("vocab.json has {} tokens, config.json says {v}", vocab.len()));
    }
    let source = source_text(&model_name(opts, out));
    let mut w = Writer::new(c.clone(), source, vocab, sizes, offsets, mult);

    let linear = |w: &mut Writer, src: &str, dst: &str, rows: usize, cols: usize, take: &mut Take| -> Result<(), String> {
        let x = take(src, &[rows, cols])?;
        let (q, s, _) = quantize_rows(&x, cols, false);
        w.add(dst, DType::I8, &[rows, cols], i8_bytes(q));
        w.add(&format!("{dst}.scale"), DType::F32, &[rows], f32_bytes(&s));
        Ok(())
    };
    let vector = |w: &mut Writer, src: &str, dst: &str, n: usize, take: &mut Take| -> Result<(), String> {
        let x = take(src, &[n])?;
        w.add(dst, DType::F32, &[n], f32_bytes(&x));
        Ok(())
    };

    linear(&mut w, "embed.weight", "embed", v, d, &mut take)?;
    for i in 0..c.n_layers {
        vector(&mut w, &format!("blocks.{i}.norm1.weight"), &format!("blocks.{i}.norm1"), d, &mut take)?;
        linear(&mut w, &format!("blocks.{i}.mixer.qkv.weight"), &format!("blocks.{i}.qkv"), 3 * d, d, &mut take)?;
        linear(&mut w, &format!("blocks.{i}.mixer.o.weight"), &format!("blocks.{i}.o"), d, d, &mut take)?;
        vector(&mut w, &format!("blocks.{i}.norm2.weight"), &format!("blocks.{i}.norm2"), d, &mut take)?;
        linear(&mut w, &format!("blocks.{i}.ffn.w1.weight"), &format!("blocks.{i}.w1"), 2 * ffn, d, &mut take)?;
        linear(&mut w, &format!("blocks.{i}.ffn.w2.weight"), &format!("blocks.{i}.w2"), d, ffn, &mut take)?;
    }
    let rows = w.sizes.iter().sum::<u64>() as usize;
    let table = take("engram.table.weight", &[rows, c.engram_dim])?;
    let (q, _, s16) = quantize_rows(&table, c.engram_dim, true);
    drop(table);
    w.add("engram.table", DType::I8, &[rows, c.engram_dim], i8_bytes(q));
    w.add("engram.table.scale", DType::F16, &[rows], s16.iter().flat_map(|h| h.to_le_bytes()).collect());
    let e_dim = c.engram_tables() * c.engram_dim;
    linear(&mut w, "engram.wk.weight", "engram.wk", d, e_dim, &mut take)?;
    linear(&mut w, "engram.wv.weight", "engram.wv", d, e_dim, &mut take)?;
    for n in ["norm_h", "norm_k", "norm_v"] {
        vector(&mut w, &format!("engram.{n}.weight"), &format!("engram.{n}"), d, &mut take)?;
    }
    let conv = take("engram.conv.weight", &[d, 1, c.conv_kernel])?;
    w.add("engram.conv", DType::F32, &[d, c.conv_kernel], f32_bytes(&conv));
    vector(&mut w, "norm_f.weight", "norm_f", d, &mut take)?;
    if !t.is_empty() {
        return Err(format!("model.safetensors has tensors the engine does not use: {:?}", t.keys().collect::<Vec<_>>()));
    }

    if let Some(dir) = out.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    w.write(out).map_err(|e| format!("{}: {e}", out.display()))?;
    let m = Model::open(out)?; // reads back every tensor the forward pass needs
    println!(
        "wrote {}: {:.2} MiB ({} layers, d {d}, Engram {rows} rows), {:.1} s",
        out.display(),
        m.file_len() as f64 / 1048576.0,
        c.n_layers,
        t0.elapsed().as_secs_f64()
    );
    if let Some(p) = &opts.provenance {
        let inputs = [
            ("model.safetensors", st_path.clone()),
            ("config.json", export.join("config.json")),
            ("vocab.json", export.join("vocab.json")),
            ("layout", layout_path.to_path_buf()),
            ("out", out.to_path_buf()),
        ];
        let mut text = format!("export {}\n", export.file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default());
        for (label, path) in inputs {
            text += &format!("sha256 {label} {}\n", sha256(&path)?);
        }
        text += &source_text(&model_name(opts, out));
        std::fs::write(p, text).map_err(|e| format!("{}: {e}", p.display()))?;
        println!("provenance in {}", p.display());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(a: &[&str]) -> Vec<String> {
        a.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn the_source_section_names_the_model_and_the_packer_only() {
        let s = source_text("tsuzuri-v1");
        assert_eq!(s, format!("name tsuzuri-v1\npacker tsuzuri-cli {}\n", env!("CARGO_PKG_VERSION")));
        assert!(!s.contains("sha256"));
    }

    #[test]
    fn the_name_defaults_to_the_output_stem() {
        let none = Options::default();
        assert_eq!(model_name(&none, Path::new("models/tsuzuri-v1.tsz")), "tsuzuri-v1");
        let named = Options::parse(&args(&["--name", "Tsuzuri v1"])).unwrap();
        assert_eq!(model_name(&named, Path::new("x.tsz")), "Tsuzuri v1");
    }

    #[test]
    fn options_parse() {
        assert_eq!(Options::parse(&[]).unwrap(), Options::default());
        let o = Options::parse(&args(&["--provenance", "p.txt", "--name", "m"])).unwrap();
        assert_eq!(o.name.as_deref(), Some("m"));
        assert_eq!(o.provenance.as_deref(), Some(Path::new("p.txt")));
        assert!(Options::parse(&args(&["--name"])).is_err());
        assert!(Options::parse(&args(&["--name", " "])).is_err());
        assert!(Options::parse(&args(&["--bogus"])).is_err());
    }
}
