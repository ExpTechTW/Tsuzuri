// Facts about the installed model for the About page and the settings limits: Contents/Resources/model-info.json
// of the input method, written at build time by `tsuzuri info` (build.sh).

import Foundation

struct ModelInfo {
    var name = "?"
    var fileBytes: Int64 = 0
    var layers = 0
    var dModel = 0
    var vocab = 0
    var engramRows = 0
    var maxOut = 0
    var contextChars = TsuzuriSettings.maxContextChars
    var engineBytes: Int64 = 0
    /// Greedy outputs equal to PyTorch (int8 simulation, fp32) on the parity rows.
    var parity: (rows: Int, int8: Int, fp32: Int)?

    /// The input method's bundle: this app sits in its Contents/Helpers.
    static var imeBundleURL: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static var defaultURL: URL {
        imeBundleURL.appendingPathComponent("Contents/Resources/model-info.json")
    }

    /// The input method's version (this app's own when it runs on its own).
    static var version: String {
        let outer = Bundle(url: imeBundleURL)?.infoDictionary?["CFBundleShortVersionString"] as? String
        return outer ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
    }

    static func load(_ url: URL = defaultURL) -> ModelInfo? {
        guard let data = try? Data(contentsOf: url),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var m = ModelInfo()
        m.name = j["name"] as? String ?? m.name
        m.fileBytes = (j["file_bytes"] as? NSNumber)?.int64Value ?? 0
        m.layers = j["layers"] as? Int ?? 0
        m.dModel = j["d_model"] as? Int ?? 0
        m.vocab = j["vocab"] as? Int ?? 0
        m.engramRows = j["engram_rows"] as? Int ?? 0
        m.maxOut = j["max_out"] as? Int ?? 0
        if let n = j["context_chars"] as? Int, n > 0 { m.contextChars = n }
        m.engineBytes = (j["engine_buffers_bytes"] as? NSNumber)?.int64Value ?? 0
        if let p = j["parity"] as? [String: Any], let rows = p["rows"] as? Int {
            m.parity = (rows, p["equal_pytorch_int8"] as? Int ?? 0, p["equal_pytorch_fp32"] as? Int ?? 0)
        }
        return m
    }
}
