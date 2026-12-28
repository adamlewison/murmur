// Capturing a meeting's sound: the microphone, and for calls the sound coming out of the Mac
// (Teams, Zoom, Meet…) through a Core Audio tap. Both become 16 kHz mono, the rate Whisper and the
// speaker finder want, are written to a WAV file per track, and are cut into utterances at pauses.

import AVFoundation
import CoreAudio

let meetingSampleRate = 16_000.0

/// Converts any PCM buffer to 16 kHz mono Float32 samples, averaging stereo down to one channel.
final class Downmixer {
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: meetingSampleRate, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var input: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        if input != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: output)
            converter?.downmix = true
            input = buffer.format
        }
        guard let converter, buffer.frameLength > 0 else { return [] }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * meetingSampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
        var handedOver = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if handedOver {
                status.pointee = .noDataNow
                return nil
            }
            handedOver = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}

/// A source of sound for a meeting. `onSamples` gets 16 kHz mono samples, on a background queue.
protocol SoundSource: AnyObject {
    func start(onSamples: @escaping ([Float]) -> Void) throws
    func stop()
}

// MARK: - Microphone

/// The default microphone, via AVAudioEngine. Keeps going when the microphone changes (AirPods plugged in).
final class MicrophoneSource: SoundSource {
    private var engine = AVAudioEngine()
    private let downmixer = Downmixer()
    private var onSamples: (([Float]) -> Void)?
    private var observer: NSObjectProtocol?

    func start(onSamples: @escaping ([Float]) -> Void) throws {
        self.onSamples = onSamples
        try startEngine()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, (note.object as? AVAudioEngine) === self.engine else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.engine = AVAudioEngine()
            try? self.startEngine()
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MurmurError.microphone }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.onSamples?(self.downmixer.convert(buffer))
        }
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        onSamples = nil
    }
}

// MARK: - The call (everything the Mac plays)

enum CallAudioError: LocalizedError {
    case failed(String, OSStatus)
    var errorDescription: String? {
        switch self {
        case .failed(let step, let status): "Couldn't listen to the call's sound (\(step), error \(status))."
        }
    }
}

/// Everything the Mac plays, except Murmur's own sounds, through a Core Audio process tap (macOS 14.2+).
/// The first time, macOS asks to allow "System Audio Recording"; until it's allowed the tap hears silence.
///
/// The tap is recorded on its own, not tied to the speakers or headphones. Tied to them, it runs at their
/// rate, which drops when a call starts using AirPods' microphone, while the tap's format still says
/// 48 kHz: the call came out as fast, high-pitched squeaks.
final class CallAudioSource: SoundSource {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var format: AVAudioFormat? // read and changed on `queue` once started
    private let queue = DispatchQueue(label: "murmur.call-audio")
    private let downmixer = Downmixer()

    func start(onSamples: @escaping ([Float]) -> Void) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownProcessObject().map { [$0] } ?? [])
        description.uuid = UUID()
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &tapID), "creating the tap")

        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd), "reading its format")

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Murmur call audio",
            kAudioAggregateDeviceUIDKey: "local.murmur.call-audio.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID), "creating its device")

        // Sound arrives at the device's rate, whatever the tap's format says, so go by the device.
        format = Self.format(asbd, at: deviceRate())
        guard format != nil else {
            stop()
            throw CallAudioError.failed("reading its format", -1)
        }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, let rate = self.deviceRate() else { return }
            self.format = Self.format(asbd, at: rate)
        }
        var rateAddress = Self.rateAddress
        try check(AudioObjectAddPropertyListenerBlock(deviceID, &rateAddress, queue, listener), "watching its rate")
        rateListener = listener

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { [weak self] _, input, _, _, _ in
            guard let self, let format = self.format,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            onSamples(self.downmixer.convert(buffer))
        }, "listening")
        try check(AudioDeviceStart(deviceID, procID), "starting")
    }

    func stop() {
        if deviceID != kAudioObjectUnknown {
            AudioDeviceStop(deviceID, procID)
            if let procID { AudioDeviceDestroyIOProcID(deviceID, procID) }
            var rateAddress = Self.rateAddress
            if let rateListener { AudioObjectRemovePropertyListenerBlock(deviceID, &rateAddress, queue, rateListener) }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        rateListener = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr {
            stop()
            throw CallAudioError.failed(step, status)
        }
    }

    /// Murmur's own Core Audio process, so its start and finish sounds aren't in the call track.
    private func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static let rateAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    /// The rate sound is really arriving at; nil if it can't be read.
    private func deviceRate() -> Double? {
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        var address = Self.rateAddress
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return status == noErr && rate > 0 ? rate : nil
    }

    private static func format(_ description: AudioStreamBasicDescription, at rate: Double?) -> AVAudioFormat? {
        var description = description
        if let rate { description.mSampleRate = rate }
        return AVAudioFormat(streamDescription: &description)
    }
}

