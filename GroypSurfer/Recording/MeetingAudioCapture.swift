import AudioToolbox
import CoreAudio
import Foundation

/// The process that macOS holds responsible for `pid`. WebKit plays page audio from its GPU
/// helper, which launchd starts, so its parent is not Groyp Surfer. Its responsible process is.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(for pid: pid_t) -> pid_t

/// Captures what Groyp Surfer plays (other people in a call, any page's sound) and, if asked, the
/// microphone, and hands them over mixed into one mono stream.
///
/// Page sound comes from a Core Audio process tap on Groyp Surfer's own processes only: the app and the
/// WebKit helpers it is responsible for. Other apps, and other browsers' WebKit helpers, are not in
/// it. The tap and the microphone sit in one private aggregate device, so both arrive in the same
/// callback on the same clock and need no separate syncing. The tap leaves playback as it is.
///
/// Needs macOS 14.2. The first recording asks the person to allow audio recording
/// (`NSAudioCaptureUsageDescription`), and the microphone if it is included.
final class MeetingAudioCapture: @unchecked Sendable {
    enum Failure: LocalizedError {
        case needsNewerMacOS
        case noAudioDevice
        case coreAudio(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case .needsNewerMacOS: "Recording needs macOS 14.2 or later."
            case .noAudioDevice: "No sound output or microphone is available."
            case .coreAudio(let step, let status): "Couldn’t \(step) (Core Audio error \(Self.code(status)))."
            }
        }

