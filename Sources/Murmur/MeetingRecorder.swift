// Recording a meeting and turning it into a transcript with speakers, then notes.
//
// While recording, each track (your microphone; for calls also the call's sound) is saved to a WAV
// and cut into utterances at pauses, and each utterance is transcribed as soon as it ends, so the
// transcript appears live and is nearly done when you stop. Then:
//   1. speakers: the speaker finder tells the voices apart (the call's, or the room's), and any
//      utterance spanning two voices is split there and transcribed again;
//   2. on calls, lines your microphone caught from your speakers (the other side's echo) are dropped;
//   3. utterances become turns, and the AI writes the notes.

import AppKit
import AVFoundation
import Combine

enum Track: String, Codable { case mic, call }

/// One transcribed utterance from one track, times in seconds from the start of the meeting.
struct Piece: Identifiable, Hashable {
    var id = UUID()
    let track: Track
    var start: Double
    var end: Double
    var text: String
    var voice: String? = nil
}

/// The meeting being recorded right now, as the window and the meeting bar show it.
@MainActor
final class LiveMeeting: ObservableObject {
    let id: UUID
    let kind: MeetingKind
    let started = Date()
    @Published var title: String
    @Published fileprivate(set) var pieces: [Piece] = []
    @Published fileprivate(set) var micLevel: Float = 0
    @Published fileprivate(set) var callLevel: Float = 0
    /// The last few seconds of loudness per track, oldest first, for the scrolling waveform.
    @Published fileprivate(set) var micHistory = [Float](repeating: 0, count: LiveMeeting.historyLength)
    @Published fileprivate(set) var callHistory = [Float](repeating: 0, count: LiveMeeting.historyLength)
    static let historyLength = 72
    /// True once anything was heard from the call; still false after a while means the tap hears nothing.
    @Published fileprivate(set) var heardCall = false
    @Published fileprivate(set) var stopping = false
    /// What you're writing down while it records; kept as the meeting's own notes.
    @Published var notes = ""

    init(id: UUID, kind: MeetingKind, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
    }
}

enum MeetingError: LocalizedError {
    case noSpeechModel, alreadyRecording
    var errorDescription: String? {
        switch self {
        case .noSpeechModel: "The speech model isn't loaded yet. Try again in a moment, or download one in Speech."
        case .alreadyRecording: "A meeting is already being recorded."
        }
    }
}

@MainActor
final class MeetingRecorder: ObservableObject {
    static let shared = MeetingRecorder()
    /// The app's loaded speech engine (set at launch); nil while none is loaded.
    var engine: () -> Engine? = { nil }

    @Published private(set) var live: LiveMeeting?
    /// How far through transcribing a recording each meeting is, 0 to 1 (only while it's transcribing files).
    @Published private(set) var progress: [UUID: Double] = [:]
    /// Called when a meeting finishes processing, e.g. to say "Notes ready".
    var onFinished: ((Meeting) -> Void)?

    private let store = MeetingStore.shared
    private var tracks: [TrackRecorder] = []
    private var queue: [(track: Track, utterance: Utterance)] = []
    private var transcribing = false
    private var context: [Track: String] = [:] // the last words per track, carried into the next clip's prompt

    // MARK: Recording

    func start(_ kind: MeetingKind) throws {
        guard live == nil else { throw MeetingError.alreadyRecording }
        guard engine() != nil else { throw MeetingError.noSpeechModel }
        let started = Date()
        var meeting = Meeting(kind: kind, title: kind.defaultTitle(at: started), started: started)
        let you = AppSettings.shared.prefs.yourName
        meeting.speakers = kind == .room ? [] : [Speaker(id: "you", name: you)]
        try FileManager.default.createDirectory(at: meeting.folder, withIntermediateDirectories: true)

        let session = LiveMeeting(id: meeting.id, kind: kind, title: meeting.title)
        var recorders = [try TrackRecorder(track: .mic, source: MicrophoneSource(), file: meeting.micFile, started: started)]
        if kind == .call { recorders.append(try TrackRecorder(track: .call, source: CallAudioSource(), file: meeting.callFile, started: started)) }
        for recorder in recorders {
            recorder.onUtterance = { [weak self] utterance in self?.enqueue(recorder.track, utterance) }
            recorder.onLevel = { [weak session] level in
                guard let session else { return }
                if recorder.track == .mic {
                    session.micLevel = level
                    session.micHistory = Array(session.micHistory.dropFirst()) + [level]
                } else {
                    session.callLevel = level
                    session.callHistory = Array(session.callHistory.dropFirst()) + [level]
                    if level > 0.05 { session.heardCall = true }
                }
            }
        }
        do {
            for recorder in recorders { try recorder.start() }
        } catch {
            recorders.forEach { $0.stop { _ in } }
            try? FileManager.default.removeItem(at: meeting.folder)
            throw error
        }
        prefetchSpeakerModels(for: kind)
        tracks = recorders
        context = [:]
        store.save(meeting)
        live = session
    }

