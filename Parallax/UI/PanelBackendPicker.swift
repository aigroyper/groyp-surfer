import SwiftUI

/// Shown in the assistant column until a backend is connected: a cloud CLI, or a local server.
/// Each card says where messages would go, so the cloud/local difference is visible before connecting.
struct PanelBackendPicker: View {
    @ObservedObject var panel: AssistantSession
    @ObservedObject var settings: BrowserSettings

    /// The backends the column can connect to, in the order the picker shows them.
    static let backends: [(id: String, name: String)] =
        AssistantCLI.all.map { ($0.id, $0.name) } + [("local", "Local model")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text("Connect an assistant")
                        .font(.display(18))
                        .labelCase(tracking: 2.6)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("Runs on this Mac · Choose where messages go")
                        .spaceLabel(9.5, tracking: 1.6, weight: .medium)
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.bottom, Theme.Space.s)
                PanelSectionRule(title: "Backends", count: Self.backends.count)
                if panel.status.hookMissing {
                    Text(panel.status.detail)
                        .font(.ui(TypeScale.body))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(AssistantCLI.all, id: \.id) { cli in
                    backendCard(name: cli.name, where: cli.destination, backend: cli.id, path: panel.status.path(cli.id),
                                install: cli.install)
                }
                localCard
            }
            .padding(Theme.Space.l)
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
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.display(13)).labelCase(tracking: 1.8).foregroundStyle(Theme.text)
                    HStack(spacing: Theme.Space.xs) {
                        Text(path.isEmpty ? "Not found" : (signedOut ? "Not signed in" : "Found"))
                            .foregroundStyle(path.isEmpty || signedOut ? Theme.textTertiary : Theme.success)
                        Text("·").foregroundStyle(Theme.textTertiary)
                        Label(destination, icon: .cloud)
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .font(.ui(TypeScale.footnote))
                }
                Spacer(minLength: Theme.Space.s)
                Button("Connect") { panel.connect(backend) }
                    .buttonStyle(PanelPillStyle(filled: !path.isEmpty && !signedOut))
                    .disabled(path.isEmpty || signedOut)
            }
            if signedOut {
                Text(signIn(backend))
                    .font(.dataMono(TypeScale.caption))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if !path.isEmpty {
                Text(shortPath(path))
                    .font(.dataMono(TypeScale.caption))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(install)
                    .font(.dataMono(TypeScale.caption))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardShape.fill(Theme.card))
        .overlay(Theme.cardShape.strokeBorder(Theme.cardStroke))
    }

    private var localCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Local model").font(.display(13)).labelCase(tracking: 1.8).foregroundStyle(Theme.text)
                    Text(panel.localChecked && !panel.localFound ? panel.localStatusText : panel.localBadge)
                        .font(.ui(TypeScale.footnote))
                        .foregroundStyle(panel.localFound ? Theme.success : Theme.textTertiary)
                        .lineLimit(2)
                    Label("On-device", icon: .laptop)
                        .font(.ui(TypeScale.footnote))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: Theme.Space.s)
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
            localField("http://127.0.0.1:11434/v1", text: $settings.assistantLocalURL, mono: true)
            localField("Model name", text: $settings.assistantLocalModel, mono: true)
            localField("API key, if the server asks", text: $settings.assistantLocalKey, secure: true)
            if panel.localFound && !panel.status.localModels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(panel.status.localModels, id: \.self) { name in
                            Button(name) { settings.assistantLocalModel = name }
                                .buttonStyle(.plain)
                                .font(.dataMono(TypeScale.caption))
                                .foregroundStyle(settings.assistantLocalModel == name ? Theme.text : Theme.textTertiary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardShape.fill(Theme.card))
        .overlay(Theme.cardShape.strokeBorder(Theme.cardStroke))
    }

    private func localField(_ placeholder: String, text: Binding<String>, mono: Bool = false, secure: Bool = false) -> some View {
        Group {
            if secure {
                SecureField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
            } else {
                TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
            }
        }
        .textFieldStyle(.plain)
        .font(mono ? .dataMono(TypeScale.footnote) : .ui(TypeScale.body))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.controlShape.fill(Theme.window))
        .overlay(Theme.controlShape.strokeBorder(Theme.stroke))
        .accessibilityLabel(placeholder)
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}
