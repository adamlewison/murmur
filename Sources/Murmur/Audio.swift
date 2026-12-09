// Recording the microphone, and typing the result into the focused app.

import AppKit
import AVFoundation

/// Records the microphone to a 16 kHz mono WAV, the format both engines want.
@MainActor
final class Recorder {
    private static let minimumSeconds: TimeInterval = 0.3
    private static let silenceThresholdDb: Float = -45 // a recording never louder than this is silence

    private var recorder: AVAudioRecorder?
    private var meter: Timer?
    private var loudestDb: Float = -160
    /// Called about 20 times a second while recording with the loudness, 0 (silence) to 1 (loud).
    var onLevel: ((CGFloat) -> Void)?

    func start() throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let r = try AVAudioRecorder(url: Paths.recording, settings: settings)
        r.isMeteringEnabled = true
        guard r.record() else { throw MurmurError.microphone }
        recorder = r
        loudestDb = -160
        meter = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let r = self.recorder else { return }
                r.updateMeters()
                let db = r.averagePower(forChannel: 0)
                self.loudestDb = max(self.loudestDb, db)
                self.onLevel?(CGFloat(min(1, max(0, (db + 50) / 42))))
            }
        }
    }

    /// Stops recording. Returns the file, or nil if it was too short or never louder than silence.
    func stop() -> URL? {
        meter?.invalidate()
        meter = nil
        guard let r = recorder else { return nil }
        let seconds = r.currentTime
        r.stop()
        recorder = nil
        return seconds >= Self.minimumSeconds && loudestDb > Self.silenceThresholdDb ? Paths.recording : nil
    }
}

@MainActor
enum Paster {
    /// Pastes `text` into the focused app via the clipboard, then puts the clipboard back.
    static func insert(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Tells clipboard managers not to keep it.
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ours = pasteboard.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: isDown) // 9 = V
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard pasteboard.changeCount == ours else { return } // something else copied since
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved) }
        }
    }
}

/// An engine's raw text as one clean line: no "[BLANK_AUDIO]"-style tags, no line breaks.
/// e.g. " Hello there.\n [BLANK_AUDIO]" → "Hello there."
func cleanTranscript(_ raw: String) -> String {
    raw.replacingOccurrences(of: #"\[[^\]]*\]|♪"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
