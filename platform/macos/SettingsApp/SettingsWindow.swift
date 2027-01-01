// The settings window: a sidebar of pages with icons and one grouped form per page, in the layout of System
// Settings (and of EasyDisplay, ExpTechTW's display app). The sidebar is drawn here rather than by
// NavigationSplitView, whose glass sidebar offscreen renders (--render-ui) cannot capture; it looks the same.

import AppKit
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, typing, candidates, about

    /// The sidebar's groups: how Tsuzuri behaves, then Tsuzuri itself.
    static let groups: [[SettingsPage]] = [[.general, .typing, .candidates], [.about]]

    var id: String { rawValue }
    var title: String { L("settings.page.\(rawValue)") }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .typing: "keyboard"
        case .candidates: "list.number"
        case .about: "info.circle"
        }
    }
}

/// Which page the window shows.
final class SettingsNavigation: ObservableObject {
    @Published var page = SettingsPage.general {
        didSet { changed(page) }
    }
    var changed: (SettingsPage) -> Void = { _ in }
}

final class SettingsWindow {
    let window: NSWindow
    let navigation = SettingsNavigation()
    static let pages = SettingsPage.allCases

    /// `offscreen` (memory tests): a borderless window outside every screen, which may be ordered in without
    /// anyone seeing it. Renders use the normal window and never order it in.
    init(model: SettingsModel, offscreen: Bool = false) {
        let host = NSHostingController(rootView: SettingsRoot(model: model, navigation: navigation))
        host.sizingOptions = []
        window = NSWindow(contentViewController: host)
        window.styleMask = offscreen ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // the page title is drawn at the top of the page, as in System Settings
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 720, height: 620))
        window.contentMinSize = NSSize(width: 640, height: 460)
        if offscreen {
            window.setFrameOrigin(Render.offscreenOrigin(for: window.frame.size))
        }
        window.title = navigation.page.title
        // the hidden title still names the window in the Window menu and Mission Control
        navigation.changed = { [weak window] in window?.title = $0.title }
    }

    /// Shows a page by its id ("general", "typing", "candidates", "about"); unknown ids show the first page.
    func select(_ id: String) {
        navigation.page = SettingsPage(rawValue: id) ?? .general
    }
}

private struct SettingsRoot: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(page: $navigation.page)
                .frame(width: 196)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.page.title)
                    .font(.title2.weight(.semibold))
                    .padding(.horizontal, 30)
                    .padding(.top, 14)
                    .frame(height: 52, alignment: .bottomLeading)
                Group {
                    switch navigation.page {
                    case .general: GeneralPage(model: model)
                    case .typing: TypingPage(model: model)
                    case .candidates: CandidatesPage(model: model)
                    case .about: AboutPage(info: model.info)
                    }
                }
                .formStyle(.grouped)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.locale, model.s.language.locale)
        // every string is read again when the language changes
        .id(model.s.language)
    }
}

/// The page list: grouped rows with an icon, the chosen one on an accent plate, as a System Settings sidebar.
private struct Sidebar: View {
    @Binding var page: SettingsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(SettingsPage.groups, id: \.self) { group in
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(group) { p in
                        SidebarRow(page: p, selected: p == page) { page = p }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        // below the window buttons
        .padding(.top, 52)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor).overlay(Color.primary.opacity(0.035)))
    }
}

private struct SidebarRow: View {
    let page: SettingsPage
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: page.symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(Color.accentColor))
                    .frame(width: 20)
                Text(page.title)
                    .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
