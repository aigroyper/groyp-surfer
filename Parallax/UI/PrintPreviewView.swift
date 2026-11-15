import SwiftUI

/// Chrome-style print preview, drawn over the page: the pages on the left, choices on the right.
struct PrintPreviewView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var job: PrintJob
    @State private var moreSettings = false
    @State private var scaleText = "100"
    @State private var customScale = false
    @State private var customPages = false
    @State private var running = false

    var body: some View {
        ZStack {
            Theme.scrim
                .contentShape(Rectangle())
                .onTapGesture { store.closePrintPreview() }
            HStack(spacing: 0) {
                previewPane
                Rectangle().fill(Theme.stroke).frame(width: 1)
                sidebar
            }
            .frame(maxWidth: 1180, maxHeight: 820)
            .background(Theme.window)
            .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
            .shadow(color: Theme.shadow.color, radius: Theme.shadow.radius, y: Theme.shadow.y)
            .padding(28)
        }
        .background {
            Button("") { store.closePrintPreview() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    // MARK: Preview

    private var previewPane: some View {
        ZStack {
            Theme.surfaceRaised.opacity(0.5)
            if !job.pageImages.isEmpty {
                ScrollView {
                    VStack(spacing: 18) {
                        ForEach(Array(job.pageImages.enumerated()), id: \.offset) { index, image in
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 560)
                                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                                .accessibilityLabel("Page \(index + 1)")
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity)
                }
                .opacity(job.isRendering ? 0.55 : 1)
            } else if job.failed {
                BrowserPageEmpty(symbol: "exclamationmark.triangle", text: "This page couldn’t be prepared for printing.")
            }
            if job.isRendering {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Print")
                    .font(.display(22))
                    .textCase(.uppercase)
                    .tracking(1.2)
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(pageCountText)
                    .font(.dataMono(TypeScale.footnote))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 14)
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    field("Destination") {
                        Picker("", selection: $job.destination) {
                            ForEach(job.destinations, id: \.self) { destination in
                                Label(destination.label, systemImage: destination == .pdf ? "doc.richtext" : "printer")
                                    .tag(destination)
                            }
                        }
                        .labelsHidden()
                    }
                    field("Pages") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("", selection: $customPages) {
                                Text("All").tag(false)
                                Text("Custom").tag(true)
                            }
                            .labelsHidden()
                            .onChange(of: customPages) { _, custom in if !custom { job.options.pageRange = "" } }
                            if customPages {
                                SettingsField(placeholder: "e.g. 1-5, 8, 11-13", text: $job.options.pageRange, mono: true)
                                if !job.options.pageRange.isEmpty && job.selectedPages == nil && job.sourcePageCount > 0 {
                                    Text("Use page numbers from 1 to \(job.sourcePageCount).")
                                        .font(.ui(TypeScale.footnote))
                                        .foregroundStyle(Theme.danger)
                                }
                            }
                        }
                    }
                    if job.destination != .pdf {
                        field("Copies") {
                            Stepper(value: $job.copies, in: 1...99) {
                                Text("\(job.copies)").font(.dataMono(TypeScale.body)).foregroundStyle(Theme.text)
                            }
                        }
                    }
                    field("Layout") {
                        SegmentedChoice(options: PrintOptions.Layout.allCases, label: \.label, selection: $job.options.layout)
                    }
                    field("Color") {
                        SegmentedChoice(options: PrintOptions.Color.allCases, label: \.label, selection: $job.options.color)
                    }
                    Button { withAnimation(.easeOut(duration: 0.15)) { moreSettings.toggle() } } label: {
                        HStack {
                            Text("More settings")
                                .font(.ui(TypeScale.body, .medium))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                                .rotationEffect(.degrees(moreSettings ? 180 : 0))
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if moreSettings { moreFields }
                }
                .padding(20)
            }
            Rectangle().fill(Theme.stroke).frame(height: 1)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { store.closePrintPreview() }
                        .buttonStyle(SettingsButtonStyle())
                    Button(job.destination == .pdf ? "Save" : "Print") { run(systemDialog: false) }
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canRun)
                }
                Button("Print using system dialog…") { run(systemDialog: true) }
                    .buttonStyle(.plain)
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textSecondary)
                    .disabled(!canRun)
            }
            .padding(20)
        }
        .frame(width: 320)
        .background(Theme.chrome)
    }

    @ViewBuilder private var moreFields: some View {
        field("Paper size") {
            Picker("", selection: $job.options.paper) {
                ForEach(PrintOptions.Paper.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
        }
        field("Margins") {
            Picker("", selection: $job.options.margins) {
                ForEach(PrintOptions.Margins.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
        }
        field("Scale") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: $customScale) {
                    Text("Default").tag(false)
                    Text("Custom").tag(true)
                }
                .labelsHidden()
                .onChange(of: customScale) { _, custom in
                    if !custom { job.options.scale = 100; scaleText = "100" }
                }
                if customScale {
                    HStack(spacing: 8) {
                        SettingsField(placeholder: "100", text: $scaleText, mono: true) { applyScale() }
                            .frame(width: 90)
                            .onChange(of: scaleText) { _, _ in applyScale() }
                        Text("%  (\(PrintOptions.scaleRange.lowerBound)–\(PrintOptions.scaleRange.upperBound))")
                            .font(.ui(TypeScale.footnote))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
        field("Options") {
            VStack(alignment: .leading, spacing: 10) {
                optionToggle("Headers and footers", $job.options.headersAndFooters)
                    .disabled(job.options.margins == .none)
                optionToggle("Background graphics", $job.options.backgroundGraphics)
            }
        }
    }

    // MARK: Pieces

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.ui(TypeScale.caption, .semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(Theme.textTertiary)
            content()
        }
    }

    private func optionToggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.ui(TypeScale.body)).foregroundStyle(Theme.text)
            Spacer()
            SquareSwitch(isOn: isOn, label: title)
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.wrappedValue.toggle() }
    }

    private var pageCountText: String {
        guard job.sourcePageCount > 0 else { return job.isRendering ? "Preparing…" : "" }
        let count = job.printedPageCount
        let noun = job.destination == .pdf ? "page" : "sheet"
        return "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    private var canRun: Bool { job.preview != nil && job.selectedPages != nil && !job.isRendering && !running }

    private func applyScale() {
        guard let value = Int(scaleText.trimmingCharacters(in: .whitespaces)) else { return }
        job.options.scale = PrintOptions.clampScale(value)
    }

    private func run(systemDialog: Bool) {
        guard let window = store.window ?? NSApp.keyWindow else { return }
        running = true
        let destination = job.destination
        job.run(in: window, systemDialog: systemDialog) { ok in
            running = false
            guard ok else { return }
            store.closePrintPreview()
            if destination == .pdf && !systemDialog {
                store.post(Notice(text: "Saved PDF", symbol: "doc.richtext", kind: .success))
            }
        }
    }
}
