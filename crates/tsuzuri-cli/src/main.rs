//! `tsuzuri`: tools around the engine.
//!
//! ```text
//! tsuzuri pack       <export dir> <layout.json> <out.tsz> [--name <model name>] [--provenance <file>]
//!                                                       quantise a PyTorch export into a model file
//! tsuzuri parity     <model.tsz> <parity.json>          greedy outputs and logits against the PyTorch reference
//! tsuzuri convert    <model.tsz> [keys ...]             convert key strings (stdin lines without arguments)
//! tsuzuri type       <model.tsz> [keys ...]             type key by key and commit like the input methods do
//! tsuzuri candidates <model.tsz> [keys ...]             the candidate window's whole-output list, as JSON
//! tsuzuri bench      <model.tsz> <parity.json>          per-keystroke and candidate-window latency on fixture rows
//! tsuzuri info       <model.tsz> [parity.json]          model facts as JSON (the macOS app's About page)
//! ```
//!
//! Stdin lines are `keys` or `context<TAB>keys`. `layout.json` and `parity.json` come from the reference
//! implementation (it is not in this repository).

mod pack;

use std::io::BufRead;
use std::path::Path;
use std::process::ExitCode;
use std::time::Instant;

use tsuzuri_engine::{BEAM_WIDTH, Candidates, Choice, Engine, Hint, MAX_CANDIDATES, Mode, OUT_BYTES};
use tsuzuri_model::{Model, State};

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let r = match args.first().map(String::as_str) {
        Some("pack") if args.len() >= 4 => pack::Options::parse(&args[4..])
            .and_then(|o| pack::pack(Path::new(&args[1]), Path::new(&args[2]), Path::new(&args[3]), &o)),
        Some("parity") if args.len() == 3 => parity(Path::new(&args[1]), Path::new(&args[2])),
        Some("convert") if args.len() >= 2 => convert(Path::new(&args[1]), &args[2..]),
        Some("type") if args.len() >= 2 => type_keys(Path::new(&args[1]), &args[2..]),
        Some("candidates") if args.len() >= 2 => candidates(Path::new(&args[1]), &args[2..]),
        Some("bench") if args.len() == 3 => bench(Path::new(&args[1]), Path::new(&args[2])),
        Some("info") if (2..=3).contains(&args.len()) => info(Path::new(&args[1]), args.get(2).map(Path::new)),
        _ => Err(concat!(
            "usage:\n",
            "  tsuzuri pack       <export dir> <layout.json> <out.tsz> [--name <model name>] [--provenance <file>]\n",
            "  tsuzuri parity     <model.tsz> <parity.json>\n",
            "  tsuzuri convert    <model.tsz> [keys ...]   (reads lines from stdin without keys; ctx<TAB>keys works too)\n",
            "  tsuzuri type       <model.tsz> [keys ...]   (the same input; commits as the input methods do)\n",
            "  tsuzuri candidates <model.tsz> [keys ...]   (the same input; one JSON array of candidates per line)\n",
            "  tsuzuri bench      <model.tsz> <parity.json>\n",
            "  tsuzuri info       <model.tsz> [parity.json]"
        )
        .to_string()),
    };
    match r {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("tsuzuri: {e}");
            ExitCode::FAILURE
        }
    }
}

fn read_json(path: &Path) -> Result<serde_json::Value, String> {
    let s = std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
    serde_json::from_str(&s).map_err(|e| format!("{}: {e}", path.display()))
}

fn ids(v: &serde_json::Value) -> Vec<u32> {
    v.as_array().map(|a| a.iter().filter_map(|x| x.as_u64()).map(|x| x as u32).collect()).unwrap_or_default()
}

/// Greedy outputs for the fixture's prefixes (each row from scratch), compared with PyTorch's int8 simulation
/// and fp32 model; logits at the first output position for the rows that have them.
fn parity(model: &Path, fixture: &Path) -> Result<(), String> {
    parity_run(model, fixture, true).map(|_| ())
}

