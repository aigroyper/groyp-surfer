import SwiftUI
import AppKit

struct BrowserWindowView: View {
    @ObservedObject var store: TabStore

    var body: some View {
        VStack(spacing: 0) {
            TabBarView(store: store)
            if let tab = store.selectedTab {
                ToolbarView(store: store, tab: tab, downloads: store.downloads)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                HStack(spacing: 0) {
                    ContentArea(store: store, tab: tab)
                    GrokPanel(store: store)
                }
            }
        }
        .background(Theme.window)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowConfigurator())
        .overlay(alignment: .bottom) {
            NoticeView(store: store)
                .padding(.bottom, 18)
        }
    }
}

/// The page itself plus whatever overlays the tab currently needs.
private struct ContentArea: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab

    var body: some View {
        ZStack(alignment: .topTrailing) {
            WebContainer(webView: tab.webView)
                .id("web") // one container; web views are swapped inside it

            Group {
                if tab.isStartPage {
                    StartPageView(store: store, settings: store.settings)
                        .transition(.opacity)
                } else if let error = tab.loadError {
                    ErrorPageView(error: error, tab: tab, store: store)
                        .transition(.opacity)
                }
            }

            if !tab.isStartPage && !store.isSettingsVisible {
                AutofillLayer(store: store, tab: tab)
            }

            VStack(alignment: .trailing, spacing: 10) {
                if store.isFindBarVisible && !tab.isStartPage {
                    FindBarView(store: store, tab: tab)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let prompt = tab.savePrompt {
                    SavePromptView(store: store, tab: tab, prompt: prompt)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(12)

            if store.isSettingsVisible {
                SettingsPage(store: store)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.isSettingsVisible)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: tab.savePrompt?.id)
        .animation(.easeOut(duration: 0.15), value: tab.isStartPage)
        .animation(.easeOut(duration: 0.15), value: store.isFindBarVisible)
    }
}

/// Tunes the hosting NSWindow: themed chrome behind a transparent title bar,
/// no system tabbing (Parallax has its own tabs).
private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.backgroundColor = Theme.windowNS
            w.tabbingMode = .disallowed
            w.isMovableByWindowBackground = false
            w.setFrameAutosaveName("ParallaxMainWindow")
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
