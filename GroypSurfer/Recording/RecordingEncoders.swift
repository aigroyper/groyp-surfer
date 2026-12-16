import AVFoundation
import Foundation

/// Writes mono samples (-1…1) to an audio file as they arrive.
protocol RecordingEncoder: AnyObject {
    func append(_ samples: UnsafeBufferPointer<Float>) throws
    /// Writes what is left and closes the file.
    func finish() throws
}

enum RecordingEncoderError: LocalizedError {
    case setup(String)
    case write(String)

    var errorDescription: String? {
        switch self {
        case .setup(let detail): "Couldn’t start the audio file: \(detail)"
        case .write(let detail): "Couldn’t write the audio file: \(detail)"
        }
    }
}

/// MP3 through LAME 3.100 (LGPL, built into the app from Vendor/LAME). Constant bitrate with a LAME
/// tag in the first frame, so players show the right length.
final class MP3RecordingEncoder: RecordingEncoder {
    /// Mono speech and the odd shared video sound good at this rate: about 43 MB an hour.
    static let bitrate: Int32 = 96

    private let lame: OpaquePointer
    private let file: FileHandle
    private var output = [UInt8](repeating: 0, count: 64 * 1024)
    private var closed = false

    init(url: URL, sampleRate: Double) throws {
        guard let lame = lame_init() else { throw RecordingEncoderError.setup("the MP3 encoder didn’t start.") }
        lame_set_in_samplerate(lame, Int32(sampleRate.rounded()))
        lame_set_num_channels(lame, 1)
        lame_set_mode(lame, MONO)
        lame_set_VBR(lame, vbr_off)
        lame_set_brate(lame, Self.bitrate)
        lame_set_quality(lame, 5)
        lame_set_bWriteVbrTag(lame, 1)
        guard lame_init_params(lame) >= 0 else {
            lame_close(lame)
            throw RecordingEncoderError.setup("the MP3 encoder can’t use \(Int(sampleRate)) Hz.")
        }
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let file = try? FileHandle(forWritingTo: url) else {
            lame_close(lame)
            throw RecordingEncoderError.setup("Groyp Surfer can’t write to \(url.deletingLastPathComponent().path).")
        }
        self.lame = lame
        self.file = file
    }

    deinit {
        if !closed {
            try? file.close()
            lame_close(lame)
        }
    }

    func append(_ samples: UnsafeBufferPointer<Float>) throws {
        guard !closed, let base = samples.baseAddress, !samples.isEmpty else { return }
        // LAME's worst case: 1.25 × samples + 7200 bytes.
        let needed = samples.count * 5 / 4 + 7200
        if output.count < needed { output = [UInt8](repeating: 0, count: needed) }
        let written = output.withUnsafeMutableBufferPointer { out in
            lame_encode_buffer_ieee_float(lame, base, base, Int32(samples.count), out.baseAddress, Int32(out.count))
        }
        guard written >= 0 else { throw RecordingEncoderError.write("MP3 encoder error \(written).") }
        try write(count: Int(written))
    }

    func finish() throws {
        guard !closed else { return }
        closed = true
        defer {
            try? file.close()
            lame_close(lame)
        }
        let flushed = output.withUnsafeMutableBufferPointer { lame_encode_flush(lame, $0.baseAddress, Int32($0.count)) }
        if flushed > 0 { try write(count: Int(flushed)) }
        // The first frame was kept free for the LAME tag (length, delay and padding). Fill it in.
        let tagSize = output.withUnsafeMutableBufferPointer { lame_get_lametag_frame(lame, $0.baseAddress, $0.count) }
        if tagSize > 0, tagSize <= output.count {
            try file.seek(toOffset: 0)
            try file.write(contentsOf: output[0..<tagSize])
        }
    }

    private func write(count: Int) throws {
        guard count > 0 else { return }
        do { try file.write(contentsOf: output[0..<count]) } catch {
            throw RecordingEncoderError.write(error.localizedDescription)
        }
    }
}

/// AAC in an .m4a file through Core Audio's own encoder.
final class M4ARecordingEncoder: RecordingEncoder {
    private var file: AVAudioFile?
    private let input: AVAudioFormat
    private let converter: AVAudioConverter?

    init(url: URL, sampleRate: Double) throws {
        // AAC takes at most 48 kHz. Faster microphones are converted down.
        let rate = min(sampleRate, 48_000)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
        ]
        if rate >= 44_100 { settings[AVEncoderBitRateKey] = 64_000 }
        guard let input = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw RecordingEncoderError.setup("unsupported sample rate \(Int(sampleRate)) Hz.")
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            self.file = file
            converter = rate == sampleRate ? nil : AVAudioConverter(from: input, to: file.processingFormat)
        } catch {
            throw RecordingEncoderError.setup(error.localizedDescription)
        }
        self.input = input
    }

    func append(_ samples: UnsafeBufferPointer<Float>) throws {
        guard let file, let base = samples.baseAddress, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        channel.update(from: base, count: samples.count)
        buffer.frameLength = AVAudioFrameCount(samples.count)
        do {
            if let converter { try file.write(from: convert(buffer, with: converter)) } else { try file.write(from: buffer) }
        } catch {
            throw RecordingEncoderError.write(error.localizedDescription)
        }
    }

    func finish() throws {
        if #available(macOS 15.0, *) { file?.close() }
        file = nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) throws -> AVAudioPCMBuffer {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return buffer }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        return out
    }
}
