// Tsuzuri input method: the InputMethodKit server. Keys are handled in InputController.swift and
// Composer.swift, the candidate window is CandidatePanel.swift; the conversion runs in the Rust engine
// (crates/tsuzuri-ffi, linked statically). The settings window is a separate app in Contents/Helpers.
//
// `Tsuzuri --register` registers this bundle with Text Input Sources (so it shows in System Settings without
// logging out) and exits; the installers run it. It does not enable or select the input source.
// Without arguments this starts the input method server under the bundle's connection name: do not run a
// second copy by hand next to an installed Tsuzuri (the harness, platform/macos/harness.sh, tests the UI).

import Carbon
import Cocoa
import InputMethodKit

if CommandLine.arguments.contains("--register") {
    let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
    print(status == noErr ? "registered \(Bundle.main.bundlePath)" : "TISRegisterInputSource failed: \(status)")
    exit(status == noErr ? 0 : 1)
}

let connection = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String ?? "tw.exptech.inputmethod.Tsuzuri_Connection"
Prefs.start()
let server = IMKServer(name: connection, bundleIdentifier: Bundle.main.bundleIdentifier)
if Engine.shared == nil {
    NSLog("Tsuzuri: no model (Contents/Resources/model.tsz); keys pass through")
}
withExtendedLifetime(server) {
    NSApplication.shared.run()
}
