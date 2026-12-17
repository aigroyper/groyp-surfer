import SwiftUI
import AppKit

// "Make it yours": the questions a new profile is asked once, over its first browser window.
// One question per step; every pick applies to the real browser at once. The steps and what
// Continue, Back and Skip do are in FirstRunFlow.swift.

/// Covers a browser window with the first-run questions while its profile hasn't answered them.
/// Only one normal window of the profile asks (the key one); Private and Tor windows never do.
struct FirstRunGate: View {
    let store: TabStore

    var body: some View {
        if let app = store.app {
            WithApp(store: store, app: app)
        } else {
            FirstRunHost(store: store, settings: store.settings, isPresenter: true)
        }
    }

    private struct WithApp: View {
        let store: TabStore
        @ObservedObject var app: AppModel

        var body: some View {
            let windows = app.stores.map {
                FirstRunFlow.Candidate(id: ObjectIdentifier($0), profile: $0.profile, owner: $0.ownerProfile)
            }
            let presenter = FirstRunFlow.presenter(for: store.ownerProfile, among: windows,
                                                   key: app.keyStore.map(ObjectIdentifier.init))
            FirstRunHost(store: store, settings: store.settings, isPresenter: presenter == ObjectIdentifier(store))
        }
    }
}

private struct FirstRunHost: View {
    let store: TabStore
    @ObservedObject var settings: BrowserSettings
    let isPresenter: Bool
    private static let suppressed = FirstRunFlow.suppressedForAutomation()

    private var shown: Bool {
        FirstRunFlow.shouldShow(finished: settings.finishedFirstRun, profile: store.profile,
                                isPresenter: isPresenter, suppressed: Self.suppressed)
    }

    var body: some View {
        ZStack {
            if shown {
                FirstRunView(store: store, settings: settings, session: .of(settings))
                    .transition(.asymmetric(insertion: .opacity,
                                            removal: .opacity.combined(with: .scale(scale: 1.015))))
            }
        }
        .animation(.easeInOut(duration: 0.4), value: shown)
        // "Run setup again" in Settings starts over from the welcome.
        .onChange(of: settings.finishedFirstRun) { _, finished in
            if !finished { FirstRunSession.of(settings).restart() }
        }
    }
}

// MARK: - The screen

