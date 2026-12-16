import AppKit
import SwiftUI

/// Toolbar control for meeting recording. A microphone button when idle; while recording, a red
/// "REC 12:34" pill in every window. Either opens the recording panel.
struct RecordingToolbarButton: View {
    @ObservedObject var store: TabStore
    @ObservedObject private var recorder = MeetingRecorder.shared
    @State private var showing = false

    var body: some View {
        Group {
            if recorder.isRecording {
                RecordingPill(recorder: recorder) { showing.toggle() }
            } else if recorder.showsToolbarButton || showing {
                ChromeButton(symbol: .mic, help: "Record meeting audio (⌥⌘R)") { showing.toggle() }
                    .accessibilityLabel("Record meeting audio")
            }
        }
        .windowPopup(isPresented: $showing) {
            RecordingPanel(store: store, recorder: recorder) { showing = false }
        }
        // A failed start, or a recording stopped from the menu, opens the panel in the window it came from.
        .onChange(of: recorder.notice) { _, notice in
            if notice != nil, store.window?.isKeyWindow == true { showing = true }
        }
    }
}

/// The red indicator shown while recording.
private struct RecordingPill: View {
    @Environment(\.theme) private var theme
    @ObservedObject var recorder: MeetingRecorder
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RecordingDot()
                Text("REC").font(theme.ui(TypeScale.caption, .bold)).labelCase(tracking: 1)
                if let started = recorder.startedAt {
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        Text(MeetingRecorder.clock(context.date.timeIntervalSince(started)))
                            .font(theme.dataMono(TypeScale.footnote))
                            .monospacedDigit()
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(theme.controlShape.fill(theme.danger.opacity(hovering ? 1 : 0.88)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Recording meeting audio. Click to stop or see levels (⌥⌘R stops).")
        .accessibilityLabel("Recording meeting audio")
        .padding(.horizontal, 2)
    }
}

/// A dot that pulses while recording.
private struct RecordingDot: View {
    var color: Color = .white
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .opacity(dim ? 0.35 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
    }
}

/// The panel under the record button: start with options, live levels and stop, or the saved file.
struct RecordingPanel: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var recorder: MeetingRecorder
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(recorder.isRecording ? "Recording" : "Record meeting audio")
                    .font(theme.display(15))
                    .labelCase(tracking: 1)
                    .foregroundStyle(theme.text)
                Spacer()
                ChromeButton(symbol: .x, help: "Close", size: 22) { close() }
            }
            if recorder.isRecording { recordingBody } else { idleBody }
            if let notice = recorder.notice {
                HStack(alignment: .top, spacing: 8) {
                    Icon(.triangleAlert, size: 13).foregroundStyle(theme.danger)
                    Text(notice)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    // MARK: Idle

    @ViewBuilder private var idleBody: some View {
        Text("Saves what Groyp Surfer plays, such as the other people in a call, together with your microphone, as one audio file on this Mac. No video, nothing uploaded.")
            .font(theme.ui(TypeScale.footnote))
            .foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Include my microphone").font(theme.ui(TypeScale.body)).foregroundStyle(theme.text)
                Spacer()
                SquareSwitch(isOn: $recorder.includesMicrophone, label: "Include my microphone")
            }
            HStack {
                Text("Format").font(theme.ui(TypeScale.body)).foregroundStyle(theme.text)
                Spacer()
                SegmentedChoice(options: MeetingRecorder.Format.allCases, label: \.label, selection: $recorder.format)
            }
            HStack(spacing: 6) {
                Icon(.folder, size: 12).foregroundStyle(theme.textTertiary)
                Text(recorder.folderDisplayPath)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Change…") { recorder.chooseFolder(in: store.window) }
                    .buttonStyle(.plain)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        if let saved = recorder.lastSaved {
            savedRow(saved)
        }
        HStack {
            Spacer()
            Button {
                let title = MeetingRecorder.meetingTitle(in: store)
                Task { await recorder.start(title: title) }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(.white).frame(width: 7, height: 7)
                    Text(recorder.isStarting ? "Starting…" : "Start recording")
                }
            }
            .buttonStyle(SettingsButtonStyle(kind: .danger))
            .disabled(recorder.isStarting)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func savedRow(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved").font(theme.ui(TypeScale.caption, .semibold)).labelCase(tracking: 1.2)
                .foregroundStyle(theme.textTertiary)
            HStack(spacing: 8) {
                Icon(.music, size: 14).foregroundStyle(theme.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(theme.ui(TypeScale.footnote, .semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(2)
                    Text(MeetingRecorder.clock(recorder.lastDuration))
                        .font(theme.dataMono(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                }
                Spacer(minLength: 4)
                Button("Show") { recorder.showLastInFinder() }
                    .buttonStyle(SettingsButtonStyle())
                    .help("Show in Finder")
            }
            .padding(10)
            .overlay(theme.controlShape.strokeBorder(theme.stroke))
        }
    }

    // MARK: Recording

    @ViewBuilder private var recordingBody: some View {
        HStack(spacing: 8) {
            RecordingDot(color: theme.danger)
            if let started = recorder.startedAt {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(MeetingRecorder.clock(context.date.timeIntervalSince(started)))
                        .font(theme.dataMono(TypeScale.headline))
                        .monospacedDigit()
                        .foregroundStyle(theme.text)
                }
            }
            Spacer()
        }
        if let file = recorder.currentFile {
            Text(file.lastPathComponent)
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
        }
        VStack(alignment: .leading, spacing: 8) {
            LevelMeter(title: "Tabs", symbol: .volume, level: recorder.levels.pages, isOn: true)
            LevelMeter(title: "Microphone", symbol: .mic, level: recorder.levels.microphone, isOn: recorder.recordingMicrophone)
        }
        HStack {
            Spacer()
            Button {
                recorder.stop()
            } label: {
                HStack(spacing: 6) {
                    Rectangle().fill(.white).frame(width: 8, height: 8)
                    Text("Stop and save")
                }
            }
            .buttonStyle(SettingsButtonStyle(kind: .danger))
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// A source's live level, as a bar.
private struct LevelMeter: View {
    @Environment(\.theme) private var theme
    let title: String
    let symbol: Lucide
    let level: Float
    let isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Icon(symbol, size: 12).foregroundStyle(theme.textTertiary).frame(width: 14)
            Text(title).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary).frame(width: 78, alignment: .leading)
            if isOn {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(theme.surfaceRaised)
                        Rectangle().fill(theme.glow).frame(width: geo.size.width * CGFloat(Self.scale(level)))
                            .animation(.linear(duration: 0.12), value: level)
                    }
                }
                .frame(height: 6)
            } else {
                Text("Off").font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textTertiary)
                Spacer()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "\(Int(Self.scale(level) * 100)) percent" : "Off")
    }

    /// Decibels, so quiet speech still moves the bar: -50 dB is empty, 0 dB full.
    static func scale(_ peak: Float) -> Float {
        guard peak > 0 else { return 0 }
        return min(1, max(0, (20 * log10(peak) + 50) / 50))
    }
}

/// Settings ▸ General ▸ Recording.
struct RecordingSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        SettingsCard(title: "Recording",
                     footer: "Records what Groyp Surfer plays, such as the other people in a meeting, and your microphone into one audio file. Other apps aren’t recorded. Start it from the microphone button in the toolbar or View ▸ Record Meeting Audio (⌥⌘R). Everything stays on this Mac. Tell the others in the meeting that you’re recording.") {
            SettingsRow(title: "Save recordings to", detail: recorder.folderDisplayPath) {
                HStack(spacing: 8) {
                    Button("Show") { showFolder() }
                        .buttonStyle(SettingsButtonStyle())
                    Button("Change…") { recorder.chooseFolder(in: store.window) }
                        .buttonStyle(SettingsButtonStyle())
                    if !recorder.isDefaultFolder {
                        Button("Use Default") { recorder.useDefaultFolder() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
                .fixedSize()
            }
            RowDivider()
            SettingsRow(title: "Format",
                        detail: recorder.format == .mp3 ? "MP3, mono, 96 kbps: plays everywhere, about 43 MB an hour." : "M4A (AAC), mono, 64 kbps: smaller, about 29 MB an hour.") {
                SegmentedChoice(options: MeetingRecorder.Format.allCases, label: \.label, selection: $recorder.format)
            }
            RowDivider()
            ToggleRow(title: "Include my microphone", isOn: $recorder.includesMicrophone,
                      detail: "Mixes in your own voice. With speakers instead of headphones, the others may be heard twice.")
            RowDivider()
            ToggleRow(title: "Show the record button in the toolbar", isOn: $recorder.showsToolbarButton,
                      detail: "The red indicator always shows while recording.")
        }
    }

    private func showFolder() {
        try? FileManager.default.createDirectory(at: recorder.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([recorder.folder])
    }
}

/// View ▸ Record Meeting Audio / Stop Recording (⌥⌘R).
struct RecordingMenuItem: View {
    let store: TabStore?
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        Button(recorder.isRecording ? "Stop Recording" : "Record Meeting Audio") {
            recorder.toggle(store: store)
        }
        .keyboardShortcut("r", modifiers: [.command, .option])
        .disabled(recorder.isStarting)
    }
}
