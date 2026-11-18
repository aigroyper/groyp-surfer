import SwiftUI

/// Tab watches (TabWatch.swift), above the thread in the column: what each waits for, how often it
/// checks, which model judges it and the latest result. Each row's menu checks now, changes the
/// interval or model, and stops it. A watch on a cloud model says once that a local one is recommended.
struct PanelWatchList: View {
    @ObservedObject var store: TabStore
    @ObservedObject private var watches = TabWatches.shared

    var body: some View {
        if !watches.watches.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    PanelSectionRule(title: "Watching", count: watches.active.count)
                    if watches.active.count > 1 {
                        Button("Stop all") { for watch in watches.active { watches.stop(watch) } }
                            .buttonStyle(.plain)
                            .font(.ui(TypeScale.footnote, .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
                ForEach(watches.watches) { watch in
                    PanelWatchRow(store: store, watch: watch)
                }
            }
            .padding(.horizontal, Theme.Space.s)
            .padding(.bottom, Theme.Space.s)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
        }
    }
}

private struct PanelWatchRow: View {
    @ObservedObject var store: TabStore
    @ObservedObject var watch: TabWatch
    @State private var hovering = false

    private var center: TabWatches { TabWatches.shared }
    private var local: WatchJudge? { WatchJudge.local(store.settings) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { center.reveal(watch) } label: {
                    HStack(spacing: 10) {
                        statusIcon.frame(width: 16, height: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(watch.title)
                                .font(.ui(TypeScale.callout, watch.state == .matched ? .medium : .regular))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            TimelineView(.periodic(from: .now, by: 15)) { _ in
                                Text(summary)
                                    .font(.ui(TypeScale.footnote))
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show the watched tab. Waiting for: \(watch.condition)")
                menu
                if watch.isActive {
                    ChromeButton(symbol: .square, help: "Stop watching", size: 26) { center.stop(watch) }
                } else {
                    ChromeButton(symbol: .x, help: "Remove from the list", size: 26) { center.dismiss(watch) }
                }
            }
            if watch.isActive, let judge = watch.judge, !judge.isLocal {
                cloudNote(judge)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(Theme.cardShape.fill(hovering ? Theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Watch: \(watch.title). \(summary)")
    }

    private var summary: String {
        var parts = [watch.host.isEmpty ? "This tab" : watch.host]
        if watch.isActive {
            parts.append(watch.intervalText)
            parts.append(watch.judge?.label ?? "no model")
        }
        var line = parts.joined(separator: " · ")
        switch watch.state {
        case .matched:
            if let at = watch.matchedAt { line += " · happened at " + at.formatted(date: .omitted, time: .shortened) }
        case .checking:
            line += " · checking…"
        default:
            var detail = watch.detail
            if let checked = watch.lastChecked, watch.state == .waiting {
                detail += ", " + checked.formatted(.relative(presentation: .named))
            }
            line += " · " + detail
        }
        return line
    }

    private func cloudNote(_ judge: WatchJudge) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(.cpu, size: 12).foregroundStyle(Theme.textTertiary)
            Text("Each change it finds is one \(judge.label) request. A local model is recommended: free, and the page stays on this Mac.")
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let local {
                Button("Use \(local.model)") { watch.judge = local }
                    .buttonStyle(SettingsButtonStyle())
            } else {
                Button("Set up") { store.showSettings(.general) }
                    .buttonStyle(SettingsButtonStyle())
                    .help("Settings → Assistant: connect a local model (Ollama)")
            }
        }
        .padding(.leading, 26)
        .padding(.trailing, 8)
    }

    private var menu: some View {
        Menu {
            Button("Check Now") { center.checkNow(watch) }.disabled(!watch.isActive)
            Button("Show Tab") { center.reveal(watch) }
            Divider()
            Menu("Check Every") {
                ForEach(TabWatches.intervalChoices, id: \.self) { minutes in
                    Button {
                        watch.minutes = minutes
                    } label: {
                        let text = TabWatch.intervalText(minutes).replacingOccurrences(of: "every ", with: "")
                        if watch.minutes == minutes { Label(text, icon: .check) } else { Text(text) }
                    }
                }
            }
            .disabled(!watch.isActive)
            Menu("Model") {
                ForEach(modelChoices, id: \.backend) { judge in
                    Button {
                        watch.judge = judge
                    } label: {
                        let text = judge.isLocal ? "\(judge.label) (on this Mac)" : judge.label
                        if watch.judge == judge { Label(text, icon: .check) } else { Text(text) }
                    }
                }
            }
            .disabled(!watch.isActive)
            Toggle("Switch to the Tab When It Happens", isOn: $watch.opensTab)
            Divider()
            Text("Waiting for: \(watch.condition)")
            Text("\(watch.checks) checks, \(watch.modelCalls) model calls")
        } label: {
            Icon(.ellipsis, size: 14).foregroundStyle(Theme.textSecondary).frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Watch options")
    }

    /// The local model, then the chat's model when it is another one that can judge.
    private var modelChoices: [WatchJudge] {
        var out: [WatchJudge] = []
        if let local { out.append(local) }
        if let chat = WatchJudge.chat(store.settings), !out.contains(chat) { out.append(chat) }
        if let current = watch.judge, !out.contains(current) { out.append(current) }
        return out
    }

    @ViewBuilder private var statusIcon: some View {
        switch watch.state {
        case .checking, .asking:
            TimelineView(.animation) { context in
                Icon(.circleDashed, size: 15)
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) * 180))
            }
        case .waiting:
            Icon(.eye, size: 15).foregroundStyle(Theme.accentInk)
        case .matched:
            Icon(.circleCheck, size: 15).foregroundStyle(Theme.text)
        case .stopped, .tabClosed:
            Icon(.eyeOff, size: 15).foregroundStyle(Theme.textTertiary)
        }
    }
}