/// Greedy parity against the fixture; returns (rows equal to PyTorch int8, rows equal to fp32, rows).
fn parity_run(model: &Path, fixture: &Path, verbose: bool) -> Result<(usize, usize, usize), String> {
    let m = Model::open(model)?;
    let fx = read_json(fixture)?;
    let rows = fx["rows"].as_array().ok_or("fixture has no rows")?;
    let mut st = State::new(&m, m.config.max_len);
    let mut out = vec![0u32; m.config.max_out];
    let (mut same_q, mut same_f, mut n) = (0, 0, 0);
    let mut groups: std::collections::BTreeMap<String, (usize, usize)> = Default::default();
    let t0 = Instant::now();
    for r in rows {
        let prefix = ids(&r["prefix"]);
        st.truncate(0);
        for &t in &prefix {
            m.step(&mut st, t);
        }
        let k = m.greedy(&mut st, &mut out);
        let got = &out[..k];
        let (q, f) = (ids(&r["int8"]), ids(&r["fp32"]));
        let g = groups.entry(r["group"].as_str().unwrap_or("?").to_string()).or_default();
        g.1 += 1;
        if got == q.as_slice() {
            same_q += 1;
            g.0 += 1;
        } else if verbose {
            let text = |v: &[u32]| v.iter().map(|&i| m.vocab()[i as usize].as_str()).collect::<String>();
            println!("differs: keys {:?}\n  rust  {}\n  int8  {}\n  fp32  {}", r["keys"].as_str().unwrap_or(""), text(got), text(&q), text(&f));
        }
        same_f += (got == f.as_slice()) as usize;
        n += 1;
    }
    let secs = t0.elapsed().as_secs_f64();
    if !verbose {
        return Ok((same_q, same_f, n));
    }
    println!("greedy outputs: rust == pytorch int8 on {same_q}/{n}, == pytorch fp32 on {same_f}/{n} ({secs:.1} s, one thread)");
    for (g, (s, t)) in &groups {
        println!("  {g:<6} {s}/{t}");
    }
    let logits = fx["logits"].as_array().cloned().unwrap_or_default();
    let mut worst = 0.0f32;
    for (i, (r, want)) in rows.iter().zip(&logits).enumerate() {
        st.truncate(0);
        for &t in &ids(&r["prefix"]) {
            m.step(&mut st, t);
        }
        m.logits(&mut st);
        let want: Vec<f32> = want.as_array().into_iter().flatten().filter_map(|x| x.as_f64()).map(|x| x as f32).collect();
        let d = st.logits.iter().zip(&want).fold(0.0f32, |a, (x, y)| a.max((x - y).abs()));
        let range = want.iter().fold(0.0f32, |a, x| a.max(x.abs()));
        println!("logits row {i}: max |rust - pytorch int8| = {d:.4} (largest |logit| {range:.2})");
        worst = worst.max(d);
    }
    if !logits.is_empty() {
        println!("logits: worst max abs diff {worst:.4} over {} rows", logits.len().min(rows.len()));
    }
    Ok((same_q, same_f, n))
}

/// Model facts as JSON (for the macOS app's About page): name, shape, size, and parity when a fixture is given.
fn info(model: &Path, fixture: Option<&Path>) -> Result<(), String> {
    let e = Engine::open(model)?;
    let m = e.model();
    let c = &m.config;
    let mut v = serde_json::json!({
        "name": model_name(m.source(), model),
        "packer": source_field(m.source(), "packer").unwrap_or_default(),
        "file_bytes": m.file_len(),
        "layers": c.n_layers,
        "d_model": c.d_model,
        "vocab": c.vocab_size,
        "engram_rows": m.engram_layout().total_rows(),
        "max_out": c.max_out,
        "context_chars": tsuzuri_engine::CONTEXT_CHARS,
        "engine_buffers_bytes": e.state_bytes(),
    });
    if let Some(fx) = fixture {
        let (q, f, n) = parity_run(model, fx, false)?;
        v["parity"] = serde_json::json!({"rows": n, "equal_pytorch_int8": q, "equal_pytorch_fp32": f});
    }
    println!("{}", serde_json::to_string_pretty(&v).map_err(|e| e.to_string())?);
    Ok(())
}

