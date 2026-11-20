import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// parallax://downloads — this window's downloads, by day, in a tab of its own.
struct DownloadsPage: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var downloads: DownloadManager
    @State private var query = ""

    var body: some View {
        BrowserPageFrame(title: "Downloads", searchPrompt: "Search downloads", query: $query) {
            HStack(spacing: 8) {
                Button("Open Downloads Folder") {
                    if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                        NSWorkspace.shared.open(folder)
                    }
                }
                .buttonStyle(SettingsButtonStyle())
                Button("Clear All") { downloads.clearFinished() }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(!downloads.items.contains { !$0.isActive })
            }
            .fixedSize()
        } content: {
            let items = filtered
            if downloads.blocksDownloads {
                DownloadsBlockedBanner { store.showSettings(.security) }
                    .clipShape(theme.cardShape)
                    .overlay(theme.cardShape.strokeBorder(theme.stroke))
            }
            if items.isEmpty {
                BrowserPageEmpty(symbol: .circleArrowDown,
                                 text: query.isEmpty ? "Files you download will appear here." : "No downloads match “\(query)”.")
            } else {
                ForEach(DayLabel.group(items, date: \.started), id: \.title) { group in
                    BrowserPageSection(title: group.title) {
                        ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { RowDivider() }
                            DownloadPageRow(item: item, downloads: downloads, store: store)
                        }
                    }
                }
            }
        }
    }

    private var filtered: [DownloadItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return downloads.items }
        return downloads.items.filter {
            $0.filename.lowercased().contains(needle)
                || ($0.sourceURL?.absoluteString.lowercased().contains(needle) ?? false)
        }
    }
}

private struct DownloadPageRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var item: DownloadItem
    let downloads: DownloadManager
    let store: TabStore
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(nsImage: fileIcon)
                .resizable()
                .frame(width: 32, height: 32)
                .opacity(item.state == .finished ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 4) {
                Button { downloads.open(item) } label: {
                    Text(item.filename)
                        .font(theme.ui(TypeScale.callout, .medium))
                        .foregroundStyle(item.state == .finished ? theme.text : theme.textSecondary)
                        .strikethrough(item.state == .cancelled, color: theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .disabled(item.state != .finished)
                .help(item.state == .finished ? "Open" : "")
                if let source = item.sourceURL {
                    Button { openFromBrowserPage(source, store: store) } label: {
                        Text(source.absoluteString)
                            .font(theme.dataMono(TypeScale.caption))
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .help("Open the download’s address")
                }
                if item.state == .downloading || item.state == .paused {
                    ProgressView(value: item.fraction)
                        .progressViewStyle(.linear)
                        .tint(theme.accentInkMuted)
                        .frame(maxWidth: 360)
                }
                Text(status)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(statusColor)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                switch item.state {
                case .finished:
                    ChromeButton(symbol: .search, help: "Show in Finder", size: 26) { downloads.reveal(item) }
                case .downloading:
                    ChromeButton(symbol: .pauseFill, help: "Pause", size: 26) { item.pause() }
                    ChromeButton(symbol: .x, help: "Cancel download", size: 26) { item.cancel() }
                case .paused:
                    ChromeButton(symbol: .playFill, help: "Resume", size: 26) { downloads.resume(item) }
                    ChromeButton(symbol: .x, help: "Cancel download", size: 26) { item.cancel() }
                case .choosingDestination:
                    ChromeButton(symbol: .x, help: "Cancel download", size: 26) { item.cancel() }
                default:
                    if item.canResume {
                        ChromeButton(symbol: .playFill, help: "Resume", size: 26) { downloads.resume(item) }
                    } else if item.canRetry {
                        ChromeButton(symbol: .rotateCw, help: "Retry", size: 26) { downloads.retry(item) }
                    }
                }
                if !item.isActive {
                    ChromeButton(symbol: .trash, help: "Remove from list (the file stays)", size: 26) {
                        downloads.remove(item)
                    }
                    .opacity(hovering ? 1 : 0)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
        .contextMenu {
            if item.state == .downloading { Button("Pause") { item.pause() } }
            if item.canResume { Button("Resume") { downloads.resume(item) } }
            if item.canRetry { Button("Retry") { downloads.retry(item) } }
            if item.state == .finished {
                Button("Open") { downloads.open(item) }
                Button("Show in Finder") { downloads.reveal(item) }
            }
            if let source = item.sourceURL {
                Button("Copy Download Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source.absoluteString, forType: .string)
                }
            }
            if !item.isActive {
                Divider()
                Button("Remove from List") { downloads.remove(item) }
            }
        }
    }

    private var fileIcon: NSImage {
        if let url = item.destination, item.state == .finished, FileManager.default.fileExists(atPath: url.path) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        let ext = (item.filename as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private var status: String {
        let fmt = ByteCountFormatter()
        switch item.state {
        case .choosingDestination: return "Choosing where to save…"
        case .downloading:
            let got = fmt.string(fromByteCount: item.bytesReceived)
            return item.bytesExpected > 0 ? "\(got) of \(fmt.string(fromByteCount: item.bytesExpected))" : got
        case .finished:
            if let url = item.destination, !FileManager.default.fileExists(atPath: url.path) { return "Deleted" }
            let size = item.bytesExpected > 0 ? fmt.string(fromByteCount: item.bytesExpected) + " · " : ""
            return size + "Saved to \(item.destination?.deletingLastPathComponent().lastPathComponent ?? "disk")"
        case .paused:
            let got = fmt.string(fromByteCount: item.bytesReceived)
            return "Paused · " + (item.bytesExpected > 0 ? "\(got) of \(fmt.string(fromByteCount: item.bytesExpected))" : got)
        case .failed(let message): return "Failed — \(message)" + (item.canResume ? " · can resume" : "")
        case .cancelled: return "Cancelled"
        }
    }

    private var statusColor: Color {
        switch item.state {
        case .failed: theme.danger
        default: theme.textTertiary
        }
    }
}

