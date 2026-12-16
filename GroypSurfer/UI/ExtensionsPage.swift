import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers

/// groyp://extensions — the profile's extensions, as chrome://extensions: turn each on or off,
/// pin it to the toolbar, open its options, see what it can access, or remove it. New ones come
/// from Safari extensions in apps on this Mac, or from a folder or .zip with Load Unpacked.
struct ExtensionsPage: View {
    @ObservedObject var store: TabStore

    var body: some View {
        if #available(macOS 15.4, *), let manager = ExtensionHub.shared.manager(for: store.profile) {
            ExtensionsPageContent(store: store, manager: manager)
        } else {
            BrowserPageFrame(title: "Extensions", searchPrompt: "Search extensions", query: .constant("")) {
                EmptyView()
            } content: {
                BrowserPageEmpty(symbol: .puzzle, text: store.profile.isPrivate
                                 ? "Extensions don't run in private windows."
                                 : "Extensions need macOS 15.4 or later.")
            }
        }
    }
}

@available(macOS 15.4, *)
private struct ExtensionsPageContent: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var manager: ExtensionManager
    @State private var query = ""

    var body: some View {
        BrowserPageFrame(title: "Extensions", searchPrompt: "Search extensions", query: $query) {
            Button { loadUnpacked() } label: { Label { Text("Load Unpacked") } icon: { Icon(.folderPlus, size: 14) } }
                .buttonStyle(SettingsButtonStyle())
                .fixedSize()
                .help("Add an extension from a folder with a manifest.json, or a .zip of one")
        } content: {
            if let busy = manager.busy {
                Text(busy).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
            }
            installed
            safariSection
            Text("Extensions run in this profile's windows only, never in private windows. Each profile keeps its own extensions and their data. Groyp Surfer can't talk to an extension's Mac app, so features that need the app (such as unlocking with Touch ID) may not work.")
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { manager.refreshAvailable() }
    }

    private var filtered: [ExtensionRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return manager.records }
        return manager.records.filter { record in
            let ext = manager.extensions[record.id]
            return [ext?.displayName, ext?.displayDescription, record.path].compactMap { $0?.lowercased() }
                .contains { $0.contains(needle) }
        }
    }

    @ViewBuilder private var installed: some View {
        let rows = filtered
        if manager.records.isEmpty {
            BrowserPageSection(title: "Installed") {
                EmptyRow(text: "No extensions yet. Add a Safari extension below, or use Load Unpacked.")
            }
        } else if rows.isEmpty {
            BrowserPageEmpty(symbol: .puzzle, text: "No extensions match “\(query)”.")
        } else {
            BrowserPageSection(title: "Installed · \(rows.count)") {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, record in
                    if index > 0 { RowDivider() }
                    ExtensionRow(manager: manager, store: store, record: record)
                }
            }
        }
    }

    @ViewBuilder private var safariSection: some View {
        BrowserPageSection(title: "Safari extensions on this Mac") {
            if manager.available.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No other Safari extensions found. Safari extensions come inside Mac apps: install one from the App Store (Bitwarden, 1Password for Safari, uBlock Origin Lite, and others), then come back here to add it.")
                        .font(theme.ui(TypeScale.callout))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Open App Store") { openAppStore() }
                            .buttonStyle(SettingsButtonStyle())
                        Button("Look Again") { manager.refreshAvailable() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
                .padding(16)
            } else {
                ForEach(Array(manager.available.enumerated()), id: \.element) { index, appex in
                    if index > 0 { RowDivider() }
                    AvailableRow(manager: manager, appex: appex)
                }
            }
        }
    }

    private func openAppStore() {
        // The App Store's own category of Safari extensions.
        if let url = URL(string: "macappstore://apps.apple.com/story/id1377753262") {
            NSWorkspace.shared.open(url)
        }
    }

    private func loadUnpacked() {
        let panel = NSOpenPanel()
        panel.message = "Choose an extension's folder (with a manifest.json), or a .zip of one."
        panel.prompt = "Add Extension"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        panel.allowsMultipleSelection = false
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await manager.addUnpacked(at: url) }
        }
        if let window = store.window { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
    }
}

@available(macOS 15.4, *)
private struct AvailableRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var manager: ExtensionManager
    let appex: URL
    @State private var adding = false

    var body: some View {
        let app = ExtensionLibrary.containingApp(of: appex)
        HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: (app ?? appex).path))
                .resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(appex.deletingPathExtension().lastPathComponent)
                    .font(theme.ui(TypeScale.callout)).foregroundStyle(theme.text)
                Text("From \(app?.deletingPathExtension().lastPathComponent ?? "an app")")
                    .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
            }
            Spacer(minLength: 12)
            Button(adding ? "Adding…" : "Add") {
                adding = true
                Task {
                    await manager.addSafariExtension(at: appex)
                    adding = false
                }
            }
            .buttonStyle(SettingsButtonStyle(kind: .primary))
            .disabled(adding)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