/// A `key value` line of the model file's source section.
fn source_field<'a>(source: &'a str, key: &str) -> Option<&'a str> {
    source.lines().find_map(|l| l.strip_prefix(key)?.strip_prefix(' ')).map(str::trim)
}

/// The model's name: the source section's `name`, else the model file's stem (symlinks resolved).
fn model_name(source: &str, model: &Path) -> String {
    source_field(source, "name").map(String::from).unwrap_or_else(|| {
        let p = std::fs::canonicalize(model).unwrap_or_else(|_| model.to_path_buf());
        p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default()
    })
}

fn convert(model: &Path, keys: &[String]) -> Result<(), String> {
    let t = Instant::now();
    let mut e = Engine::open(model)?;
    eprintln!("loaded {} in {:.0} ms ({:.1} MiB file, {:.1} MiB state)", model.display(), t.elapsed().as_secs_f64() * 1e3,
        e.model().file_len() as f64 / 1048576.0, e.state_bytes() as f64 / 1048576.0);
    let mut out = String::with_capacity(OUT_BYTES);
    let mut one = |line: &str| {
        let (ctx, k) = line.split_once('\t').unwrap_or(("", line));
        let t = Instant::now();
        let fed = e.convert(ctx, k, &mut out);
        println!("{out}\t({fed} tokens, {:.1} ms)", t.elapsed().as_secs_f64() * 1e3);
    };
    if keys.is_empty() {
        for line in std::io::stdin().lock().lines() {
            one(&line.map_err(|e| e.to_string())?);
        }
    } else {
        for k in keys {
            one(k);
        }
    }
    Ok(())
}

/// The candidate window's whole-output list (beam search, as many as the window shows) for each input, after the
/// conversion the input method shows while typing. One line per input: a JSON array of the candidates, best
/// first, then a tab and the time taken.
fn candidates(model: &Path, keys: &[String]) -> Result<(), String> {
    let mut e = Engine::open(model)?;
    let mut out = String::with_capacity(OUT_BYTES);
    let mut c = Candidates::new();
    let mut one = |line: &str| -> Result<(), String> {
        let (ctx, k) = line.split_once('\t').unwrap_or(("", line));
        let t = Instant::now();
        e.convert(ctx, k, &mut out);
        e.candidates(ctx, k, "", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut c);
        let list: Vec<&str> = c.iter().collect();
        let json = serde_json::to_string(&list).map_err(|e| e.to_string())?;
        println!("{json}\t({} candidates, {:.1} ms)", list.len(), t.elapsed().as_secs_f64() * 1e3);
        Ok(())
    };
    if keys.is_empty() {
        for line in std::io::stdin().lock().lines() {
            one(&line.map_err(|e| e.to_string())?)?;
        }
    } else {
        for k in keys {
            one(k)?;
        }
    }
    Ok(())
}

/// Byte offset in `comp` where the keys of the last `n` characters of `out` start (`unit_start` walked back, no
/// conversion), at least one key staying before them; `comp.len()` when none can go.
fn last_units_start(comp: &str, out: &str, n: usize) -> usize {
    let (mut end, mut text) = (comp.len(), out);
    for _ in 0..n {
        let Some((cut, _)) = text.char_indices().next_back() else { break };
        let s = tsuzuri_engine::unit_start(&comp[..end], text);
        if s == 0 || s >= end {
            break;
        }
        end = s;
        text = &text[..cut];
    }
    end
}

