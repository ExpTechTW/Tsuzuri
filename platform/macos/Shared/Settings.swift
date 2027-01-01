// User settings, shared by the input method and the settings app (Contents/Helpers/Tsuzuri 設定.app).
//
// Both read and write the input method's defaults domain. The settings app saves and posts a distributed
// notification; the input method reloads on it (and whenever an input session starts), so changes apply at once.

import Foundation

enum CandidateLayout: String, CaseIterable {
    case vertical
    case horizontal
}

enum CapsLockMode: String, CaseIterable {
    /// Caps Lock on: keys go to the app unconverted (plain English).
    case english
    /// Caps Lock is ignored: keys are converted as usual.
    case convert
}

struct TsuzuriSettings: Equatable {
    static let domain = "tw.exptech.inputmethod.Tsuzuri"
    static let changed = Notification.Name("tw.exptech.inputmethod.Tsuzuri.settingsChanged")
    /// Asks a running settings app to show a page (object: a SettingsPage raw value, such as "general" or "about").
    static let showTab = Notification.Name("tw.exptech.inputmethod.Tsuzuri.showTab")
    /// Longest left context the model reads (characters). The settings app reads the installed model's value from
    /// model-info.json (`context_chars`), so a model that reads longer context widens the choices without a code
    /// change; this is the fallback.
    static let maxContextChars = 32
    static let candidateCounts = [5, 6, 7, 8, 9]
    static let fontSizes: ClosedRange<Double> = 12...26

    /// Left-context lengths offered in the settings, up to what the model reads: context longer than that makes
    /// conversions worse.
    static func contextChoices(max limit: Int) -> [Int] {
        var c = [0, 8, 16, 32, 64, 128, 256].filter { $0 <= limit }
        if !c.contains(limit) { c.append(limit) }
        return c
    }

    /// Show the candidate window; off, ↓ steps through the candidates in the marked text itself.
    var candidatePanel = true
    var candidateCount = 9
    var layout = CandidateLayout.vertical
    var fontSize = 17.0
    var shiftPunctuation = true
    /// With full-width punctuation on: half-width after English text and in terminals.
    var halfWidthAfterEnglish = true
    /// Backspace takes back the last character's keys (a syllable, a kana) instead of one key press.
    var backspaceUnit = true
    var capsLock = CapsLockMode.english
    /// Characters left of the cursor given to the model; 0 turns the left context off.
    var contextChars = maxContextChars
    /// The interface language of the input menu, the candidate window and the settings app.
    var language = AppLanguage.system

    private static var store: UserDefaults {
        // inside the input method the domain is its own (standard) domain
        Bundle.main.bundleIdentifier == domain ? .standard : (UserDefaults(suiteName: domain) ?? .standard)
    }

    static func load() -> TsuzuriSettings {
        CFPreferencesAppSynchronize(domain as CFString)
        let d = store
        var s = TsuzuriSettings()
        if let b = d.object(forKey: "candidatePanel") as? Bool { s.candidatePanel = b }
        if let n = d.object(forKey: "candidateCount") as? Int, candidateCounts.contains(n) { s.candidateCount = n }
        if let v = d.string(forKey: "layout"), let l = CandidateLayout(rawValue: v) { s.layout = l }
        if let f = d.object(forKey: "fontSize") as? Double, fontSizes.contains(f) { s.fontSize = f }
        if let b = d.object(forKey: "shiftPunctuation") as? Bool { s.shiftPunctuation = b }
        if let b = d.object(forKey: "halfWidthAfterEnglish") as? Bool { s.halfWidthAfterEnglish = b }
        if let b = d.object(forKey: "backspaceUnit") as? Bool { s.backspaceUnit = b }
        if let v = d.string(forKey: "capsLock"), let c = CapsLockMode(rawValue: v) { s.capsLock = c }
        if let n = d.object(forKey: "contextChars") as? Int, (0...256).contains(n) { s.contextChars = n }
        if let v = d.string(forKey: "language"), let l = AppLanguage(rawValue: v) { s.language = l }
        return s
    }

    /// Saves and tells the input method.
    func save() {
        let d = Self.store
        d.set(candidatePanel, forKey: "candidatePanel")
        d.set(candidateCount, forKey: "candidateCount")
        d.set(layout.rawValue, forKey: "layout")
        d.set(fontSize, forKey: "fontSize")
        d.set(shiftPunctuation, forKey: "shiftPunctuation")
        d.set(halfWidthAfterEnglish, forKey: "halfWidthAfterEnglish")
        d.set(backspaceUnit, forKey: "backspaceUnit")
        d.set(capsLock.rawValue, forKey: "capsLock")
        d.set(contextChars, forKey: "contextChars")
        d.set(language.rawValue, forKey: "language")
        CFPreferencesAppSynchronize(Self.domain as CFString)
        DistributedNotificationCenter.default().postNotificationName(Self.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }
}