    /// Stops recording, finishes the transcript, then works out speakers and writes the notes.
    func stop() {
        guard let session = live, !session.stopping else { return }
        session.stopping = true
        Task {
            let duration = Date().timeIntervalSince(session.started)
            for recorder in tracks {
                if let last = await withCheckedContinuation({ done in recorder.stop { done.resume(returning: $0) } }) {
                    enqueue(recorder.track, last)
                }
            }
            tracks = []
            store.update(session.id) {
                $0.duration = duration
                if session.title != $0.title {
                    $0.title = session.title
                    $0.titleFromUser = true
                }
                $0.yourNotes = session.notes.isEmpty ? nil : session.notes
                $0.stage = .transcribing
            }
            while transcribing || !queue.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
            let pieces = session.pieces
            store.open = session.id // the window moves on to the meeting, where the steps tick off
            live = nil
            await process(session.id, pieces: pieces)
        }
    }

    /// Murmur is quitting mid-meeting: closes the files so the recording is kept, to finish next time.
    func stopForQuit() {
        guard let session = live else { return }
        tracks.forEach { $0.stopNow() }
        store.update(session.id) {
            $0.duration = Date().timeIntervalSince(session.started)
            $0.yourNotes = session.notes.isEmpty ? nil : session.notes
            $0.stage = .interrupted
        }
        tracks = []
        live = nil
    }

    /// Stops and throws the recording away.
    func discard() {
        guard let session = live else { return }
        tracks.forEach { $0.stop { _ in } }
        tracks = []
        queue = []
        live = nil
        store.delete(session.id)
    }

    private func enqueue(_ track: Track, _ utterance: Utterance) {
        queue.append((track, utterance))
        pump()
    }

    /// Transcribes queued utterances one at a time, oldest first.
    private func pump() {
        guard !transcribing, !queue.isEmpty, let session = live else { return }
        transcribing = true
        let (track, utterance) = queue.removeFirst()
        Task {
            defer {
                transcribing = false
                pump()
            }
            guard let text = await transcribe(utterance.samples, track: track) else { return }
            session.pieces.append(Piece(track: track, start: utterance.startSeconds, end: utterance.endSeconds, text: text))
            session.pieces.sort { $0.start < $1.start }
        }
    }

    /// One clip's text, or nil when there was nothing worth keeping (silence, or a Whisper stock phrase).
    private func transcribe(_ samples: [Float], track: Track) async -> String? {
        guard let engine = engine() else { return nil }
        let vocabulary = readVocabulary()
        var prompt = vocabulary.isEmpty ? "" : vocabulary.joined(separator: ", ") + ". "
        prompt += context[track] ?? ""
        guard let raw = try? await engine.transcribe(wav: WAV.encode(samples), prompt: prompt) else { return nil }
        let text = cleanTranscript(raw)
        let seconds = Double(samples.count) / meetingSampleRate
        guard !text.isEmpty, !(seconds < 3 && Self.stockPhrases.contains(text.lowercased())) else { return nil }
        context[track] = String(((context[track] ?? "") + " " + text).suffix(200))
        return text
    }

    /// What Whisper tends to "hear" in silence or noise.
    private static let stockPhrases: Set<String> = [
        "thank you.", "thank you", "thanks.", "thank you very much.", "thanks for watching!", "thanks for watching.",
        "thank you for watching.", "you", "you.", "bye.", "bye!", "bye", ".", "okay.", "so", "so.", "oh.", "hmm.",
    ]

