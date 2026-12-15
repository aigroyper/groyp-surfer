import SwiftUI

/// Shown in the assistant column until a backend is connected: a cloud CLI, or a local server.
/// Each card says where messages would go, so the cloud/local difference is visible before connecting.
struct PanelBackendPicker: View {
    @Environment(\.theme) private var theme
    @ObservedObject var panel: AssistantSession
    @ObservedObject var settings: BrowserSettings

    /// The backends the column can connect to, in the order the picker shows them.
    static let backends: [(id: String, name: String)] =
        AssistantCLI.all.map { ($0.id, $0.name) } + [("local", "Local model")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: theme.space.s) {
                    Text("Connect an assistant")
                        .font(theme.display(18))
                        .labelCase(tracking: 2.6)
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("Runs on this Mac · Choose where messages go")
                        .spaceLabel(9.5, tracking: 1.6, weight: .medium)
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.bottom, theme.space.s)
                PanelSectionRule(title: "Backends", count: Self.backends.count)
                if panel.status.hookMissing {
                    Text(panel.status.detail)
                        .font(theme.ui(TypeScale.body))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(AssistantCLI.all, id: \.id) { cli in
                    backendCard(name: cli.name, where: cli.destination, backend: cli.id, path: panel.status.path(cli.id),
                                install: cli.install)
                }
                localCard
            }
            .padding(theme.space.l)
        }
        // Ollama may have started since the last look; a quick check makes Connect ready without a click.
        .onAppear {
            panel.refreshLocal()
            panel.refreshSignIn()
        }
    }

    private func signIn(_ backend: String) -> String {
        switch backend {
        case "codex": "Run codex login in Terminal, then come back."
        case "cursor": "Run cursor-agent login in Terminal, then come back."
        case "claude": "Run claude in Terminal and sign in, then come back."
        default: "Run grok login in Terminal, then come back."
        }
    }

    private func backendCard(name: String, where destination: String, backend: String, path: String,
                             install: String) -> some View {
        let signedOut = panel.needsSignIn(backend)
        return VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(theme.display(13)).labelCase(tracking: 1.8).foregroundStyle(theme.text)
                    HStack(spacing: theme.space.xs) {
                        Text(path.isEmpty ? "Not found" : (signedOut ? "Not signed in" : "Found"))
                            .foregroundStyle(path.isEmpty || signedOut ? theme.textTertiary : theme.success)
                        Text("·").foregroundStyle(theme.textTertiary)
                        Label(destination, icon: .cloud)
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .font(theme.ui(TypeScale.footnote))
                }
                Spacer(minLength: theme.space.s)
                Button("Connect") { panel.connect(backend) }
                    .buttonStyle(PanelPillStyle(filled: !path.isEmpty && !signedOut))
                    .disabled(path.isEmpty || signedOut)
            }
            if signedOut {
                Text(signIn(backend))
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if !path.isEmpty {
                Text(shortPath(path))
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(install)
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.cardShape.fill(theme.card))
        .overlay(theme.cardShape.strokeBorder(theme.cardStroke))
    }

    private var localCard: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Local model").font(theme.display(13)).labelCase(tracking: 1.8).foregroundStyle(theme.text)
                    Text(panel.localChecked && !panel.localFound ? panel.localStatusText : panel.localBadge)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(panel.localFound ? theme.success : theme.textTertiary)
                        .lineLimit(2)
                    Label("On-device", icon: .laptop)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer(minLength: theme.space.s)
                if panel.localStartable {
                    Button("Start") { panel.startLocal() }
                        .buttonStyle(PanelPillStyle(filled: true))
                        .disabled(panel.status.localProbing)
                        .help("Open Ollama in the background")
                } else {
                    Button("Check") { panel.checkLocal() }
                        .buttonStyle(PanelPillStyle(filled: true))
                }
                Button("Connect") { panel.connect("local") }
                    .buttonStyle(PanelPillStyle(filled: panel.localReady))
                    .disabled(!panel.localReady)
            }
            LocalPresetPicker(endpoint: $settings.assistantLocalURL) { panel.checkLocal() }
            localField(BrowserSettings.defaultLocalEndpoint, text: $settings.assistantLocalURL, mono: true)
            localField("Model name", text: $settings.assistantLocalModel, mono: true)
            localField("API key, if the server asks", text: $settings.assistantLocalKey, secure: true)
            if panel.localFound && !panel.status.localModels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(panel.status.localModels, id: \.self) { name in
                            Button(name) { settings.assistantLocalModel = name }
                                .buttonStyle(.plain)
                                .font(theme.dataMono(TypeScale.caption))
                                .foregroundStyle(settings.assistantLocalModel == name ? theme.text : theme.textTertiary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.cardShape.fill(theme.card))
        .overlay(theme.cardShape.strokeBorder(theme.cardStroke))
    }

    private func localField(_ placeholder: String, text: Binding<String>, mono: Bool = false, secure: Bool = false) -> some View {
        Group {
            if secure {
                SecureField("", text: text, prompt: Text(placeholder).foregroundStyle(theme.textTertiary))
            } else {
                TextField("", text: text, prompt: Text(placeholder).foregroundStyle(theme.textTertiary))
            }
        }
        .textFieldStyle(.plain)
        .font(mono ? theme.dataMono(TypeScale.footnote) : theme.ui(TypeScale.body))
        .foregroundStyle(theme.text)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(theme.controlShape.fill(theme.window))
        .overlay(theme.controlShape.strokeBorder(theme.stroke))
        .accessibilityLabel(placeholder)
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}
