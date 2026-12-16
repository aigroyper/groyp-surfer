import SwiftUI

// MARK: - Error page

struct ErrorPageView: View {
    @Environment(\.theme) private var theme
    let error: PageLoadError
    @ObservedObject var tab: BrowserTab
    @ObservedObject var store: TabStore

    var body: some View {
        ZStack {
            theme.window.ignoresSafeArea()
            VStack(spacing: 16) {
                Icon(error.symbol, size: 48)
                    .foregroundStyle(error.isSecurityError ? AnyShapeStyle(theme.danger) : AnyShapeStyle(theme.glowDiagonal))
                    .padding(.bottom, 4)
                Text(error.title)
                    .font(theme.display(24))
                    .foregroundStyle(theme.text)
                    .multilineTextAlignment(.center)
                Text(error.message)
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = error.failingURL {
                    Text(url.absoluteString)
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: 460)
                        .textSelection(.enabled)
                }
                if error.danger != nil {
                    HStack(spacing: 10) {
                        Button("Go Back") { leaveDangerousSite() }
                            .buttonStyle(PillButtonStyle(prominent: true))
                            .keyboardShortcut(.defaultAction)
                        if let url = error.failingURL {
                            Button("Visit Anyway") { visitAnyway(url) }
                                .buttonStyle(PillButtonStyle(prominent: false))
                        }
                    }
                    .padding(.top, 8)
                    Text("Visit Anyway lets this site load in this profile until you quit Groyp Surfer. You can turn the check off in Settings ▸ Advanced security measures.")
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                } else {
                    HStack(spacing: 10) {
                        if tab.canGoBack {
                            Button("Go Back") { tab.goBack() }
                                .buttonStyle(PillButtonStyle(prominent: !error.canRetry))
                        }
                        if error.canRetry {
                            Button("Try Again") { tab.reload() }
                                .buttonStyle(PillButtonStyle(prominent: true))
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(.top, 8)
                    Text(verbatim: "Error \(error.code)")
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary.opacity(0.7))
                        .padding(.top, 4)
                }
            }
            .padding(40)
        }
    }

    /// The blocked page never started loading, so the page the person was on is still in the tab:
    /// Go Back just uncovers it. A tab opened straight onto the blocked address goes back to the
    /// new tab page if it came from one, and closes otherwise.
    private func leaveDangerousSite() {
        if tab.webView.backForwardList.currentItem != nil {
            tab.loadError = nil
        } else if tab.canGoBack {
            tab.goBack()
        } else {
            store.closeTab(tab)
        }
    }

    private func visitAnyway(_ url: URL) {
        if let host = url.host() { DangerousSites.shared.bypass(host, profile: store.profile) }
        tab.load(url)
    }
}

/// Square ghost button: hairline outline that floods with ink on hover (prominent ones start filled).
struct PillButtonStyle: ButtonStyle {
    var prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        GhostButtonBody(label: configuration.label, prominent: prominent, pressed: configuration.isPressed)
    }
}

private struct GhostButtonBody<Label: View>: View {
    @Environment(\.theme) private var theme
    let label: Label
    let prominent: Bool
    let pressed: Bool
    @State private var hovering = false

    private var filled: Bool { prominent != hovering }

    var body: some View {
        label
            .font(theme.display(12))
            .labelCase(tracking: 2)
            .foregroundStyle(filled ? theme.window : theme.text)
            .padding(.horizontal, 22).padding(.vertical, 10)
            .background(theme.controlShape.fill(filled ? theme.text : Color.clear))
            .overlay(theme.controlShape.strokeBorder(theme.text.opacity(filled ? 1 : 0.7), lineWidth: 1))
            .contentShape(Rectangle())
            .opacity(pressed ? 0.75 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.18), value: hovering)
    }
}

// MARK: - Find in page

