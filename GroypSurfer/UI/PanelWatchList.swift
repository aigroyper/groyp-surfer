import SwiftUI

/// Tab watches (TabWatch.swift), above the thread in the column: what each waits for, how often it
/// checks, which model judges it and the latest result. Each row's menu checks now, changes the
/// interval or model, and stops it. A watch on a cloud model says once that a local one is recommended.
struct PanelWatchList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject private var watches = TabWatches.shared

    var body: some View {
        if watches.watches.contains(where: { !$0.isProposed }) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    PanelSectionRule(title: "Watching", count: watches.active.count)
                    if watches.active.count > 1 {
                        Button("Stop all") { for watch in watches.active { watches.stop(watch) } }
                            .buttonStyle(.plain)
                            .font(theme.ui(TypeScale.footnote, .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
                ForEach(watches.watches.filter { !$0.isProposed }) { watch in
                    PanelWatchRow(store: store, watch: watch)
                }
            }
            .padding(.horizontal, theme.space.s)
            .padding(.bottom, theme.space.s)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.stroke).frame(height: 1) }
        }
    }
}

private struct PanelWatchRow: View {
    @Environment(\.theme) private var theme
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
                                .font(theme.ui(TypeScale.callout, watch.state == .matched ? .medium : .regular))
                                .foregroundStyle(theme.text)
                                .lineLimit(1)
                            TimelineView(.periodic(from: .now, by: 15)) { _ in
                                Text(summary)
                                    .font(theme.ui(TypeScale.footnote))
                                    .foregroundStyle(theme.textTertiary)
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
        .background(theme.cardShape.fill(hovering ? theme.surfaceHover : .clear))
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
            Icon(.cpu, size: 12).foregroundStyle(theme.textTertiary)
            Text("Each change it finds is one \(judge.label) request. A local model is recommended: free, and the page stays on this Mac.")
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let local {
                Button("Use \(local.model)") { watch.judge = local }
                    .buttonStyle(SettingsButtonStyle())
            } else {
                Button("Set up") { store.showSettings(.assistant) }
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
            Icon(.ellipsis, size: 14).foregroundStyle(theme.textSecondary).frame(width: 22, height: 22)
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
                    .foregroundStyle(theme.textSecondary)
                    .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) * 180))
            }
        case .waiting, .proposed:
            Icon(.eye, size: 15).foregroundStyle(theme.accentInk)
        case .matched:
            Icon(.circleCheck, size: 15).foregroundStyle(theme.text)
        case .stopped, .tabClosed:
            Icon(.eyeOff, size: 15).foregroundStyle(theme.textTertiary)
        }
    }
}

/// The assistant's suggested watch, above the message box: what it waits for, where, how often and
/// with which model. Nothing on the page is read until the person presses Start watching.
struct PanelWatchProposals: View {
    let store: TabStore
    @ObservedObject private var watches = TabWatches.shared

    var body: some View {
        ForEach(watches.proposals(in: store)) { watch in
            PanelWatchProposalCard(store: store, watch: watch)
        }
    }
}

private struct PanelWatchProposalCard: View {
    @Environment(\.theme) private var theme
    let store: TabStore
    @ObservedObject var watch: TabWatch

    private var center: TabWatches { TabWatches.shared }
    private var local: WatchJudge? { WatchJudge.local(store.settings) }

    private var choices: [WatchJudge] {
        var out: [WatchJudge] = []
        if let local { out.append(local) }
        if let chat = WatchJudge.chat(store.settings), !out.contains(chat) { out.append(chat) }
        if let current = watch.judge, !out.contains(current) { out.append(current) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(alignment: .firstTextBaseline, spacing: theme.space.s) {
                Icon(.eye, size: 14).foregroundStyle(theme.accentInk)
                Text("Watch for “\(watch.title)”?")
                    .font(theme.ui(TypeScale.body, .semibold))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(watch.request.isEmpty ? "Waiting for: \(watch.condition)" : "You asked: “\(watch.request)”")
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: theme.space.s) {
                Text(watch.host.isEmpty ? "This tab" : watch.host)
                    .font(theme.ui(TypeScale.footnote, .medium))
                    .foregroundStyle(theme.textSecondary)
                Menu {
                    ForEach(TabWatches.intervalChoices, id: \.self) { minutes in
                        Button(TabWatch.intervalText(minutes)) { watch.minutes = minutes }
                    }
                } label: {
                    chip(watch.intervalText, icon: .refreshCw)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("How often Groyp Surfer reloads the tab")
                Menu {
                    ForEach(choices, id: \.backend) { judge in
                        Button(judge.isLocal ? "\(judge.label) (on this Mac)" : judge.label) { watch.judge = judge }
                    }
                } label: {
                    chip(watch.judge?.label ?? "No model", icon: .cpu)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("The model that decides, each time the page changes")
            }
            if let judge = watch.judge, !judge.isLocal {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("A local model is recommended: free, and the page stays on this Mac. Each change it finds is one \(judge.label) request.")
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let local {
                        Button("Use \(local.model)") { watch.judge = local }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
            }
            Toggle("Switch to the tab when it happens", isOn: $watch.opensTab)
                .toggleStyle(.checkbox)
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
            HStack(spacing: theme.space.s) {
                Spacer(minLength: 0)
                Button("Cancel") { center.stop(watch) }
                    .buttonStyle(SettingsButtonStyle())
                Button("Start watching") { center.confirm(watch) }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(watch.judge == nil)
            }
            .padding(.top, 2)
        }
        .padding(theme.space.m)
        .background(theme.cardShape.fill(theme.surfaceRaised))
        .overlay(theme.cardShape.strokeBorder(theme.stroke))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggested watch: \(watch.title)")
    }

    private func chip(_ text: String, icon: Lucide) -> some View {
        HStack(spacing: 4) {
            Icon(icon, size: 11)
            Text(text)
            Icon(.chevronDown, size: 9)
        }
        .font(theme.ui(TypeScale.footnote, .medium))
        .foregroundStyle(theme.textSecondary)
    }
}