struct FirstRunView: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var session: FirstRunSession
    @State private var appeared = false
    @State private var keyMonitor: Any?

    private var flow: FirstRunFlow { session.flow }
    private static let columnWidth: CGFloat = 720
    private static let stepSpring = Animation.spring(response: 0.42, dampingFraction: 0.86)

    var body: some View {
        ZStack {
            FirstRunBackdrop(step: flow.step)

            VStack(spacing: 0) {
                ZStack {
                    stepView
                        .id(flow.step)
                        .transition(stepTransition)
                }
                .frame(maxWidth: Self.columnWidth, maxHeight: .infinity)
                .padding(.horizontal, 40)
                .padding(.top, 48)

                if flow.step != .welcome {
                    footer
                        .frame(maxWidth: Self.columnWidth)
                        .padding(.horizontal, 40)
                        .padding(.bottom, 36)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                }
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 14)
            .blur(radius: appeared || reduceMotion ? 0 : 10)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture {} // nothing behind the questions takes clicks
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.9).delay(0.05)) { appeared = true }
            // Typing goes to the questions, not to the address field behind them.
            store.window?.makeFirstResponder(nil)
            installKeys()
        }
        .onDisappear { removeKeys() }
    }

    // MARK: Steps

    @ViewBuilder private var stepView: some View {
        switch flow.step {
        case .welcome:
            welcome
        default:
            VStack(alignment: .leading, spacing: 36) {
                StepHeading(step: flow.step)
                options
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            LiveTitle(text: FirstRunFlow.Step.welcome.title, size: 60)
            Text(FirstRunFlow.Step.welcome.subtitle)
                .font(theme.ui(16))
                .foregroundStyle(theme.textSecondary)
            Button { advance() } label: {
                Text(flow.continueTitle)
            }
            .buttonStyle(FirstRunButtonStyle(kind: .primary, returnHint: true))
            .padding(.top, 22)
            QuietButton(title: "Skip", help: "Keep the defaults (Esc)") { skip() }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -40)
    }

    @ViewBuilder private var options: some View {
        switch flow.step {
        case .welcome: EmptyView()
        case .tabs: tabsOptions
        case .corners: cornerOptions
        case .fonts: fontOptions
        case .newTab: newTabOptions
        case .search: searchOptions
        }
    }

    private var tabsOptions: some View {
        HStack(spacing: 16) {
            ForEach([TabPlacement.side, .top]) { placement in
                ChoiceCard(selected: settings.tabPlacement == placement) {
                    pick { settings.tabPlacement = placement }
                } content: { selected in
                    VStack(alignment: .leading, spacing: 0) {
                        TabsWireframe(placement: placement, active: selected)
                            .frame(height: 150)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 28)
                            .padding(.top, 24)
                            .padding(.bottom, 20)
                        CardCaption(title: placement.label, detail: placement.detail)
                    }
                }
            }
        }
    }

    private var cornerOptions: some View {
        HStack(spacing: 16) {
            ForEach(CornerStyle.allCases) { style in
                ChoiceCard(selected: theme.spec.cornerRadius == style.radius) {
                    pick { settings.theme.setCornerStyle(style) }
                } content: { selected in
                    VStack(alignment: .leading, spacing: 0) {
                        CornerSample(radius: style.radius, active: selected)
                            .frame(maxWidth: .infinity)
                            .frame(height: 132)
                        CardCaption(title: style.label, detail: nil)
                    }
                }
            }
        }
    }

    private var fontOptions: some View {
        VStack(alignment: .leading, spacing: 24) {
            FontRow(label: "Title", active: flow.activeRow == .titleFont, presets: TitleFontPreset.allCases,
                    selected: TitleFontPreset.of(theme.spec.fonts.display), font: \.font, name: \.label,
                    sample: { _ in "Where to next?" }, sampleSize: 34) { preset in
                session.flow.focusRow(.titleFont)
                pick { settings.theme.setTitleFont(preset) }
            }
            FontRow(label: "Body", active: flow.activeRow == .bodyFont, presets: BodyFontPreset.allCases,
                    selected: BodyFontPreset.of(theme.spec.fonts.body), font: \.font, name: \.label,
                    sample: { _ in "Search or type an address" }, sampleSize: 34) { preset in
                session.flow.focusRow(.bodyFont)
                pick { settings.theme.setBodyFont(preset) }
            }
        }
    }

    private var newTabOptions: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 0) {
                ToggleRow(title: "Search box", isOn: animated($settings.showStartSearch))
                RowDivider()
                ToggleRow(title: "Shortcuts", isOn: animated($settings.showStartShortcuts))
                RowDivider()
                ToggleRow(title: "Recent pages", isOn: animated($settings.showStartRecents))
                RowDivider()
                ToggleRow(title: "Time", isOn: animated($settings.showStartClock))
                RowDivider()
                SettingsRow(title: "Shortcut size") {
                    SegmentedChoice(options: ShortcutSize.allCases, label: \.label,
                                    selection: animated($settings.shortcutSize))
                }
                .opacity(settings.showStartShortcuts ? 1 : 0.4)
                .disabled(!settings.showStartShortcuts)
            }
            .frame(width: 360)
            .background(theme.cardShape.fill(theme.card))
            .clipShape(theme.cardShape)
            .overlay(theme.cardShape.strokeBorder(theme.stroke))

            NewTabSketch(settings: settings)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.cardShape.fill(theme.window))
                .overlay(theme.cardShape.strokeBorder(theme.stroke))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var searchOptions: some View {
        let engines: [SearchEngine] = [.duckDuckGo, .perplexity, .brave, .google]
        return Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(engines[(row * 2)..<(row * 2 + 2)]) { engine in
                        ChoiceCard(selected: settings.searchEngine == engine) {
                            pick { settings.searchEngine = engine }
                        } content: { _ in
                            CardCaption(title: engine.label, detail: Self.engineDetail(engine), large: true)
                                .padding(.top, 8)
                        }
                    }
                }
            }
        }
    }

    static func engineDetail(_ engine: SearchEngine) -> String {
        switch engine {
        case .duckDuckGo: "Private search. The default."
        case .perplexity: "Answers written from the web, with sources."
        case .brave: "Results from its own independent index."
        case .google: "The largest index of the web."
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            ProgressTicks(count: FirstRunFlow.questions.count, current: flow.progress)
            Spacer()
            QuietButton(title: "Skip", help: "Keep the defaults (Esc)") { skip() }
                .padding(.trailing, 6)
            Button("Back") { retreat() }
                .buttonStyle(FirstRunButtonStyle(kind: .secondary))
            Button { advance() } label: {
                Text(flow.continueTitle)
                    .contentTransition(.opacity)
            }
            .buttonStyle(FirstRunButtonStyle(kind: .primary, returnHint: true))
        }
    }

    // MARK: Actions

    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let shift: CGFloat = flow.direction == .forward ? 36 : -36
        return .asymmetric(insertion: .blurSlide(x: shift), removal: .blurSlide(x: -shift))
    }

    private func pick(_ change: () -> Void) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { change() }
    }

    private func animated<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        binding.animation(.spring(response: 0.32, dampingFraction: 0.85))
    }

    private func advance() { Self.advance(session: session, settings: settings, store: store) }
    private func retreat() { withAnimation(Self.stepSpring) { session.flow.back() } }
    private func skip() { withAnimation(.easeInOut(duration: 0.35)) { FirstRunFlow.skip(settings) } }

    static func advance(session: FirstRunSession, settings: BrowserSettings, store: TabStore) {
        var flow = session.flow
        if flow.next() == .finished {
            withAnimation(.easeInOut(duration: 0.45)) { FirstRunFlow.finish(settings) }
            // Start on a new tab, with the address field ready.
            if store.selectedTab?.isStartPage == true, store.selectedTab?.internalPage == nil {
                store.requestAddressFocus()
            } else {
                store.newTab()
            }
        } else {
            withAnimation(stepSpring) { session.flow = flow }
        }
    }

    // MARK: Keyboard

    /// Return continues, Esc skips, ← → change the choice, ↑ ↓ pick the row on steps with two.
    /// Only this window's keys, and never ones with ⌘, so menu shortcuts keep working.
    private func installKeys() {
        removeKeys()
        let session = session, settings = settings, store = store
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak store] event in
            guard let store, event.window === store.window, !event.modifierFlags.contains(.command) else { return event }
            let handled = MainActor.assumeIsolated {
                Self.handleKey(event.keyCode, session: session, settings: settings, store: store)
            }
            return handled ? nil : event
        }
    }

    private func removeKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    @MainActor
    static func handleKey(_ code: UInt16, session: FirstRunSession, settings: BrowserSettings, store: TabStore) -> Bool {
        guard !settings.finishedFirstRun else { return false }
        switch code {
        case 36, 76: // Return, Enter
            advance(session: session, settings: settings, store: store)
        case 53: // Esc
            withAnimation(.easeInOut(duration: 0.35)) { FirstRunFlow.skip(settings) }
        case 123, 124: // ← →
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                session.flow.nudge(settings, by: code == 123 ? -1 : 1)
            }
        case 125, 126: // ↓ ↑
            withAnimation(.easeOut(duration: 0.15)) { session.flow.moveRow(by: code == 126 ? -1 : 1) }
        default:
            break
        }
        // Every other key stops here too: nothing behind the questions should get typing.
        return true
    }
}