struct FindBarView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var query = ""
    @State private var notFound = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 14.5).foregroundStyle(theme.textSecondary)
            TextField("Find in page", text: $query)
                .textFieldStyle(.plain)
                .font(theme.ui(13))
                .foregroundStyle(theme.text)
                .frame(width: 180)
                .focused($focused)
                .onSubmit { run(backwards: false) }
                .onExitCommand { store.hideFindBar() }
            if !query.isEmpty {
                Text(notFound ? "0 of 0" : (store.findMatchCount > 0 ? "\(store.findMatchIndex) of \(store.findMatchCount)" : ""))
                    .font(theme.dataMono(11))
                    .foregroundStyle(notFound ? theme.danger : theme.textSecondary)
                    .monospacedDigit()
                    .fixedSize()
            }
            ChromeButton(symbol: .chevronUp, help: "Previous (⇧⌘G)", isEnabled: !query.isEmpty, size: 24) { run(backwards: true) }
            ChromeButton(symbol: .chevronDown, help: "Next (⌘G)", isEnabled: !query.isEmpty, size: 24) { run(backwards: false) }
            ChromeButton(symbol: .x, help: "Done (Esc)", size: 24) { store.hideFindBar() }
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .frame(height: 38)
        .background(theme.cardShape.fill(theme.surfaceRaised))
        .overlay(theme.cardShape.strokeBorder(theme.strokeStrong))
        .themeShadow()
        .onAppear { query = store.findQuery; focused = true }
        .onChange(of: store.findFocusToken) { _, _ in focused = true }
        .onChange(of: query) { _, q in
            store.findQuery = q
            if q.isEmpty { notFound = false } else { run(backwards: false) }
        }
        .onChange(of: store.findResultToken) { _, _ in notFound = !store.lastFindMatched }
        .onChange(of: store.findQueryToken) { _, _ in query = store.findQuery }
    }

    private func run(backwards: Bool) {
        store.findInPage(backwards: backwards)
    }
}

// MARK: - Notices

