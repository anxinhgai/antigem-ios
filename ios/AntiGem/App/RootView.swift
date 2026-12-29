// Swift 5 · iOS 15.0+ · Tab shell
// NavigationView + TabView because NavigationStack / TabView(.page) redesigns
// are iOS 16+ and this build must run on 15.0 through 15.8 (TrollStore ceiling
// on A12-and-below without MacDirtyCow, and the cleanest CoreTrust window).

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var tab: Tab = .chat

    enum Tab: String, CaseIterable, Identifiable {
        case chat, terminal, editor, browser, settings
        var id: String { rawValue }

        var title: String {
            switch self {
            case .chat: return "Chat"
            case .terminal: return "Term"
            case .editor: return "Code"
            case .browser: return "Web"
            case .settings: return "Setup"
            }
        }

        // SF Symbols that exist on iOS 15 (no "brain", no "curlybraces.square.fill").
        var symbol: String {
            switch self {
            case .chat: return "bubble.left.and.bubble.right"
            case .terminal: return "terminal"
            case .editor: return "chevron.left.forwardslash.chevron.right"
            case .browser: return "safari"
            case .settings: return "gearshape"
            }
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationView { ChatView() }
                .navigationViewStyle(.stack)
                .tabItem { Label(Tab.chat.title, systemImage: Tab.chat.symbol) }
                .tag(Tab.chat)

            NavigationView { TerminalView() }
                .navigationViewStyle(.stack)
                .tabItem { Label(Tab.terminal.title, systemImage: Tab.terminal.symbol) }
                .tag(Tab.terminal)

            NavigationView { EditorView() }
                .navigationViewStyle(.stack)
                .tabItem { Label(Tab.editor.title, systemImage: Tab.editor.symbol) }
                .tag(Tab.editor)

            NavigationView { BrowserView() }
                .navigationViewStyle(.stack)
                .tabItem { Label(Tab.browser.title, systemImage: Tab.browser.symbol) }
                .tag(Tab.browser)

            NavigationView { SettingsView() }
                .navigationViewStyle(.stack)
                .tabItem { Label(Tab.settings.title, systemImage: Tab.settings.symbol) }
                .tag(Tab.settings)
        }
        .accentColor(Theme.accent)
    }
}