// MARK: - Pieces

/// The step's title in the title font, and a line under it. The title re-renders with a soft
/// crossfade when the title font changes, so picking a font shows on the question itself.
private struct StepHeading: View {
    @Environment(\.theme) private var theme
    let step: FirstRunFlow.Step

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LiveTitle(text: step.title, size: 44)
            Text(step.subtitle)
                .font(theme.ui(15))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LiveTitle: View {
    @Environment(\.theme) private var theme
    let text: String
    let size: CGFloat

    var body: some View {
        let face = theme.spec.fonts.display
        ZStack {
            Text(text)
                .font(theme.display(size))
                .foregroundStyle(theme.text)
                .tracking(-0.4)
                .id(face)
                .transition(.blurFade)
        }
        .animation(.easeOut(duration: 0.32), value: face)
    }
}

/// A card that is one choice of several. The picked one gets a lavender rim and glow.
private struct ChoiceCard<Content: View>: View {
    @Environment(\.theme) private var theme
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content(selected)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(theme.cardShape)
        }
        .buttonStyle(PressStyle())
        .background {
            ZStack {
                theme.cardShape.fill(selected ? theme.accentInk.opacity(0.07) : hovering ? theme.cardHover : theme.card)
                // The glow: a soft blurred rim just outside the card.
                theme.cardShape
                    .stroke(theme.accentInk, lineWidth: 6)
                    .blur(radius: 14)
                    .opacity(selected ? 0.4 : 0)
            }
        }
        .overlay {
            theme.cardShape.strokeBorder(selected ? theme.accentInk : hovering ? theme.strokeStrong : theme.stroke,
                                         lineWidth: selected ? 1.5 : 1)
        }
        .overlay(alignment: .topTrailing) {
            if selected {
                Icon(.check, size: 13)
                    .foregroundStyle(theme.accentInk)
                    .padding(12)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

private struct CardCaption: View {
    @Environment(\.theme) private var theme
    let title: String
    let detail: String?
    var large = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(theme.ui(large ? 17 : TypeScale.title, .medium))
                .foregroundStyle(theme.text)
            if let detail {
                Text(detail)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
        .padding(.top, large ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row of font cards: "Aa" and the face's name, drawn in that face.
private struct FontRow<Preset: Identifiable & Hashable>: View {
    @Environment(\.theme) private var theme
    let label: String
    let active: Bool
    let presets: [Preset]
    let selected: Preset?
    let font: KeyPath<Preset, FontChoice>
    let name: KeyPath<Preset, String>
    let sample: (Preset) -> String?
    let sampleSize: CGFloat
    let choose: (Preset) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label)
                .font(theme.ui(TypeScale.footnote, .medium))
                .foregroundStyle(active ? theme.textSecondary : theme.textTertiary)
            HStack(spacing: 16) {
                ForEach(presets) { preset in
                    let face = preset[keyPath: font]
                    ChoiceCard(selected: preset == selected) { choose(preset) } content: { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Aa")
                                .font(theme.font(face, sampleSize))
                                .foregroundStyle(theme.text)
                                .frame(height: 44, alignment: .bottomLeading)
                            Text(preset[keyPath: name])
                                .font(theme.font(face, TypeScale.callout, .medium))
                                .foregroundStyle(theme.text)
                            if let line = sample(preset) {
                                Text(line)
                                    .font(theme.font(face, TypeScale.footnote))
                                    .foregroundStyle(theme.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(18)
                    }
                }
            }
        }
    }
}

/// Thin segments, one per question. The current one is longer and lit; nothing is numbered.
private struct ProgressTicks: View {
    @Environment(\.theme) private var theme
    let count: Int
    /// 1-based; 0 lights none.
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...count, id: \.self) { i in
                Rectangle()
                    .fill(i == current ? theme.accentInk : i < current ? theme.accentInk.opacity(0.45) : theme.strokeStrong)
                    .frame(width: i == current ? 28 : 14, height: 2)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: current)
        .accessibilityElement()
        .accessibilityLabel("Question \(current) of \(count)")
    }
}

/// Continue (primary, lavender) and Back (secondary): the settings buttons' family, a size up.
private struct FirstRunButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    let kind: Kind
    var returnHint = false

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind, returnHint: returnHint)
    }