    /// Starts downloading the speaker finder's models during the meeting, so they're ready at the end.
    private func prefetchSpeakerModels(for kind: MeetingKind) {
        guard kind != .solo else { return }
        Task { _ = try? await SpeakerFinder.prepare() }
    }

    // MARK: Importing

    /// Makes a meeting from an audio file (a Voice Memo, an .m4a, .mp3, .wav…), dated when it was
    /// recorded, then transcribes it and writes the notes as if it had been recorded here.
    @discardableResult
    func importRecording(_ url: URL, kind: MeetingKind) async throws -> UUID {
        guard engine() != nil else { throw MeetingError.noSpeechModel }
        let recorded = await recordingDate(of: url)
        var meeting = Meeting(kind: kind, title: kind.defaultTitle(at: recorded), started: recorded)
        let name = url.deletingPathExtension().lastPathComponent
        if !name.isEmpty, !name.hasPrefix("New Recording"), !name.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) {
            meeting.title = name // a Voice Memo's name, e.g. "office-chat": shown until the AI's title replaces it
        }
        meeting.stage = .transcribing
        meeting.speakers = kind == .room ? [] : [Speaker(id: "you", name: AppSettings.shared.prefs.yourName)]
        try FileManager.default.createDirectory(at: meeting.folder, withIntermediateDirectories: true)
        store.save(meeting)
        do {
            meeting.duration = try await Task.detached { try Self.convert(url, to: meeting.micFile) }.value
        } catch {
            store.delete(meeting.id)
            throw error
        }
        store.save(meeting)
        let id = meeting.id
        Task { await process(id) }
        return id
    }

    /// Converts any audio file to a 16 kHz mono WAV and returns its length in seconds.
    nonisolated private static func convert(_ source: URL, to destination: URL) throws -> Double {
        let input = try AVAudioFile(forReading: source)
        let writer = try TrackWriter(url: destination)
        let downmixer = Downmixer()
        let block: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: block) else { return 0 }
        var seconds = 0.0
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: block)
            if buffer.frameLength == 0 { break }
            let samples = downmixer.convert(buffer)
            writer.write(samples)
            seconds += Double(samples.count) / meetingSampleRate
        }
        writer.close()
        return seconds
    }

    /// When the recording was made: its own creation date (Voice Memos keep it), else the file's.
    private func recordingDate(of url: URL) async -> Date {
        if let item = try? await AVURLAsset(url: url).load(.creationDate), let date = try? await item.load(.dateValue) {
            return date
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.creationDate] as? Date ?? Date()
    }

    // MARK: Processing

    /// Turns a meeting's utterances into speakers, turns and notes. Without `pieces` (an interrupted
    /// meeting, or "Start again"), it transcribes the saved recordings first.
    func process(_ id: UUID, pieces given: [Piece]? = nil) async {
        guard var meeting = store.meeting(id) else { return }
        meeting.problem = nil
        var pieces = given ?? []
        if given == nil {
            [meeting.micFile, meeting.callFile].forEach(WAV.repair) // in case Murmur was stopped mid-recording
            meeting.stage = .transcribing
            saveKeepingEdits(&meeting)
            context = [:]
            pieces = await transcribeFiles(of: meeting)
            if meeting.duration == 0 { meeting.duration = WAV.duration(meeting.micFile) }
        }

        meeting.stage = .speakers
        saveKeepingEdits(&meeting)
        do {
            pieces = try await findSpeakers(in: pieces, of: &meeting)
        } catch SpeakerError.couldNotRun(let error, let labelled) {
            pieces = labelled.sorted { $0.start < $1.start }
            meeting.problem = SpeakerError.explain(error)
        } catch {
            meeting.problem = SpeakerError.explain(error)
        }
        meeting.turns = turns(from: pieces)
        meeting.stage = .notes
        saveKeepingEdits(&meeting)

        await writeNotes(&meeting)
        meeting.stage = .ready
        saveKeepingEdits(&meeting)
        onFinished?(meeting)
    }

    /// Saves a meeting this was working on, keeping what you changed meanwhile: your notes, and the title
    /// if you've renamed it (the work holds an older copy, across minutes of transcribing and summarising).
    private func saveKeepingEdits(_ meeting: inout Meeting) {
        if let current = store.meeting(meeting.id) {
            meeting.yourNotes = current.yourNotes
            meeting.partOf = current.partOf
            meeting.parts = current.parts
            if current.titleFromUser {
                meeting.title = current.title
                meeting.titleFromUser = true
            }
        }
        store.save(meeting)
    }

    /// Writes (or rewrites) the notes, when there's an AI key. Keeps the title if you've changed it.
    func rewriteNotes(_ id: UUID) async {
        guard var meeting = store.meeting(id) else { return }
        meeting.problem = nil
        meeting.stage = .notes
        saveKeepingEdits(&meeting)
        await writeNotes(&meeting)
        meeting.stage = .ready
        saveKeepingEdits(&meeting)
    }

    private func writeNotes(_ meeting: inout Meeting) async {
        let prefs = AppSettings.shared.prefs
        // A combined meeting is summarised from all its parts, one after another.
        let source = meeting.isCombined ? meeting.flattened(parts: store.parts(of: meeting)) : meeting
        guard prefs.meetingNotes, source.turns.contains(where: { $0.speaker != Meeting.partMarker }),
              Keychain.read(prefs.provider.rawValue) != nil else { return }
        do {
            let written = try await NotesWriter.write(source, prefs: prefs, vocabulary: readVocabulary())
            meeting.notes = written.notes
            if !meeting.titleFromUser { meeting.title = written.title }
            let voicesFound = !meeting.isCombined && meeting.problem?.contains("voices apart") != true
            for (id, name) in written.names where voicesFound {
                if let i = meeting.speakers.firstIndex(where: { $0.id == id }), meeting.speakers[i].name.hasPrefix("Speaker") {
                    meeting.speakers[i].suggestion = name
                }
            }
        } catch {
            meeting.problem = "Couldn't write the notes: \(error.localizedDescription)"
        }
    }

    /// Transcribes a saved meeting's recordings from scratch, cutting them at pauses as if live.
    private func transcribeFiles(of meeting: Meeting) async -> [Piece] {
        var pieces: [Piece] = []
        for (track, file) in [(Track.mic, meeting.micFile), (.call, meeting.callFile)] where FileManager.default.fileExists(atPath: file.path) {
            let cutter = UtteranceCutter()
            let length = WAV.duration(file)
            var utterances: [Utterance] = []
            var from = 0.0
            while from < length {
                utterances += cutter.feed(WAV.read(file, from: from, to: from + 30))
                from += 30
            }
            if let last = cutter.flush() { utterances.append(last) }
            for (n, utterance) in utterances.enumerated() {
                progress[meeting.id] = Double(n) / Double(max(1, utterances.count))
                if let text = await transcribe(utterance.samples, track: track) {
                    pieces.append(Piece(track: track, start: utterance.startSeconds, end: utterance.endSeconds, text: text))
                }
            }
        }
        progress[meeting.id] = nil
        return pieces.sorted { $0.start < $1.start }
    }

    // MARK: Speakers

    /// Gives every piece a speaker: you for your microphone on a call or alone; otherwise the voice
    /// the speaker finder heard. Adds the speakers it found to the meeting, in order of first speaking.
    private func findSpeakers(in pieces: [Piece], of meeting: inout Meeting) async throws -> [Piece] {
        var pieces = pieces
        let you = AppSettings.shared.prefs.yourName
        if meeting.kind != .room, meeting.speaker("you") == nil { meeting.speakers.insert(Speaker(id: "you", name: you), at: 0) }
        for i in pieces.indices where pieces[i].track == .mic && meeting.kind != .room { pieces[i].voice = "you" }
        if meeting.kind == .call { pieces = withoutEcho(pieces) }

        let track: Track? = switch meeting.kind {
        case .call: .call
        case .room: .mic
        case .solo: nil
        }
        guard let track else { return pieces }
        let file = track == .call ? meeting.callFile : meeting.micFile
        let mine = pieces.filter { $0.track == track }
        guard !mine.isEmpty else { return pieces }

        // If the speaker finder can't answer, everyone on that track stays one "Speaker 1".
        var assigned = mine.map { piece in var p = piece; p.voice = "s1"; return p }
        var failure: Error?
        do {
            let spans = try await SpeakerFinder.voices(in: file)
            if !spans.isEmpty { assigned = await assign(mine, to: spans, file: file) }
        } catch {
            failure = error
        }
        addSpeakers(from: assigned, to: &meeting)
        if let failure { throw SpeakerError.couldNotRun(failure, pieces: (pieces.filter { $0.track != track } + assigned)) }
        let others = pieces.filter { $0.track != track }
        return (others + assigned).sorted { $0.start < $1.start }
    }

    /// Names voices "Speaker 1", "Speaker 2"… in the order they first speak, keeping names already given.
    private func addSpeakers(from pieces: [Piece], to meeting: inout Meeting) {
        var order: [String] = []
        for piece in pieces.sorted(by: { $0.start < $1.start }) {
            if let voice = piece.voice, voice != "you", !order.contains(voice) { order.append(voice) }
        }
        meeting.speakers.removeAll { !$0.isYou }
        for (n, voice) in order.enumerated() { meeting.speakers.append(Speaker(id: voice, name: "Speaker \(n + 1)")) }
    }

    /// Gives each piece the voice that spoke most of it. A piece where two voices each spoke a fair
    /// share is split at the change of voice and each part transcribed again.
    private func assign(_ pieces: [Piece], to spans: [VoiceSpan], file: URL) async -> [Piece] {
        // The speaker finder's labels ("S0", "S3") become "s1", "s2"… in order of first speaking.
        var ids: [String: String] = [:]
        for span in spans where ids[span.voice] == nil { ids[span.voice] = "s\(ids.count + 1)" }

        var result: [Piece] = []
        for piece in pieces {
            let inside = spans.compactMap { span -> VoiceSpan? in
                let start = max(span.start, piece.start), end = min(span.end, piece.end)
                return end > start ? VoiceSpan(voice: ids[span.voice]!, start: start, end: end) : nil
            }
            var share: [String: Double] = [:]
            for span in inside { share[span.voice, default: 0] += span.end - span.start }
            let total = share.values.reduce(0, +)
            guard let main = share.max(by: { $0.value < $1.value }) else {
                // Nobody heard by the speaker finder: give it to whoever spoke nearest in time.
                let nearest = spans.min { distance($0, piece) < distance($1, piece) }
                result.append(withVoice(piece, nearest.flatMap { ids[$0.voice] } ?? "s1"))
                continue
            }
            if main.value / total >= 0.8 || piece.end - piece.start < 3 {
                result.append(withVoice(piece, main.key))
                continue
            }
            let parts = await split(piece, at: inside, file: file)
            result += parts.isEmpty ? [withVoice(piece, main.key)] : parts
        }
        return result
    }

    /// The piece cut where the voice changes, each part (at least 0.8 s) transcribed again.
    private func split(_ piece: Piece, at spans: [VoiceSpan], file: URL) async -> [Piece] {
        var runs: [VoiceSpan] = []
        for span in spans.sorted(by: { $0.start < $1.start }) {
            if let last = runs.last, last.voice == span.voice, span.start - last.end < 0.5 {
                runs[runs.count - 1] = VoiceSpan(voice: last.voice, start: last.start, end: max(last.end, span.end))
            } else if let last = runs.last, span.end <= last.end {
                continue // overlapping speech inside the previous run
            } else {
                runs.append(span)
            }
        }
        runs = runs.filter { $0.end - $0.start >= 0.8 }
        guard runs.count > 1 else { return [] }
        var parts: [Piece] = []
        for run in runs {
            let samples = WAV.read(file, from: run.start - 0.15, to: run.end + 0.15)
            if let text = await transcribe(samples, track: piece.track) {
                parts.append(Piece(track: piece.track, start: run.start, end: run.end, text: text, voice: run.voice))
            }
        }
        return parts
    }

    private func withVoice(_ piece: Piece, _ voice: String) -> Piece {
        var piece = piece
        piece.voice = voice
        return piece
    }

    private func distance(_ span: VoiceSpan, _ piece: Piece) -> Double {
        max(0, max(span.start - piece.end, piece.start - span.end))
    }

    /// Drops what your microphone picked up from your speakers: a mic line whose words were mostly
    /// said on the call at the same moment. (With headphones there's nothing to drop.)
    private func withoutEcho(_ pieces: [Piece]) -> [Piece] {
        let call = pieces.filter { $0.track == .call }
        return pieces.filter { piece in
            guard piece.track == .mic else { return true }
            let words = Self.words(piece.text)
            guard !words.isEmpty else { return false }
            let heard = call.filter { $0.start < piece.end + 1.5 && $0.end > piece.start - 1.5 }
                .reduce(into: Set<String>()) { $0.formUnion(Self.words($1.text)) }
            let echoed = words.filter { heard.contains($0) }.count
            return Double(echoed) / Double(words.count) < 0.5
        }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }
    }

    /// Joins consecutive pieces by the same speaker (less than 2 s apart) into one turn, starting a new
    /// paragraph every 40 s or so, so a long stretch by one person stays readable.
    private func turns(from pieces: [Piece]) -> [Turn] {
        var turns: [Turn] = []
        for piece in pieces.sorted(by: { $0.start < $1.start }) {
            let speaker = piece.voice ?? "you"
            if let last = turns.last, last.speaker == speaker, piece.start - last.end < 2, last.end - last.start < 40 {
                turns[turns.count - 1].text += " " + piece.text
                turns[turns.count - 1].end = max(last.end, piece.end)
            } else {
                turns.append(Turn(speaker: speaker, start: piece.start, end: piece.end, text: piece.text))
            }
        }
        return turns
    }
}

