//! C ABI of the engine (`include/tsuzuri.h`). The platform shells link the static library.
//!
//! Nothing here may panic on bad input: the library runs inside the input method process and the release
//! profile aborts on panic. Invalid pointers are the caller's contract; NULL and invalid UTF-8 are checked.

use std::ffi::{CStr, c_char};
use std::path::Path;
use std::sync::{Mutex, MutexGuard};

use tsuzuri_engine::{Candidates, Choice, Engine, Hint, MAX_CANDIDATES, Mode, OUT_BYTES};

struct Inner {
    engine: Engine,
    text: String,
    cands: Candidates,
}

pub struct TszEngine {
    inner: Mutex<Inner>,
    max_keys: u32,
    max_fixed: u32,
    max_out: u32,
}

impl TszEngine {
    fn lock(&self) -> MutexGuard<'_, Inner> {
        match self.inner.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        }
    }
}

/// # Safety
/// `p` is NULL or a NUL-terminated string.
unsafe fn str_arg<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    // SAFETY: non-null, NUL-terminated by the caller's contract.
    unsafe { CStr::from_ptr(p) }.to_str().ok()
}

/// Copies `s` into `out` (cap bytes, NUL-terminated, cut at a character boundary); returns the bytes copied.
///
/// # Safety
/// `out` has `cap >= 1` writable bytes.
unsafe fn write_str(s: &str, out: *mut c_char, cap: usize) -> usize {
    let mut n = s.len().min(cap - 1);
    while !s.is_char_boundary(n) {
        n -= 1;
    }
    // SAFETY: out has cap >= n + 1 bytes.
    unsafe {
        std::ptr::copy_nonoverlapping(s.as_ptr(), out as *mut u8, n);
        *out.add(n) = 0;
    }
    n
}

/// # Safety
/// `model_path` is NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_open(model_path: *const c_char) -> *mut TszEngine {
    let Some(path) = (unsafe { str_arg(model_path) }) else {
        return std::ptr::null_mut();
    };
    match Engine::open(Path::new(path)) {
        Ok(e) => {
            let (max_keys, max_fixed, max_out) = (e.max_keys() as u32, e.max_fixed() as u32, e.max_out() as u32);
            let inner = Inner { engine: e, text: String::with_capacity(OUT_BYTES), cands: Candidates::new() };
            Box::into_raw(Box::new(TszEngine { inner: Mutex::new(inner), max_keys, max_fixed, max_out }))
        }
        Err(err) => {
            eprintln!("tsuzuri: {err}");
            std::ptr::null_mut()
        }
    }
}

/// # Safety
/// `engine` is NULL or a pointer from `tsz_open` that is not used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_close(engine: *mut TszEngine) {
    if !engine.is_null() {
        // SAFETY: created by Box::into_raw in tsz_open, closed once.
        drop(unsafe { Box::from_raw(engine) });
    }
}

/// # Safety
/// `engine` comes from `tsz_open`; `context` and `keys` are NUL-terminated; `out` has `cap` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_convert(engine: *mut TszEngine, context: *const c_char, keys: *const c_char, out: *mut c_char, cap: usize) -> i32 {
    let empty = c"";
    unsafe { tsz_convert_fixed(engine, context, keys, empty.as_ptr(), out, cap) }
}

/// # Safety
/// `engine` comes from `tsz_open`; `context`, `keys` and `fixed` are NUL-terminated; `out` has `cap` writable
/// bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_convert_fixed(
    engine: *mut TszEngine,
    context: *const c_char,
    keys: *const c_char,
    fixed: *const c_char,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    unsafe { tsz_convert_at(engine, context, keys, fixed, 0, 0, out, cap) }
}

/// # Safety
/// `engine` comes from `tsz_open`; `context`, `keys` and `fixed` are NUL-terminated; `out` has `cap` writable
/// bytes.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn tsz_convert_at(
    engine: *mut TszEngine,
    context: *const c_char,
    keys: *const c_char,
    fixed: *const c_char,
    choice_keys: u32,
    choice_bytes: u32,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    if engine.is_null() || out.is_null() || cap == 0 {
        return -1;
    }
    let (Some(ctx), Some(keys), Some(fixed)) = (unsafe { str_arg(context) }, unsafe { str_arg(keys) }, unsafe { str_arg(fixed) }) else {
        return -1;
    };
    // SAFETY: a live engine from tsz_open.
    let e = unsafe { &*engine };
    let mut g = e.lock();
    let Inner { engine, text, .. } = &mut *g;
    engine.convert_at(ctx, keys, fixed, Choice { keys: choice_keys as usize, text: choice_bytes as usize }, text);
    (unsafe { write_str(text, out, cap) }) as i32
}

/// # Safety
/// `engine` comes from `tsz_open`; `context`, `keys` and `fixed` are NUL-terminated; `out` has `cap` writable
/// bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_candidates(
    engine: *mut TszEngine,
    context: *const c_char,
    keys: *const c_char,
    fixed: *const c_char,
    mode: u32,
    n: u32,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    unsafe { tsz_candidates_at(engine, context, keys, fixed, 0, 0, mode, n, out, cap) }
}

