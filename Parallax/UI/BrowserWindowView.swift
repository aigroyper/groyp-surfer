import SwiftUI
import AppKit

struct BrowserWindowView: View {
    @ObservedObject var store: TabStore

    var body: some View {
        VStack(spacing: 0) {
            TabBarView(store: store)
            if let tab = store.selectedTab {
                ToolbarView(store: store, tab: tab, downloads: store.downloads)
                    .zIndex(2)
                Rectangle().fill(Theme.stroke).frame(height: 1)
                HStack(spacing: 0) {
                    ContentArea(store: store, tab: tab)
                        .overlay {
                            ZStack {
                                if store.agentAttention {
                                    AgentWindowGlow()
                                }
                            }
                            .animation(.easeInOut(duration: 0.3), value: store.agentAttention)
                            .allowsHitTesting(false)
                        }
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0,
                                bottomLeadingRadius: 0,
                                bottomTrailingRadius: store.settings.grokPanelOpen ? 16 : 0,
                                topTrailingRadius: store.settings.grokPanelOpen ? 16 : 0,
                                style: .continuous
                            )
                        )
                    GrokPanel(store: store, tab: tab)
                }
                .animation(.easeOut(duration: 0.18), value: store.settings.grokPanelOpen)
            }
        }
        .background(Theme.window)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowConfigurator(store: store))
        .overlay(alignment: .bottom) {
            NoticeView(store: store)
                .padding(.bottom, 18)
        }
    }
}

/// Soft white rim around the page. It stays inside the content area, so the address field and the assistant column stay clear.
private struct AgentWindowGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 28)
                .blur(radius: 18)
                .opacity(0.55)
            Rectangle()
                .strokeBorder(Color.white, lineWidth: 12)
                .blur(radius: 7)
                .opacity(0.8)
            Rectangle()
                .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
        }
        .opacity(reduceMotion ? 0.85 : (bright ? 1 : 0.6))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) {
                bright = true
            }
        }
    }
}

/// The page itself plus whatever overlays the tab currently needs.
private struct ContentArea: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab

    var body: some View {
        ZStack(alignment: .topTrailing) {
            WebContainer(webView: tab.webView, attached: !tab.coveringWithStartPage)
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

            VStack(alignment: .trailing, spacing: 10) {
                if store.isFindBarVisible && !tab.isStartPage {
                    FindBarView(store: store, tab: tab)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(12)

            if store.isSettingsVisible {
                SettingsPage(store: store)
                    .transition(.opacity)
            }

            if store.addressFocused && !store.historySuggestions().isEmpty && !store.isSettingsVisible {
                HistorySuggestions(store: store)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            if store.isTabSearchVisible {
                TabSearchOverlay(store: store)
            }

            if store.isHistoryVisible, let history = store.history {
                HistoryOverlay(store: store, history: history)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.isSettingsVisible)
        .animation(.easeOut(duration: 0.15), value: tab.isStartPage)
        .animation(.easeOut(duration: 0.15), value: store.isFindBarVisible)
    }
}

/// Tunes the hosting NSWindow: themed chrome behind a transparent title bar,
/// no system tabbing (Parallax has its own tabs).
private struct WindowConfigurator: NSViewRepresentable {
    let store: TabStore

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(view, store: store)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(nsView, store: store)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var attached = false
        private var observers: [NSObjectProtocol] = []

        func attach(_ view: NSView, store: TabStore) {
            DispatchQueue.main.async {
                guard let window = view.window else { return }
                store.window = window
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.styleMask.insert(.fullSizeContentView)
                window.backgroundColor = Theme.windowNS
                window.tabbingMode = .disallowed
                window.isMovableByWindowBackground = false
                WindowDragSwizzle.install(on: window)
                let name = "ParallaxWindow-\(store.profile.rawValue)"
                if window.frameAutosaveName != name { window.setFrameAutosaveName(name) }
                self.applyTitle(window, store: store)
                guard !self.attached else { return }
                self.attached = true
                let key = NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
                ) { _ in
                    MainActor.assumeIsolated { store.app?.windowDidBecomeKey(store) }
                }
                let close = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main
                ) { _ in
                    MainActor.assumeIsolated { store.app?.windowWillClose(store) }
                }
                let resign = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { _ in
                    MainActor.assumeIsolated { store.rememberInteractions() }
                }
                self.observers = [key, close, resign]
                store.app?.windowDidBecomeKey(store)
            }
        }

        private func applyTitle(_ window: NSWindow, store: TabStore) {
            switch store.profile {
            case .personal: window.title = "Parallax"
            case .work: window.title = "Parallax — Work"
            case .private: window.title = "Parallax — Private"
            }
        }
    }
}
