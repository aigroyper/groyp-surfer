import SwiftUI

/// The composer's usage button: a ring for how full the thread's context is. It opens the usage
/// popover with this thread's tokens, speed and cost, and each signed-in CLI's plan limits.
struct PanelUsageButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    @State private var hovering = false

    private var open: Binding<Bool> {
        Binding(get: { panel.openMenu == .usage },
                set: { if !$0 && panel.openMenu == .usage { panel.openMenu = nil } })
    }

    private var fraction: Double? {
        guard let u = panel.transcript.latestUsage, u.window > 0, u.context > 0 else { return nil }
        return min(1, Double(u.context) / Double(u.window))
    }

    var body: some View {
        Button { panel.openMenu = panel.openMenu == .usage ? nil : .usage } label: {
            PanelContextRing(fraction: fraction ?? 0, size: 18)
                .opacity(fraction == nil ? 0.55 : 1)
                .frame(width: 34, height: 38)
                .background(theme.controlShape.fill(open.wrappedValue ? theme.surfaceHover : (hovering ? theme.surface : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .windowPopup(isPresented: open, alignment: .trailing, edge: .above) {
            PanelUsageList(settings: settings, panel: panel, plan: AssistantPlanUsage.shared)
        }
    }

    private var help: String {
        guard let u = panel.transcript.latestUsage, u.context > 0 else { return "Usage and plan limits" }
        if u.window > 0 {
            return "Context \(PanelUsageFormat.tokens(u.context)) of \(PanelUsageFormat.tokens(u.window)) · Usage and plan limits"
        }
        return "Context \(PanelUsageFormat.tokens(u.context)) · Usage and plan limits"
    }
}

/// A thin ring, filled clockwise. Turns the warning color past 80%.
struct PanelContextRing: View {
    @Environment(\.theme) private var theme
    let fraction: Double
    var size: CGFloat = 18

    var body: some View {
        ZStack {
            Circle().stroke(theme.stroke, lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(0.001, fraction))
                .stroke(fraction > 0.8 ? theme.warning : theme.text, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A straight meter: track and fill. Square ends, as the default theme is square.
struct PanelMeter: View {
    @Environment(\.theme) private var theme
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(theme.surfaceHover)
                Rectangle()
                    .fill(fraction >= 0.9 ? theme.danger : (fraction >= 0.75 ? theme.warning : theme.text))
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct PanelUsageList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    @ObservedObject var plan: AssistantPlanUsage

    /// The CLIs the popover shows limits for: the one in use, then the others that are signed in.
    private var backends: [String] {
        var list = AssistantCLI.all.map(\.id).filter { panel.canUse($0) }
        let current = settings.assistantBackend
        if !current.isEmpty {
            list.removeAll { $0 == current }
            list.insert(current, at: 0)
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.m) {
            thread
            Rectangle().fill(theme.stroke).frame(height: 1)
            VStack(alignment: .leading, spacing: theme.space.m) {
                Text("Plan limits")
                    .spaceLabel(9.5, tracking: 1.8, weight: .medium)
                    .foregroundStyle(theme.textTertiary)
                ForEach(backends, id: \.self) { backend in
                    PanelPlanRow(backend: backend, limits: plan.limits[backend],
                                 refreshing: plan.refreshing.contains(backend)) {
                        panel.refreshPlanLimits(backend)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .onAppear {
            panel.refreshSignIn()
            // Claude Code answers /usage without a model call, so it is read fresh each time (at most once a minute).
            for backend in backends where backend == "claude" || backend == "codex" {
                if let fetched = plan.limits[backend]?.fetched, Date().timeIntervalSince(fetched) < 60 { continue }
                panel.refreshPlanLimits(backend)
            }
        }
    }

    private var thread: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            Text("This thread")
                .spaceLabel(9.5, tracking: 1.8, weight: .medium)
                .foregroundStyle(theme.textTertiary)
            if let latest = panel.transcript.latestUsage, let total = panel.transcript.totalUsage {
                if latest.context > 0 {
                    HStack {
                        Text("Context")
                        Spacer()
                        Text(latest.window > 0
                             ? "\(PanelUsageFormat.tokens(latest.context)) / \(PanelUsageFormat.tokens(latest.window))"
                             : PanelUsageFormat.tokens(latest.context))
                            .font(theme.dataMono(TypeScale.footnote))
                    }
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.text)
                    if latest.window > 0 {
                        PanelMeter(fraction: Double(latest.context) / Double(latest.window))
                    }
                }
                stat("Tokens in", PanelUsageFormat.tokens(total.totalInput)
                     + (total.cacheRead > 0 ? " (\(PanelUsageFormat.tokens(total.cacheRead)) cached)" : ""))
                stat("Tokens out", PanelUsageFormat.tokens(total.output)
                     + (total.reasoning > 0 ? " (\(PanelUsageFormat.tokens(total.reasoning)) reasoning)" : ""))
                if let speed = panel.transcript.averageSpeed {
                    stat("Speed", "\(Int(speed.rounded())) tokens/s")
                }
                if let cost = PanelUsageFormat.cost(total.cost) {
                    stat("Cost", total.cost == 0 ? "Free (on this Mac)" : "\(cost), CLI estimate")
                }
            } else {
                Text(panel.busy ? "Counting when this reply ends…" : "Send a message to see its tokens, speed, and cost.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(theme.textSecondary)
            Spacer(minLength: theme.space.s)
            Text(value).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.text)
        }
        .font(theme.ui(TypeScale.callout))
    }
}

/// One CLI's plan: a meter per window, or a line saying why there are no numbers.
private struct PanelPlanRow: View {
    @Environment(\.theme) private var theme
    let backend: String
    let limits: PlanLimits?
    let refreshing: Bool
    let refresh: () -> Void

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: theme.space.s) {
                PanelMenuIcon.backend(backend).view
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 16, height: 16)
                Text(AssistantCLI.info(backend)?.name ?? backend)
                    .font(theme.ui(TypeScale.callout, .medium))
                    .foregroundStyle(theme.text)
                Spacer(minLength: theme.space.s)
                if let fetched = limits?.fetched, !(limits?.windows.isEmpty ?? true) {
                    Text(Date().timeIntervalSince(fetched) < 60 ? "just now"
                         : Self.relative.localizedString(for: fetched, relativeTo: Date()))
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                }
                Button(action: refresh) {
                    Icon(.refreshCw, size: 12)
                        .foregroundStyle(refreshing ? theme.textTertiary : theme.textSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .help(refreshing ? "Checking…" : "Check again")
            }
            if let limits, !limits.windows.isEmpty {
                ForEach(limits.windows) { window in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(window.label)
                            Spacer(minLength: theme.space.s)
                            Text(PanelUsageFormat.percent(window.used) + " used")
                                .font(theme.dataMono(TypeScale.footnote))
                        }
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        PanelMeter(fraction: window.used)
                        if let reset = resetLine(window) {
                            Text(reset)
                                .font(theme.ui(TypeScale.caption))
                                .foregroundStyle(theme.textTertiary)
                        }
                    }
                }
            } else {
                Text(refreshing ? "Checking…" : (limits?.note.isEmpty == false ? limits!.note : defaultNote))
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var defaultNote: String {
        switch backend {
        case "grok": "Grok Build shows plan limits only inside grok (/usage)."
        case "cursor": "Cursor CLI doesn't report plan limits."
        case "codex": "Codex reports its limits after a message."
        default: "Not checked yet."
        }
    }

    private func resetLine(_ window: PlanWindow) -> String? {
        if let date = window.resetDate { return "Resets \(Self.time.string(from: date))" }
        return window.resetText.isEmpty ? nil : "Resets \(window.resetText)"
    }
}
