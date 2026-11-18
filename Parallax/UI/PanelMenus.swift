import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One row in the column's menus: icon, title, an optional badge, and a trailing mark.
struct PanelMenuRow<Trailing: View>: View {
    var icon: PanelMenuIcon?
    let title: String
    var badge: String?
    var dimmed = false
    var isEnabled = true
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon {
                    icon.view
                        .foregroundStyle(dimmed ? Theme.textTertiary : (hovering ? Theme.text : Theme.textSecondary))
                        .frame(width: 20, height: 20)
                }
                Text(title)
                    .font(.ui(TypeScale.callout))
                    .foregroundStyle(dimmed ? Theme.textTertiary : Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let badge {
                    Text(badge)
                        .font(.ui(TypeScale.caption, .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Capsule().fill(Theme.surfaceHover))
                        .fixedSize()
                }
                Spacer(minLength: Theme.Space.s)
                trailing()
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Theme.cardShape.fill(hovering && isEnabled ? Theme.surfaceHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .accessibilityLabel(badge.map { "\(title), \($0)" } ?? title)
    }
}

extension PanelMenuRow where Trailing == EmptyView {
    init(icon: PanelMenuIcon? = nil, title: String, badge: String? = nil, dimmed: Bool = false,
         isEnabled: Bool = true, action: @escaping () -> Void) {
        self.init(icon: icon, title: title, badge: badge, dimmed: dimmed, isEnabled: isEnabled, action: action) { EmptyView() }
    }
}

/// A Lucide icon, or the Grok mark for Grok models.
enum PanelMenuIcon {
    case lucide(Lucide)
    case grok

    @ViewBuilder var view: some View {
        switch self {
        case .lucide(let symbol): Icon(symbol, size: 18)
        case .grok:
            Image("GrokMark").resizable().renderingMode(.template).scaledToFit().frame(width: 16, height: 16)
        }
    }

    static func backend(_ id: String) -> PanelMenuIcon {
        switch id {
        case "grok": .grok
        case "claude": .lucide(.asterisk)
        case "codex": .lucide(.code)
        case "cursor": .lucide(.terminal)
        default: .lucide(.laptop)
        }
    }
}

// MARK: Add menu

/// The + menu: rises above the box inside the composer's card, like Comet's.
struct PanelPlusMenu: View {
    let store: TabStore
    @ObservedObject var panel: AssistantSession
    @ObservedObject var tab: BrowserTab

    private var onPage: Bool { !tab.isStartPage && tab.displayURL?.host() != nil }

    /// Other open web pages, which "@" attaches to the message as an accessibility tree.
    private var otherTabs: [BrowserTab] {
        Array(store.tabs.filter { $0.id != tab.id && !$0.isStartPage && $0.displayURL?.host() != nil }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelMenuRow(icon: .lucide(.paperclip), title: "Add images and files") {
                panel.openMenu = nil
                pickFiles()
            }
            PanelMenuRow(icon: .lucide(.focus), title: "Screenshot", dimmed: !onPage, isEnabled: onPage) {
                panel.openMenu = nil
                store.attachPageScreenshot()
            }
            ForEach(otherTabs, id: \.id) { other in
                PanelMenuRow(icon: .lucide(.link), title: "@ " + String(other.displayTitle.prefix(48))) {
                    panel.openMenu = nil
                    store.attachTab(other)
                }
            }
            if panel.isSharing(tab) {
                PanelMenuRow(icon: .lucide(.appWindow), title: "Stop sharing this tab") {
                    panel.openMenu = nil
                    panel.stopSharing()
                }
            } else {
                PanelMenuRow(icon: .lucide(.appWindow), title: "Share this tab", dimmed: !onPage, isEnabled: onPage) {
                    panel.openMenu = nil
                    panel.shareTab(tab)
                }
            }
        }
    }

    private func pickFiles() {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        open.canChooseFiles = true
        open.allowedContentTypes = PanelAttachments.openTypes
        open.message = "Images go to the model as pictures; text files and PDFs as text."
        open.prompt = "Attach"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            panel.attach(urls: open.urls)
        }
        if let window = store.window { open.beginSheetModal(for: window, completionHandler: finish) } else { open.begin(completionHandler: finish) }
    }
}

// MARK: Model picker

/// Every model the column can use, across Grok, Claude, and a local server. Picking a model on
/// another backend switches to it. Backends that aren't installed or checked show a lock.
struct PanelModelButton: View {
    let store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    @State private var hovering = false