        private static func code(_ status: OSStatus) -> String {
            let bytes = withUnsafeBytes(of: status.bigEndian, Array.init)
            if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) { return "'" + String(decoding: bytes, as: UTF8.self) + "'" }
            return String(status)
        }
    }

    /// Peak level of each source over the last callback, 0…1.
    struct Levels: Equatable {
        var pages: Float = 0
        var microphone: Float = 0
    }

    let includesMicrophone: Bool
    /// The stream's sample rate. Known after `prepare()`.
    private(set) var sampleRate: Double = 48_000
    /// Called on the capture queue with each block of mixed mono samples, -1…1.
    var onSamples: ((UnsafeBufferPointer<Float>) -> Void)?

    private let queue = DispatchQueue(label: "local.groyp.recording.capture", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var tapDescription: AnyObject?
    private var processListener: AudioObjectPropertyListenerBlock?
    /// How many of the aggregate's input channels come first from the microphone. The tap's follow.
    private var microphoneChannels = 0
    private var mix: [Float] = []
    private var micSum: [Float] = []
    private var pageSum: [Float] = []
    private let levelLock = NSLock()
    private var peak = Levels()

    init(includesMicrophone: Bool) {
        self.includesMicrophone = includesMicrophone
    }

    deinit { stop() }

    // MARK: Start and stop

    /// Makes the tap and the aggregate device. Nothing is captured until `start()`.
    func prepare() throws {
        guard #available(macOS 14.2, *) else { throw Failure.needsNewerMacOS }
        let description = CATapDescription(monoMixdownOfProcesses: Self.groypAudioProcesses())
        description.uuid = UUID()
        description.name = "Groyp Surfer meeting recording"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "start capturing Groyp Surfer’s sound")
        tapID = tap
        tapDescription = description

        let microphone = includesMicrophone ? Self.defaultDevice(input: true) : nil
        guard let main = microphone ?? Self.defaultDevice(output: true), let mainUID = Self.uid(of: main) else {
            throw Failure.noAudioDevice
        }
        microphoneChannels = microphone.map { Self.channelCount(of: $0, scope: kAudioObjectPropertyScopeInput) } ?? 0

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Groyp Surfer Recorder",
            kAudioAggregateDeviceUIDKey: "local.groyp.recorder." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: mainUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: mainUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "set up the recorder")
        aggregateID = aggregate
        if let rate: Float64 = Self.property(aggregate, kAudioDevicePropertyNominalSampleRate), rate > 0 {
            sampleRate = rate
        }
        watchForNewProcesses()
    }

    func start() throws {
        var proc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.receive(input)
        }, "start recording")
        ioProc = proc
        try check(AudioDeviceStart(aggregateID, proc), "start recording")
    }

    /// Stops capture. Every block already captured has reached `onSamples` when this returns.
    func stop() {
        if let processListener {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, processListener)
            self.processListener = nil
        }
        if let ioProc {
            AudioDeviceStop(aggregateID, ioProc)
            AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            self.ioProc = nil
        }
        queue.sync {}
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        onSamples = nil
    }

    /// The loudest sample from each source since the last call.
    func takeLevels() -> Levels {
        levelLock.lock(); defer { levelLock.unlock() }
        let levels = peak
        peak = Levels()
        return levels
    }

    // MARK: Mixing

    private func receive(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var frames = 0
        for buffer in buffers where buffer.mNumberChannels > 0 && buffer.mDataByteSize > 0 {
            frames = max(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * Int(buffer.mNumberChannels)))
        }
        guard frames > 0 else { return }
        if mix.count < frames {
            mix = [Float](repeating: 0, count: frames)
            micSum = mix
            pageSum = mix
        }
        let stats = mix.withUnsafeMutableBufferPointer { mixed in
            micSum.withUnsafeMutableBufferPointer { mic in
                pageSum.withUnsafeMutableBufferPointer { pages in
                    Self.mix(buffers, frames: frames, microphoneChannels: microphoneChannels,
                             mic: mic, pages: pages, into: mixed)
                }
            }
        }
        levelLock.lock()
        peak.pages = max(peak.pages, stats.pages)
        peak.microphone = max(peak.microphone, stats.microphone)
        levelLock.unlock()
        mix.withUnsafeBufferPointer { onSamples?(UnsafeBufferPointer(rebasing: $0[0..<frames])) }
    }

    /// Averages each source's channels to mono, adds the two sources and keeps the sum in -1…1.
    /// Returns each source's peak. Channels before `microphoneChannels` are the microphone's.
    static func mix(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, microphoneChannels: Int,
                    mic: UnsafeMutableBufferPointer<Float>, pages: UnsafeMutableBufferPointer<Float>,
                    into mixed: UnsafeMutableBufferPointer<Float>) -> Levels {
        for i in 0..<frames { mic[i] = 0; pages[i] = 0 }
        var channel = 0, micCount = 0, pageCount = 0
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
            let isMic = channel < microphoneChannels
            let sum = isMic ? mic : pages
            for frame in 0..<count {
                var s: Float = 0
                for c in 0..<channels { s += samples[frame * channels + c] }
                sum[frame] += s
            }
            if isMic { micCount += channels } else { pageCount += channels }
            channel += channels
        }
        var levels = Levels()
        let micScale = micCount > 0 ? 1 / Float(micCount) : 0
        let pageScale = pageCount > 0 ? 1 / Float(pageCount) : 0
        for i in 0..<frames {
            let m = mic[i] * micScale, p = pages[i] * pageScale
            levels.microphone = max(levels.microphone, abs(m))
            levels.pages = max(levels.pages, abs(p))
            mixed[i] = min(1, max(-1, m + p))
        }
        return levels
    }

    // MARK: Which processes

    /// Core Audio's objects for Groyp Surfer and every process macOS holds Groyp Surfer responsible for.
    static func groypAudioProcesses() -> [AudioObjectID] {
        let me = getpid()
        return processObjects().filter { object in
            guard let pid: pid_t = property(object, kAudioProcessPropertyPID), pid > 0 else { return false }
            return pid == me || responsiblePID(for: pid) == me
        }
    }

    /// A page that starts playing after recording began may bring up a new WebKit helper. Add it.
    private func watchForNewProcesses() {
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refreshProcesses() }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) == noErr {
            processListener = listener
        }
    }

    private func refreshProcesses() {
        guard #available(macOS 14.2, *), let description = tapDescription as? CATapDescription,
              tapID != kAudioObjectUnknown else { return }
        let current = Self.groypAudioProcesses()
        guard Set(current) != Set(description.processes) else { return }
        description.processes = current
        var address = Self.address(kAudioTapPropertyDescription)
        // The property is a reference to the description object.
        var reference = Unmanaged.passUnretained(description).toOpaque()
        AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &reference)
    }

    // MARK: Core Audio helpers

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw Failure.coreAudio(step, status) }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        let value = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { value.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.load(as: T.self)
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func defaultDevice(input: Bool = false, output: Bool = false) -> AudioDeviceID? {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        guard let device: AudioDeviceID = property(AudioObjectID(kAudioObjectSystemObject), selector),
              device != kAudioObjectUnknown else { return nil }
        if input, channelCount(of: device, scope: kAudioObjectPropertyScopeInput) == 0 { return nil }
        return device
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var address = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func channelCount(of device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