enum SpeakerError: Error {
    /// The speaker finder failed; `pieces` are labelled as one speaker so the transcript still reads.
    case couldNotRun(Error, pieces: [Piece])

    /// A sentence for the meeting page, e.g. when a web filter stopped the models downloading.
    static func explain(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.contains("BlockPage") || text.contains("HTML instead of JSON") {
            return "Couldn't tell the voices apart: your network's web filter blocked the speaker models (huggingface.co). Everything else worked."
        }
        return "Couldn't tell the voices apart: \(text)"
    }
}

// MARK: - One track

/// One sound source being recorded: saved to its WAV, cut into utterances, its loudness reported.
/// Sound arrives on the source's thread and is handled on this track's own queue; callbacks run on main.
final class TrackRecorder {
    let track: Track
    private let source: SoundSource
    private let writer: TrackWriter
    private let cutter = UtteranceCutter()
    private let queue: DispatchQueue
    private let started: Date
    private var written = 0
    private var lastLevelReport = Date.distantPast
    var onUtterance: ((Utterance) -> Void)?
    var onLevel: ((Float) -> Void)?

    init(track: Track, source: SoundSource, file: URL, started: Date) throws {
        self.track = track
        self.source = source
        self.started = started
        writer = try TrackWriter(url: file)
        queue = DispatchQueue(label: "murmur.track.\(track.rawValue)")
    }

