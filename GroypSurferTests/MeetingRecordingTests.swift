import AVFoundation
import CoreAudio
import XCTest
@testable import GroypSurfer

/// Meeting recording: mixing the tab sound with the microphone, the MP3 and M4A files, and names.
final class MeetingRecordingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Mixing

    func testMixAveragesEachSourceAndAddsThem() {
        // Microphone: one buffer, 2 interleaved channels. Tap: one mono buffer.
        let frames = 4
        var mic: [Float] = [0.2, 0.4, -0.2, -0.4, 0, 0, 0.9, 0.9]
        var tap: [Float] = [0.1, 0.1, 0.5, 0.8]
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        var mixed = [Float](repeating: 0, count: frames)
        var micSum = mixed, pageSum = mixed
        let levels = mic.withUnsafeMutableBytes { micBytes in
            tap.withUnsafeMutableBytes { tapBytes in
                list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(micBytes.count), mData: micBytes.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(tapBytes.count), mData: tapBytes.baseAddress)
                return mixed.withUnsafeMutableBufferPointer { out in
                    micSum.withUnsafeMutableBufferPointer { m in
                        pageSum.withUnsafeMutableBufferPointer { p in
                            MeetingAudioCapture.mix(list, frames: frames, microphoneChannels: 2, mic: m, pages: p, into: out)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(mixed[0], 0.4, accuracy: 0.0001) // 0.3 + 0.1
        XCTAssertEqual(mixed[1], -0.2, accuracy: 0.0001) // -0.3 + 0.1
        XCTAssertEqual(mixed[2], 0.5, accuracy: 0.0001) // 0 + 0.5
        XCTAssertEqual(mixed[3], 1, accuracy: 0.0001)   // 0.9 + 0.8, held at 1
        XCTAssertEqual(levels.microphone, 0.9, accuracy: 0.0001)
        XCTAssertEqual(levels.pages, 0.8, accuracy: 0.0001)
    }

    func testMixWithoutMicrophoneIsJustTheTabs() {
        var tap: [Float] = [0.25, -0.5]
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(list.unsafeMutablePointer) }
        var mixed: [Float] = [0, 0], m: [Float] = [0, 0], p: [Float] = [0, 0]
        let levels = tap.withUnsafeMutableBytes { bytes in
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            return mixed.withUnsafeMutableBufferPointer { out in
                m.withUnsafeMutableBufferPointer { mic in
                    p.withUnsafeMutableBufferPointer { pages in
                        MeetingAudioCapture.mix(list, frames: 2, microphoneChannels: 0, mic: mic, pages: pages, into: out)
                    }
                }
            }
        }
        XCTAssertEqual(mixed, [0.25, -0.5])
        XCTAssertEqual(levels.microphone, 0)
        XCTAssertEqual(levels.pages, 0.5)
    }

    // MARK: Files

    func testMP3FilePlaysForTheRecordedLength() throws {
        let url = folder.appendingPathComponent("tone.mp3")
        let encoder = try MP3RecordingEncoder(url: url, sampleRate: 48_000)
        try feedTone(seconds: 3, rate: 48_000, to: encoder)
        try encoder.finish()
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 3, accuracy: 0.1)
        let bytes = try Data(contentsOf: url)
        // ~96 kbps for 3 seconds.
        XCTAssertEqual(Double(bytes.count), 3 * 96_000 / 8, accuracy: 4_000)
        XCTAssertTrue(bytes.range(of: Data("LAME".utf8)) != nil, "the first frame carries the LAME tag")
    }

    func testMP3AcceptsAHeadsetSampleRate() throws {
        let url = folder.appendingPathComponent("headset.mp3")
        let encoder = try MP3RecordingEncoder(url: url, sampleRate: 16_000)
        try feedTone(seconds: 2, rate: 16_000, to: encoder)
        try encoder.finish()
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 2, accuracy: 0.15)
    }

    func testM4AFilePlaysForTheRecordedLength() throws {
        let url = folder.appendingPathComponent("tone.m4a")
        let encoder = try M4ARecordingEncoder(url: url, sampleRate: 48_000)
        try feedTone(seconds: 2, rate: 48_000, to: encoder)
        try encoder.finish()
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 2, accuracy: 0.1)
    }

    func testM4AConvertsFastMicrophonesDown() throws {
        let url = folder.appendingPathComponent("fast.m4a")
        let encoder = try M4ARecordingEncoder(url: url, sampleRate: 96_000)
        try feedTone(seconds: 1, rate: 96_000, to: encoder)
        try encoder.finish()
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 1, accuracy: 0.1)
    }

    // MARK: Names

    func testFileNameUsesDateAndMeetingTitle() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 11; parts.day = 19; parts.hour = 14; parts.minute = 5
        let date = Calendar.current.date(from: parts)!
        XCTAssertEqual(MeetingRecorder.fileName(title: "Meet – abc/def: weekly", date: date),
                       "2026-11-19 14.05 Meet – abc-def- weekly")
        XCTAssertEqual(MeetingRecorder.fileName(title: nil, date: date), "2026-11-19 14.05 Recording")
        XCTAssertEqual(MeetingRecorder.fileName(title: "  ..hidden", date: date), "2026-11-19 14.05 hidden")
    }

    func testUniqueFileDoesNotOverwrite() throws {
        let first = MeetingRecorder.uniqueFile(in: folder, name: "Call", ext: "mp3")
        XCTAssertEqual(first.lastPathComponent, "Call.mp3")
        try Data().write(to: first)
        XCTAssertEqual(MeetingRecorder.uniqueFile(in: folder, name: "Call", ext: "mp3").lastPathComponent, "Call 2.mp3")
    }

    func testClock() {
        XCTAssertEqual(MeetingRecorder.clock(5), "0:05")
        XCTAssertEqual(MeetingRecorder.clock(754), "12:34")
        XCTAssertEqual(MeetingRecorder.clock(3_723), "1:02:03")
    }

    @MainActor
    func testSettingsAreRemembered() {
        let suite = "rec-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = MeetingRecorder(defaults: defaults)
        XCTAssertEqual(recorder.format, .mp3)
        XCTAssertTrue(recorder.includesMicrophone)
        XCTAssertTrue(recorder.isDefaultFolder)
        // Tests never rename a real folder, so an old ~/Downloads/Parallax Recordings stays in use here.
        XCTAssertTrue(recorder.folderDisplayPath.hasSuffix("Downloads/Groyp Surfer Recordings")
                      || recorder.folderDisplayPath.hasSuffix("Downloads/Parallax Recordings"))
        recorder.format = .m4a
        recorder.includesMicrophone = false
        let again = MeetingRecorder(defaults: defaults)
        XCTAssertEqual(again.format, .m4a)
        XCTAssertFalse(again.includesMicrophone)
    }

    private func feedTone(seconds: Double, rate: Double, to encoder: RecordingEncoder) throws {
        let block = 512
        let total = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: block)
        var done = 0
        while done < total {
            let n = min(block, total - done)
            for i in 0..<n { samples[i] = 0.3 * sin(2 * .pi * 440 * Float(done + i) / Float(rate)) }
            try samples.withUnsafeBufferPointer { try encoder.append(UnsafeBufferPointer(rebasing: $0[0..<n])) }
            done += n
        }
    }
}
