import SwiftUI

/// The local new-tab page: a Grok prompt and three shortcuts. Rendered natively, no web content.
struct StartPageView: View {
    @ObservedObject var store: TabStore
    @State private var prompt = ""
    @FocusState private var promptFocused: Bool

    struct Shortcut: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let url: URL
        let tint: Color
        let glyph: AnyView
    }

    static let shortcuts: [Shortcut] = [
        Shortcut(id: "x", title: "X", subtitle: "x.com", url: URL(string: "https://x.com/")!, tint: Color(hex: 0xE7E9EE),
                 glyph: AnyView(Text("𝕏").font(.system(size: 22, weight: .bold)))),
        Shortcut(id: "youtube", title: "YouTube", subtitle: "youtube.com", url: URL(string: "https://www.youtube.com/")!, tint: Color(hex: 0xFF4E45),
                 glyph: AnyView(Image(systemName: "play.rectangle.fill").font(.system(size: 22, weight: .semibold)))),
        Shortcut(id: "amazon", title: "Amazon", subtitle: "amazon.com", url: URL(string: "https://www.amazon.com/")!, tint: Color(hex: 0xFFA43A),
                 glyph: AnyView(Image(systemName: "shippingbox.fill").font(.system(size: 20, weight: .semibold)))),
    ]

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                Spacer(minLength: 40)
                wordmark
                    .padding(.bottom, 34)
                promptField
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 32)
                Text("Opens in this tab on grok.com · Press ⌘L to use the address bar")
                    .font(.ui(11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 12)
                shortcutsRow
                    .padding(.top, 44)
                Spacer(minLength: 40)
                Spacer(minLength: 0)
            }
        }
    }

    private var background: some View {
        ZStack {
            Theme.window
            RadialGradient(colors: [Theme.glowViolet.opacity(0.05), .clear], center: .init(x: 0.5, y: 0.28),
                           startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Theme.glowCyan.opacity(0.03), .clear], center: .init(x: 0.62, y: 0.42),
                           startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }

    private var wordmark: some View {
        VStack(spacing: 14) {
            ZStack {
                Rectangle().strokeBorder(Theme.glowDiagonal, lineWidth: 2.5).frame(width: 46, height: 46)
                    .shadow(color: Theme.glowViolet.opacity(0.25), radius: 8)
                Rectangle().fill(Theme.glowDiagonal).frame(width: 10, height: 10)
                    .offset(x: 10, y: -10)
                    .shadow(color: Theme.glowCyan.opacity(0.9), radius: 6)
            }
            Text("Parallax")
                .font(.wordmark(56))
                .foregroundStyle(Theme.text)
        }
    }

    private var promptField: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.glowDiagonal)
            TextField("Ask Grok anything…", text: $prompt)
                .textFieldStyle(.plain)
                .font(.ui(17))
                .foregroundStyle(Theme.text)
                .focused($promptFocused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(prompt.isEmpty ? Theme.textTertiary : Theme.window)
                    .frame(width: 32, height: 32)
                    .background(Rectangle().fill(prompt.isEmpty ? AnyShapeStyle(Theme.surfaceRaised) : AnyShapeStyle(Theme.glowDiagonal)))
            }
            .buttonStyle(.plain)
            .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Ask Grok")
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(height: 58)
        .background(Rectangle().fill(Theme.surface))
        .overlay(
            Rectangle()
                .strokeBorder(promptFocused ? AnyShapeStyle(Theme.glow) : AnyShapeStyle(Theme.strokeStrong), lineWidth: promptFocused ? 1.4 : 1)
        )
        .shadow(color: Theme.glowViolet.opacity(promptFocused ? 0.10 : 0), radius: promptFocused ? 16 : 0)
        .contentShape(Rectangle())
        .onTapGesture { promptFocused = true }
        .animation(.easeOut(duration: 0.18), value: promptFocused)
    }

    private var shortcutsRow: some View {
        HStack(spacing: 16) {
            ForEach(Self.shortcuts) { s in
                ShortcutTile(shortcut: s) { store.navigateSelected(to: s.url) }
            }
        }
    }

    private func send() {
        let text = prompt
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        prompt = ""
        store.askGrok(text)
    }
}

private struct ShortcutTile: View {
    let shortcut: StartPageView.Shortcut
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                shortcut.glyph
                    .foregroundStyle(shortcut.tint)
                    .frame(width: 52, height: 52)
                    .background(Rectangle().fill(Theme.surfaceRaised))
                    .overlay(Rectangle().strokeBorder(Theme.stroke))
                    .shadow(color: shortcut.tint.opacity(hovering ? 0.35 : 0), radius: 14)
                VStack(spacing: 2) {
                    Text(shortcut.title).font(.display(12.5)).foregroundStyle(Theme.text)
                    Text(shortcut.subtitle).font(.dataMono(10.5)).foregroundStyle(Theme.textTertiary)
                }
            }
            .frame(width: 112, height: 116)
            .background(Rectangle().fill(hovering ? Theme.surface : .clear))
            .overlay(Rectangle().strokeBorder(hovering ? Theme.stroke : .clear))
            .scaleEffect(hovering ? 1.03 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open \(shortcut.subtitle)")
        .accessibilityLabel("Open \(shortcut.title)")
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
    }
}
