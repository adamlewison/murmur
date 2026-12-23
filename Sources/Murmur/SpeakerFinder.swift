// Telling voices apart ("who spoke when"), on this Mac, with NVIDIA's Nemotron 3 Diarization through
// FluidAudio. It follows the conversation directly (up to 8 people) rather than grouping voice
// fingerprints, so it keeps up with quick back-and-forth between people at one microphone.
// Its model (about 190 MB) is downloaded once, the first time a meeting needs it.

import FluidAudio
import Foundation

/// One stretch of one voice, e.g. { voice: "S2", start: 12.5, end: 19.0 } (seconds).
struct VoiceSpan {
    let voice: String
    let start: Double
    let end: Double
}

enum SpeakerFinder {
    static let directory = Paths.support.appendingPathComponent("Speaker models", isDirectory: true)
    /// The whole-recording profile: the most accurate, and it reads a meeting in about a second.
    private static let config = Nemotron3Config.offline

    /// Downloads the model if it isn't on this Mac yet, so it's ready when the meeting ends.
    static func prepare() async throws {
        _ = try await Nemotron3Models.loadFromHuggingFace(config: config, cacheDirectory: directory)
    }

    /// The voices in a recording, in time order.
    static func voices(in file: URL) async throws -> [VoiceSpan] {
        let directory = self.directory, config = self.config
        return try await Task.detached {
            let models = try await Nemotron3Models.loadFromHuggingFace(config: config, cacheDirectory: directory)
            let audio = try AudioConverter().resampleAudioFile(path: file.path)
            let (probabilities, frames) = try Nemotron3Diarizer(config: config, models: models).processComplete(audio)
            return Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames)
                .map { VoiceSpan(voice: "S\($0.speakerIndex)", start: Double($0.startSeconds), end: Double($0.endSeconds)) }
                .sorted { $0.start < $1.start }
        }.value
    }
}