    private struct StyledButton: View {
        @Environment(\.theme) private var theme
        let configuration: Configuration
        let kind: Kind
        let returnHint: Bool
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 8) {
                configuration.label
                if returnHint {
                    Text("↩").opacity(0.55)
                }
            }
            .font(theme.ui(TypeScale.callout, .medium))
            .foregroundStyle(kind == .primary ? theme.window : hovering ? theme.text : theme.textSecondary)
            .padding(.horizontal, 20)
            .frame(height: 40)
            .background {
                if kind == .primary {
                    ZStack {
                        theme.controlShape
                            .fill(theme.accentInk)
                            .blur(radius: 16)
                            .opacity(hovering ? 0.45 : 0.2)
                        theme.controlShape.fill(theme.glowDiagonal)
                        theme.controlShape.fill(Color.white.opacity(hovering ? 0.1 : 0))
                    }
                } else {
                    theme.controlShape.fill(hovering ? theme.surfaceRaised : theme.surface)
                }
            }
            .overlay(theme.controlShape.strokeBorder(kind == .secondary ? theme.strokeStrong : .clear))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
        }
    }
}

/// A small text button for leaving: "Skip".
private struct QuietButton: View {
    @Environment(\.theme) private var theme
    let title: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(theme.ui(TypeScale.body))
                .foregroundStyle(hovering ? theme.text : theme.textTertiary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(theme.controlShape.fill(hovering ? theme.surfaceRaised : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

// MARK: - Backdrop

/// True black in the middle, thinning toward the edges so the browser shows faintly behind: the
/// tab strip or rail moves there as the person picks. A lavender horizon rises on the welcome.
private struct FirstRunBackdrop: View {
    @Environment(\.theme) private var theme
    let step: FirstRunFlow.Step

    /// How dark the edges are. Lighter on the tabs question, so the tab layout is easy to see.
    private var edge: Double {
        switch step {
        case .welcome: 0.94
        case .tabs: 0.62
        default: 0.8
        }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Color.black.opacity(edge)
                EllipticalGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.5),
                                          .init(color: .black.opacity(0), location: 1)],
                                   center: .center, startRadiusFraction: 0, endRadiusFraction: 0.72)
                Horizon(size: size, raised: step == .welcome, ink: theme.accentInk)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: step)
        .allowsHitTesting(false)
    }
}

