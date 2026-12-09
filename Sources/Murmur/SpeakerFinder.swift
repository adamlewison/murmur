// Telling voices apart ("who spoke when"), on this Mac's Neural Engine, with FluidAudio's offline
// pipeline: pyannote finds speech, WeSpeaker fingerprints each voice, VBx groups the fingerprints.
// Its models (about 30 MB) are downloaded once, the first time a meeting needs them.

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
    @MainActor private static var models: OfflineDiarizerModels?

    /// Downloads (first time) and loads the models. Safe to call again; cheap once loaded.
    @MainActor
    static func prepare() async throws -> OfflineDiarizerModels {
        if let models { return models }
        let directory = self.directory
        let loaded = try await Task.detached { try await OfflineDiarizerModels.load(from: directory) }.value
        models = loaded
        return loaded
    }

    /// The voices in a 16 kHz mono WAV, in time order.
    @MainActor
    static func voices(in file: URL) async throws -> [VoiceSpan] {
        let models = try await prepare()
        return try await Task.detached {
            let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
            manager.initialize(models: models)
            let result = try await manager.process(file)
            return result.segments
                .map { VoiceSpan(voice: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
                .sorted { $0.start < $1.start }
        }.value
    }
}
