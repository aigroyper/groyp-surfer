import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Appearance (themes)

/// Settings ▸ Appearance: the simple look choices (mode, tabs, corners, fonts), the theme gallery,
/// and the theme editor folded under them. Edits apply to this profile's windows as you make them;
/// the window itself is the preview.
struct AppearanceSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @Binding var modal: SettingsModal?
    /// This window's profile's theme. Editing it leaves other profiles' windows alone.
    private var themes: ThemeManager { settings.theme }
    /// The theme active when this page opened, for Revert.
    @State private var original: ThemeSpec?
    @State private var saveName = ""
    @State private var editingDark = true
    @State private var showAllColors = false
    /// The theme editor is for tinkerers: folded away until asked for.
    @State private var showEditor = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LookChoicesSection(settings: settings, themes: themes)
        presets
        editorDisclosure
        if showEditor {
            Group {
                editorHeader
                ThemePreviewCard()
                shapeCard
                colorsCard
                fontsCard
                backgroundCard
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        Color.clear.frame(height: 0)
            .onAppear {
                if original == nil { original = themes.spec }
                editingDark = colorScheme == .dark
            }
    }

    /// The row that opens the theme editor.
    private var editorDisclosure: some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { showEditor.toggle() }
        } label: {
            HStack(spacing: 10) {
                Icon(.slidersHorizontal, size: 15).foregroundStyle(theme.textSecondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Customize theme").font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text)
                    Text("Colors, fonts, corner radius, density and the new-tab background.")
                        .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                }
                Spacer(minLength: 12)
                Icon(.chevronDown, size: 13)
                    .foregroundStyle(theme.textTertiary)
                    .rotationEffect(.degrees(showEditor ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(theme.cardShape.fill(theme.surface))
            .overlay(theme.cardShape.strokeBorder(theme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showEditor ? "Hide theme editor" : "Customize theme")
    }

    // MARK: Presets and saved themes

    private var presets: some View {
        SettingsCard(title: "Themes",
                     footer: "The theme and mode apply to this profile’s windows only. Saved themes are offered in every profile. Right-click one to export, duplicate or delete it.") {
            themeGrid(ThemePresets.all, heading: "Built-in")
            if !themes.customThemes.isEmpty {
                RowDivider()
                themeGrid(themes.customThemes, heading: "Your themes")
            }
            RowDivider()
            HStack(spacing: 8) {
                Button { importTheme() } label: { Label("Import…", icon: .download) }
                Button { export(themes.spec) } label: { Label("Export…", icon: .share) }
                Spacer(minLength: 0)
                Button("Reset to Groyp Surfer") { themes.apply(ThemePresets.groypSurfer) }
                    .disabled(themes.spec == ThemePresets.groypSurfer)
            }
            .buttonStyle(SettingsButtonStyle())
            .padding(12)
        }
    }

    private func themeGrid(_ list: [ThemeSpec], heading: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 170), spacing: 12, alignment: .leading)], spacing: 12) {
                ForEach(list) { spec in
                    ThemeTile(spec: spec, blurb: ThemePresets.blurbs[spec.id],
                              isActive: spec.id == themes.spec.id,
                              isModified: spec.id == themes.spec.id && spec != themes.spec) {
                        themes.apply(spec)
                    }
                    .contextMenu { tileMenu(spec) }
                }
            }
        }
        .padding(14)
    }

    @ViewBuilder private func tileMenu(_ spec: ThemeSpec) -> some View {
        Button("Apply") { themes.apply(spec) }
        Button("Export…") { export(spec) }
        Button("Duplicate") {
            let copy = spec.copy(named: ThemeManager.uniqueName("\(spec.name) Copy", in: themes.allThemes.map(\.name)))
            themes.upsert(copy)
            themes.apply(copy)
        }
        if themes.isCustom(spec.id) {
            Divider()
            Button("Delete", role: .destructive) {
                modal = .confirm(id: "delete-theme", title: "Delete \(spec.name)?",
                                 text: "The theme is removed from this Mac. Export it first to keep a copy.",
                                 confirm: "Delete") { themes.delete(id: spec.id) }
            }
        }
    }

    /// Unsaved-changes bar: name the edit and save it, or put the old theme back.
    private var editorHeader: some View {
        let dirty = !themes.activeMatchesSaved
        let preset = themes.isPreset(themes.spec.id)
        return SettingsCard(title: "Edit theme",
                            footer: preset ? "Editing a built-in theme saves your version as a new theme." : nil) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(themes.spec.name).font(theme.ui(TypeScale.callout, .semibold)).foregroundStyle(theme.text)
                    Text(dirty ? "Unsaved changes" : "Saved")
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(dirty ? theme.textSecondary : theme.textTertiary)
                }
                Spacer(minLength: 12)
                if dirty {
                    if preset || saveName != "" {
                        SettingsField(placeholder: "Theme name", text: $saveName) { save() }
                            .frame(width: 180)
                    }
                    Button("Save") { save() }.buttonStyle(SettingsButtonStyle(kind: .primary))
                }
                Button("Revert") { if let original { themes.apply(original) } }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(original == nil || original == themes.spec)
                    .help("Restore the theme that was active when you opened this page")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func save() {
        let name = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        if themes.isPreset(themes.spec.id) {
            themes.saveActive(as: name.isEmpty
                ? ThemeManager.uniqueName("\(themes.spec.name) Custom", in: themes.allThemes.map(\.name)) : name)
        } else {
            themes.saveActive(as: name.isEmpty ? nil : name)
        }
        saveName = ""
    }

    // MARK: Shape and density

    private var shapeCard: some View {
        SettingsCard(title: "Shape") {
            SettingsRow(title: "Corner radius", detail: "0 is square, like the original Groyp Surfer look.") {
                HStack(spacing: 10) {
                    Slider(value: binding(\.cornerRadius), in: ThemeSpec.radiusRange, step: 1)
                        .frame(width: 180)
                        .accessibilityLabel("Corner radius")
                    Text("\(Int(themes.spec.cornerRadius)) pt")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            RowDivider()
            SettingsRow(title: "Density", detail: "Spacing and the height of the toolbar and address field.") {
                SegmentedChoice(options: ThemeDensity.allCases, label: \.label, selection: binding(\.density))
            }
        }
    }

    // MARK: Colors

    private var colorsCard: some View {
        let isDark = editingDark
        let palette = themes.spec.palette(dark: isDark)
        return SettingsCard(title: "Colors",
                            footer: "Each theme has a dark and a light palette; Groyp Surfer uses the one that matches the mode above.") {
            SettingsRow(title: "Palette") {
                SegmentedChoice(options: PaletteSide.allCases, label: \.label,
                                selection: Binding(get: { isDark ? .dark : .light }, set: { editingDark = $0 == .dark }))
            }
            ForEach(ColorRole.essentials) { role in
                RowDivider()
                colorRow(role, dark: isDark)
            }
            if let warning = contrastWarning(palette) {
                RowDivider()
                HStack(spacing: 8) {
                    Icon(.triangleAlert, size: 14).foregroundStyle(theme.warning)
                    Text(warning).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            RowDivider()
            Button { showAllColors.toggle() } label: {
                HStack {
                    Text(showAllColors ? "Fewer colors" : "All colors")
                        .font(theme.ui(TypeScale.footnote, .semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    Icon(showAllColors ? .chevronUp : .chevronDown, size: 12)
                        .foregroundStyle(theme.textTertiary)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showAllColors {
                ForEach(ColorRole.allCases.filter { !ColorRole.essentials.contains($0) }) { role in
                    RowDivider()
                    colorRow(role, dark: isDark)
                }
            }
        }
    }

    private func colorRow(_ role: ColorRole, dark: Bool) -> some View {
        let value = themes.spec.palette(dark: dark)[role]
        return SettingsRow(title: role.label) {
            HStack(spacing: 10) {
                Text(value.hex).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                ColorPicker("", selection: Binding(
                    get: { Color(nsColor: value.ns) },
                    set: { new in
                        let rgba = RGBA(NSColor(new))
                        themes.update { spec in
                            if dark { spec.dark[role] = rgba } else { spec.light[role] = rgba }
                        }
                    }
                ), supportsOpacity: true)
                .labelsHidden()
                .accessibilityLabel("\(role.label) color")
            }
        }
    }

    private func contrastWarning(_ p: ThemePalette) -> String? {
        let text = p[.text].contrast(with: p[.surface])
        let muted = p[.textTertiary].contrast(with: p[.surface])
        if text < 4.5 { return String(format: "Text on surfaces is %.1f:1. Aim for 4.5:1 or more so labels stay readable.", text) }
        if muted < 3 { return String(format: "Muted text on surfaces is %.1f:1. Aim for 3:1 or more.", muted) }
        return nil
    }

    // MARK: Fonts

    private var fontsCard: some View {
        SettingsCard(title: "Fonts") {
            fontRow("Headings", \.fonts.display)
            RowDivider()
            fontRow("Interface", \.fonts.body)
            RowDivider()
            fontRow("Addresses and data", \.fonts.mono)
            RowDivider()
            SettingsRow(title: "Text size") {
                HStack(spacing: 10) {
                    Slider(value: binding(\.fonts.scale), in: 0.85...1.3, step: 0.05)
                        .frame(width: 180)
                        .accessibilityLabel("Text size")
                    Text("\(Int((themes.spec.fonts.scale * 100).rounded()))%")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            RowDivider()
            ToggleRow(title: "Uppercase labels", isOn: binding(\.fonts.uppercaseLabels))
        }
    }

    private func fontRow(_ title: String, _ path: WritableKeyPath<ThemeSpec, FontChoice>) -> some View {
        let current = themes.spec[keyPath: path]
        return SettingsRow(title: title) {
            Menu {
                ForEach(FontChoice.builtIn) { choice in
                    Button(choice.label) { themes.update { $0[keyPath: path] = choice } }
                }
                Divider()
                Menu("Installed fonts") {
                    ForEach(Typeface.installedFamilies, id: \.self) { family in
                        Button(family) { themes.update { $0[keyPath: path] = .family(family) } }
                    }
                }
            } label: {
                Text(current.label).font(theme.font(current, TypeScale.body))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("\(title) font")
        }
    }

    // MARK: New-tab background

    private var backgroundCard: some View {
        let bg = themes.spec.background
        return SettingsCard(title: "New tab background",
                            footer: "Shown behind the prompt and shortcuts on new tabs.") {
            SettingsRow(title: "Style") {
                SegmentedChoice(options: ThemeBackground.Kind.allCases, label: \.label, selection: binding(\.background.kind))
            }
            if bg.kind == .color || bg.kind == .gradient {
                RowDivider()
                SettingsRow(title: bg.kind == .gradient ? "From" : "Color") {
                    ColorPicker("", selection: rgbaBinding(\.background.color), supportsOpacity: false).labelsHidden()
                }
            }
            if bg.kind == .gradient {
                RowDivider()
                SettingsRow(title: "To") {
                    ColorPicker("", selection: rgbaBinding(\.background.gradientEnd), supportsOpacity: false).labelsHidden()
                }
            }
            if bg.kind == .image {
                RowDivider()
                SettingsRow(title: "Image", detail: bg.imageFile == nil ? "No image chosen" : nil) {
                    Button("Choose Image…") { chooseImage() }.buttonStyle(SettingsButtonStyle())
                }
            }
            if bg.kind != .none {
                RowDivider()
                SettingsRow(title: "Dim") {
                    Slider(value: binding(\.background.dim), in: 0...0.8)
                        .frame(width: 180)
                        .accessibilityLabel("Background dim")
                }
            }
        }
    }

    // MARK: Bindings

    private func binding<V>(_ path: WritableKeyPath<ThemeSpec, V>) -> Binding<V> {
        Binding(get: { themes.spec[keyPath: path] }, set: { v in themes.update { $0[keyPath: path] = v } })
    }

    private func rgbaBinding(_ path: WritableKeyPath<ThemeSpec, RGBA>) -> Binding<Color> {
        Binding(get: { Color(nsColor: themes.spec[keyPath: path].ns) },
                set: { c in themes.update { $0[keyPath: path] = RGBA(NSColor(c)) } })
    }

    // MARK: Files

    private static var themeType: UTType { UTType(filenameExtension: ThemeSpec.fileExtension, conformingTo: .json) ?? .json }
    private static var legacyThemeType: UTType { UTType(filenameExtension: ThemeSpec.legacyFileExtension, conformingTo: .json) ?? .json }

    private func importTheme() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.themeType, Self.legacyThemeType, .json]
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        present(panel) { url in
            do {
                let data = try Data(contentsOf: url)
                let spec = try themes.importTheme(data: data)
                original = original ?? spec
            } catch {
                modal = .message(title: "Couldn’t import theme", text: error.localizedDescription)
            }
        }
    }

    private func export(_ spec: ThemeSpec) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.themeType]
        panel.nameFieldStringValue = "\(spec.name).\(ThemeSpec.fileExtension)"
        panel.prompt = "Export"
        present(panel) { url in
            do {
                try themes.exportData(for: spec).write(to: url, options: .atomic)
            } catch {
                modal = .message(title: "Couldn’t export theme", text: error.localizedDescription)
            }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        present(panel) { url in
            do {
                let data = try Data(contentsOf: url)
                let file = try themes.storeImage(data)
                themes.update { $0.background.imageFile = file; $0.background.kind = .image }
            } catch {
                modal = .message(title: "Couldn’t use that image", text: "Pick a PNG, JPEG or HEIC image.")
            }
        }
    }

    private func present(_ panel: NSSavePanel, then handle: @escaping (URL) -> Void) {
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            handle(url)
        }
        if let window = store.window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }
}

private enum PaletteSide: String, CaseIterable, Identifiable {
    case dark, light
    var id: String { rawValue }
    var label: String { self == .dark ? "Dark" : "Light" }
}

// MARK: - Preview pieces

/// A theme in the picker, drawn from its own palette (not the active theme's) so every tile shows its look.
private struct ThemeTile: View {
    @Environment(\.theme) private var theme
    let spec: ThemeSpec
    /// What the preset looks like or what inspired it; nil for saved themes.
    var blurb: String?
    let isActive: Bool
    let isModified: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ThemeMiniature(spec: spec, dark: colorScheme == .dark)
                    .frame(height: 70)
                HStack(spacing: 6) {
                    Text(spec.name)
                        .font(theme.ui(TypeScale.footnote, .semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    if isModified {
                        Text("Edited").font(theme.ui(TypeScale.caption)).foregroundStyle(theme.textTertiary)
                    }
                    Spacer(minLength: 0)
                    if isActive {
                        Icon(.check, size: 12).foregroundStyle(theme.accentInk)
                    }
                }
                HStack(spacing: 6) {
                    ThemeSwatches(spec: spec)
                    Text(blurb ?? shapeLabel)
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
            }
            .padding(8)
            .background(theme.cardShape.fill(hovering ? theme.surfaceHover : Color.clear))
            .overlay(theme.cardShape.strokeBorder(isActive ? theme.accentInk : theme.stroke, lineWidth: isActive ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(blurb.map { "\(spec.name): \($0)" } ?? spec.name)
        .accessibilityLabel(blurb.map { "\(spec.name), \($0)" } ?? spec.name)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var shapeLabel: String {
        spec.cornerRadius == 0 ? "Square" : "\(Int(spec.cornerRadius)) pt corners"
    }
}

/// The theme's accent and surface in both modes: dark on the left half of each dot, light on the right,
/// so a tile shows both palettes whichever mode the picker is in.
struct ThemeSwatches: View {
    @Environment(\.theme) private var theme
    let spec: ThemeSpec

    var body: some View {
        HStack(spacing: -3) {
            dot(.accent)
            dot(.window)
        }
        .accessibilityHidden(true)
    }

    private func dot(_ role: ColorRole) -> some View {
        HStack(spacing: 0) {
            Color(nsColor: spec.dark[role].ns)
            Color(nsColor: spec.light[role].ns)
        }
        .frame(width: 12, height: 12)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(theme.strokeStrong, lineWidth: 1))
    }
}

/// A tiny browser window in a theme's colors and corners.
struct ThemeMiniature: View {
    let spec: ThemeSpec
    let dark: Bool

    var body: some View {
        let p = spec.palette(dark: dark)
        let r = CGFloat(spec.cornerRadius) * 0.5
        func c(_ role: ColorRole) -> Color { Color(nsColor: p[role].ns) }
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(c(.textTertiary)).frame(width: 5, height: 5)
                RoundedRectangle(cornerRadius: r * 0.6, style: .continuous).fill(c(.surfaceRaised))
                    .frame(width: 34, height: 9)
                    .overlay(alignment: .bottom) { Rectangle().fill(c(.text)).frame(height: 1) }
                RoundedRectangle(cornerRadius: r * 0.6, style: .continuous).fill(c(.surfaceHover)).frame(width: 28, height: 9)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(height: 16)
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .fill(c(.surface))
                    .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(c(.stroke)))
                    .frame(height: 11)
                RoundedRectangle(cornerRadius: r * 0.6, style: .continuous)
                    .fill(LinearGradient(colors: [c(.accent), c(.accentMuted)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 14, height: 11)
            }
            .padding(.horizontal, 6).frame(height: 16)
            Rectangle().fill(c(.stroke)).frame(height: 1)
            ZStack {
                backdrop(p)
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: r, style: .continuous)
                            .fill(c(.card))
                            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(c(.cardStroke)))
                            .frame(height: 22)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .background(c(.window))
        .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(c(.strokeStrong)))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func backdrop(_ p: ThemePalette) -> some View {
        let bg = spec.background
        switch bg.kind {
        case .gradient:
            LinearGradient(colors: [Color(nsColor: bg.color.ns), Color(nsColor: bg.gradientEnd.ns)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        case .color: Color(nsColor: bg.color.ns)
        default: Color(nsColor: p[.window].ns)
        }
    }
}

/// Live preview of the active theme: real tokens, so it changes as you edit.
private struct ThemePreviewCard: View {
    @Environment(\.theme) private var theme
    @State private var on = true

    var body: some View {
        SettingsCard(title: "Preview") {
            VStack(spacing: 0) {
                HStack(spacing: TabMetrics.spacing) {
                    previewTab("Groyp Surfer", selected: true)
                    previewTab("Docs", selected: false)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background(theme.chrome)
                HStack(spacing: 8) {
                    Icon(.chevronLeft, size: 14).foregroundStyle(theme.textSecondary)
                    Icon(.rotateCw, size: 14).foregroundStyle(theme.textTertiary)
                    HStack {
                        Icon(.lock, size: 12).foregroundStyle(theme.textTertiary)
                        Text("groyp://settings/appearance").font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.text)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: theme.fieldHeight)
                    .background(theme.cardShape.fill(theme.surface.opacity(0.6)))
                    .overlay(theme.cardShape.strokeBorder(theme.stroke))
                    Icon(.ellipsisVertical, size: 14).foregroundStyle(theme.textSecondary)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: theme.toolbarHeight)
                .background(theme.chrome)
                Rectangle().fill(theme.stroke).frame(height: 1)
                HStack(alignment: .top, spacing: theme.space.m) {
                    VStack(alignment: .leading, spacing: theme.space.s) {
                        Text("Heading").font(theme.display(17)).foregroundStyle(theme.text)
                        Text("Body text in the interface font.").font(theme.ui(TypeScale.body)).foregroundStyle(theme.textSecondary)
                        Text("Muted detail · 12:00 UTC").font(theme.dataMono(TypeScale.caption)).foregroundStyle(theme.textTertiary)
                        HStack(spacing: 8) {
                            Button("Primary") {}.buttonStyle(SettingsButtonStyle(kind: .primary))
                            Button("Secondary") {}.buttonStyle(SettingsButtonStyle())
                            SquareSwitch(isOn: $on, label: "Preview switch")
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Menu").font(theme.ui(TypeScale.caption)).foregroundStyle(theme.textTertiary)
                        ForEach(["New Tab", "History", "Downloads"], id: \.self) { item in
                            Text(item).font(theme.ui(TypeScale.body)).foregroundStyle(theme.text)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .frame(width: 140, alignment: .leading)
                                .background(theme.controlShape.fill(item == "History" ? theme.surfaceRaised : .clear))
                        }
                    }
                    .padding(8)
                    .background(theme.surface)
                    .clipShape(theme.panelShape)
                    .overlay(theme.panelShape.strokeBorder(theme.strokeStrong))
                    .themeShadow(Theme.shadowSmall)
                }
                .padding(theme.space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.window)
            }
            .allowsHitTesting(true)
        }
    }

    private func previewTab(_ title: String, selected: Bool) -> some View {
        HStack(spacing: 6) {
            Circle().fill(theme.textTertiary).frame(width: 8, height: 8)
            Text(title).font(theme.ui(TypeScale.footnote)).foregroundStyle(selected ? theme.text : theme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(width: 140, height: 28)
        .background(theme.text.opacity(selected ? 0.07 : 0), in: theme.controlShape)
        .overlay(alignment: .bottom) {
            if selected { Rectangle().fill(theme.text).frame(height: 2) }
        }
    }
}

// MARK: - New-tab backdrop

/// The new-tab page background from the active theme (plain window color by default).
struct ThemeBackdrop: View {
    @Environment(\.theme) private var theme
    var body: some View {
        let bg = theme.spec.background
        ZStack {
            theme.window
            switch bg.kind {
            case .none: EmptyView()
            case .color: Color(nsColor: bg.color.ns)
            case .gradient:
                LinearGradient(colors: [Color(nsColor: bg.color.ns), Color(nsColor: bg.gradientEnd.ns)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            case .image:
                if let image = theme.wallpaper {
                    // The filled image is larger than the page. `clipped()` trims only the drawing,
                    // not the hit area, so laid out at its own size it covered the bookmarks bar.
                    Color.clear
                        .overlay {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        }
                        .clipped()
                }
            }
            if bg.kind != .none { Color.black.opacity(bg.dim) }
        }
        // Decoration only: clicks go to whatever is under or over it, never to the backdrop.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
