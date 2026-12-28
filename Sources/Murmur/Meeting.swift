// A meeting: who said what and when, the summary written from it, your own notes, and where it's kept.
// Each meeting is a folder in ~/Library/Application Support/Murmur/Meetings/<id>/:
// meeting.json, plus mic.wav and (for calls) call.wav.
//
// Meetings can be combined: a combined meeting holds no recording of its own, just its parts in order
// (`parts`), each still a whole meeting of its own that points back with `partOf`. Separating them deletes
// only the combined meeting.

import AppKit
import SwiftUI

enum MeetingKind: String, Codable, CaseIterable, Identifiable {
    case call, room, solo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .call: "Call"
        case .room: "In the room"
        case .solo: "Just me"
        }
    }

    var pitch: String {
        switch self {
        case .call: "Teams, Zoom, Meet or a phone call. Records you and the other side."
        case .room: "People around one microphone. Tells the voices apart."
        case .solo: "Think out loud and get it back written down."
        }
    }

    /// Its shortcut in the File menu.
    var shortcut: String {
        switch self {
        case .call: "⌘N"
        case .room: "⇧⌘N"
        case .solo: "⌥⌘N"
        }
    }

    var symbol: String {
        switch self {
        case .call: "video"
        case .room: "person.2"
        case .solo: "text.bubble"
        }
    }

    /// The name a meeting gets until the notes name it, e.g. "Call, 9 Dec at 14:30".
    func defaultTitle(at date: Date) -> String {
        let when = date.formatted(.dateTime.day().month(.abbreviated)) + " at " + date.formatted(date: .omitted, time: .shortened)
        return switch self {
        case .call: "Call, \(when)"
        case .room: "Meeting, \(when)"
        case .solo: "Notes, \(when)"
        }
    }
}

/// One person in a meeting. `id` is what turns refer to: "you", or "s1", "s2"… for other voices.
struct Speaker: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    /// A name the notes writer picked up from the conversation ("Priya"), offered until accepted or renamed.
    var suggestion: String?
    var isYou: Bool { id == "you" }
}

/// One person speaking without interruption, e.g. { speaker: "s1", start: 62.4, end: 71.0, text: "…" } (seconds).
struct Turn: Codable, Identifiable, Hashable {
    var id = UUID()
    var speaker: String
    var start: Double
    var end: Double
    var text: String
}

/// What the AI wrote from the transcript: a summary in plain prose (the title goes on the meeting).
struct MeetingNotes: Codable, Hashable {
    var summary: String
    /// The model that wrote it, e.g. "gpt-6-luna".
    var writtenBy: String
}

struct Meeting: Codable, Identifiable, Hashable {
    enum Stage: String, Codable {
        case recording, transcribing, speakers, notes, ready
        /// Interrupted (Murmur quit while it was recording or working); the audio is still there.
        case interrupted
    }

    var id = UUID()
    var kind: MeetingKind
    var title: String
    /// True once you've named it, so the notes don't rename it.
    var titleFromUser = false
    var started: Date
    var duration: TimeInterval = 0
    var stage = Stage.recording
    var speakers: [Speaker] = []
    var turns: [Turn] = []
    var notes: MeetingNotes?
    /// What you wrote yourself, during or after the meeting. Nil when you haven't written anything.
    var yourNotes: String?
    /// A combined meeting's parts, in order (meeting ids). Nil for an ordinary meeting.
    var parts: [UUID]?
    /// The combined meeting this one is a part of, if any. Parts don't show in the list on their own.
    var partOf: UUID?
    /// Something that went wrong but didn't stop the meeting being saved, e.g. "Notes: no OpenAI key".
    var problem: String?

