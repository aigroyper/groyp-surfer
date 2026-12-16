import AppKit
import Combine
import WebKit

/// A Tor window's link to `TorLauncher`: pages wait while Tor connects, then load.
///
/// The data store already fails closed (see `TorLauncher`), so a load before Tor is ready could
/// only fail. Holding it instead means the address the person typed or clicked opens by itself
/// once Tor is up, and the window shows the connection's progress meanwhile.
@MainActor
final class TorWindow: ObservableObject {
    private weak var store: TabStore?
    /// Addresses waiting for Tor, by tab.
    @Published private(set) var held: [UUID: URL] = [:]
    private var watch: AnyCancellable?

    init(store: TabStore) {
        self.store = store
        watch = TorLauncher.shared.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                if state == .ready { self?.release() }
            }
    }

    /// Keeps `url` for `tab` until Tor is ready. A newer address in the same tab replaces it.
    func hold(_ url: URL, in tab: BrowserTab) {
        held[tab.id] = url
        TorLauncher.shared.start()
    }

    func heldURL(for tab: BrowserTab) -> URL? { held[tab.id] }

    private func release() {
        guard !held.isEmpty, let store else { return }
        let waiting = held
        held = [:]
        for tab in store.tabs {
            if let url = waiting[tab.id] { tab.load(url, fromNewTab: false) }
        }
    }

    /// Loads that go out over the network wait for Tor. Local pages (about:, data:, blob:, a
    /// file the person opened) don't touch the network and aren't held.
    nonisolated static func needsTor(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "about", "data", "blob", "file", nil: false
        default: true
        }
    }

    /// A feature that would connect without Tor, or send the page to a service outside it,
    /// is off in Tor windows. Says so instead of doing nothing.
    static func noteUnavailable(_ feature: String, in store: TabStore) {
        store.post(Notice(text: "\(feature) isn’t available in Tor windows: it would connect without Tor",
                          symbol: .globe, kind: .info))
    }

    // MARK: Web view hardening

    /// Settings for every web view on a Tor store, popups included. Each one would reach the
    /// network around the proxy, or hand a site something that identifies this Mac.
    static func harden(_ configuration: WKWebViewConfiguration) {
        // WebRTC: ICE gathers this Mac's addresses and STUN goes out over UDP, which a SOCKS
        // proxy can't carry. With peer connections off, RTCPeerConnection isn't defined at all.
        WebCapability.setFlag("_setPeerConnectionEnabled:", false, on: configuration.preferences)
        // DNS prefetching resolves link host names with the Mac's resolver, outside the proxy.
        // It is off by default in WebKit; this keeps it off whatever the default becomes.
        WebCapability.setFlag("_setDNSPrefetchingEnabled:", false, on: configuration.preferences)
        // Ad attribution reports are sent later, by WebKit, not by the page.
        WebCapability.setFlag("_setPrivateClickMeasurementEnabled:", false, on: configuration.preferences)
        // Safe Browsing lookups and AirPlay receivers go out on their own, not through the store.
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        configuration.allowsAirPlayForMediaPlayback = false
    }

    /// For a web view already made: force-click link previews load the link in a separate
    /// web view that WebKit makes itself, outside this store.
    static func harden(_ webView: WKWebView) {
        webView.allowsLinkPreview = false
    }
}

extension TabStore {
    /// True for the windows whose pages go through Tor.
    var isTor: Bool { profile.isTor }

    /// The engine this window searches with: Tor windows have their own (Settings ▸ Privacy ▸ Tor);
    /// every other window, private ones included, follows the profile's.
    var searchEngine: SearchEngine { isTor ? torSettings.searchEngine : settings.searchEngine }

    /// The address that searches the web for `text` from this window. In a Tor window it is the
    /// engine's onion service when there is one.
    func webSearchURL(for text: String) -> URL? {
        WebSearch.url(for: text, engine: searchEngine, overTor: isTor)
    }
}
