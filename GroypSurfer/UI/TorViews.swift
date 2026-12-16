import SwiftUI

/// The tab strip's marker for a Tor window, where Private windows say PRIVATE. While Tor
/// connects it shows how far along it is.
struct TorBadge: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var tor = TorLauncher.shared

    var body: some View {
        HStack(spacing: 5) {
            Text("TOR")
                .spaceLabel(10, tracking: 2.4)
            switch tor.state {
            case .starting(let percent, _):
                Text("\(percent)%").font(theme.dataMono(10))
            case .failed:
                Icon(.shieldAlert, size: 11)
            case .ready, .stopped:
                EmptyView()
            }
        }
        .foregroundStyle(color)
        .fixedSize()
        .padding(.horizontal, 4)
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tor window. \(help)")
    }

    private var color: Color {
        switch tor.state {
        case .ready: theme.accentInk
        case .failed: theme.danger
        case .starting, .stopped: theme.warning
        }
    }

    private var help: String { TorStatusText.line(for: tor.state) }
}

/// Plain-English status, shared by the badge, the connection card and Settings.
enum TorStatusText {
    static func line(for state: TorLauncher.State) -> String {
        switch state {
        case .stopped: "Tor isn’t running. It starts when you open a Tor window."
        case .starting(let percent, let status): "Connecting to Tor (\(percent)%): \(status)"
        case .ready: "Connected to Tor. Pages in Tor windows go through the Tor network."
        case .failed(let message): "Couldn’t connect to Tor. \(message)"
        }
    }
}

/// Covers a Tor window's page while Tor isn't connected: progress while it connects, the error
/// and Retry when it fails. Pages wait underneath and open once Tor is ready.
struct TorConnectionCard: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var tor = TorLauncher.shared

    var body: some View {
        if tor.state != .ready {
            ZStack {
                theme.window.opacity(tab.isStartPage ? 0.94 : 1).ignoresSafeArea()
                VStack(spacing: 14) {
                    Icon(failed ? .shieldAlert : .globe, size: 40)
                        .foregroundStyle(failed ? AnyShapeStyle(theme.danger) : AnyShapeStyle(theme.glowDiagonal))
                    Text(title)
                        .font(theme.display(22))
                        .foregroundStyle(theme.text)
                    if case .starting(let percent, _) = tor.state {
                        ProgressView(value: Double(percent), total: 100)
                            .progressViewStyle(.linear)
                            .frame(width: 320)
                    }
                    Text(detail)
                        .font(theme.ui(TypeScale.callout))
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                        .fixedSize(horizontal: false, vertical: true)
                    if let held = store.torWindow?.heldURL(for: tab) {
                        Text("Then opens \(held.host() ?? held.absoluteString)")
                            .font(theme.dataMono(TypeScale.footnote))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 460)
                    }
                    HStack(spacing: 10) {
                        if failed || tor.state == .stopped {
                            Button("Retry") { TorLauncher.shared.restart() }
                                .buttonStyle(PillButtonStyle(prominent: true))
                                .keyboardShortcut(.defaultAction)
                        }
                        Button("Tor Settings") { store.showSettings(.privacy) }
                            .buttonStyle(PillButtonStyle(prominent: false))
                    }
                    .padding(.top, 6)
                }
                .padding(32)
            }
            .transition(.opacity)
        }
    }

    private var failed: Bool {
        if case .failed = tor.state { return true }
        return false
    }

    private var title: String {
        switch tor.state {
        case .failed: "Couldn’t connect to Tor"
        case .stopped: "Tor isn’t running"
        default: "Connecting to Tor…"
        }
    }

    private var detail: String {
        switch tor.state {
        case .starting(_, let status): status
        case .failed(let message): message
        case .stopped: "Pages in this window load only through Tor."
        case .ready: ""
        }
    }
}
