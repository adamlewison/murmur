// A meeting: who said what and when, the notes written from it, and where it's kept.
// Each meeting is a folder in ~/Library/Application Support/Murmur/Meetings/<id>/:
// meeting.json, plus mic.wav and (for calls) call.wav.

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
        case .call: "Teams, Zoom, Meet or a phone call on your Mac. Records you and the call."
        case .room: "Someone at your desk or in the office. Tells your voices apart."
        case .solo: "Think out loud. Murmur turns it into tidy notes."
        }
    }

    var symbol: String {
        switch self {
        case .call: "video.fill"
        case .room: "person.2.fill"
        case .solo: "text.bubble.fill"
        }
    }

    var tint: Color {
        switch self {
        case .call: .blue
        case .room: .green
        case .solo: .orange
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
    /// Something that went wrong but didn't stop the meeting being saved, e.g. "Notes: no OpenAI key".
    var problem: String?

    var folder: URL { MeetingStore.folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    var micFile: URL { folder.appendingPathComponent("mic.wav") }
    var callFile: URL { folder.appendingPathComponent("call.wav") }
    var hasAudio: Bool { FileManager.default.fileExists(atPath: micFile.path) }
    var isWorking: Bool { [.recording, .transcribing, .speakers, .notes].contains(stage) }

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

    @Published private(set) var meetings: [Meeting] = []
    /// The meeting open in the window, if any (the list shows when nil).
    @Published var open: UUID?
    /// Set by File › Add a Recording…; the Meetings page answers with its file picker.
    @Published var importRequested = false

    private init() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        meetings = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")),
                  var meeting = try? decoder.decode(Meeting.self, from: data) else { return nil }
            return meeting
        }
        .sorted { $0.started > $1.started }
        // Murmur stopped part way through these: mark them so they can be finished from their recording.
        for meeting in meetings where meeting.isWorking {
            update(meeting.id) { $0.stage = .interrupted }
        }
    }

    func meeting(_ id: UUID?) -> Meeting? { meetings.first { $0.id == id } }

    /// Adds or replaces `meeting`, and writes it to disk.
    func save(_ meeting: Meeting) {
        if let i = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[i] = meeting
        } else {
            meetings.insert(meeting, at: 0)
        }
        try? FileManager.default.createDirectory(at: meeting.folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(meeting).write(to: meeting.folder.appendingPathComponent("meeting.json"), options: .atomic)
    }

    /// Changes one meeting in place, e.g. `update(id) { $0.title = "Budget" }`.
    func update(_ id: UUID, _ change: (inout Meeting) -> Void) {
        guard var meeting = meeting(id) else { return }
        change(&meeting)
        save(meeting)
    }

    /// Deletes the meeting and its recordings.
    func delete(_ id: UUID) {
        guard let meeting = meeting(id) else { return }
        try? FileManager.default.removeItem(at: meeting.folder)
        meetings.removeAll { $0.id == id }
        if open == id { open = nil }
    }
}

// MARK: - Export

extension Meeting {
    /// The whole meeting as Markdown: the summary first, then the transcript, ready to paste into Claude Code
    /// or save as a file.
    func markdown(includeTranscript: Bool = true) -> String {
        var lines = ["# \(title)", ""]
        let when = started.formatted(date: .complete, time: .shortened)
        var about = "\(when) · \(durationText) · \(kind.title)"
        let people = speakers.map(\.name)
        if !people.isEmpty { about += " · " + people.joined(separator: ", ") }
        lines += [about, ""]

        if let notes, !notes.summary.isEmpty {
            lines += ["## Summary", "", notes.summary, ""]
        }

        if includeTranscript, !turns.isEmpty {
            lines += ["## Transcript", ""]
            for turn in turns {
                let who = kind == .solo ? "" : "**\(name(of: turn.speaker))** "
                lines += ["\(who)[\(clock(turn.start))] \(turn.text)", ""]
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// The transcript alone as plain text, "Priya [02:15]: …" per turn.
    var plainTranscript: String {
        turns.map { "\(kind == .solo ? "" : name(of: $0.speaker) + " ")[\(clock($0.start))]: \($0.text)" }
            .joined(separator: "\n\n")
    }
}

/// Seconds as a clock, e.g. 75 → "01:15", 3725 → "1:02:05".
func clock(_ seconds: Double) -> String {
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}
