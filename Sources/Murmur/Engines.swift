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

/// Turns a recording into text. One engine is loaded at a time.
@MainActor
protocol Engine: AnyObject {
    /// Loads the model so the first dictation doesn't wait for it. Safe to call again.
    func prepare() async throws
    /// Transcribes a 16 kHz mono WAV, nudging spelling towards `vocabulary` (["Murmur", "Kubernetes"]).
    func transcribe(_ audio: URL, vocabulary: [String]) async throws -> String
    /// Transcribes WAV bytes. `prompt` is text Whisper treats as what came just before: names to spell,
    /// and in a meeting the last few sentences, so a sentence split across two clips reads on.
    func transcribe(wav: Data, prompt: String) async throws -> String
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
                           "--language", "en", "--no-timestamps"]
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
        let prompt = vocabulary.isEmpty ? "" : vocabulary.joined(separator: ", ") + "."
        return try await transcribe(wav: try Data(contentsOf: audio), prompt: prompt)
    }

    func transcribe(wav: Data, prompt: String) async throws -> String {
        try await prepare()
        let boundary = "murmur-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in [("response_format", "text"), ("temperature", "0"), ("prompt", prompt)] {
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
        return String(decoding: data, as: UTF8.self)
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

