import SwiftUI

/// The usual addresses of local OpenAI-compatible servers, so nobody has to know the ports.
enum LocalModelPreset: String, CaseIterable, Identifiable {
    case ollama, lmStudio, llamaCpp

    var id: String { rawValue }

    var name: String {
        switch self {
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .llamaCpp: "llama.cpp"
        }
    }

    var endpoint: String {
        switch self {
        case .ollama: "http://127.0.0.1:11434/v1"
        case .lmStudio: "http://127.0.0.1:1234/v1"
        case .llamaCpp: "http://127.0.0.1:8080/v1"
        }
    }

    /// The preset whose address is `endpoint`, ignoring a trailing slash and `localhost` for 127.0.0.1.
    static func matching(_ endpoint: String) -> LocalModelPreset? {
        let key = normalized(endpoint)
        return allCases.first { normalized($0.endpoint) == key }
    }

    private static func normalized(_ endpoint: String) -> String {
        var text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasSuffix("/") { text.removeLast() }
        return text.replacingOccurrences(of: "://localhost:", with: "://127.0.0.1:")
    }
}

/// Which presets have a server answering on this Mac: a quick GET of `/models` on each, never
/// anything but 127.0.0.1.
@MainActor
final class LocalPresetProbe: ObservableObject {
    static let shared = LocalPresetProbe()

    @Published private(set) var answering: Set<LocalModelPreset> = []
    private var lastRun: Date?
    private var running = false

    /// Looks again, at most every few seconds.
    func refresh() {
        guard !running else { return }
        if let lastRun, Date().timeIntervalSince(lastRun) < 3 { return }
        running = true
        lastRun = Date()
        Task {
            var found: Set<LocalModelPreset> = []
            await withTaskGroup(of: (LocalModelPreset, Bool).self) { group in
                for preset in LocalModelPreset.allCases {
                    group.addTask { (preset, await Self.answers(preset.endpoint)) }
                }
                for await (preset, ok) in group where ok { found.insert(preset) }
            }
            answering = found
            running = false
        }
    }

    /// True when `endpoint/models` gets an answer an OpenAI-compatible server would give: a list
    /// (2xx), or a request for a key (401/403).
    nonisolated static func answers(_ endpoint: String, timeout: TimeInterval = 0.8) async -> Bool {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespaces) + "/models"),
              url.host() == "127.0.0.1" else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(status) || status == 401 || status == 403
    }
}

/// A row of preset buttons that fill the server address. A dot marks the servers that answer.
struct LocalPresetPicker: View {
    @Environment(\.theme) private var theme
    @Binding var endpoint: String
    @ObservedObject var probe: LocalPresetProbe = .shared
    /// Runs after a preset fills the address, to check it.
    var onPick: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            ForEach(LocalModelPreset.allCases) { preset in
                let selected = LocalModelPreset.matching(endpoint) == preset
                let up = probe.answering.contains(preset)
                Button {
                    endpoint = preset.endpoint
                    onPick()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(up ? theme.success : theme.textTertiary.opacity(0.35))
                            .frame(width: 6, height: 6)
                        Text(preset.name)
                    }
                    .font(theme.ui(TypeScale.footnote, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? theme.text : theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(theme.controlShape.fill(selected ? theme.surfaceHover : .clear))
                    .overlay(theme.controlShape.strokeBorder(selected ? theme.strokeStrong : theme.stroke))
                    .contentShape(theme.controlShape)
                }
                .buttonStyle(.plain)
                .help("\(preset.endpoint)\(up ? " · answering" : "")")
                .accessibilityLabel("\(preset.name)\(up ? ", answering" : "")")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .onAppear { probe.refresh() }
    }
}
