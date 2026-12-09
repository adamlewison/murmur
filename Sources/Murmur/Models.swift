// The Whisper models Murmur knows about: which are on this Mac, and downloading or deleting them.

import Foundation

/// One Whisper model, e.g. { file: "ggml-small.en.bin", title: "Small (English)", megabytes: 465 }.
/// Files dropped into Murmur's folder by hand show up too, with a title made from the file name.
struct WhisperModel: Identifiable, Hashable {
    let file: String
    let title: String
    let summary: String
    let megabytes: Int
    var recommended = false
    var id: String { file }

    var url: URL { Paths.support.appendingPathComponent(file) }
    var downloadURL: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(file)")! }

    static let catalog: [WhisperModel] = [
        WhisperModel(file: "ggml-small.en.bin", title: "Small · English",
                     summary: "The fastest. Fine for clear speech, more slips on names.", megabytes: 465),
        WhisperModel(file: "ggml-large-v3-turbo-q5_0.bin", title: "Large v3 Turbo",
                     summary: "The best balance of speed and accuracy.", megabytes: 547, recommended: true),
        WhisperModel(file: "ggml-large-v3-turbo-q8_0.bin", title: "Large v3 Turbo · High precision",
                     summary: "The same model at higher precision: a touch more accurate, a little slower.", megabytes: 834),
    ]

    /// The catalogue entry for `file`, or a plain entry for a file Murmur doesn't know.
    static func named(_ file: String) -> WhisperModel {
        if let known = catalog.first(where: { $0.file == file }) { return known }
        let name = file.replacingOccurrences(of: "ggml-", with: "").replacingOccurrences(of: ".bin", with: "")
        return WhisperModel(file: file, title: name, summary: "Added by hand.", megabytes: 0)
    }
}

private struct DownloadRefused: LocalizedError {
    var errorDescription: String? { "The download was refused. Your network may be filtering it." }
}

/// Which models are installed, and any downloads in progress.
@MainActor
final class ModelLibrary: ObservableObject {
    static let shared = ModelLibrary()

    @Published private(set) var installed: Set<String> = []
    /// Downloads in progress: file → fraction done (0–1).
    @Published private(set) var downloading: [String: Double] = [:]
    /// The last download that failed: file → why.
    @Published var failures: [String: String] = [:]

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var observations: [String: NSKeyValueObservation] = [:]

    private init() { refresh() }

    /// Every model to show: the catalogue, plus any other model files found in the folder.
    var all: [WhisperModel] {
        let extra = installed.subtracting(WhisperModel.catalog.map(\.file)).sorted().map(WhisperModel.named)
        return WhisperModel.catalog + extra
    }

    func refresh() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Paths.support.path)) ?? []
        installed = Set(files.filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") })
    }

    func download(_ model: WhisperModel) {
        guard tasks[model.file] == nil else { return }
        failures[model.file] = nil
        downloading[model.file] = 0
        let task = URLSession.shared.downloadTask(with: model.downloadURL) { [weak self] temp, response, error in
            // The temporary file is deleted when this returns, so move it first.
            let outcome: Result<Void, Error> = Result {
                if let error { throw error }
                guard let temp, let http = response as? HTTPURLResponse, http.statusCode == 200,
                      !(http.mimeType ?? "").contains("html") else {
                    throw DownloadRefused()
                }
                try? FileManager.default.removeItem(at: model.url)
                try FileManager.default.moveItem(at: temp, to: model.url)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finished(model, outcome) }
            }
        }
        observations[model.file] = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if self?.downloading[model.file] != nil { self?.downloading[model.file] = fraction } }
            }
        }
        tasks[model.file] = task
        task.resume()
    }

    func cancel(_ model: WhisperModel) {
        tasks[model.file]?.cancel()
    }

    func delete(_ model: WhisperModel) {
        try? FileManager.default.removeItem(at: model.url)
        refresh()
    }

    private func finished(_ model: WhisperModel, _ outcome: Result<Void, Error>) {
        tasks[model.file] = nil
        observations[model.file] = nil
        downloading[model.file] = nil
        if case .failure(let error) = outcome, (error as? URLError)?.code != .cancelled {
            failures[model.file] = error.localizedDescription
        }
        refresh()
    }
}
