// Murmur as an MCP server, so Claude (Claude Code, Claude Desktop…) can work with your meetings and notes
// directly: `Murmur --mcp` speaks JSON-RPC over stdin/stdout, one message per line.
//
// Claude can search, list and read meetings, write your notes on one, rename it, and combine meetings into
// one with parts (or separate them again). It works on the files themselves, through MeetingFiles, then
// tells the running app to reload (MeetingFiles.changed). It leaves alone any meeting that's being recorded
// or written up, since the app holds the newer copy of those.
//
//   claude mcp add murmur --scope user -- ~/Applications/Murmur.app/Contents/MacOS/Murmur --mcp

import Foundation

enum MCPServer {
    /// Answers requests until stdin closes.
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            guard let id = message["id"] else { continue } // a notification: nothing to answer
            let method = message["method"] as? String ?? ""
            let params = message["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                reply(id, result: [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "murmur", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"],
                    "instructions": """
                    Murmur records the user's meetings on their Mac: calls (Teams, Zoom…), meetings in the room, \
                    and notes to self ("Just me"). Each has a title, a short AI summary, the user's own notes and \
                    a transcript with speakers. Meetings can be combined into one with parts (Part 1, Part 2…), \
                    each part still its own recording and transcript. Use search_meetings to find what was said \
                    about something, list_meetings to browse, and get_meeting to read one in full. \
                    write_notes, rename_meeting, combine_meetings and separate_meeting change meetings; the \
                    Murmur app shows the change at once.
                    """,
                ])
            case "ping":
                reply(id, result: [:])
            case "tools/list":
                reply(id, result: ["tools": tools])
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let arguments = params["arguments"] as? [String: Any] ?? [:]
                do {
                    reply(id, result: ["content": [["type": "text", "text": try call(name, arguments)]]])
                } catch {
                    reply(id, result: ["content": [["type": "text", "text": "\(error)"]], "isError": true])
                }
            default:
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]])
            }
        }
        exit(0)
    }

    // MARK: Tools

    private static let idProperty: [String: Any] = [
        "type": "string", "description": "The meeting's id (the first 8 characters are enough), or \"latest\"",
    ]

    private static let tools: [[String: Any]] = [
        [
            "name": "list_meetings",
            "description": "Lists the user's Murmur meetings and notes to self, newest first: date, title, kind, length, people, parts and summary. Filter by date range, kind or words in the title, summary or the user's notes.",
            "inputSchema": object([
                "from": ["type": "string", "description": "Earliest day, YYYY-MM-DD (inclusive)"],
                "to": ["type": "string", "description": "Latest day, YYYY-MM-DD (inclusive)"],
                "kind": ["type": "string", "enum": ["call", "room", "solo"], "description": "call = an online call, room = in person, solo = notes to self"],
                "query": ["type": "string", "description": "Only meetings whose title, summary, notes or people mention all these words"],
                "limit": ["type": "integer", "description": "How many to return (default 25)"],
            ]),
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "search_meetings",
            "description": "Searches every meeting's title, summary, the user's notes and the transcript (parts included) for words: all must appear in the meeting; any line matching one is shown. Returns each matching meeting with the lines that matched, who said them, when, and in which part.",
            "inputSchema": object([
                "query": ["type": "string", "description": "Words to look for, e.g. \"launch date pricing\""],
                "limit": ["type": "integer", "description": "How many meetings to return (default 10)"],
            ], required: ["query"]),
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_meeting",
            "description": "One meeting in full, as Markdown: title, date, people, summary, the user's notes, and the whole transcript with speakers and timestamps (part by part for a combined meeting).",
            "inputSchema": object([
                "id": idProperty,
                "transcript": ["type": "boolean", "description": "Include the transcript (default true)"],
            ], required: ["id"]),
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "write_notes",
            "description": "Writes the user's own notes on a meeting (or on one part of a combined meeting). Markdown is fine. Replaces what's there unless mode is \"append\". The AI summary is separate and isn't changed.",
            "inputSchema": object([
                "id": idProperty,
                "notes": ["type": "string", "description": "The notes. Empty with mode \"replace\" clears them."],
                "mode": ["type": "string", "enum": ["replace", "append"], "description": "replace (default) or append, which adds after what's there"],
            ], required: ["id", "notes"]),
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true],
        ],
        [
            "name": "rename_meeting",
            "description": "Gives a meeting (or one part of a combined meeting) a new title. Murmur keeps it: the AI won't rename it later.",
            "inputSchema": object([
                "id": idProperty,
                "title": ["type": "string", "description": "The new title, short and specific, like a good email subject"],
            ], required: ["id", "title"]),
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true],
        ],
        [
            "name": "combine_meetings",
            "description": "Combines two or more meetings into one meeting with a part for each (Part 1, Part 2…, in the order they happened). Each part keeps its own transcript, recording, people and notes; nothing is merged or lost. A meeting that's already combined brings its parts along. Murmur then writes a title (unless one is given) and a summary of the whole. Undo with separate_meeting.",
            "inputSchema": object([
                "ids": ["type": "array", "items": ["type": "string"], "minItems": 2, "description": "The meetings' ids (first 8 characters are enough)"],
                "title": ["type": "string", "description": "A title for the combined meeting; leave out to let Murmur write one"],
            ], required: ["ids"]),
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false],
        ],
        [
            "name": "separate_meeting",
            "description": "Splits a combined meeting back into the meetings it was made from. Only the combined meeting's own title and summary go; notes written on it move to its first part.",
            "inputSchema": object(["id": idProperty], required: ["id"]),
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false],
        ],
    ]

    private static func object(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required]
    }

    private typealias Problem = MeetingFiles.Problem

    private static func call(_ name: String, _ args: [String: Any]) throws -> String {
        let all = MeetingFiles.loadAll()
        let shown = all.filter { $0.partOf == nil } // parts are reached through their combined meeting
        func parts(of meeting: Meeting) -> [Meeting] { (meeting.parts ?? []).compactMap { id in all.first { $0.id == id } } }

        switch name {
        case "list_meetings":
            let from = try day(args["from"], "from")
            let to = try day(args["to"], "to").map { Calendar.current.date(byAdding: .day, value: 1, to: $0)! }
            let kind = (args["kind"] as? String).flatMap(MeetingKind.init(rawValue:))
            let words = terms(args["query"] as? String ?? "")
            let found = shown.filter { m in
                (from.map { m.started >= $0 } ?? true) && (to.map { m.started < $0 } ?? true)
                    && (kind.map { m.kind == $0 } ?? true)
                    && words.allSatisfy { word in
                        ([m] + parts(of: m)).contains { p in
                            [p.title, p.notes?.summary ?? "", p.writtenNotes, p.speakers.map(\.name).joined(separator: " ")]
                                .contains { $0.localizedCaseInsensitiveContains(word) }
                        }
                    }
            }
            let listed = found.prefix(limit(args, default: 25))
            guard !listed.isEmpty else { return shown.isEmpty ? "There are no meetings in Murmur yet." : "No meetings match." }
            var text = listed.map { describe($0, parts: parts(of: $0)) }.joined(separator: "\n\n")
            if found.count > listed.count { text += "\n\n(\(found.count - listed.count) more; raise limit or narrow the dates to see them.)" }
            return text

        case "search_meetings":
            let words = terms(args["query"] as? String ?? "")
            guard !words.isEmpty else { throw Problem(description: "Give some words to search for.") }
            func matches(_ text: String) -> Bool { words.contains { text.localizedCaseInsensitiveContains($0) } }
            let hits: [(Meeting, [String])] = shown.compactMap { m in
                let pieces = [m] + parts(of: m)
                let everything = pieces.flatMap { p in [p.title, p.notes?.summary ?? "", p.writtenNotes] + p.turns.map(\.text) + p.speakers.map(\.name) }
                    .joined(separator: "\n")
                guard words.allSatisfy({ everything.localizedCaseInsensitiveContains($0) }) else { return nil }
                var lines: [String] = []
                for (index, p) in pieces.enumerated() {
                    let part = index == 0 || pieces.count == 1 ? "" : "Part \(index) · "
                    if let summary = p.notes?.summary, matches(summary) { lines.append("\(part)Summary: \(summary)") }
                    if matches(p.writtenNotes) { lines.append("\(part)Your notes: \(p.writtenNotes)") }
                    for turn in p.turns where matches(turn.text) {
                        let who = p.kind == .solo ? "" : "\(p.name(of: turn.speaker)) "
                        lines.append("\(part)\(who)[\(clock(turn.start))]: \(turn.text)")
                    }
                }
                return (m, lines)
            }
            .sorted { $0.1.count > $1.1.count || ($0.1.count == $1.1.count && $0.0.started > $1.0.started) }
            guard !hits.isEmpty else { return "Nothing in any meeting mentions \(words.joined(separator: " and "))." }
            return hits.prefix(limit(args, default: 10)).map { meeting, lines in
                var block = describe(meeting, parts: parts(of: meeting), summary: false)
                let quoted = lines.prefix(8)
                if !quoted.isEmpty { block += "\n" + quoted.map { "  > \($0)" }.joined(separator: "\n") }
                if lines.count > quoted.count { block += "\n  (\(lines.count - quoted.count) more matching lines; use get_meeting to read it all)" }
                return block
            }
            .joined(separator: "\n\n")

        case "get_meeting":
            let meeting = try find(args["id"], in: all)
            var text = meeting.markdown(includeTranscript: args["transcript"] as? Bool ?? true, parts: parts(of: meeting))
            if let parent = meeting.partOf.flatMap({ id in all.first { $0.id == id } }) {
                let number = (parent.parts?.firstIndex(of: meeting.id) ?? 0) + 1
                text += "\n(This is part \(number) of “\(parent.title)”, id \(parent.id.uuidString.prefix(8)).)\n"
            }
            if meeting.isWorking { text += "\n(Murmur is still working on this meeting; it may be incomplete.)\n" }
            return text + "\nid: \(meeting.id.uuidString)\n"

        case "write_notes":
            var meeting = try editable(args["id"], in: all)
            let notes = (args["notes"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if args["mode"] as? String == "append" {
                meeting.yourNotes = [meeting.writtenNotes, notes].filter { !$0.isEmpty }.joined(separator: "\n\n")
            } else {
                meeting.yourNotes = notes.isEmpty ? nil : notes
            }
            try MeetingFiles.write(meeting)
            tellApp()
            return meeting.writtenNotes.isEmpty ? "Cleared the notes on “\(meeting.title)”." : "Saved the notes on “\(meeting.title)”:\n\n\(meeting.writtenNotes)"

        case "rename_meeting":
            var meeting = try editable(args["id"], in: all)
            let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw Problem(description: "Give the new title.") }
            let old = meeting.title
            meeting.title = title
            meeting.titleFromUser = true
            try MeetingFiles.write(meeting)
            tellApp()
            return "Renamed “\(old)” to “\(title)”."

        case "combine_meetings":
            let ids = try (args["ids"] as? [String] ?? []).map { try find($0, in: all).id }
            let combined = try MeetingFiles.combine(ids, title: args["title"] as? String, in: all)
            let after = MeetingFiles.loadAll()
            let parts = (combined.parts ?? []).compactMap { id in after.first { $0.id == id } }
            tellApp(summarise: combined.id)
            return "Combined them into one meeting with \(parts.count) parts, id \(combined.id.uuidString.prefix(8)):\n"
                + parts.enumerated().map { "  Part \($0.offset + 1): \($0.element.title) (\($0.element.started.formatted(date: .abbreviated, time: .shortened)))" }
                    .joined(separator: "\n")
                + (combined.titleFromUser ? "\nTitle: \(combined.title)" : "\nMurmur is writing its title and summary now (if the app is running and has an AI key).")

        case "separate_meeting":
            let meeting = try find(args["id"], in: all)
            let names = parts(of: meeting).map(\.title)
            try MeetingFiles.separate(meeting.id, in: all)
            tellApp()
            return "Separated “\(meeting.title)” back into \(names.count) meetings: " + names.map { "“\($0)”" }.joined(separator: ", ") + "."

        default:
            throw Problem(description: "Unknown tool \(name)")
        }
    }

    // MARK: Helpers

    /// The meeting an id names: a full id, its first few characters, or "latest".
    private static func find(_ value: Any?, in all: [Meeting]) throws -> Meeting {
        let key = (value as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let match = key == "latest" ? all.first { $0.partOf == nil } : all.first { !key.isEmpty && $0.id.uuidString.lowercased().hasPrefix(key) }
        guard let meeting = match else {
            throw Problem(description: "No meeting with id \"\(key)\". Use list_meetings or search_meetings to find one.")
        }
        return meeting
    }

    /// A meeting Claude may change: not one Murmur is recording or writing up right now.
    private static func editable(_ value: Any?, in all: [Meeting]) throws -> Meeting {
        let meeting = try find(value, in: all)
        if meeting.isWorking {
            throw Problem(description: "“\(meeting.title)” is still being recorded or written up. Try again once it's finished.")
        }
        return meeting
    }

    /// Tells the Murmur app (if it's running) to show the change, and to summarise `summarise`.
    private static func tellApp(summarise: UUID? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            MeetingFiles.changed, object: summarise?.uuidString, userInfo: nil, deliverImmediately: true)
    }

    /// "- 2026-12-09 10:00 · Shipping the iOS app · Call · 32 min · Alex, Priya · 2 parts · id 6D7C89A9",
    /// then the summary and the start of your notes.
    private static func describe(_ m: Meeting, parts: [Meeting], summary: Bool = true) -> String {
        var line = [m.started.formatted(.iso8601.year().month().day().dateSeparator(.dash)) + " " + m.started.formatted(date: .omitted, time: .shortened),
                    m.title, m.kind.title]
        if m.duration > 0 { line.append(m.durationText) }
        let people = parts.isEmpty ? m.speakers.map(\.name) : Meeting.people(in: parts)
        if m.kind != .solo, !people.isEmpty { line.append(people.joined(separator: ", ")) }
        if !parts.isEmpty { line.append("\(parts.count) parts") }
        if m.isWorking || m.stage == .interrupted { line.append("unfinished") }
        line.append("id \(m.id.uuidString.prefix(8))")
        var text = "- " + line.joined(separator: " · ")
        for (index, part) in parts.enumerated() {
            text += "\n  Part \(index + 1): \(part.title) · \(part.started.formatted(date: .omitted, time: .shortened)) · id \(part.id.uuidString.prefix(8))"
        }
        if summary, let s = m.notes?.summary, !s.isEmpty { text += "\n  " + s.replacingOccurrences(of: "\n\n", with: " ") }
        if summary, !m.writtenNotes.isEmpty {
            let notes = m.writtenNotes.replacingOccurrences(of: "\n", with: " ")
            text += "\n  Your notes: " + (notes.count > 200 ? notes.prefix(200) + "…" : notes)
        }
        return text
    }

    private static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { $0.count > 1 }
    }

    private static func limit(_ args: [String: Any], default value: Int) -> Int {
        max(1, (args["limit"] as? Int) ?? value)
    }

    private static func day(_ value: Any?, _ name: String) throws -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.timeZone = .current
        guard let date = parser.date(from: text) else { throw Problem(description: "\(name) should be a day like 2026-12-09.") }
        return date
    }

    private static func reply(_ id: Any, result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message), let line = String(data: data, encoding: .utf8) else { return }
        print(line)
    }
}