/// Byte offset in `comp` where an unfinished syllable at its end starts: up to three one-key presses and no tone
/// key, at least one press staying before them; `comp.len()` when there is none.
fn open_syllable_start(comp: &str) -> usize {
    let mut presses: Vec<(usize, usize)> = Vec::new();
    let (mut pos, mut shifted) = (0, false);
    tsuzuri_engine::split_keys(comp, |k| {
        match presses.last_mut() {
            Some(p) if shifted => p.1 = pos + k.len(),
            _ => presses.push((pos, pos + k.len())),
        }
        shifted = k == "<S>" && !shifted;
        pos += k.len();
    });
    let open = presses
        .iter()
        .rev()
        .take(3.min(presses.len().saturating_sub(1)))
        .take_while(|&&(a, b)| b - a == 1 && !matches!(comp.as_bytes()[a], b' ' | b'3' | b'4' | b'6' | b'7'))
        .count();
    if open == 0 { comp.len() } else { presses[presses.len() - open].0 }
}

/// Types `keys` one key press at a time (`<S>` with its key is one press) after `ctx` and commits where the
/// input methods do ([`Hint`]): before the next key after `CommitBeforeNext`, keeping the last three characters'
/// keys composing; before a row passes `max_keys`, keeping an unfinished syllable's keys; on `Overflow` the last
/// unit (a syllable, a kana, else one press: `unit_start`) is taken back, the rest committed and the unit typed
/// again. Returns the committed text and the number of commits.
fn type_one(e: &mut Engine, ctx: &str, keys: &str, out: &mut String) -> (String, usize) {
    let mut committed = String::new();
    let mut comp = String::new();
    let (mut pending, mut commits) = (false, 0);
    let mut left = ctx.to_string();
    let mut parts: Vec<String> = Vec::new();
    let mut shifted = false;
    tsuzuri_engine::split_keys(keys, |k| {
        match parts.last_mut() {
            Some(p) if shifted => p.push_str(k),
            _ => parts.push(k.to_string()),
        }
        shifted = k == "<S>" && !shifted;
    });
    out.clear();
    for k in &parts {
        if pending || (!comp.is_empty() && Engine::key_count(&comp) + 1 > e.max_keys()) {
            let from = if pending { last_units_start(&comp, out, 3) } else { open_syllable_start(&comp) };
            let keep = comp.split_off(from);
            if !keep.is_empty() {
                e.convert(&left, &comp, out);
            }
            committed.push_str(out);
            left.push_str(out);
            comp = keep;
            out.clear();
            pending = false;
            commits += 1;
        }
        comp.push_str(k);
        e.convert(&left, &comp, out);
        match e.hint() {
            Hint::Overflow if tsuzuri_engine::unit_start(&comp, out) > 0 => {
                let unit = comp.split_off(tsuzuri_engine::unit_start(&comp, out));
                e.convert(&left, &comp, out);
                committed.push_str(out);
                left.push_str(out);
                commits += 1;
                comp = unit;
                e.convert(&left, &comp, out);
                pending = e.hint() == Hint::CommitBeforeNext;
            }
            Hint::CommitBeforeNext => pending = true,
            _ => {}
        }
    }
    committed.push_str(out);
    (committed, commits)
}

fn type_keys(model: &Path, keys: &[String]) -> Result<(), String> {
    let mut e = Engine::open(model)?;
    let mut out = String::with_capacity(OUT_BYTES);
    let mut one = |line: &str| {
        let (ctx, k) = line.split_once('\t').unwrap_or(("", line));
        let t = Instant::now();
        let (text, commits) = type_one(&mut e, ctx, k, &mut out);
        println!("{text}\t({commits} commits, {:.1} ms)", t.elapsed().as_secs_f64() * 1e3);
    };
    if keys.is_empty() {
        for line in std::io::stdin().lock().lines() {
            one(&line.map_err(|e| e.to_string())?);
        }
    } else {
        for k in keys {
            one(k);
        }
    }
    Ok(())
}

