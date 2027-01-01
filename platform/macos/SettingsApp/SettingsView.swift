// The settings pages (SwiftUI), as grouped forms: every row a title with a grey caption and its control on the
// right, small print under a card. 一般 (language, left context), 輸入 (keys), 候選窗 (with a live preview),
// 關於. Every change is saved at once and the input method picks it up (TsuzuriSettings.save).

import AppKit
import SwiftUI

final class SettingsModel: ObservableObject {
    /// False for renders and memory tests, which must not write the user's settings.
    let autosave: Bool
    let info: ModelInfo?
    @Published var s: TsuzuriSettings {
        didSet {
            if s.language != oldValue.language { Strings.use(s.language) }
            if autosave && s != oldValue { s.save() }
        }
    }

    init(info: ModelInfo?, settings: TsuzuriSettings = .load(), autosave: Bool = true) {
        self.info = info
        self.autosave = autosave
        self.s = settings
        Strings.use(settings.language)
    }

    var contextLimit: Int { info?.contextChars ?? TsuzuriSettings.maxContextChars }
}

// MARK: - pages

struct GeneralPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker(selection: $model.s.language) {
                    ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text(L("language.title"))
                    Text(L("language.hint"))
                }
            }

            Section {
                Picker(selection: $model.s.contextChars) {
                    ForEach(TsuzuriSettings.contextChoices(max: model.contextLimit), id: \.self) { n in
                        Text(n == 0 ? L("context.off") : LF("context.chars", n)).tag(n)
                    }
                } label: {
                    Text(L("context.title"))
                    Text(L("context.hint"))
                }
            } footer: {
                Footnote(LF("context.footer", model.contextLimit))
            }
        }
    }
}

struct TypingPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.s.backspaceUnit) {
                    Text(L("typing.backspace"))
                    Text(L("typing.backspace_hint"))
                }
                Toggle(isOn: $model.s.shiftPunctuation) {
                    Text(L("typing.punct"))
                    Text(L("typing.punct_hint"))
                }
                Toggle(isOn: $model.s.halfWidthAfterEnglish) {
                    Text(L("typing.half"))
                    Text(L("typing.half_hint"))
                }
                .disabled(!model.s.shiftPunctuation)
                Picker(selection: $model.s.capsLock) {
                    Text(L("typing.caps_english")).tag(CapsLockMode.english)
                    Text(L("typing.caps_convert")).tag(CapsLockMode.convert)
                } label: {
                    Text(L("typing.caps"))
                    Text(L("typing.caps_hint"))
                }
            }

            Section {
                KeyRow(keys: "Enter", title: L("keys.enter"))
                KeyRow(keys: "Esc", title: L("keys.esc"))
                KeyRow(keys: "⌫", title: L(model.s.backspaceUnit ? "keys.backspace_unit" : "keys.backspace_key"))
                KeyRow(keys: "↓", title: L("keys.down"))
                KeyRow(keys: "Tab", title: L("keys.tab"))
                KeyRow(keys: "← →", title: L("keys.arrows"))
            } header: {
                Text(L("keys.header"))
            } footer: {
                Footnote(L("keys.footer"))
            }
        }
    }
}

struct CandidatesPage: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.s.candidatePanel) {
                    Text(L("candidates.panel"))
                    Text(L(model.s.candidatePanel ? "candidates.panel_on" : "candidates.panel_off"))
                }
                Group {
                    Picker(selection: $model.s.candidateCount) {
                        ForEach(TsuzuriSettings.candidateCounts, id: \.self) { Text("\($0)").tag($0) }
                    } label: {
                        Text(L("candidates.count"))
                        Text(L("candidates.count_hint"))
                    }
                    Picker(L("candidates.layout"), selection: $model.s.layout) {
                        Text(L("candidates.vertical")).tag(CandidateLayout.vertical)
                        Text(L("candidates.horizontal")).tag(CandidateLayout.horizontal)
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 12) {
                        Text(L("candidates.font"))
                        Spacer()
                        Slider(value: $model.s.fontSize, in: TsuzuriSettings.fontSizes, step: 1)
                            .labelsHidden()
                            .frame(maxWidth: 220)
                        Text("\(Int(model.s.fontSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!model.s.candidatePanel)
            } footer: {
                Footnote(L("candidates.footer"))
            }

            Section {
                CandidateDemo(style: style, perPage: model.s.candidateCount, appearance: scheme == .dark ? Render.dark : Render.light,
                              inline: !model.s.candidatePanel)
                    .padding(.vertical, 4)
            }
        }
    }

    private var style: CandidateStyle {
        CandidateStyle(layout: model.s.layout, fontSize: CGFloat(model.s.fontSize))
    }
}

