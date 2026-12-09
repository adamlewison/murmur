// Murmur as an MCP server, so Claude (Claude Code, Claude Desktop…) can look through your meetings and
// notes to self directly: `Murmur --mcp` speaks JSON-RPC over stdin/stdout, one message per line.
//
// Read-only. It reads each meeting.json straight from disk on every call, never through MeetingStore, so
// it sees new meetings at once and can't disturb one that's being recorded.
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
                    and notes to self ("Just me"). Each has a title, a short AI summary and a transcript with \
                    speakers. Use search_meetings to find what was said about something, list_meetings to browse \
                    by date or kind, and get_meeting to read one in full.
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

    private static let tools: [[String: Any]] = [
        [
            "name": "list_meetings",
            "description": "Lists the user's Murmur meetings and notes to self, newest first: date, title, kind, length, people and summary. Filter by date range, kind or words in the title or summary.",
            "inputSchema": object([
                "from": ["type": "string", "description": "Earliest day, YYYY-MM-DD (inclusive)"],
                "to": ["type": "string", "description": "Latest day, YYYY-MM-DD (inclusive)"],
                "kind": ["type": "string", "enum": ["call", "room", "solo"], "description": "call = an online call, room = in person, solo = notes to self"],
                "query": ["type": "string", "description": "Only meetings whose title, summary or people mention all these words"],
                "limit": ["type": "integer", "description": "How many to return (default 25)"],
            ]),
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "search_meetings",
            "description": "Searches every meeting's title, summary and transcript for words (all must appear in the meeting; any line matching one is shown). Returns each matching meeting with the lines that matched, who said them and when.",
            "inputSchema": object([
                "query": ["type": "string", "description": "Words to look for, e.g. \"launch date pricing\""],
                "limit": ["type": "integer", "description": "How many meetings to return (default 10)"],
            ], required: ["query"]),
            "annotations": ["readOnlyHint": true],
        ],
        [
            "name": "get_meeting",
            "description": "One meeting in full, as Markdown: title, date, people, summary and the whole transcript with speakers and timestamps.",
            "inputSchema": object([
                "id": ["type": "string", "description": "The meeting's id (the first 8 characters are enough), or \"latest\""],
                "transcript": ["type": "boolean", "description": "Include the transcript (default true)"],
            ], required: ["id"]),
            "annotations": ["readOnlyHint": true],
        ],
    ]

    private static func object(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required]
    }

    private struct Problem: Error, CustomStringConvertible { let description: String }

    private static func call(_ name: String, _ args: [String: Any]) throws -> String {
        let meetings = loadMeetings()
        switch name {
        case "list_meetings":
            let from = try day(args["from"], "from")
            let to = try day(args["to"], "to").map { Calendar.current.date(byAdding: .day, value: 1, to: $0)! }
            let kind = (args["kind"] as? String).flatMap(MeetingKind.init(rawValue:))
            let words = terms(args["query"] as? String ?? "")
            let found = meetings.filter { m in
                (from.map { m.started >= $0 } ?? true) && (to.map { m.started < $0 } ?? true)
                    && (kind.map { m.kind == $0 } ?? true)
                    && words.allSatisfy { word in
                        [m.title, m.notes?.summary ?? "", m.speakers.map(\.name).joined(separator: " ")]
                            .contains { $0.localizedCaseInsensitiveContains(word) }
                    }
            }
            let shown = found.prefix(limit(args, default: 25))
            guard !shown.isEmpty else { return meetings.isEmpty ? "There are no meetings in Murmur yet." : "No meetings match." }
            var text = shown.map(describe).joined(separator: "\n\n")
            if found.count > shown.count { text += "\n\n(\(found.count - shown.count) more; raise limit or narrow the dates to see them.)" }
            return text

        case "search_meetings":
            let words = terms(args["query"] as? String ?? "")
            guard !words.isEmpty else { throw Problem(description: "Give some words to search for.") }
            let hits: [(Meeting, [String])] = meetings.compactMap { m in
                let everything = ([m.title, m.notes?.summary ?? ""] + m.turns.map(\.text) + m.speakers.map(\.name)).joined(separator: "\n")
                guard words.allSatisfy({ everything.localizedCaseInsensitiveContains($0) }) else { return nil }
                var lines: [String] = []
                if let summary = m.notes?.summary, words.contains(where: { summary.localizedCaseInsensitiveContains($0) }) {
                    lines.append("Summary: \(summary)")
                }
                for turn in m.turns where words.contains(where: { turn.text.localizedCaseInsensitiveContains($0) }) {
                    let who = m.kind == .solo ? "" : "\(m.name(of: turn.speaker)) "
                    lines.append("\(who)[\(clock(turn.start))]: \(turn.text)")
                }
                return (m, lines)
            }
            .sorted { $0.1.count > $1.1.count || ($0.1.count == $1.1.count && $0.0.started > $1.0.started) }
            guard !hits.isEmpty else { return "Nothing in any meeting mentions \(words.joined(separator: " and "))." }
            return hits.prefix(limit(args, default: 10)).map { meeting, lines in
                var block = describe(meeting, summary: false)
                let shown = lines.prefix(8)
                if !shown.isEmpty { block += "\n" + shown.map { "  > \($0)" }.joined(separator: "\n") }
                if lines.count > shown.count { block += "\n  (\(lines.count - shown.count) more matching lines; use get_meeting to read it all)" }
                return block
            }
            .joined(separator: "\n\n")

        case "get_meeting":
            let key = (args["id"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let match = key == "latest" ? meetings.first : meetings.first { $0.id.uuidString.lowercased().hasPrefix(key) && !key.isEmpty }
            guard let meeting = match else { throw Problem(description: "No meeting with id \"\(key)\". Use list_meetings or search_meetings to find one.") }
            var text = meeting.markdown(includeTranscript: args["transcript"] as? Bool ?? true)
            if meeting.isWorking { text += "\n(Murmur is still working on this meeting; it may be incomplete.)\n" }
            return text + "\nid: \(meeting.id.uuidString)\n"

        default:
            throw Problem(description: "Unknown tool \(name)")
        }
    }

    // MARK: Helpers

    /// Every meeting on disk, newest first.
    private static func loadMeetings() -> [Meeting] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: MeetingStore.folder, includingPropertiesForKeys: nil)) ?? []
        return folders
            .compactMap { try? decoder.decode(Meeting.self, from: Data(contentsOf: $0.appendingPathComponent("meeting.json"))) }
            .sorted { $0.started > $1.started }
    }

    /// "2026-12-09 11:30 · Shipping the iOS app · Call · 32 min · Alex, Priya · id 6D7C89A9", then the summary.
    private static func describe(_ m: Meeting) -> String { describe(m, summary: true) }

    private static func describe(_ m: Meeting, summary: Bool) -> String {
        var parts = [m.started.formatted(.iso8601.year().month().day().dateSeparator(.dash)) + " " + m.started.formatted(date: .omitted, time: .shortened),
                     m.title, m.kind.title]
        if m.duration > 0 { parts.append(m.durationText) }
        if m.kind != .solo, !m.speakers.isEmpty { parts.append(m.speakers.map(\.name).joined(separator: ", ")) }
        if m.isWorking || m.stage == .interrupted { parts.append("unfinished") }
        parts.append("id \(m.id.uuidString.prefix(8))")
        var text = "- " + parts.joined(separator: " · ")
        if summary, let s = m.notes?.summary, !s.isEmpty { text += "\n  " + s.replacingOccurrences(of: "\n\n", with: " ") }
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