/// Types each fixture row's keys one key at a time (as the input method does) and times every conversion; then
/// opens the candidate window on the full row: whole-output candidates (beam search) and, with the cursor in the
/// middle of the output, next-character candidates.
fn bench(model: &Path, fixture: &Path) -> Result<(), String> {
    let mut e = Engine::open(model)?;
    let fx = read_json(fixture)?;
    let rows = fx["rows"].as_array().ok_or("fixture has no rows")?;
    let mut out = String::with_capacity(OUT_BYTES);
    let mut cands = Candidates::new();
    let (mut times, mut sentence, mut next) = (Vec::new(), Vec::new(), Vec::new());
    let mut exact = 0;
    for r in rows {
        let (ctx, keys) = (r["ctx"].as_str().unwrap_or(""), r["keys"].as_str().unwrap_or(""));
        e.reset();
        let mut prefix = String::new();
        let mut parts = Vec::new();
        tsuzuri_engine::split_keys(keys, |k| parts.push(k.to_string()));
        for k in &parts {
            prefix.push_str(k);
            let t = Instant::now();
            e.convert(ctx, &prefix, &mut out);
            times.push(t.elapsed().as_secs_f64() * 1e3);
        }
        exact += (out == r["gold"].as_str().unwrap_or("")) as usize;
        let t = Instant::now();
        e.candidates(ctx, keys, "", Choice::NONE, Mode::Sentence, MAX_CANDIDATES, &mut cands);
        sentence.push(t.elapsed().as_secs_f64() * 1e3);
        let half: String = out.chars().take(out.chars().count() / 2).collect();
        let t = Instant::now();
        e.candidates(ctx, keys, &half, Choice::NONE, Mode::NextChar, MAX_CANDIDATES, &mut cands);
        next.push(t.elapsed().as_secs_f64() * 1e3);
    }
    let report = |name: &str, v: &mut Vec<f64>| {
        v.sort_by(f64::total_cmp);
        let q = |p: f64| v[((v.len() - 1) as f64 * p) as usize];
        println!("{name}: {} calls, p50 {:.1} ms, p90 {:.1} ms, p99 {:.1} ms, max {:.1} ms", v.len(), q(0.5), q(0.9), q(0.99), q(1.0));
    };
    println!("{} rows, scalar kernels, one thread", rows.len());
    report("keystroke (convert)", &mut times);
    report(&format!("candidates, whole output (beam {BEAM_WIDTH}, {MAX_CANDIDATES} listed)"), &mut sentence);
    report(&format!("candidates, next character at mid-output ({MAX_CANDIDATES} listed)"), &mut next);
    println!("final conversion == gold on {exact}/{}", rows.len());
    println!("engine buffers (state + beam): {:.2} MiB", e.state_bytes() as f64 / 1048576.0);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{last_units_start, model_name, open_syllable_start, source_field};
    use std::path::Path;

    #[test]
    fn info_names_the_model() {
        let source = "name Tsuzuri v1\npacker tsuzuri-cli 0.2.2\n";
        assert_eq!(source_field(source, "name"), Some("Tsuzuri v1"));
        assert_eq!(source_field(source, "packer"), Some("tsuzuri-cli 0.2.2"));
        assert_eq!(source_field(source, "nam"), None);
        assert_eq!(model_name(source, Path::new("x.tsz")), "Tsuzuri v1");
        // a file without a name: its stem
        assert_eq!(model_name("packer tsuzuri-cli 0.2.2\n", Path::new("/nonexistent/tsuzuri-v1.tsz")), "tsuzuri-v1");
    }

    #[test]
    fn the_last_three_characters_stay() {
        assert_eq!(last_units_start("su3cl3su3cl3", "你好你好", 3), 3);
        // one character always goes first
        assert_eq!(last_units_start("su3cl3", "你好", 3), 3);
        assert_eq!(last_units_start("su3", "你", 3), 3);
        assert_eq!(last_units_start("su3cl3", "", 3), 6);
    }

    #[test]
    fn an_unfinished_syllable_stays() {
        assert_eq!(open_syllable_start("a3c"), 2);
        assert_eq!(open_syllable_start("ab3"), 3);
        assert_eq!(open_syllable_start("abcd"), 1);
        assert_eq!(open_syllable_start("<S>ab"), 4);
        assert_eq!(open_syllable_start("a"), 1);
    }
}