    var folder: URL { MeetingStore.folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    var micFile: URL { folder.appendingPathComponent("mic.wav") }
    var callFile: URL { folder.appendingPathComponent("call.wav") }
    var hasAudio: Bool { FileManager.default.fileExists(atPath: micFile.path) }
    var isWorking: Bool { [.recording, .transcribing, .speakers, .notes].contains(stage) }
    var isCombined: Bool { !(parts ?? []).isEmpty }
    /// Your notes, or "" when there are none.
    var writtenNotes: String { yourNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    /// Its kind's symbol, or a stack when it's combined.
    var symbol: String { isCombined ? "rectangle.stack" : kind.symbol }

    /// What it's waiting on, e.g. "Transcribing 40%" or "Unfinished"; nil once it's done.
    func stageText(progress: Double?) -> String? {
        switch stage {
        case .recording: "Recording"
        case .transcribing: progress.map { "Transcribing \(Int($0 * 100))%" } ?? "Transcribing"
        case .speakers: "Finding voices"
        case .notes: "Summarising"
        case .interrupted: "Unfinished"
        case .ready: problem == nil ? nil : "Needs a look"
        }
    }

    /// What deleting it takes with it.
    var deleteWarning: String {
        isCombined
            ? "Its \(parts?.count ?? 0) parts go too, with their transcripts and recordings. To keep them, separate the parts instead."
            : "Its summary, your notes, the transcript and the recording are deleted."
    }

    func speaker(_ id: String) -> Speaker? { speakers.first { $0.id == id } }
    func name(of id: String) -> String { speaker(id)?.name ?? "Someone" }

    /// e.g. "47 min", "1 h 5 min", "40 s".
    var durationText: String {
        let minutes = Int((duration / 60).rounded())
        if duration < 60 { return "\(Int(duration)) s" }
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Every meeting, newest first, saved as you go.
@MainActor
final class MeetingStore: ObservableObject {
    static let shared = MeetingStore()
    nonisolated static let folder = Paths.support.appendingPathComponent("Meetings", isDirectory: true)

    /// Every meeting, parts included, newest first. The list shows `topLevel`.
    @Published private(set) var meetings: [Meeting] = []
    /// The meeting open in the window, if any (the list shows when nil).
    @Published var open: UUID?
    /// Set by File › Add a Recording…; the Meetings page answers with its file picker.
    @Published var importRequested = false

    private init() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        meetings = MeetingFiles.loadAll()
        // Murmur stopped part way through these: mark them so they can be finished from their recording.
        for meeting in meetings where meeting.isWorking {
            update(meeting.id) { $0.stage = .interrupted }
        }
    }

    func meeting(_ id: UUID?) -> Meeting? { meetings.first { $0.id == id } }

    /// The meetings the list shows: everything that isn't a part of a combined meeting.
    var topLevel: [Meeting] { meetings.filter { $0.partOf == nil } }

    /// A combined meeting's parts, in order; [] for an ordinary meeting.
    func parts(of meeting: Meeting) -> [Meeting] { (meeting.parts ?? []).compactMap { self.meeting($0) } }

    /// The meeting as Markdown, with its parts if it's combined.
    func markdown(_ meeting: Meeting, includeTranscript: Bool = true) -> String {
        meeting.markdown(includeTranscript: includeTranscript, parts: parts(of: meeting))
    }

    /// Adds or replaces `meeting`, and writes it to disk.
    func save(_ meeting: Meeting) {
        if let i = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[i] = meeting
        } else {
            meetings.insert(meeting, at: 0)
        }
        try? MeetingFiles.write(meeting)
    }

    /// Reads every meeting from disk again, after something else (Claude, through `Murmur --mcp`) changed them.
    /// A meeting being recorded or worked on here keeps the version in memory, which is the newer one.
    func reload() {
        let working = meetings.filter(\.isWorking)
        var fresh = MeetingFiles.loadAll().filter { m in !working.contains { $0.id == m.id } } + working
        fresh.sort { $0.started > $1.started }
        meetings = fresh
        if let open, meeting(open) == nil { self.open = nil }
    }

    /// Combines meetings into one with a part for each, and opens it. Its title and summary are written next.
    func combine(_ ids: [UUID], title: String? = nil) throws -> Meeting {
        let combined = try MeetingFiles.combine(ids, title: title, in: meetings)
        reload()
        open = combined.id
        return combined
    }

    /// Splits a combined meeting back into the meetings it was made from.
    func separate(_ id: UUID) throws {
        try MeetingFiles.separate(id, in: meetings)
        reload()
    }

    /// Changes one meeting in place, e.g. `update(id) { $0.title = "Budget" }`.
    func update(_ id: UUID, _ change: (inout Meeting) -> Void) {
        guard var meeting = meeting(id) else { return }
        change(&meeting)
        save(meeting)
    }

    /// Deletes the meeting and its recordings; a combined meeting's parts go with it.
    func delete(_ id: UUID) {
        guard let meeting = meeting(id) else { return }
        for part in parts(of: meeting) { delete(part.id) }
        try? FileManager.default.removeItem(at: meeting.folder)
        meetings.removeAll { $0.id == id }
        if let parent = meeting.partOf { update(parent) { $0.parts?.removeAll { $0 == id } } }
        if open == id { open = nil }
    }
}

// MARK: - Export

extension Meeting {
    /// The whole meeting as Markdown: summary, your notes, then the transcript (part by part for a
    /// combined meeting), ready to paste into Claude Code or save as a file.
    func markdown(includeTranscript: Bool = true, parts: [Meeting] = []) -> String {
        var lines = ["# \(title)", "", about(people: parts.isEmpty ? speakers.map(\.name) : Self.people(in: parts)), ""]
        if let notes, !notes.summary.isEmpty { lines += ["## Summary", "", notes.summary, ""] }
        if !writtenNotes.isEmpty { lines += ["## Your notes", "", writtenNotes, ""] }
        if parts.isEmpty {
            if includeTranscript, !turns.isEmpty { lines += ["## Transcript", ""] + transcriptLines }
        } else {
            for (index, part) in parts.enumerated() {
                lines += ["## Part \(index + 1): \(part.title)", "", part.about(people: part.speakers.map(\.name)), ""]
                if let summary = part.notes?.summary, !summary.isEmpty { lines += ["### Summary", "", summary, ""] }
                if !part.writtenNotes.isEmpty { lines += ["### Your notes", "", part.writtenNotes, ""] }
                if includeTranscript, !part.turns.isEmpty { lines += ["### Transcript", ""] + part.transcriptLines }
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// "Wednesday, 9 December 2026 at 10:00 · 32 min · Call · Alex, Priya"
    private func about(people: [String]) -> String {
        var about = "\(started.formatted(date: .complete, time: .shortened)) · \(durationText) · \(kind.title)"
        if !people.isEmpty { about += " · " + people.joined(separator: ", ") }
        return about
    }

    private var transcriptLines: [String] {
        turns.flatMap { turn in ["\(kind == .solo ? "" : "**\(name(of: turn.speaker))** ")[\(clock(turn.start))] \(turn.text)", ""] }
    }

    /// Everyone across some parts, each name once, you first.
    static func people(in parts: [Meeting]) -> [String] {
        var names: [String] = []
        for speaker in parts.flatMap(\.speakers).sorted(by: { $0.isYou && !$1.isYou }) where !names.contains(speaker.name) {
            names.append(speaker.name)
        }
        return names
    }

    /// The transcript alone as plain text, "Priya [02:15]: …" per turn, part by part for a combined meeting.
    func plainTranscript(parts: [Meeting] = []) -> String {
        guard !parts.isEmpty else {
            return turns.map { "\(kind == .solo ? "" : name(of: $0.speaker) + " ")[\(clock($0.start))]: \($0.text)" }
                .joined(separator: "\n\n")
        }
        return parts.enumerated().map { index, part in
            "Part \(index + 1): \(part.title)\n\n" + part.plainTranscript()
        }
        .joined(separator: "\n\n")
    }

    /// A combined meeting as one meeting, for the AI to summarise: every part's turns one after another
    /// (each part's times carry on from the last), with a "Part 2: …" line where each part starts, and each
    /// part's voices kept apart ("Speaker 1 (part 2)") since the same label can be a different person.
    func flattened(parts: [Meeting]) -> Meeting {
        var whole = self
        whole.speakers = [Speaker(id: Meeting.partMarker, name: "—")]
        whole.turns = []
        var offset = 0.0
        var notes = writtenNotes.isEmpty ? [] : [writtenNotes]
        for (index, part) in parts.enumerated() {
            let number = index + 1
            whole.turns.append(Turn(speaker: Meeting.partMarker, start: offset, end: offset,
                                    text: "Part \(number): \(part.title), \(part.started.formatted(date: .abbreviated, time: .shortened))"))
            for speaker in part.speakers {
                let id = speaker.isYou ? "you" : "p\(number)-\(speaker.id)"
                let name = speaker.name.hasPrefix("Speaker") ? "\(speaker.name) (part \(number))" : speaker.name
                if whole.speaker(id) == nil { whole.speakers.append(Speaker(id: id, name: name)) }
            }
            for turn in part.turns {
                let id = turn.speaker == "you" ? "you" : "p\(number)-\(turn.speaker)"
                whole.turns.append(Turn(speaker: id, start: offset + turn.start, end: offset + turn.end, text: turn.text))
            }
            if !part.writtenNotes.isEmpty { notes.append("Part \(number): \(part.writtenNotes)") }
            offset += max(part.duration, part.turns.last?.end ?? 0)
        }
        whole.yourNotes = notes.joined(separator: "\n\n")
        return whole
    }

    /// The speaker id of the "Part 2: …" lines in a flattened meeting.
    static let partMarker = "part"
}

// MARK: - Files

/// Reading and changing meetings straight on disk. The app (through `MeetingStore`) and Claude (through
/// `Murmur --mcp`) both use these, so a combined meeting is made the same way whoever asks.
enum MeetingFiles {
    struct Problem: LocalizedError, CustomStringConvertible {
        let description: String
        var errorDescription: String? { description }
    }

    /// Posted (between processes) after Claude changes a meeting; the app reloads, and writes the summary
    /// of the meeting named in `summarise` if there is one.
    static let changed = Notification.Name("local.murmur.meetingsChanged")

    /// Every meeting on disk, parts included, newest first.
    static func loadAll() -> [Meeting] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: MeetingStore.folder, includingPropertiesForKeys: nil)) ?? []
        return folders
            .compactMap { try? decoder.decode(Meeting.self, from: Data(contentsOf: $0.appendingPathComponent("meeting.json"))) }
            .sorted { $0.started > $1.started }
    }

    static func write(_ meeting: Meeting) throws {
        try FileManager.default.createDirectory(at: meeting.folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(meeting).write(to: meeting.folder.appendingPathComponent("meeting.json"), options: .atomic)
    }

    /// Makes one meeting out of `ids`, with a part for each, in the order they happened. A meeting that's
    /// already combined brings its parts (and its notes) along, and is replaced. Returns the combined
    /// meeting; it has no summary yet, and a stand-in title unless `title` is given.
    static func combine(_ ids: [UUID], title: String?, in all: [Meeting]) throws -> Meeting {
        func find(_ id: UUID) throws -> Meeting {
            guard let meeting = all.first(where: { $0.id == id }) else { throw Problem(description: "There's no meeting \(id.uuidString.prefix(8)).") }
            return meeting
        }
        var chosen: [Meeting] = []
        for id in ids where !chosen.contains(where: { $0.id == id }) { chosen.append(try find(id)) }
        if let busy = chosen.first(where: \.isWorking) {
            throw Problem(description: "“\(busy.title)” is still being recorded or written up. Try again when it's finished.")
        }
        if let part = chosen.first(where: { $0.partOf != nil }) {
            throw Problem(description: "“\(part.title)” is already a part of another meeting. Combine that meeting instead.")
        }
        let replaced = chosen.filter(\.isCombined)
        let parts = try chosen.flatMap { $0.isCombined ? try $0.parts!.map(find) : [$0] }.sorted { $0.started < $1.started }
        guard parts.count >= 2 else { throw Problem(description: "Choose at least two meetings to combine.") }

        let kinds = Set(parts.map(\.kind))
        var combined = Meeting(kind: kinds.count == 1 ? parts[0].kind : kinds.contains(.call) ? .call : .room,
                               title: parts.count == 2 ? "\(parts[0].title) and \(parts[1].title)" : "\(parts[0].title) and \(parts.count - 1) more",
                               started: parts[0].started)
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            combined.title = title
            combined.titleFromUser = true
        } else if let named = replaced.first(where: \.titleFromUser) {
            combined.title = named.title
            combined.titleFromUser = true
        }
        combined.stage = .ready
        combined.duration = parts.reduce(0) { $0 + $1.duration }
        var people: [Speaker] = []
        for speaker in parts.flatMap(\.speakers).sorted(by: { $0.isYou && !$1.isYou }) where !people.contains(where: { $0.name == speaker.name }) {
            people.append(Speaker(id: speaker.isYou ? "you" : "s\(people.count + 1)", name: speaker.name))
        }
        combined.speakers = people
        combined.parts = parts.map(\.id)
        let notes = replaced.map(\.writtenNotes).filter { !$0.isEmpty }
        combined.yourNotes = notes.isEmpty ? nil : notes.joined(separator: "\n\n")

        try write(combined)
        for var part in parts {
            part.partOf = combined.id
            try write(part)
        }
        for old in replaced { try? FileManager.default.removeItem(at: old.folder) }
        return combined
    }

    /// Splits a combined meeting back into its parts, which become meetings of their own again.
    /// Your notes on the combined meeting are kept on its first part.
    static func separate(_ id: UUID, in all: [Meeting]) throws {
        guard let combined = all.first(where: { $0.id == id }), combined.isCombined else {
            throw Problem(description: "That meeting isn't made of parts.")
        }
        if combined.isWorking { throw Problem(description: "Murmur is still writing this one up. Try again in a moment.") }
        for (index, partID) in combined.parts!.enumerated() {
            guard var part = all.first(where: { $0.id == partID }) else { continue }
            part.partOf = nil
            if index == 0, !combined.writtenNotes.isEmpty {
                part.yourNotes = [combined.writtenNotes, part.writtenNotes].filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            try write(part)
        }
        try FileManager.default.removeItem(at: combined.folder)
    }
}

/// Seconds as a clock, e.g. 75 → "01:15", 3725 → "1:02:05".
func clock(_ seconds: Double) -> String {
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}