/// # Safety
/// `engine` comes from `tsz_open`; `context`, `keys` and `fixed` are NUL-terminated; `out` has `cap` writable
/// bytes.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn tsz_candidates_at(
    engine: *mut TszEngine,
    context: *const c_char,
    keys: *const c_char,
    fixed: *const c_char,
    choice_keys: u32,
    choice_bytes: u32,
    mode: u32,
    n: u32,
    out: *mut c_char,
    cap: usize,
) -> i32 {
    if engine.is_null() || out.is_null() || cap == 0 {
        return -1;
    }
    let mode = match mode {
        0 => Mode::Sentence,
        1 => Mode::NextChar,
        _ => return -1,
    };
    let (Some(ctx), Some(keys), Some(fixed)) = (unsafe { str_arg(context) }, unsafe { str_arg(keys) }, unsafe { str_arg(fixed) }) else {
        return -1;
    };
    // SAFETY: a live engine from tsz_open.
    let e = unsafe { &*engine };
    let mut g = e.lock();
    let Inner { engine, cands, .. } = &mut *g;
    let choice = Choice { keys: choice_keys as usize, text: choice_bytes as usize };
    engine.candidates(ctx, keys, fixed, choice, mode, n as usize, cands);
    // each candidate followed by NUL, then one more NUL; only whole candidates
    let mut at = 0;
    let mut written = 0;
    for c in cands.iter() {
        if at + c.len() + 2 > cap {
            break;
        }
        // SAFETY: at + len + 2 <= cap.
        unsafe {
            std::ptr::copy_nonoverlapping(c.as_ptr(), (out as *mut u8).add(at), c.len());
            *out.add(at + c.len()) = 0;
        }
        at += c.len() + 1;
        written += 1;
    }
    // SAFETY: at < cap (at + 1 <= cap by the check above, or at == 0).
    unsafe { *out.add(at) = 0 };
    written
}

/// # Safety
/// `engine` is NULL or comes from `tsz_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_reset(engine: *mut TszEngine) {
    if let Some(e) = unsafe { engine.as_ref() } {
        e.lock().engine.reset();
    }
}

/// # Safety
/// `engine` is NULL or comes from `tsz_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_max_keys(engine: *const TszEngine) -> u32 {
    unsafe { engine.as_ref() }.map_or(0, |e| e.max_keys)
}

/// What the input method should do after the last conversion: 0 nothing, 1 commit before the next key,
/// 2 take the last key press back, commit, and type it again. -1 for NULL.
///
/// # Safety
/// `engine` is NULL or comes from `tsz_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_hint(engine: *const TszEngine) -> i32 {
    match unsafe { engine.as_ref() } {
        None => -1,
        Some(e) => match e.lock().engine.hint() {
            Hint::None => 0,
            Hint::CommitBeforeNext => 1,
            Hint::Overflow => 2,
        },
    }
}

/// # Safety
/// `engine` is NULL or comes from `tsz_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_max_out(engine: *const TszEngine) -> u32 {
    unsafe { engine.as_ref() }.map_or(0, |e| e.max_out)
}

/// # Safety
/// `engine` is NULL or comes from `tsz_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_max_fixed(engine: *const TszEngine) -> u32 {
    unsafe { engine.as_ref() }.map_or(0, |e| e.max_fixed)
}

/// # Safety
/// `keys` is NULL or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_key_count(keys: *const c_char) -> u32 {
    unsafe { str_arg(keys) }.map_or(0, |k| Engine::key_count(k) as u32)
}

/// Byte offset in `keys` where the last unit (the keys of the output's last syllable or kana, else one key
/// press) begins; 0 for NULL or no keys.
///
/// # Safety
/// `keys` and `output` are NULL or NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tsz_unit_start(keys: *const c_char, output: *const c_char) -> u32 {
    let (Some(keys), output) = (unsafe { str_arg(keys) }, unsafe { str_arg(output) }.unwrap_or("")) else {
        return 0;
    };
    tsuzuri_engine::unit_start(keys, output) as u32
}

