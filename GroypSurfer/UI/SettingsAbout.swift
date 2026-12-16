import AppKit
import SwiftUI

/// Settings ▸ About Groyp Surfer, laid out like the Chromium build's About page: the app, whether
/// this build is up to date with its source folder, Update from Source with its progress, then help
/// links and credits.
struct AboutSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject private var updater = SelfUpdater.shared

    static let sourceURL = URL(string: "https://github.com/aigroyper/groyp-surfer")!
    static let releasesURL = URL(string: "https://github.com/aigroyper/groyp-surfer/releases")!
    static let noticesURL = URL(string: "https://github.com/aigroyper/groyp-surfer/blob/main/THIRD_PARTY_NOTICES.md")!

    private var comparison: SelfUpdater.Comparison {
        SelfUpdater.compare(installed: SelfUpdater.installedBuild, source: updater.source?.build)
    }

    var body: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Groyp Surfer")
                    .font(theme.display(22))
                    .foregroundStyle(theme.text)
                Text("A private browser for macOS, built on WebKit.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
            }
        }

        SettingsCard(title: "Version") {
            HStack(alignment: .center, spacing: 14) {
                statusIcon.frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusText)
                        .font(theme.ui(TypeScale.callout, .medium))
                        .foregroundStyle(theme.text)
                        .accessibilityAddTraits(.updatesFrequently)
                    Text(verbatim: "Version \(SettingsPage.version) · arm64")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                    Text(verbatim: "WebKit from Safari \(WebViewFactory.engineMarketingVersion)")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer(minLength: 12)
                Button(updater.isUpdating ? "Updating…" : "Update from Source") { updater.update() }
                    .buttonStyle(SettingsButtonStyle(kind: comparison == .upToDate ? .secondary : .primary))
                    .disabled(updater.isUpdating)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            if updater.isUpdating {
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    IndeterminateBar()
                    Text(updater.step ?? "Starting the build…")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                    Text(buildingText)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            if let error = updater.error, !updater.isUpdating {
                RowDivider()
                ScrollView {
                    Text(error)
                        .font(theme.dataMono(11))
                        .foregroundStyle(theme.danger)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }

        SettingsCard(title: "Help") {
            linkRow("Report an issue", .messageCircleQuestion, BrowserMenuPanel.issuesURL)
            RowDivider()
            linkRow("Releases", .package, Self.releasesURL)
            RowDivider()
            linkRow("Source code", .code, Self.sourceURL)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Groyp Surfer · Copyright © 2026 The Groyp Surfer Authors · MIT License")
            Text("Groyp Surfer is made possible by the WebKit open source project, Tor and other open source software.")
            Button("Third-party notices") { open(Self.noticesURL) }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accentInkMuted)
        }
        .font(theme.ui(TypeScale.footnote))
        .foregroundStyle(theme.textTertiary)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { updater.refreshSource() }
    }

    private var statusText: String {
        if updater.isUpdating { return "Updating Groyp Surfer…" }
        if updater.error != nil { return "Groyp Surfer couldn’t be updated" }
        switch comparison {
        case .upToDate: return "Groyp Surfer is up to date"
        case .newChanges(let n): return n == 1 ? "Source has 1 new change" : "Source has \(n) new changes"
        case .uncommitted: return "Source has changes that aren’t committed"
        case .unknown: return "Groyp Surfer"
        }
    }

    @ViewBuilder private var statusIcon: some View {
        if updater.isUpdating {
            SpinningIcon(symbol: .refreshCw).foregroundStyle(theme.textSecondary)
        } else if updater.error != nil {
            Icon(.circleX, size: 20).foregroundStyle(theme.danger)
        } else {
            switch comparison {
            case .upToDate: Icon(.circleCheck, size: 20).foregroundStyle(theme.success)
            case .newChanges, .uncommitted: Icon(.circleArrowDown, size: 20).foregroundStyle(theme.accentInkMuted)
            case .unknown: Icon(.info, size: 20).foregroundStyle(theme.textSecondary)
            }
        }
    }

    private var buildingText: String {
        let folder = updater.source?.folder ?? "the source folder"
        return "Building \(folder). Keep browsing: Groyp Surfer quits and reopens with your tabs when the build is done."
    }

    private func linkRow(_ title: String, _ symbol: Lucide, _ url: URL) -> some View {
        Button { open(url) } label: {
            HStack(spacing: 12) {
                Icon(symbol, size: 15).foregroundStyle(theme.textSecondary).frame(width: 18)
                Text(title).font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text)
                Spacer()
                Icon(.externalLink, size: 13).foregroundStyle(theme.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ url: URL) {
        store.newTab(url: url)
    }
}

/// A thin bar with a segment sliding across it, for work of unknown length.
private struct IndeterminateBar: View {
    @Environment(\.theme) private var theme
    @State private var phase: CGFloat = -0.4

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(theme.stroke)
                .overlay(alignment: .leading) {
                    Capsule().fill(theme.glow)
                        .frame(width: geo.size.width * 0.4)
                        .offset(x: geo.size.width * phase)
                }
                .clipShape(Capsule())
        }
        .frame(height: 4)
        .frame(maxWidth: 440)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1.0 }
        }
        .accessibilityLabel("Building")
    }
}

private struct SpinningIcon: View {
    let symbol: Lucide
    @State private var angle: Double = 0

    var body: some View {
        Icon(symbol, size: 20)
            .rotationEffect(.degrees(angle))
            .onAppear {
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { angle = 360 }
            }
    }
}
