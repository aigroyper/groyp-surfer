#if DEBUG
import Foundation

/// DEBUG automation for meeting recording. Launch with `-RecordingFolder <dir>` so runs keep
/// their files and settings apart from real ones.
extension DebugAutomation {
    static func recordCommand(_ cmd: String, _ arg: String, store: TabStore) async {
        let recorder = MeetingRecorder.shared
        switch cmd {
        case "record":
            await recorder.start(title: arg.isEmpty ? MeetingRecorder.meetingTitle(in: store) : arg)
            log("  record started=\(recorder.isRecording) file=\(recorder.currentFile?.path ?? "none") notice=\(recorder.notice ?? "none")")
        case "recordstop":
            recorder.stop()
            log("  record saved=\(recorder.lastSaved?.path ?? "none") seconds=\(Int(recorder.lastDuration)) notice=\(recorder.notice ?? "none")")
        case "recordstate":
            let processes = MeetingAudioCapture.parallaxAudioProcesses()
            log("  record recording=\(recorder.isRecording) pages=\(recorder.levels.pages) mic=\(recorder.levels.microphone) processes=\(processes.count) notice=\(recorder.notice ?? "none")")
        case "recordformat":
            recorder.format = MeetingRecorder.Format(rawValue: arg) ?? .mp3
        case "recordmic":
            recorder.includesMicrophone = arg != "off"
        default: break
        }
    }
}
#endif