/// Most candidates one `tsz_candidates` call returns.
#[unsafe(no_mangle)]
pub extern "C" fn tsz_max_candidates() -> u32 {
    MAX_CANDIDATES as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    fn split(buf: &[c_char]) -> Vec<String> {
        let bytes: Vec<u8> = buf.iter().map(|&c| c as u8).collect();
        let end = bytes.windows(2).position(|w| w == [0, 0]).map_or(0, |i| i + 1);
        if bytes[0] == 0 {
            return Vec::new();
        }
        bytes[..end].split(|&b| b == 0).filter(|s| !s.is_empty()).map(|s| String::from_utf8(s.to_vec()).unwrap()).collect()
    }

    #[test]
    fn open_convert_close_through_the_c_abi() {
        let dir = std::env::temp_dir().join(format!("tsz-ffi-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("tiny.tsz");
        std::fs::write(&path, tsuzuri_model::testing::tiny_model_bytes(5)).unwrap();
        let p = CString::new(path.to_str().unwrap()).unwrap();
        unsafe {
            assert!(tsz_open(std::ptr::null()).is_null());
            let bad = CString::new("/nonexistent/model.tsz").unwrap();
            assert!(tsz_open(bad.as_ptr()).is_null());
            let e = tsz_open(p.as_ptr());
            assert!(!e.is_null());
            let (ctx, keys) = (CString::new("12").unwrap(), CString::new("ab<S>c").unwrap());
            let mut out = [0 as c_char; 128];
            let n = tsz_convert(e, ctx.as_ptr(), keys.as_ptr(), out.as_mut_ptr(), out.len());
            assert!(n >= 0);
            assert_eq!(CStr::from_ptr(out.as_ptr()).to_bytes().len(), n as usize);
            // a tiny buffer is cut, still NUL-terminated
            let mut small = [1 as c_char; 2];
            let m = tsz_convert(e, ctx.as_ptr(), keys.as_ptr(), small.as_mut_ptr(), small.len());
            assert!((0..=1).contains(&m) && small[m as usize] == 0);
            assert_eq!(tsz_convert(e, std::ptr::null(), keys.as_ptr(), out.as_mut_ptr(), out.len()), -1);
            assert_eq!(tsz_key_count(keys.as_ptr()), 4); // a b <S> c
            // Backspace by unit: "<S>c" is one press; a syllable goes whole
            assert_eq!(tsz_unit_start(keys.as_ptr(), std::ptr::null()), 2);
            let (zk, zo) = (CString::new("su3cl3").unwrap(), CString::new("你好").unwrap());
            assert_eq!(tsz_unit_start(zk.as_ptr(), zo.as_ptr()), 3);
            assert_eq!(tsz_unit_start(std::ptr::null(), zo.as_ptr()), 0);
            assert!(tsz_max_keys(e) > 0);

            // fixed output comes back first
            let fixed = CString::new("98").unwrap();
            let n = tsz_convert_fixed(e, ctx.as_ptr(), keys.as_ptr(), fixed.as_ptr(), out.as_mut_ptr(), out.len());
            assert!(n >= 2 && CStr::from_ptr(out.as_ptr()).to_str().unwrap().starts_with("98"));
            assert_eq!(tsz_max_fixed(e), 7);
            assert_eq!(tsz_max_out(e), 8);
            assert!((0..=2).contains(&tsz_hint(e)));
            assert_eq!(tsz_hint(std::ptr::null()), -1);

            // a whole choice for the first two key bytes, then clauses after full-width punctuation
            let n = tsz_convert_at(e, ctx.as_ptr(), keys.as_ptr(), fixed.as_ptr(), 2, 2, out.as_mut_ptr(), out.len());
            assert!(n >= 2 && CStr::from_ptr(out.as_ptr()).to_str().unwrap().starts_with("98"));
            let punct = CString::new("ab<，>c<！><？>").unwrap();
            let mut big = [0 as c_char; 1025];
            let n = tsz_convert(e, ctx.as_ptr(), punct.as_ptr(), big.as_mut_ptr(), big.len());
            let s = CStr::from_ptr(big.as_ptr()).to_str().unwrap();
            assert!(n > 0 && s.contains('，') && s.ends_with("！？"), "{s:?}");
            assert_eq!(tsz_hint(e), 0); // the last clause is closed: nothing open to commit
            // three syllables ending at a tone key: at least 3 of the tiny model's 8 characters, at a boundary
            let syl = CString::new("g h3b4").unwrap();
            tsz_convert(e, ctx.as_ptr(), syl.as_ptr(), big.as_mut_ptr(), big.len());
            assert!(tsz_hint(e) >= 1);

            // candidates: NUL-separated, double NUL at the end, whole candidates only
            let empty = CString::new("").unwrap();
            let mut buf = [0 as c_char; 10240];
            for mode in [0, 1] {
                let k = tsz_candidates(e, ctx.as_ptr(), keys.as_ptr(), empty.as_ptr(), mode, 9, buf.as_mut_ptr(), buf.len());
                assert!(k >= 1 && k as u32 <= tsz_max_candidates());
                assert_eq!(split(&buf).len(), k as usize);
            }
            let mut tight = [1 as c_char; 12];
            let k = tsz_candidates(e, ctx.as_ptr(), keys.as_ptr(), empty.as_ptr(), 0, 9, tight.as_mut_ptr(), tight.len());
            assert!(k >= 0 && split(&tight).len() == k as usize);
            assert_eq!(tsz_candidates(e, ctx.as_ptr(), keys.as_ptr(), empty.as_ptr(), 7, 9, buf.as_mut_ptr(), buf.len()), -1);
            let k = tsz_candidates_at(e, ctx.as_ptr(), keys.as_ptr(), fixed.as_ptr(), 2, 2, 0, 9, buf.as_mut_ptr(), buf.len());
            assert!(k >= 1 && split(&buf).iter().all(|c| c.starts_with("98")));
            tsz_reset(e);
            tsz_close(e);
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