    private var open: Binding<Bool> {
        Binding(get: { panel.openMenu == .models },
                set: { if !$0 && panel.openMenu == .models { panel.openMenu = nil } })
    }

    var body: some View {
        Button { panel.openMenu = panel.openMenu == .models ? nil : .models } label: {
            HStack(spacing: 6) {
                PanelMenuIcon.backend(settings.assistantBackend).view
                    .frame(width: 18, height: 18)
                // Shrinks with a trailing ellipsis when the column is narrow, instead of pushing
                // the composer wider than the card.
                Text(chipLabel)
                    .font(.ui(TypeScale.footnote, .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(hovering || open.wrappedValue ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: 38)
            .background(Theme.controlShape.fill(open.wrappedValue ? Theme.surfaceHover : (hovering ? Theme.surface : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("Model: \(currentLabel)")
        .windowPopup(isPresented: open, alignment: .trailing, edge: .above) {
            PanelModelList(store: store, settings: settings, panel: panel)
        }
    }

    /// "Opus · High", "4.7 · Low", "qwen3.5:2b · Off": the model and effort the next message uses.
    private var chipLabel: String {
        let backend = settings.assistantBackend
        if backend == "local" {
            let name = settings.assistantLocalModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let short = name.count > 14 ? String(name.prefix(13)) + "…" : name
            return "\(short.isEmpty ? "Local" : short) · \(LocalLaunch.effortLabel(panel.localEffort, model: name))"
        }
        let model = PanelLaunch.modelLabel(backend, panel.launchModel)
        let shortModel = model == "Default" ? panel.connectedName : (model.count > 14 ? String(model.prefix(13)) + "…" : model)
        guard PanelLaunch.hasEffort(backend) else { return shortModel }
        return "\(shortModel) · \(PanelLaunch.effortLabel(backend, panel.launchEffort, model: panel.effortModel))"
    }

    private var currentLabel: String {
        PanelModelList.entries(panel: panel, settings: settings).first(where: \.selected)?.title ?? panel.connectedName
    }

    private var help: String {
        let destination = panel.destination.map { $0.onDevice ? "Runs on this Mac" : "Sent to \($0.label.replacingOccurrences(of: "Cloud: ", with: ""))" } ?? ""
        return destination.isEmpty ? "Model: \(currentLabel)" : "Model: \(currentLabel) · \(destination)"
    }
}

struct PanelModelList: View {
    let store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession

    struct Entry: Identifiable {
        var id: String { "\(backend)/\(model)" }
        var backend: String
        var model: String
        var title: String
        var badge: String?
        var available: Bool
        var selected: Bool
        /// Why a locked row is locked, shown as its tooltip.
        var hint = "Not set up on this Mac. Set it up in Settings › General."
    }

    static func entries(panel: AssistantSession, settings: BrowserSettings) -> [Entry] {
        let backend = settings.assistantBackend
        // Only CLIs that are installed and signed in, plus the one in use (so its rows say where you are).
        let shows = { (id: String) in panel.canUse(id) || id == backend && !panel.status.path(id).isEmpty }
        let grokFound = shows("grok")
        let claudeFound = shows("claude")
        var list: [Entry] = !grokFound ? [] : GrokLaunch.models.map { choice in
            Entry(backend: "grok", model: choice.id, title: "Grok \(choice.label)", badge: nil, available: grokFound,
                  selected: backend == "grok" && settings.assistantGrokModel == choice.id)
        }
        if claudeFound { list += ClaudeLaunch.models.map { choice in
            Entry(backend: "claude", model: choice.id,
                  title: choice.id == ClaudeLaunch.defaultModel ? "Claude" : "Claude \(choice.label)",
                  badge: choice.id == ClaudeLaunch.defaultModel ? "Default" : nil, available: claudeFound,
                  selected: backend == "claude" && settings.assistantClaudeModel == choice.id)
        } }
        let codexFound = shows("codex")
        if codexFound { list += CodexLaunch.models.map { choice in
            let isDefault = choice.id == CodexLaunch.defaultModel
            return Entry(backend: "codex", model: choice.id, title: isDefault ? "Codex" : choice.label,
                         badge: isDefault ? "Default" : nil, available: codexFound,
                         selected: backend == "codex" && settings.assistantCodexModel == choice.id)
        } }
        let cursorFound = shows("cursor")
        let cursorModels = CursorLaunch.models
        let shown = cursorModels.prefix(CursorLaunch.menuLimit + 1)
            + cursorModels.dropFirst(CursorLaunch.menuLimit + 1).filter { $0.id == settings.assistantCursorModel }
        if cursorFound { list += shown.map { choice in
            let isDefault = choice.id == CursorLaunch.defaultModel
            return Entry(backend: "cursor", model: choice.id, title: isDefault ? "Cursor" : "Cursor \(choice.label)",
                         badge: isDefault ? "Default" : nil, available: cursorFound,
                         selected: backend == "cursor" && settings.assistantCursorModel == choice.id)
        } }
        list += localEntries(panel: panel, settings: settings)
        return list
    }

    /// One row for each model the local server (Ollama) lists, or one locked row that says what's missing.
    static func localEntries(panel: AssistantSession, settings: BrowserSettings) -> [Entry] {
        let backend = settings.assistantBackend
        let localName = settings.assistantLocalModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let listed = panel.localFound ? panel.status.localModels : []
        if !listed.isEmpty {
            var rows = listed.map { name in
                Entry(backend: "local", model: name, title: name, badge: "On-device", available: true,
                      selected: backend == "local" && localName == name)
            }
            // A model typed in Settings that the server doesn't list stays pickable while it's in use.
            if backend == "local", !localName.isEmpty, !listed.contains(localName) {
                rows.append(Entry(backend: "local", model: localName, title: localName, badge: "On-device",
                                  available: true, selected: true))
            }
            return rows
        }
        let state = panel.localMenuState
        let available = panel.localReady || backend == "local"
        return [Entry(backend: "local", model: localName, title: localName.isEmpty ? "Local model" : localName,
                      badge: available ? "On-device" : state.badge, available: available,
                      selected: backend == "local", hint: state.hint)]
    }

    /// The backends in menu order, each with its rows. A CLI that isn't signed in has none.
    private var groups: [(backend: String, rows: [Entry])] {
        let all = Self.entries(panel: panel, settings: settings)
        return (AssistantCLI.all.map(\.id) + ["local"]).compactMap { backend in
            let rows = all.filter { $0.backend == backend }
            return rows.isEmpty ? nil : (backend, rows)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            manageRow
                .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.backend) { group in
                        groupHeader(group.backend)
                        ForEach(group.rows) { entry in row(entry) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 520)
            .fixedSize(horizontal: false, vertical: true)
            if let hint = localHint {
                Text(hint)
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 44).padding(.trailing, 12).padding(.bottom, 4)
            }
            if panel.localStartable && !panel.status.localProbing {
                PanelMenuRow(icon: .backend("local"), title: "Start Ollama") {
                    panel.startLocal()
                } trailing: {
                    Icon(.arrowRight, size: 14)
                }
                .help("Open Ollama in the background, then list its models")
            }
            if let hidden = signedOutNote {
                Text(hidden)
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 2)
            }
        }
        .padding(8)
        .frame(width: 340)
        .onAppear {
            panel.refreshLocal()
            panel.refreshSignIn()
        }
    }

    private func row(_ entry: Entry) -> some View {
        PanelMenuRow(icon: .backend(entry.backend), title: entry.title, badge: entry.badge,
                     dimmed: !entry.available, isEnabled: entry.available) {
            panel.openMenu = nil
            panel.choose(backend: entry.backend, model: entry.model)
        } trailing: {
            if !entry.available {
                Icon(.lock, size: 16)
            } else if entry.selected {
                Icon(.check, size: 16).foregroundStyle(Theme.accentInk)
            }
        }
        .help(entry.available ? "" : entry.hint)
    }

    /// The CLI's name, and its own Reasoning menu: each CLI keeps its effort.
    private func groupHeader(_ backend: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text(backend == "local" ? "Local" : (AssistantCLI.info(backend)?.name ?? backend))
                .spaceLabel(9.5, tracking: 1.8, weight: .medium)
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: Theme.Space.s)
            if PanelLaunch.hasEffort(backend) && (backend != "local" || panel.localReady || settings.assistantBackend == "local") {
                effortMenu(backend)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    /// Codex and Cursor are found on this Mac but not signed in: say why they aren't listed.
    private var signedOutNote: String? {
        let names = AssistantCLI.all.filter { panel.needsSignIn($0.id) && $0.id != settings.assistantBackend }.map(\.short)
        guard !names.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: names)
        return "\(list) \(names.count == 1 ? "isn’t" : "aren’t") signed in, so \(names.count == 1 ? "it isn’t" : "they aren’t") listed. Sign in in Terminal and reopen this menu."
    }

    /// Under a locked local row: what to do so a local model shows up.
    private var localHint: String? {
        let rows = Self.localEntries(panel: panel, settings: settings)
        guard rows.count == 1, let row = rows.first, !row.available, !row.hint.isEmpty else { return nil }
        return row.hint
    }

    /// Comet puts a banner on top of this list; here it leads to the assistant settings.
    private var manageRow: some View {
        Button {
            panel.openMenu = nil
            store.showSettings(.general)
        } label: {
            HStack {
                Text("Manage assistants")
                    .font(.ui(TypeScale.callout, .medium))
                    .foregroundStyle(Theme.text)
                Spacer()
                Icon(.arrowRight, size: 16)
                    .foregroundStyle(Theme.accentInk)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Theme.cardShape.fill(Theme.surfaceRaised))
            .overlay(Theme.cardShape.strokeBorder(Theme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func effortMenu(_ backend: String) -> some View {
        let model = panel.effortModel(for: backend)
        let current = panel.effort(for: backend)
        return Menu {
            Section("Reasoning") {
                ForEach(PanelLaunch.efforts(backend, model: model)) { choice in
                    Button {
                        panel.setEffort(choice.id, backend: backend)
                    } label: {
                        if choice.id == current {
                            Label(choice.label, icon: .check)
                        } else {
                            Text(choice.label)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Icon(.gauge, size: 12)
                Text(PanelLaunch.effortLabel(backend, current, model: model))
                Icon(.chevronDown, size: 10)
            }
            .font(.ui(TypeScale.footnote, .medium))
            .foregroundStyle(Theme.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(backend == "local" ? "Thinking for the local model. Off answers much faster."
              : "Reasoning effort for \(AssistantCLI.info(backend)?.short ?? backend)")
    }
}

// MARK: Sessions

/// The header's ⋯: the latest threads, and View all for the full list.
struct PanelSessionsButton: View {
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    let showAll: () -> Void
    let copyThread: (() -> Void)?
    @State private var hovering = false

    private var open: Binding<Bool> {
        Binding(get: { panel.openMenu == .sessions },
                set: { if !$0 && panel.openMenu == .sessions { panel.openMenu = nil } })
    }

    var body: some View {
        Button { panel.openMenu = panel.openMenu == .sessions ? nil : .sessions } label: {
            Icon(.ellipsis, size: 20)
                .foregroundStyle(hovering || open.wrappedValue ? Theme.text : Theme.textSecondary)
                .frame(width: 40, height: 36)
                .background(Theme.cardShape.fill(open.wrappedValue ? Theme.surfaceRaised : (hovering ? Theme.surface : .clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Threads")
        .accessibilityLabel("Threads")
        .windowPopup(isPresented: open, alignment: .trailing) {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 2) {
            let recent = Array(settings.assistantChats.prefix(5))
            if recent.isEmpty {
                Text("Threads you have with the assistant show up here.")
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            ForEach(recent) { chat in
                PanelMenuRow(title: chat.title) {
                    panel.openMenu = nil
                    panel.openChat(chat.id)
                }
                .help(chat.title)
            }
            if !recent.isEmpty {
                PanelMenuRow(title: "View all…", dimmed: true) {
                    panel.openMenu = nil
                    showAll()
                }
            }
            if let copyThread {
                Rectangle().fill(Theme.stroke).frame(height: 1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                PanelMenuRow(icon: .lucide(.copy), title: "Copy thread") {
                    panel.openMenu = nil
                    copyThread()
                }
            }
        }
        .padding(8)
        .frame(width: 300)
    }
}