struct AboutPage: View {
    let info: ModelInfo?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    AppMark()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tsuzuri 綴").font(.title.bold())
                        Text(L("app.tagline")).foregroundStyle(.secondary)
                        Text(LF("about.version", ModelInfo.version))
                            .monospacedDigit()
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 6)
            }

            Section {
                if let m = info {
                    LabeledContent(L("model.name"), value: m.name)
                    LabeledContent(L("model.size"), value: mib(m.fileBytes))
                    LabeledContent(L("model.shape"), value: LF("model.shape_value", m.layers, m.dModel, m.vocab.formatted()))
                    LabeledContent("Engram", value: LF("model.engram_value", m.engramRows.formatted()))
                    LabeledContent(L("model.context"), value: LF("context.chars", m.contextChars))
                    LabeledContent(L("model.max_out"), value: LF("context.chars", m.maxOut))
                    LabeledContent(L("model.buffers"), value: mib(m.engineBytes))
                    if let p = m.parity {
                        LabeledContent {
                            Text(LF("model.parity_value", p.int8, p.rows, p.fp32, p.rows)).multilineTextAlignment(.trailing)
                        } label: {
                            Text(L("model.parity"))
                            Text(L("model.parity_hint"))
                        }
                    }
                } else {
                    Text(L("model.missing")).foregroundStyle(.secondary)
                }
            } header: {
                Text(L("model.header"))
            } footer: {
                Footnote(L("about.footer"))
            }
            .monospacedDigit()
        }
    }

    private func mib(_ n: Int64) -> String {
        String(format: "%.1f MiB", Double(n) / 1048576)
    }
}

// MARK: - parts

/// Small print under a section.
struct Footnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // in line with the section's own text
            .padding(.horizontal, 10)
    }
}

/// A key and what it does while typing, the key drawn as a keycap.
struct KeyRow: View {
    let keys: String
    let title: String

    var body: some View {
        LabeledContent {
            Text(keys)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        } label: {
            Text(title)
        }
    }
}

/// The app's mark: 綴 on an accent-coloured rounded square.
struct AppMark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: [Color(nsColor: .controlAccentColor).opacity(0.85), Color(nsColor: .controlAccentColor)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: 72, height: 72)
            .overlay(Text("綴").font(.system(size: 42, weight: .medium)).foregroundStyle(.white))
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

/// Sample candidates for the preview: whole outputs of ㄐㄧㄣ ㄊㄧㄢ ㄊㄧㄢ ㄑㄧˋ ㄏㄣˇ ㄏㄠˇ, then the keys as typed.
let demoCandidates = ["今天天氣很好", "今天天氣狠好", "今天添器很好", "金天天氣很好", "今天天起很好",
                      "今天田氣很好", "今添天氣很好", "今天天汽很好"]
let demoRaw = "rup wu0 wu0 fu4cp3cl3"

/// A piece of text being typed with the candidate window under it (or, without the window, the text alone with
/// its chosen part underlined thick), in a fixed appearance.
struct CandidateDemo: View {
    let style: CandidateStyle
    let perPage: Int
    let appearance: NSAppearance
    var inline = false

    var body: some View {
        let items = demoCandidates.map { CandidateItem(text: $0) } + [CandidateItem.raw(demoRaw)]
        let pages = CandidatePages(all: items, perPage: perPage, selected: 0)
        let font = Font(CandidateStyle.font(size: style.fontSize, weight: .regular))
        VStack(alignment: .leading, spacing: 6) {
            if inline {
                Text(demoCandidates[1])
                    .font(font)
                    .underline()
                    .foregroundStyle(Color(nsColor: .labelColor))
                Text(L("candidates.inline_demo"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(demoCandidates[0])
                    .font(font)
                    .underline()
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .padding(.leading, style.textInset)
                CandidatePreview(pages: pages, style: style)
                    .fixedSize()
                    .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        .background(Color(nsColor: Render.backdrop(appearance)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .environment(\.colorScheme, appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
        .clipped()
    }
}

/// The candidate window as the input method draws it (CandidateView), made into a bitmap and shown as an
/// image: hosting the NSView itself in the form cost this process about 250 MiB for a moment.
struct CandidatePreview: View {
    let pages: CandidatePages
    let style: CandidateStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let image = Self.image(pages: pages, style: style, appearance: scheme == .dark ? Render.dark : Render.light) {
            Image(nsImage: image)
        }
    }

    static func image(pages: CandidatePages, style: CandidateStyle, appearance: NSAppearance) -> NSImage? {
        let v = CandidateView()
        v.drawsBackground = true
        v.style = style
        v.items = pages.visible
        v.highlighted = pages.highlightedOnPage
        v.pageText = pages.pageText
        v.appearance = appearance
        v.frame = NSRect(origin: .zero, size: v.preferredSize)
        var rep: NSBitmapImageRep?
        appearance.performAsCurrentDrawingAppearance { rep = Render.bitmap(of: v) }
        guard let rep else { return nil }
        let image = NSImage(size: v.frame.size)
        image.addRepresentation(rep)
        return image
    }
}