@available(macOS 15.4, *)
private struct ExtensionRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var manager: ExtensionManager
    @ObservedObject var store: TabStore
    let record: ExtensionRecord
    @State private var showDetails = false

    var body: some View {
        let ext = manager.extensions[record.id]
        let context = manager.contexts[record.id]
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                ExtensionIcon(image: ext?.icon(for: CGSize(width: 32, height: 32)), size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(ext?.displayName ?? URL(fileURLWithPath: record.path).lastPathComponent)
                            .font(theme.ui(TypeScale.callout, .semibold)).foregroundStyle(theme.text)
                        if let version = ext?.displayVersion ?? ext?.version {
                            Text(version).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                        }
                    }
                    if let description = ext?.displayDescription, !description.isEmpty {
                        Text(description).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(sourceLine).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary).lineLimit(1)
                    if let problem = manager.problems[record.id] {
                        HStack(spacing: 6) {
                            Icon(.triangleAlert, size: 13)
                            Text(problem).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.danger)
                    }
                }
                Spacer(minLength: 12)
                SquareSwitch(isOn: Binding(get: { record.enabled }, set: { manager.setEnabled($0, id: record.id) }),
                             label: "Turn on \(ext?.displayName ?? "extension")")
            }
            HStack(spacing: 8) {
                Button(showDetails ? "Hide Details" : "Details") { showDetails.toggle() }
                    .buttonStyle(SettingsButtonStyle())
                if context?.optionsPageURL != nil {
                    Button("Options") { manager.openOptions(id: record.id) }
                        .buttonStyle(SettingsButtonStyle())
                }
                Button(record.pinned ? "Unpin" : "Pin to Toolbar") { manager.setPinned(!record.pinned, id: record.id) }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(context == nil)
                if record.source == .folder {
                    Button("Reload") { manager.reload(id: record.id) }
                        .buttonStyle(SettingsButtonStyle())
                        .help("Read the extension's files again after changing them")
                }
                Spacer()
                Button("Remove") { confirmRemove(name: ext?.displayName ?? "this extension") }
                    .buttonStyle(SettingsButtonStyle(kind: .danger))
            }
            .padding(.leading, 46)
            if showDetails { details(ext: ext, context: context).padding(.leading, 46) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var sourceLine: String {
        switch record.source {
        case .safari:
            let app = ExtensionLibrary.containingApp(of: URL(fileURLWithPath: record.path))
            return "Safari extension from \(app?.deletingPathExtension().lastPathComponent ?? "an app")"
        case .folder:
            return "Unpacked · \(record.origin ?? record.path)"
        }
    }

    @ViewBuilder
    private func details(ext: WKWebExtension?, context: WKWebExtensionContext?) -> some View {
        let granted = context.map { Array($0.grantedPermissions.keys.map(\.rawValue)) } ?? record.grantedPermissions
        let patterns = context.map { Array($0.grantedPermissionMatchPatterns.keys.map(\.string)) } ?? record.grantedPatterns
        let lines = Array(Set(granted.map(ExtensionLibrary.describe(permission:)))).sorted()
        VStack(alignment: .leading, spacing: 6) {
            Text("Access").font(theme.ui(TypeScale.footnote, .semibold)).labelCase(tracking: 1).foregroundStyle(theme.textTertiary)
            if let sites = ExtensionLibrary.siteSummary(patterns) {
                Text("• " + sites).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
            } else {
                Text("• No site access until you click its button on a page").font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
            }
            ForEach(lines, id: \.self) { line in
                Text("• " + line).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
            }
            if let ext, let version = ext.manifest["manifest_version"] {
                Text("Manifest version \(String(describing: version))")
                    .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
            }
            if !patterns.isEmpty {
                Button("Remove Site Access") { revokeSites(context: context) }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(context == nil)
                    .help("The extension asks again before it reads or changes a site")
            }
        }
    }

    private func revokeSites(context: WKWebExtensionContext?) {
        guard let context else { return }
        context.grantedPermissionMatchPatterns = [:]
    }

    private func confirmRemove(name: String) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(name)”?"
        alert.informativeText = "Its settings and saved data in this profile are deleted too."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let done: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { manager.remove(id: record.id) }
        }
        if let window = store.window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }
}
