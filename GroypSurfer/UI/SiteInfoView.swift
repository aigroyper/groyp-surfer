import SwiftUI
import WebKit

/// Button at the left of the address bar. Opens the site info panel: connection,
/// per-site permissions, cookies and site data, and a link to Sites in Settings.
struct SiteInfoButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let url: URL
    @State private var showing = false
    @State private var hovering = false

    private var connection: SiteConnection {
        SiteConnection.of(url: url, hasOnlySecureContent: tab.hasOnlySecureContent, isLoading: tab.isLoading,
                          securityError: tab.loadError?.isSecurityError == true)
    }

    var body: some View {
        Button { showing.toggle() } label: {
            icon
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(theme.controlShape.fill(hovering || showing ? theme.surfaceRaised : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -3)
        .onHover { hovering = $0 }
        .help("View site information")
        .accessibilityLabel("View site information. \(connection.title)")
        .windowPopup(isPresented: $showing, alignment: .leading) {
            if let host = SiteHost.key(for: url) {
                SiteInfoPanel(store: store, tab: tab, sites: store.siteSettings, host: host,
                              connection: connection) { showing = false }
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch connection {
        case .blocked:
            Icon(.shieldOff, size: 15).foregroundStyle(theme.danger)
        case .insecure:
            Icon(.triangleAlert, size: 15).foregroundStyle(theme.warning)
        case .mixed:
            Icon(.lockOpen, size: 15).foregroundStyle(theme.warning)
        case .secure, .local:
            if GrokLink.isGrok(url) {
                Icon(.sparkles, size: 15).foregroundStyle(theme.glowDiagonal)
            } else {
                Icon(.slidersHorizontal, size: 15).foregroundStyle(hovering || showing ? theme.text : theme.textSecondary)
            }
        }
    }
}

struct SiteInfoPanel: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var sites: SiteSettingsStore
    let host: String
    let connection: SiteConnection
    let close: () -> Void

    @State private var showsConnection = false
    @State private var certificate: CertificateSummary?
    @State private var cookieCount: Int?
    @State private var confirmingClear = false
    @State private var cleared = false
    @State private var needsReload = false

    private var policy: SitePolicy { sites.policy(for: host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(theme.stroke)
            connectionSection
            Divider().overlay(theme.stroke)
            adsSection
            Divider().overlay(theme.stroke)
            permissionsSection
            Divider().overlay(theme.stroke)
            dataSection
        }
        .frame(width: 340)
        .background(theme.surface)
        .onAppear {
            certificate = CertificateSummary.of(tab.webView)
            countCookies()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(host)
                .font(theme.dataMono(TypeScale.callout, .semibold))
                .foregroundStyle(theme.text)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            ChromeButton(symbol: .x, help: "Close", size: 22, action: close)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    // MARK: Connection

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.15)) { showsConnection.toggle() } } label: {
                HStack(spacing: 10) {
                    Icon(connection.symbol)
                        .foregroundStyle(connection.isWarning ? (connection == .blocked ? theme.danger : theme.warning) : theme.textSecondary)
                        .frame(width: 18)
                    Text(connection.title)
                        .font(theme.ui(TypeScale.body, .medium))
                        .foregroundStyle(theme.text)
                    Spacer()
                    Icon(.chevronRight, size: 12)
                        .foregroundStyle(theme.textTertiary)
                        .rotationEffect(.degrees(showsConnection ? 90 : 0))
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(SiteInfoRowStyle())
            if showsConnection {
                VStack(alignment: .leading, spacing: 6) {
                    Text(connection.detail)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let certificate, connection == .secure || connection == .mixed {
                        detailLine("Issued to", certificate.issuedTo)
                        if let issuer = certificate.issuedBy { detailLine("Issued by", issuer) }
                    }
                }
                .padding(.leading, 42).padding(.trailing, 14).padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).spaceLabel(9.5, tracking: 1.2).foregroundStyle(theme.textTertiary)
                .frame(width: 66, alignment: .leading)
            Text(value).font(theme.dataMono(TypeScale.caption)).foregroundStyle(theme.text)
                .lineLimit(2).textSelection(.enabled)
        }
    }

    // MARK: Shields

    /// The site's Shields: the ad and tracker blocker (on = blocking) and what it stopped on this
    /// page, fingerprinting, scripts, and forget me. Each follows Settings ▸ Shields until changed here.
    private var adsSection: some View {
        let blocking = store.blocksAds(on: tab)
        return VStack(alignment: .leading, spacing: 0) {
            sectionLabel("Shields")
            if store.settings.blockTrackers {
                rowLayout(symbol: blocking ? .shieldCheck : .shieldOff,
                          title: blocking ? "Trackers and ads blocked" : "Trackers and ads allowed",
                          detail: adsDetail(blocking)) {
                    SquareSwitch(isOn: Binding(
                        get: { store.blocksAds(on: tab) },
                        set: { store.setAdsAllowed(!$0, for: tab) }
                    ), label: "Block ads and trackers on \(host)")
                }
            } else {
                rowLayout(symbol: .shieldOff, title: "Ad blocking is off",
                          detail: "Turn on Block ads and trackers in Settings ▸ Shields.") {
                    Button("Settings") { close(); store.showSettings(.shields) }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            rowLayout(symbol: .eyeOff, title: "Fingerprinting") {
                Menu(fingerprintingLabel(policy.fingerprinting)) {
                    ForEach([nil] + FingerprintingLevel.allCases.map(Optional.some), id: \.self) { level in
                        Button(fingerprintingLabel(level)) {
                            guard sites.policy(for: host).fingerprinting != level else { return }
                            store.setFingerprinting(level, host: host, reload: false)
                            needsReload = true
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(theme.ui(TypeScale.footnote))
                .accessibilityLabel("Fingerprinting: \(fingerprintingLabel(policy.fingerprinting))")
            }
            rowLayout(symbol: .code, title: "Block scripts",
                      detail: store.allowsJavaScript(onSite: host) ? nil : "This site’s scripts don’t run.") {
                SquareSwitch(isOn: Binding(
                    get: { !store.allowsJavaScript(onSite: host) },
                    set: { store.setJavaScript(!$0, host: host, reload: false); needsReload = true }
                ), label: "Block scripts on \(host)")
            }
            if store.profile.persistsSession {
                rowLayout(symbol: .eraser, title: "Forget me when I close this site",
                          detail: store.forgets(site: host) ? "Cookies and site data go when its last tab closes." : nil) {
                    SquareSwitch(isOn: Binding(
                        get: { store.forgets(site: host) },
                        set: { on in sites.setForget(on == store.settings.forgetSitesOnClose ? nil : on, host: host) }
                    ), label: "Forget \(host) when closed")
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func fingerprintingLabel(_ level: FingerprintingLevel?) -> String {
        guard let level else { return "Default (\(store.settings.fingerprintingLevel.label))" }
        return level.label
    }

    private func adsDetail(_ blocking: Bool) -> String {
        guard blocking else { return "Ads and trackers load on \(host). The page reloads when you switch." }
        let count = tab.blockedCount
        let hosts = tab.blockedHosts.count
        if count == 0 { return "Nothing blocked on this page yet." }
        return "\(count) blocked on this page, from \(hosts) \(hosts == 1 ? "server" : "servers")."
    }

    // MARK: Permissions

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel("Permissions")
            ForEach(SitePermissionRow.allCases) { row in
                rowLayout(symbol: row.symbol, title: row.title) {
                    Menu(row.choice(in: policy).label) {
                        ForEach([SiteChoice.ask, .allow, .deny], id: \.self) { choice in
                            Button(choice.label) { set(choice, for: row) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(theme.ui(TypeScale.footnote))
                    .accessibilityLabel("\(row.title): \(row.choice(in: policy).label)")
                }
            }
            rowLayout(symbol: policy.audioMuted ? .volumeX : .volume, title: "Sound") {
                SquareSwitch(isOn: Binding(
                    get: { !sites.policy(for: host).audioMuted },
                    set: { on in if on == sites.policy(for: host).audioMuted { store.toggleMute(tab) } }
                ), label: "Sound on \(host)")
            }
            rowLayout(symbol: .tvPlay, title: "Autoplay with sound") {
                Menu(autoplayLabel(policy.autoplay)) {
                    ForEach([SiteChoice.ask, .allow, .deny], id: \.self) { choice in
                        Button(autoplayLabel(choice)) {
                            guard sites.policy(for: host).autoplay != choice else { return }
                            sites.setAutoplay(choice, host: host)
                            needsReload = true
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(theme.ui(TypeScale.footnote))
                .accessibilityLabel("Autoplay with sound: \(autoplayLabel(policy.autoplay))")
            }
            if tab.url?.scheme?.lowercased() == "http" || policy.allowHTTP {
                rowLayout(symbol: .network, title: "Allow HTTP",
                          detail: "Don’t upgrade this site to HTTPS.") {
                    SquareSwitch(isOn: Binding(
                        get: { sites.policy(for: host).allowHTTP },
                        set: { sites.setAllowHTTP($0, host: host); needsReload = true }
                    ), label: "Allow HTTP on \(host)")
                }
            }
            if abs(policy.zoom - 1) > 0.01 {
                rowLayout(symbol: .zoomIn, title: "Zoom \(Int((policy.zoom * 100).rounded()))%") {
                    Button("Reset") { tab.setZoom(1) }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            rowLayout(symbol: .pictureInPicture, title: "Picture in picture", detail: "Float the video playing on this page.") {
                Button("Float") { close(); store.togglePictureInPicture() }
                    .buttonStyle(SettingsButtonStyle())
            }
            if needsReload || hasCustomPermissions {
                HStack(spacing: 8) {
                    if needsReload {
                        Button("Reload to Apply") { tab.reload(); needsReload = false }
                            .buttonStyle(SettingsButtonStyle(kind: .primary))
                    }
                    Spacer()
                    if hasCustomPermissions {
                        Button("Reset Permissions") { resetPermissions() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
                .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 4)
            }
        }
        .padding(.bottom, 8)
    }

    private func autoplayLabel(_ choice: SiteChoice) -> String {
        switch choice {
        case .allow: "Allow"
        case .deny: "Block"
        case .ask: store.settings.blockAutoplaySound ? "Default (Block)" : "Default (Allow)"
        }
    }

    private var hasCustomPermissions: Bool {
        SitePermissionRow.allCases.contains { $0.choice(in: policy) != .ask }
    }

    private func set(_ choice: SiteChoice, for row: SitePermissionRow) {
        guard row.choice(in: policy) != choice else { return }
        if row == .popups {
            store.setPopups(choice, host: host)
        } else {
            store.rememberSite(choice, kind: row.kind, host: host)
        }
        needsReload = true
    }

    private func resetPermissions() {
        for row in SitePermissionRow.allCases { set(.ask, for: row) }
    }

    // MARK: Cookies and site data

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if confirmingClear {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Clear cookies and cache for \(host) in \(store.profile.label)? You may be signed out. Saved passwords stay.")
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Cancel") { confirmingClear = false }
                            .buttonStyle(SettingsButtonStyle())
                        Button("Clear") { clearData() }
                            .buttonStyle(SettingsButtonStyle(kind: .danger))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            } else {
                rowLayout(symbol: .server, title: "Cookies and site data", detail: cookieDetail) {
                    Button("Clear") { confirmingClear = true }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            Button {
                close()
                store.showSettings(.general)
            } label: {
                HStack(spacing: 10) {
                    Icon(.settings).foregroundStyle(theme.textSecondary).frame(width: 18)
                    Text("Site settings").font(theme.ui(TypeScale.body, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    Icon(.externalLink, size: 14.5)
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(SiteInfoRowStyle())
        }
        .padding(.vertical, 4)
    }

    private var cookieDetail: String {
        if cleared { return "Cleared. Reload to start fresh." }
        guard let cookieCount else { return "Counting…" }
        switch cookieCount {
        case 0: return "No cookies in \(store.profile.label)"
        case 1: return "1 cookie in \(store.profile.label)"
        default: return "\(cookieCount) cookies in \(store.profile.label)"
        }
    }

    private func countCookies() {
        SiteDataWiper.cookieCount(host: host, store: store.dataStore) { count in
            cookieCount = count
        }
    }

    private func clearData() {
        confirmingClear = false
        SiteDataWiper.wipe(host: host, store: store.dataStore) { _ in
            cleared = true
            needsReload = true
            countCookies()
        }
    }

    // MARK: Layout

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .spaceLabel(9.5, tracking: 1.6)
            .foregroundStyle(theme.textTertiary)
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
    }

    private func rowLayout<Trailing: View>(symbol: Lucide, title: String, detail: String? = nil,
                                           @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Icon(symbol).foregroundStyle(theme.textSecondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(theme.ui(TypeScale.body, .medium)).foregroundStyle(theme.text)
                if let detail {
                    Text(detail).font(theme.ui(TypeScale.caption)).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }
}

/// Full-width row that tints on hover, like the rest of the chrome.
private struct SiteInfoRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        @Environment(\.theme) private var theme
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(theme.controlShape.fill(configuration.isPressed ? theme.surfaceRaised : (hovering ? theme.surfaceHover : .clear)))
                .onHover { hovering = $0 }
        }
    }
}
