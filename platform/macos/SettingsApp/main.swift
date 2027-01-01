// 「Tsuzuri 設定」: the settings app inside the input method (Tsuzuri.app/Contents/Helpers). It is a separate
// process so that SwiftUI never loads into the input method, whose memory is capped.
// The input method opens it from its input menu with `--tab general|about` (any SettingsPage id); it saves to
// the input method's defaults domain and posts a distributed notification (TsuzuriSettings.save).
//
// Test modes, which touch neither the user's settings nor the input method:
//   --render-ui <dir> [--model-info <json>]   PNGs of every page, light and dark, in 繁體中文 (settings-<page>-<look>.png)
//                                             and in 日本語 and English (…-ja.png, …-en.png)
//   --memtest                                 phys_footprint with the window open, as JSON

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: SettingsWindow?
    private let firstTab: String

    init(tab: String) {
        firstTab = tab
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let model = SettingsModel(info: ModelInfo.load())
        NSApp.mainMenu = Self.mainMenu()
        let s = SettingsWindow(model: model)
        s.select(firstTab)
        s.window.center()
        s.window.makeKeyAndOrderFront(nil)
        settings = s
        NSApp.activate(ignoringOtherApps: true)
        DistributedNotificationCenter.default().addObserver(forName: TsuzuriSettings.showTab, object: nil, queue: .main) { [weak self] n in
            guard let self, let s = self.settings else { return }
            if let tab = n.object as? String { s.select(tab) }
            s.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("app.menu_hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("app.menu_quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("app.menu_window"))
        windowMenu.addItem(withTitle: L("app.menu_close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("app.menu_minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        return main
    }
}

// MARK: - test modes

func render(to dir: URL, info: ModelInfo?) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for (language, suffix) in [(AppLanguage.traditionalChinese, ""), (.japanese, "-ja"), (.english, "-en")] {
        try render(to: dir, info: info, language: language, suffix: suffix)
    }
}

func render(to dir: URL, info: ModelInfo?, language: AppLanguage, suffix: String) throws {
    var demo = TsuzuriSettings()
    demo.candidateCount = 9
    demo.language = language
    let model = SettingsModel(info: info, settings: demo, autosave: false)
    for (name, appearance) in [("light", Render.light), ("dark", Render.dark)] {
        // the whole window, title bar included, for each page
        let s = SettingsWindow(model: model)
        s.window.appearance = appearance
        // drawn without ordering the window in: nothing appears on screen
        for p in SettingsWindow.pages {
            s.select(p.id)
            s.window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            guard let frameView = s.window.contentView?.superview else { continue }
            let url = dir.appendingPathComponent("settings-\(p.id)-\(name)\(suffix).png")
            try Render.png(frameView, appearance: appearance, to: url, margin: 30, shadowRadius: 18, backdrop: Render.backdrop(appearance),
                           fill: .windowBackgroundColor, cornerRadius: 12)
            print("wrote \(url.path)")
        }
    }
}

func memtest() {
    let before = Footprint.now()
    // borderless and outside every screen, so nothing appears on the user's display; never activated
    let s = SettingsWindow(model: SettingsModel(info: ModelInfo.load(), autosave: false), offscreen: true)
    s.window.orderFrontRegardless()
    var pages: [String] = []
    for p in SettingsWindow.pages {
        s.select(p.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        pages.append("\"\(p.id)\": \(Footprint.mib(Footprint.now().current))")
    }
    let after = Footprint.now()
    print("""
    {"process": "settings app", "footprint_launch_mib": \(Footprint.mib(before.current)), \
    "footprint_window_mib": \(Footprint.mib(after.current)), "peak_mib": \(Footprint.mib(after.peak)), \
    "after_page_mib": {\(pages.joined(separator: ", "))}}
    """)
}

let args = CommandLine.arguments
func value(after name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let app = NSApplication.shared
if let dir = value(after: "--render-ui") {
    app.setActivationPolicy(.prohibited)
    let info = value(after: "--model-info").map { ModelInfo.load(URL(fileURLWithPath: $0)) } ?? ModelInfo.load()
    do {
        try render(to: URL(fileURLWithPath: dir), info: info)
        exit(0)
    } catch {
        print("render failed: \(error.localizedDescription)")
        exit(1)
    }
}
if args.contains("--memtest") {
    app.setActivationPolicy(.prohibited)
    memtest()
    exit(0)
}
let delegate = AppDelegate(tab: value(after: "--tab") ?? "general")
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