struct NoticeView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore

    var body: some View {
        Group {
            if let n = store.notice {
                HStack(spacing: 10) {
                    Icon(n.symbol, size: 15)
                        .foregroundStyle(color(n.kind))
                    Text(n.text)
                        .font(theme.ui(TypeScale.footnote, .medium))
                        .foregroundStyle(theme.text)
                        .lineLimit(2)
                    if let title = n.actionTitle, let action = n.action {
                        Button(title) { action(); store.notice = nil }
                            .buttonStyle(.plain)
                            .font(theme.ui(TypeScale.footnote, .semibold))
                            .foregroundStyle(theme.accentInkMuted)
                    }
                    Button { store.notice = nil } label: {
                        Icon(.x, size: 11).foregroundStyle(theme.textTertiary)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(theme.cardShape.fill(theme.surfaceRaised))
                .overlay(theme.cardShape.strokeBorder(theme.strokeStrong))
                .themeShadow()
                .frame(maxWidth: 560)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(n.id)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.notice?.id)
    }

    private func color(_ k: Notice.Kind) -> Color {
        switch k {
        case .info: return theme.textSecondary
        case .success: return theme.success
        case .error: return theme.danger
        }
    }
}

// MARK: - Downloads

struct DownloadsButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var downloads: DownloadManager

    var body: some View {
        ChromeButton(symbol: downloads.activeCount > 0 ? .circleArrowDownFill : .circleArrowDown,
                     help: "Downloads") { store.isDownloadsVisible.toggle() }
            .overlay(alignment: .topTrailing) {
                if downloads.activeCount > 0 {
                    Rectangle().fill(theme.accentInkMuted).frame(width: 7, height: 7)
                        .shadow(color: theme.accentInkMuted, radius: 3)
                        .offset(x: -3, y: 3)
                }
            }
            .windowPopup(isPresented: $store.isDownloadsVisible) {
                DownloadsList(downloads: downloads, showAll: { store.showDownloads() }, openSecurity: {
                    store.isDownloadsVisible = false
                    store.showSettings(.security)
                })
            }
    }
}

private struct DownloadsList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var downloads: DownloadManager
    let showAll: () -> Void
    let openSecurity: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(theme.display(13)).labelCase(tracking: 0.8).foregroundStyle(theme.text)
                Spacer()
                if downloads.items.contains(where: { !$0.isActive }) {
                    Button("Clear") { downloads.clearFinished() }
                        .buttonStyle(.plain).font(theme.ui(12)).foregroundStyle(theme.accentInkMuted)
                }
            }
            .padding(14)
            Divider().overlay(theme.stroke)
            if downloads.blocksDownloads {
                DownloadsBlockedBanner(openSettings: openSecurity)
                Divider().overlay(theme.stroke)
            }
            if downloads.items.isEmpty {
                Text("No downloads yet")
                    .font(theme.ui(12)).foregroundStyle(theme.textTertiary)
                    .frame(maxWidth: .infinity).padding(28)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(downloads.items) { DownloadRow(item: $0, downloads: downloads) }
                    }
                }
                .frame(maxHeight: 320)
            }
            Divider().overlay(theme.stroke)
            Button(action: showAll) {
                HStack {
                    Text("Show all downloads").font(theme.ui(TypeScale.footnote, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    Icon(.arrowUpRight, size: 12)
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(BrowserPageRowStyle())
        }
        .frame(width: 340)
        .background(theme.surface)
    }
}

private struct DownloadRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var item: DownloadItem
    let downloads: DownloadManager

    var body: some View {
        HStack(spacing: 10) {
            Icon(icon, size: 18).foregroundStyle(tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.filename).font(theme.ui(TypeScale.footnote, .medium)).foregroundStyle(theme.text)
                    .lineLimit(1).truncationMode(.middle)
                if item.state == .downloading || item.state == .paused {
                    ProgressView(value: item.fraction).progressViewStyle(.linear).tint(theme.accentInkMuted)
                }
                Text(status).font(theme.ui(11)).foregroundStyle(theme.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if item.state == .finished {
                ChromeButton(symbol: .search, help: "Show in Finder", size: 24) { downloads.reveal(item) }
            } else {
                if item.state == .downloading {
                    ChromeButton(symbol: .pauseFill, help: "Pause", size: 24) { item.pause() }
                } else if item.canResume {
                    ChromeButton(symbol: .playFill, help: "Resume", size: 24) { downloads.resume(item) }
                } else if item.canRetry {
                    ChromeButton(symbol: .rotateCw, help: "Retry", size: 24) { downloads.retry(item) }
                }
                if item.isActive {
                    ChromeButton(symbol: .x, help: "Cancel", size: 24) { item.cancel() }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var icon: Lucide {
        switch item.state {
        case .finished: return .circleCheck
        case .failed: return .triangleAlert
        case .cancelled: return .circleX
        case .paused: return .circlePause
        default: return .circleArrowDown
        }
    }

    private var tint: Color {
        switch item.state {
        case .finished: return theme.success
        case .failed: return theme.danger
        case .cancelled: return theme.textTertiary
        default: return theme.accentInkMuted
        }
    }

    private var status: String {
        let fmt = ByteCountFormatter()
        switch item.state {
        case .choosingDestination: return "Choosing where to save…"
        case .downloading:
            let got = fmt.string(fromByteCount: item.bytesReceived)
            return item.bytesExpected > 0 ? "\(got) of \(fmt.string(fromByteCount: item.bytesExpected))" : got
        case .finished: return item.destination?.deletingLastPathComponent().lastPathComponent.isEmpty == false
            ? "Saved to \(item.destination!.deletingLastPathComponent().lastPathComponent)" : "Done"
        case .paused:
            let got = fmt.string(fromByteCount: item.bytesReceived)
            return "Paused · " + (item.bytesExpected > 0 ? "\(got) of \(fmt.string(fromByteCount: item.bytesExpected))" : got)
        case .failed(let msg): return "Failed — \(msg)"
        case .cancelled: return "Cancelled"
        }
    }
}
