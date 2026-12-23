// The speech-to-text engines Murmur can use, and the list of models the menu offers.

import Foundation

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    /// Murmur's data folder. MURMUR_DATA points it somewhere else, for trying things out on a copy.
    static let support = ProcessInfo.processInfo.environment["MURMUR_DATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? home.appendingPathComponent("Library/Application Support/Murmur", isDirectory: true)
    static let vocabulary = support.appendingPathComponent("vocabulary.txt")
    static let serverLog = home.appendingPathComponent("Library/Logs/Murmur-whisper.log")
    static let recording = FileManager.default.temporaryDirectory.appendingPathComponent("murmur.wav")
    static let whisperServer = ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

enum MurmurError: LocalizedError {
    case serverUnavailable, badResponse(Int), microphone

    var errorDescription: String? {
        switch self {
        case .serverUnavailable: "Whisper didn't start (see ~/Library/Logs/Murmur-whisper.log)"
        case .badResponse(let code): "Whisper answered \(code)"
        case .microphone: "Couldn't use the microphone"
        }
    }
}

/// A word, or a piece of one, as Whisper wrote it: " Bid" then "food", or " time" then ".". A new word
/// starts with a space. `time` is when it was said, in seconds from the start of the clip.
struct TimedWord {
    let text: String
    let time: Double
}

/// Turns a recording into text. One engine is loaded at a time.
@MainActor
protocol Engine: AnyObject {
    /// Loads the model so the first dictation doesn't wait for it. Safe to call again.
    func prepare() async throws
    /// Transcribes a 16 kHz mono WAV, nudging spelling towards `vocabulary` (["Murmur", "Kubernetes"]).
    func transcribe(_ audio: URL, vocabulary: [String]) async throws -> String
    /// Transcribes one clip of a meeting (a 16 kHz mono WAV, up to 30 s), with when each word was said.
    func words(in wav: Data, vocabulary: [String]) async throws -> [TimedWord]
    /// Frees the model's memory (and stops whisper-server).
    func unload()
}

// MARK: - Whisper (whisper.cpp server, GPU)

/// Runs whisper-server with one model loaded, so a dictation never waits for a model load.
@MainActor
final class WhisperEngine: Engine {
    private static let port = 8178
    private let model: URL
    private var process: Process?
    private let base = URL(string: "http://127.0.0.1:\(port)")!

    init(model: URL) { self.model = model }

    /// Stops any whisper-server a previous Murmur left behind (after a crash), so the port is ours.
    static func stopLeftovers() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "whisper-server .*--port \(port)"]
        try? pkill.run()
        pkill.waitUntilExit()
    }

    func prepare() async throws {
        guard let binary = Paths.whisperServer else { throw MurmurError.serverUnavailable }
        if process?.isRunning != true {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = ["--model", model.path, "--host", "127.0.0.1", "--port", String(Self.port),
                           "--language", "en", "--no-timestamps"] + alignment
            FileManager.default.createFile(atPath: Paths.serverLog.path, contents: nil)
            let log = try? FileHandle(forWritingTo: Paths.serverLog)
            p.standardOutput = log
            p.standardError = log
            try p.run()
            process = p
        }
        let deadline = Date().addingTimeInterval(30)
        while !(await isAnswering()) {
            guard Date() < deadline, process?.isRunning == true else { throw MurmurError.serverUnavailable }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    func transcribe(_ audio: URL, vocabulary: [String]) async throws -> String {
        let data = try await infer(try Data(contentsOf: audio), vocabulary: vocabulary, fields: [("response_format", "text")])
        return String(decoding: data, as: UTF8.self)
    }

    func words(in wav: Data, vocabulary: [String]) async throws -> [TimedWord] {
        struct Answer: Decodable {
            struct Segment: Decodable { let words: [Word]? }
            struct Word: Decodable { let word: String; let start: Double; let t_dtw: Int? }
            let segments: [Segment]
        }
        guard let data = try? await infer(wav, vocabulary: vocabulary, fields: [("response_format", "verbose_json"), ("no_timestamps", "false")]),
              // Whisper can split one character across two words, which isn't valid UTF-8 until it's repaired.
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(String(decoding: data, as: UTF8.self).utf8)) else {
            // No times to be had: keep what was said, as one line, rather than lose the clip.
            let text = try await infer(wav, vocabulary: vocabulary, fields: [("response_format", "text")])
            return [TimedWord(text: String(decoding: text, as: UTF8.self), time: 0)]
        }
        // Aligned times (t_dtw, in hundredths of a second) stay right across pauses; `start` can be seconds out.
        return answer.segments.flatMap { $0.words ?? [] }.map { word in
            let aligned = word.t_dtw.flatMap { $0 >= 0 ? Double($0) / 100 : nil }
            return TimedWord(text: word.word, time: aligned ?? word.start)
        }
    }

    /// Switches on Whisper's word alignment, which needs to know the model, e.g. "large.v3.turbo" for
    /// ggml-large-v3-turbo-q5_0.bin. Empty for a model it doesn't know; word times are then rougher.
    private var alignment: [String] {
        let name = model.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "ggml-", with: "")
            .replacingOccurrences(of: #"-q\d.*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "-", with: ".")
        let known = ["tiny", "tiny.en", "base", "base.en", "small", "small.en", "medium", "medium.en",
                     "large.v1", "large.v2", "large.v3", "large.v3.turbo"]
        return known.contains(name) ? ["--dtw", name, "--no-flash-attn"] : []
    }

    /// Sends a WAV to whisper-server. The vocabulary goes in the prompt, which nudges its spelling.
    private func infer(_ wav: Data, vocabulary: [String], fields: [(String, String)]) async throws -> Data {
        try await prepare()
        let prompt = vocabulary.isEmpty ? "" : vocabulary.joined(separator: ", ") + "."
        let boundary = "murmur-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields + [("temperature", "0"), ("prompt", prompt)] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: base.appendingPathComponent("inference"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MurmurError.badResponse(code) }
        return data
    }

    func unload() {
        process?.terminate()
        process?.waitUntilExit() // free the port before the next server starts
        process = nil
    }

    private func isAnswering() async -> Bool {
        var request = URLRequest(url: base)
        request.timeoutInterval = 0.5
        let response = try? await URLSession.shared.data(for: request).1
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}

