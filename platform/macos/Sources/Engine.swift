// The Rust engine through its C ABI (crates/tsuzuri-ffi/include/tsuzuri.h).

import Foundation

enum Engine {
    /// The bundle's model; the harness sets another path before the first use.
    static var modelPath = Bundle.main.path(forResource: "model", ofType: "tsz")

    /// The model is mapped once per process; its pages are clean file pages (not in phys_footprint).
    static let shared: OpaquePointer? = {
        guard let path = modelPath else { return nil }
        return tsz_open(path)
    }()

    enum Mode: UInt32 {
        /// Whole outputs after the fixed text, best first (beam search).
        case sentence = 0
        /// The likeliest next characters after the fixed text, each completed greedily.
        case nextChar = 1
    }

    /// What the input method should do after the last conversion (tsz_hint).
    enum Hint: Int32 {
        case none = 0
        /// The open clause is near the model's length limit at a boundary: commit before the next typing key.
        case commitBeforeNext = 1
        /// The open clause was cut: take the last press back, commit, and type it again.
        case overflow = 2
    }

    /// A whole choice inside the fixed text: its first `text` bytes were chosen for the first `keys` bytes of
    /// the keys; those keys stay as chosen and later keys are converted after it.
    struct Choice: Equatable {
        var keys = 0
        var text = 0
    }

    static var hint: Hint {
        guard let e = shared else { return .none }
        return Hint(rawValue: tsz_hint(e)) ?? .none
    }

    /// Most characters one clause writes.
    static var maxOut: Int {
        guard let e = shared else { return 0 }
        return Int(tsz_max_out(e))
    }

    static var maxKeys: Int {
        guard let e = shared else { return 0 }
        return Int(tsz_max_keys(e))
    }

    /// Longest fixed output in characters.
    static var maxFixed: Int {
        guard let e = shared else { return 0 }
        return Int(tsz_max_fixed(e))
    }

    /// Converted text for `keys` after `context` (the text left of the cursor), starting with `fixed`;
    /// "" without a model.
    static func convert(context: String, keys: String, fixed: String = "", choice: Choice = Choice()) -> String {
        guard let e = shared else { return "" }
        var buf = [CChar](repeating: 0, count: Int(TSZ_OUT_BYTES))
        let n = context.withCString { c in
            keys.withCString { k in
                fixed.withCString { f in
                    tsz_convert_at(e, c, k, f, UInt32(choice.keys), UInt32(choice.text), &buf, buf.count)
                }
            }
        }
        return n > 0 ? String(cString: buf) : ""
    }

    /// Backspace by unit: how many bytes of `keys` stay when the keys of the last character of `output` (a
    /// syllable, a kana, else one key press) are taken back. Needs no model.
    static func unitStart(keys: String, output: String) -> Int {
        keys.withCString { k in output.withCString { o in Int(tsz_unit_start(k, o)) } }
    }

    /// Up to `n` whole outputs, each starting with `fixed`; [] without a model.
    static func candidates(context: String, keys: String, fixed: String, choice: Choice = Choice(), mode: Mode, n: Int) -> [String] {
        guard let e = shared, n > 0 else { return [] }
        var buf = [CChar](repeating: 0, count: Int(TSZ_CANDIDATES_BYTES))
        let count = context.withCString { c in
            keys.withCString { k in
                fixed.withCString { f in
                    tsz_candidates_at(e, c, k, f, UInt32(choice.keys), UInt32(choice.text), mode.rawValue, UInt32(n), &buf, buf.count)
                }
            }
        }
        guard count > 0 else { return [] }
        var out: [String] = []
        var start = 0
        for i in 0..<buf.count where buf[i] == 0 {
            if i == start { break }
            out.append(buf[start..<i].withUnsafeBufferPointer { p in
                String(decoding: p.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            })
            start = i + 1
        }
        return out
    }
}