    func start() throws {
        try source.start { [weak self] samples in
            self?.queue.async { self?.take(samples) }
        }
    }

    /// Stops the source, then hands back the utterance still in progress (if any) once everything is saved.
    func stop(_ done: @escaping (Utterance?) -> Void) {
        source.stop()
        queue.async { [self] in
            let last = cutter.flush()
            writer.close()
            DispatchQueue.main.async { done(last) }
        }
    }

    /// Stops and closes the file straight away (Murmur is quitting).
    func stopNow() {
        source.stop()
        queue.sync { writer.close() }
    }

    private func take(_ samples: [Float]) {
        // If the source paused (the microphone changed), fill the gap with silence so times stay true.
        let expected = Int(Date().timeIntervalSince(started) * meetingSampleRate)
        let gap = expected - written - samples.count
        if gap > Int(meetingSampleRate / 2) { add([Float](repeating: 0, count: gap)) }
        add(samples)
    }

    private func add(_ samples: [Float]) {
        writer.write(samples)
        written += samples.count
        let done = cutter.feed(samples)
        let level = cutter.level
        let now = Date()
        let report = now.timeIntervalSince(lastLevelReport) > 0.05
        if report { lastLevelReport = now }
        guard !done.isEmpty || report else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if report { self.onLevel?(level) }
            for utterance in done { self.onUtterance?(utterance) }
        }
    }
}