// MARK: - Cutting at pauses

/// A stretch of speech from one track: `start` is its first sample's index from the start of the track.
struct Utterance {
    let start: Int
    let samples: [Float]
    var startSeconds: Double { Double(start) / meetingSampleRate }
    var endSeconds: Double { Double(start + samples.count) / meetingSampleRate }
}

/// Cuts a stream of 16 kHz samples into utterances of 15 to 28 s, by loudness against the room's own noise.
/// Whisper reads 30 s at a time and needs the words around a word to get it right, so short clips read badly.
/// Past 15 s an utterance ends at 1 s of quiet; at 28 s it's cut at its quietest moment since 15 s.
final class UtteranceCutter {
    private static let frameLength = 480 // 30 ms
    private static let preroll = 10 // frames kept from before speech starts (300 ms)
    private static let shortest = 500 // frames (15 s)
    private static let longest = 933 // frames (28 s)

    private var pending: [Float] = []
    private var position = 0 // samples consumed so far
    private var noiseFloor: Float = -60
    private var recent: [[Float]] = [] // the last few frames before speech, for the pre-roll
    private var current: [Float] = []
    private var currentStart = 0
    private var frameLoudness: [Float] = [] // per frame of `current`
    private var speechFrames = 0
    private var quietFrames = 0
    /// The last frame's loudness, 0 (silence) to 1 (loud), for a level meter.
    private(set) var level: Float = 0

    func feed(_ samples: [Float]) -> [Utterance] {
        pending += samples
        var done: [Utterance] = []
        var offset = 0
        while pending.count - offset >= Self.frameLength {
            let frame = Array(pending[offset ..< offset + Self.frameLength])
            offset += Self.frameLength
            if let utterance = take(frame) { done.append(utterance) }
        }
        pending.removeFirst(offset)
        return done
    }

    /// Whatever speech is left when the meeting stops.
    func flush() -> Utterance? {
        defer { reset() }
        return speechFrames >= 10 ? Utterance(start: currentStart, samples: current) : nil
    }

    private func take(_ frame: [Float]) -> Utterance? {
        let rms = sqrt(frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count))
        let db = 20 * log10(max(rms, 1e-7))
        level = min(1, max(0, (db + 55) / 45))
        // The noise floor drops quickly to quiet frames and creeps up slowly, so speech doesn't become "noise".
        noiseFloor = db < noiseFloor ? noiseFloor * 0.7 + db * 0.3 : min(noiseFloor + 0.01, -30)
        let isSpeech = db > max(noiseFloor + 10, -52)
        defer { position += frame.count }

        if current.isEmpty {
            recent.append(frame)
            if recent.count > Self.preroll { recent.removeFirst() }
            guard isSpeech else { return nil }
            current = recent.flatMap { $0 }
            frameLoudness = recent.map { _ in -90 }
            currentStart = position + frame.count - current.count
            recent = []
            speechFrames = 1
            quietFrames = 0
            frameLoudness[frameLoudness.count - 1] = db
            return nil
        }

