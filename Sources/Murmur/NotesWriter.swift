// Writing up a meeting from its transcript: a title that says what it was actually about, and a
// summary in plain prose. Also picks up any names the conversation gives away ("Thanks, Priya"),
// which the meeting page offers as suggestions. Uses the same AI provider, model and key as the tidy-up.

import Foundation

enum NotesWriter {
    struct Written {
        var title: String
        var notes: MeetingNotes
        /// Speaker id → name heard in the conversation, e.g. ["s2": "Priya"].
        var names: [String: String]
    }

    static func write(_ meeting: Meeting, prefs: Preferences, vocabulary: [String]) async throws -> Written {
        let reply = try await Tidier.complete(
            system: instructions(for: meeting, prefs: prefs, vocabulary: vocabulary),
            user: "<transcript>\n\(transcript(of: meeting))\n</transcript>"
                + (meeting.writtenNotes.isEmpty ? "" : "\n\n<their_notes>\n\(meeting.writtenNotes)\n</their_notes>"),
            prefs: prefs, schema: schema, maxTokens: 4000, thorough: true, timeout: 180
        )
        guard let data = reply.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TidyError.unusable }

        let labels = Dictionary(meeting.speakers.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
        var names: [String: String] = [:]
        for pair in json["speakerNames"] as? [[String: Any]] ?? [] {
            if let label = pair["speaker"] as? String, let id = labels[label],
               let name = (pair["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name != label {
                names[id] = name
            }
        }
        let summary = (json["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (json["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\".")))
        return Written(title: title.isEmpty ? meeting.title : title,
                       notes: MeetingNotes(summary: summary, writtenBy: prefs.tidyModel), names: names)
    }

    /// "[01:15] Priya: …" per turn; no names for notes to self.
    static func transcript(of meeting: Meeting) -> String {
        meeting.turns.map { turn in
            if turn.speaker == Meeting.partMarker { return "\n--- \(turn.text) ---" }
            return meeting.kind == .solo ? "[\(clock(turn.start))] \(turn.text)" : "[\(clock(turn.start))] \(meeting.name(of: turn.speaker)): \(turn.text)"
        }
        .joined(separator: "\n")
    }

    private static func instructions(for meeting: Meeting, prefs: Preferences, vocabulary: [String]) -> String {
        let you = meeting.speaker("you")?.name
        var lines: [String] = []
        switch meeting.kind {
        case .solo:
            lines.append("""
            Someone thought out loud on their own and speech recognition wrote it down. Give it a title and \
            a summary of what they said.
            """)
        case .call, .room:
            lines.append("""
            Give this \(meeting.kind == .call ? "call" : "conversation") a title and a summary. Speech recognition \
            wrote the transcript and an automatic speaker finder labelled who spoke, so expect some misheard \
            words and the odd line under the wrong name.
            """)
            if let you { lines.append("The summary is for \(you), who is \"\(you)\" in the transcript.") }
        }
        lines.append("""
        title: what the conversation was actually about, specific enough to find it again among dozens of \
        others, like a good email subject. 3 to 8 words, sentence case, no date, no full stop. Name the real \
        subject: "Chasing the supplier's missing invoices", "Moving the launch to the 23rd", \
        "Pricing for the new enterprise plan". Never generic ("Team meeting", "Catch-up", "Discussion", "Call notes"). \
        If it covered several things, name the main one, or two joined with "and".

        summary: flowing prose a busy person can read in under a minute: what it was about, what mattered, \
        what was agreed and who is doing what next. 2 to 4 sentences for a short conversation; for a long one, \
        up to 3 short paragraphs separated by a blank line. No headings, bullet points or lists. Be concrete: \
        keep names, numbers, dates, prices, products and places. Correct words that were obviously misheard, \
        using the context. Never add anything that wasn't said. If almost nothing was said, say so in one sentence.
        """)
        if meeting.title != meeting.kind.defaultTitle(at: meeting.started) {
            lines.append("It's currently called \"\(meeting.title)\". Use that only as a hint; the title should still say what was actually discussed.")
        }
        if meeting.turns.contains(where: { $0.speaker == Meeting.partMarker }) {
            lines.append("""
            It was recorded in parts, marked "--- Part 1: … ---" in the transcript: one meeting continued \
            later, or several conversations about the same thing. Title and summarise the whole, not part by part.
            """)
        }
        if !meeting.writtenNotes.isEmpty {
            lines.append("""
            Under <their_notes> is what they wrote down themselves. Treat it as reliable: it shows what \
            mattered to them and may give context the conversation doesn't. Don't copy it out; the summary \
            still tells what was said.
            """)
        }
        let unnamed = meeting.speakers.filter { !$0.isYou && $0.name.hasPrefix("Speaker") }.map(\.name)
        if meeting.kind != .solo, !unnamed.isEmpty {
            lines.append("""
            speakerNames: for \(unnamed.joined(separator: ", ")): the person's real name, only when the \
            conversation makes it clear (they say it, or someone answers them by name). Leave out anyone whose \
            name isn't clear. Never guess. In the summary, call people by these names where you know them.
            """)
        } else {
            lines.append("speakerNames: an empty list.")
        }
        if prefs.britishSpelling { lines.append("Use British spelling.") }
        if !vocabulary.isEmpty { lines.append("Spell these names and terms exactly like this: \(vocabulary.joined(separator: ", ")).") }
        lines.append("It started \(meeting.started.formatted(date: .complete, time: .shortened)) and lasted \(meeting.durationText).")
        return lines.joined(separator: "\n\n")
    }

    /// The reply's shape. Every field is required (strict structured output); an empty list means "none".
    private static let schema: [String: Any] = {
        let text: [String: Any] = ["type": "string"]
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": Array(properties.keys), "additionalProperties": false]
        }
        return object([
            "title": text,
            "summary": text,
            "speakerNames": ["type": "array", "items": object(["speaker": text, "name": text])],
        ])
    }()
}