/// The rim of a huge dark sphere at the bottom of the screen, lit in lavender.
private struct Horizon: View {
    let size: CGSize
    let raised: Bool
    let ink: Color

    var body: some View {
        let width = max(size.width * 1.5, 1200)
        let height = width * 0.42
        // How far the crest sits above the bottom edge.
        let crest = raised ? size.height * 0.24 : -18
        let rim = LinearGradient(stops: [
            .init(color: ink.opacity(0), location: 0.12),
            .init(color: ink, location: 0.5),
            .init(color: ink.opacity(0), location: 0.88),
        ], startPoint: .leading, endPoint: .trailing)
        ZStack {
            // Light spilling up from the rim.
            Ellipse()
                .fill(RadialGradient(colors: [ink.opacity(0.16), ink.opacity(0)], center: .top,
                                     startRadius: 0, endRadius: height * 0.55))
                .frame(width: width * 0.7, height: height * 0.5)
                .offset(y: -height * 0.25)
                .blur(radius: 30)
            Ellipse()
                .fill(Color.black)
                .frame(width: width, height: height)
            Ellipse()
                .stroke(rim, lineWidth: 6)
                .frame(width: width, height: height)
                .blur(radius: 12)
                .opacity(0.7)
            Ellipse()
                .stroke(rim, lineWidth: 1)
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .position(x: size.width / 2, y: size.height - crest + height / 2)
        .opacity(raised ? 1 : 0.55)
    }
}

// MARK: - Drawings

/// A wireframe of a browser window with its tabs on top or down the side.
private struct TabsWireframe: View {
    @Environment(\.theme) private var theme
    let placement: TabPlacement
    let active: Bool

    private var ink: Color { active ? theme.accentInk : theme.textTertiary }
    private var piece: RoundedRectangle { RoundedRectangle(cornerRadius: min(theme.radius.control * 0.5, 3), style: .continuous) }

    var body: some View {
        let frame = RoundedRectangle(cornerRadius: min(theme.radius.card * 0.8, 8), style: .continuous)
        VStack(spacing: 0) {
            if placement == .top {
                topLayout
            } else {
                sideLayout
            }
        }
        .frame(maxWidth: 260)
        .background(frame.fill(Color.black))
        .clipShape(frame)
        .overlay(frame.strokeBorder(ink.opacity(active ? 0.7 : 0.4)))
        .animation(.easeOut(duration: 0.2), value: active)
    }

    private var lights: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in Circle().fill(ink.opacity(0.35)).frame(width: 4, height: 4) }
        }
    }

    private var addressBar: some View {
        piece.fill(ink.opacity(0.12)).overlay(piece.strokeBorder(ink.opacity(0.25))).frame(height: 9)
    }

    private func page(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(0..<lines, id: \.self) { i in
                piece.fill(ink.opacity(0.14)).frame(width: [90, 120, 70, 104, 60][i % 5], height: 3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var topLayout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                lights.padding(.trailing, 4)
                ForEach(0..<3, id: \.self) { i in
                    piece.fill(i == 0 ? ink.opacity(0.4) : ink.opacity(0.1))
                        .overlay(piece.strokeBorder(ink.opacity(i == 0 ? 0.6 : 0.2)))
                        .frame(width: 34, height: 11)
                }
                Spacer(minLength: 0)
            }
            addressBar
            page(lines: 5).padding(.top, 6)
        }
        .padding(10)
    }

    private var sideLayout: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                lights.padding(.bottom, 4)
                ForEach(0..<4, id: \.self) { i in
                    HStack(spacing: 5) {
                        piece.fill(ink.opacity(i == 0 ? 0.6 : 0.25)).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2.5) {
                            piece.fill(ink.opacity(i == 0 ? 0.6 : 0.3)).frame(width: [34, 28, 38, 24][i], height: 3)
                            piece.fill(ink.opacity(i == 0 ? 0.35 : 0.15)).frame(width: [24, 20, 26, 16][i], height: 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
                    .background(piece.fill(i == 0 ? ink.opacity(0.14) : .clear))
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 76)
            .frame(maxHeight: .infinity)
            Rectangle().fill(ink.opacity(0.25)).frame(width: 1)
            VStack(alignment: .leading, spacing: 8) {
                addressBar
                page(lines: 5).padding(.top, 6)
            }
            .padding(10)
        }
    }
}