        current += frame
        frameLoudness.append(db)
        if isSpeech {
            speechFrames += 1
            quietFrames = 0
        } else {
            quietFrames += 1
        }
        if frameLoudness.count >= Self.shortest, quietFrames >= 33 {
            let keep = current.count - max(0, quietFrames - 7) * Self.frameLength // keep 0.2 s of the pause
            let utterance = speechFrames >= 10 ? Utterance(start: currentStart, samples: Array(current[..<keep])) : nil
            reset()
            return utterance
        }
        return frameLoudness.count >= Self.longest ? cutAtQuietest() : nil
    }

    /// Splits a full-length utterance at its quietest quarter of a second since 15 s, carrying the rest on.
    private func cutAtQuietest() -> Utterance {
        func loudness(around i: Int) -> Float { frameLoudness[max(0, i - 4) ... min(frameLoudness.count - 1, i + 4)].reduce(0, +) }
        let quietest = (Self.shortest ..< frameLoudness.count - 4).min { loudness(around: $0) < loudness(around: $1) }!
        let cut = quietest * Self.frameLength
        let utterance = Utterance(start: currentStart, samples: Array(current[..<cut]))
        current = Array(current[cut...])
        frameLoudness = Array(frameLoudness[quietest...])
        currentStart += cut
        speechFrames = frameLoudness.filter { $0 > noiseFloor + 10 }.count
        quietFrames = 0
        return utterance
    }

    private func reset() {
        current = []
        frameLoudness = []
        speechFrames = 0
        quietFrames = 0
    }
}

// MARK: - Files

/// Writes one track to a 16 kHz mono 16-bit WAV as it's recorded.
final class TrackWriter {
    private var file: AVAudioFile?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: meetingSampleRate, channels: 1, interleaved: false)!

    init(url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: meetingSampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func write(_ samples: [Float]) {
        guard let file, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try? file.write(from: buffer)
    }

    func close() {
        file?.close()
        file = nil
    }
}

enum WAV {
    /// 16 kHz mono 16-bit WAV bytes, what whisper-server reads.
    static func encode(_ samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(meetingSampleRate)); put(UInt32(meetingSampleRate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(bytes)
        for sample in samples { put(Int16(max(-1, min(1, sample)) * 32767)) }
        return data
    }

    /// Samples `from`–`to` seconds of a 16 kHz mono file, e.g. to transcribe one speaker's part again.
    static func read(_ url: URL, from: Double = 0, to: Double? = nil) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else { return [] }
        let rate = file.processingFormat.sampleRate
        let first = AVAudioFramePosition(max(0, from) * rate)
        let last = min(file.length, to.map { AVAudioFramePosition($0 * rate) } ?? file.length)
        guard last > first, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(last - first)) else { return [] }
        file.framePosition = first
        try? file.read(into: buffer, frameCount: AVAudioFrameCount(last - first))
        guard let data = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }

    /// Fixes the sizes in a WAV's header when Murmur stopped before closing it (they're written last),
    /// so everything recorded can be read. Leaves a good file alone.
    static func repair(_ url: URL) {
        guard let handle = try? FileHandle(forUpdating: url) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 44 else { return }
        try? handle.seek(toOffset: 0)
        guard let header = try? handle.read(upToCount: 8192), header.count >= 20 else { return }
        func uint32(_ at: Int) -> UInt32 { header[at ..< at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func write(_ value: UInt32, at offset: UInt64) {
            try? handle.seek(toOffset: offset)
            withUnsafeBytes(of: value.littleEndian) { handle.write(Data($0)) }
        }
        var offset = 12
        while offset + 8 <= header.count {
            let id = String(decoding: header[offset ..< offset + 4], as: UTF8.self)
            if id == "data" {
                let actual = UInt32(size) - UInt32(offset + 8)
                guard uint32(offset + 4) != actual else { return }
                write(actual, at: UInt64(offset + 4))
                write(UInt32(size) - 8, at: 4)
                return
            }
            offset += 8 + Int(uint32(offset + 4))
        }
    }

    static func duration(_ url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