/// A button, a switch and a card drawn at one corner preset's radii.
private struct CornerSample: View {
    @Environment(\.theme) private var theme
    let radius: Double
    let active: Bool

    var body: some View {
        let r = ThemeTokens.Radii(base: CGFloat(radius))
        let control = RoundedRectangle(cornerRadius: r.control, style: .continuous)
        let card = RoundedRectangle(cornerRadius: r.card, style: .continuous)
        let track = RoundedRectangle(cornerRadius: min(r.control * 1.5, 10), style: .continuous)
        let knob = RoundedRectangle(cornerRadius: max(min(r.control * 1.5, 10) - 3, 0), style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Open")
                    .font(theme.ui(TypeScale.caption, .medium))
                    .foregroundStyle(theme.window)
                    .padding(.horizontal, 14)
                    .frame(height: 24)
                    .background(control.fill(theme.glowDiagonal))
                ZStack(alignment: .trailing) {
                    track.fill(theme.glowDiagonal)
                    knob.fill(theme.window).frame(width: 14, height: 14).padding(3)
                }
                .frame(width: 38, height: 20)
            }
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: r.control * 0.5).fill(theme.textSecondary.opacity(0.5)).frame(width: 64, height: 4)
                RoundedRectangle(cornerRadius: r.control * 0.5).fill(theme.textTertiary.opacity(0.35)).frame(width: 92, height: 3)
                RoundedRectangle(cornerRadius: r.control * 0.5).fill(theme.textTertiary.opacity(0.35)).frame(width: 78, height: 3)
            }
            .padding(12)
            .frame(width: 128, alignment: .leading)
            .background(card.fill(theme.surfaceRaised))
            .overlay(card.strokeBorder(active ? theme.accentInk.opacity(0.5) : theme.strokeStrong))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A small live sketch of the new tab with the sections that are on.
private struct NewTabSketch: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings

    private var tile: CGFloat {
        switch settings.shortcutSize {
        case .small: 16
        case .medium: 21
        case .large: 28
        }
    }

    var body: some View {
        let piece = RoundedRectangle(cornerRadius: min(theme.radius.control * 0.6, 4), style: .continuous)
        VStack(spacing: 14) {
            if settings.showStartClock {
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(theme.display(30))
                        .foregroundStyle(theme.text)
                }
                .transition(.blurFade)
            }
            if settings.showStartSearch {
                HStack(spacing: 6) {
                    Icon(.search, size: 10).foregroundStyle(theme.textTertiary)
                    piece.fill(theme.textTertiary.opacity(0.3)).frame(width: 70, height: 3)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(width: 200, height: 28)
                .background(piece.fill(theme.surface))
                .overlay(piece.strokeBorder(theme.strokeStrong))
                .transition(.blurFade)
            }
            if settings.showStartShortcuts {
                HStack(spacing: tile * 0.45) {
                    ForEach(0..<5, id: \.self) { _ in
                        piece.fill(theme.surfaceRaised).overlay(piece.strokeBorder(theme.strokeStrong))
                            .frame(width: tile, height: tile)
                    }
                }
                .transition(.blurFade)
            }
            if settings.showStartRecents {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: 6) {
                            piece.fill(theme.textTertiary.opacity(0.35)).frame(width: 6, height: 6)
                            piece.fill(theme.textTertiary.opacity(0.3)).frame(width: [96, 120, 80][i], height: 3)
                        }
                    }
                }
                .frame(width: 200, alignment: .leading)
                .transition(.blurFade)
            }
            if !settings.showStartClock && !settings.showStartSearch && !settings.showStartShortcuts && !settings.showStartRecents {
                Text("A blank page")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .transition(.opacity)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

// MARK: - Transitions

private struct BlurSlide: ViewModifier {
    var x: CGFloat
    var blur: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.offset(x: x).blur(radius: blur).opacity(opacity)
    }
}

private extension AnyTransition {
    /// Slides a little way while sharpening into place.
    static func blurSlide(x: CGFloat) -> AnyTransition {
        .modifier(active: BlurSlide(x: x, blur: 10, opacity: 0), identity: BlurSlide(x: 0, blur: 0, opacity: 1))
    }

    static var blurFade: AnyTransition {
        .modifier(active: BlurSlide(x: 0, blur: 6, opacity: 0), identity: BlurSlide(x: 0, blur: 0, opacity: 1))
    }
}
