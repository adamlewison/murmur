// The sidebar: start something new, everything you've dictated, and every meeting by day. Always there, so
// you can move between meetings (even while one records) and search all of them at once.

import SwiftUI

/// What the sidebar has selected. Worked out from the page, the open meeting and whether one is recording.
enum Place: Hashable {
    case start, live, meeting(UUID), dictations, settings
}

struct Sidebar: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var store: MeetingStore
    @ObservedObject var recorder: MeetingRecorder
    /// What the search found; nil when nothing is being searched for.
    @State private var found: [MeetingSearch.Match]?
    @State private var deleting: Meeting?

    var body: some View {
        List(selection: Binding(get: { navigator.place }, set: { if let place = $0 { navigator.go(to: place) } })) {
            if let found {
                Section(found.isEmpty ? "No meetings found" : found.count == 1 ? "1 meeting" : "\(found.count) meetings") {
                    ForEach(found) { match in
                        if let meeting = store.meeting(match.id) { row(meeting, snippet: match.snippet, dated: true) }
                    }
                }
            } else {
                Section {
                    if let live = recorder.live {
                        LiveRow(live: live).tag(Place.live)
                    } else {
                        Label("New meeting", systemImage: "plus.circle").tag(Place.start)
                    }
                    Label("Dictations", systemImage: "text.quote").tag(Place.dictations)
                }
                ForEach(MeetingGroup.groups(of: listed)) { group in
                    Section(group.title) {
                        ForEach(group.meetings) { row($0, snippet: nil, dated: group.dated) }
                    }
                }
            }
        }
        .searchable(text: $navigator.search, placement: .sidebar, prompt: "Search meetings")
        .safeAreaInset(edge: .bottom, spacing: 0) { settingsButton }
        .task(id: SearchKey(query: navigator.search, meetings: store.meetings.count)) { await search() }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { meeting in
            Button("Delete Meeting", role: .destructive) { store.delete(meeting.id) }
        } message: { Text($0.deleteWarning) }
    }

    /// The one being recorded has its own row at the top.
    private var listed: [Meeting] { store.topLevel.filter { $0.id != recorder.live?.id } }

    private func row(_ meeting: Meeting, snippet: String?, dated: Bool) -> some View {
        SidebarMeetingRow(meeting: meeting, progress: recorder.progress[meeting.id], snippet: snippet, dated: dated)
            .tag(Place.meeting(meeting.id))
            .contextMenu {
                Button("Copy for Claude") { copy(store.markdown(meeting)) }
                Divider()
                Button("Delete…", role: .destructive) { deleting = meeting }
            }
    }

    private var settingsButton: some View {
        Button { navigator.go(to: .settings) } label: {
            Label("Settings", systemImage: "gearshape")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(navigator.place == .settings ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .padding(10)
        .overlay(alignment: .top) { Divider() }
        .accessibilityAddTraits(navigator.place == .settings ? .isSelected : [])
    }

    private struct SearchKey: Hashable { let query: String; let meetings: Int }

    /// Searches off the main thread, a moment after you stop typing.
    private func search() async {
        let query = navigator.search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { found = nil; return }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let meetings = store.meetings
        let matches = await Task.detached(priority: .userInitiated) { MeetingSearch.find(query, in: meetings) }.value
        if !Task.isCancelled { found = matches }
    }
}

// MARK: - Rows

private struct SidebarMeetingRow: View {
    let meeting: Meeting
    let progress: Double?
    /// The words around what was searched for, instead of the time.
    let snippet: String?
    /// Shows the date, for lists that aren't already under one day.
    let dated: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).lineLimit(1)
                Group {
                    if let stage = meeting.stageText(progress: progress) {
                        Text(stage).foregroundStyle(meeting.isWorking ? Color.secondary : .orange)
                    } else {
                        Text(snippet ?? when).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11))
                .lineLimit(snippet == nil ? 1 : 2)
            }
        } icon: {
            Image(systemName: meeting.symbol).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .help(meeting.title)
    }

    private var when: String {
        let time = meeting.started.formatted(date: .omitted, time: .shortened)
        let start = dated ? meeting.started.formatted(.dateTime.day().month(.abbreviated)) + ", " + time : time
        return meeting.duration > 0 ? "\(start) · \(meeting.durationText)" : start
    }
}

/// The meeting being recorded, with its time ticking.
private struct LiveRow: View {
    @ObservedObject var live: LiveMeeting

    var body: some View {
        Label {
            HStack {
                Text(live.stopping ? "Finishing up" : "Recording")
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(clock(context.date.timeIntervalSince(live.started))).monospacedDigit()
                }
            }
            .fontWeight(.medium)
        } icon: {
            RecordingDot(size: 8)
        }
    }
}

// MARK: - Grouping and searching

/// Meetings under one heading: a day for the last week, a month before that.
struct MeetingGroup: Identifiable {
    let title: String
    /// True when the heading isn't a single day, so rows need their date.
    let dated: Bool
    var meetings: [Meeting]
    var id: String { title }

    /// e.g. [Today: 3, Yesterday: 2, Sunday: 1, November: 8]. `meetings` are newest first.
    static func groups(of meetings: [Meeting], now: Date = Date()) -> [MeetingGroup] {
        meetings.reduce(into: []) { groups, meeting in
            let (title, dated) = heading(for: meeting.started, now: now)
            if groups.last?.title == title {
                groups[groups.count - 1].meetings.append(meeting)
            } else {
                groups.append(MeetingGroup(title: title, dated: dated, meetings: [meeting]))
            }
        }
    }

    private static func heading(for date: Date, now: Date) -> (String, Bool) {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return ("Today", false) }
        if days == 1 { return ("Yesterday", false) }
        if days < 7 { return (date.formatted(.dateTime.weekday(.wide)), false) }
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        return (date.formatted(sameYear ? .dateTime.month(.wide) : .dateTime.month(.wide).year()), true)
    }
}

/// Finding words across titles, summaries, notes, people and everything said.
enum MeetingSearch {
    struct Match: Identifiable {
        let id: UUID
        /// The words around the match, e.g. "…launch without in-app purchases and…"; nil when the title matched.
        let snippet: String?
    }

    /// The meetings that contain `query`, in the order given. A match inside a part finds its combined meeting.
    static func find(_ query: String, in meetings: [Meeting]) -> [Match] {
        let byID = Dictionary(meetings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return meetings.filter { $0.partOf == nil && $0.stage != .recording }.compactMap { meeting in
            let all = [meeting] + (meeting.parts ?? []).compactMap { byID[$0] }
            if contains(meeting.title, query) { return Match(id: meeting.id, snippet: nil) }
            for one in all {
                let texts = [one.title, one.notes?.summary ?? "", one.writtenNotes, one.speakers.map(\.name).joined(separator: ", ")]
                for text in texts + one.turns.map(\.text) {
                    if let snippet = snippet(of: query, in: text) { return Match(id: meeting.id, snippet: snippet) }
                }
            }
            return nil
        }
    }

    private static func contains(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private static func snippet(of query: String, in text: String) -> String? {
        guard let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        var start = text.index(range.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
        if start > text.startIndex, let space = text[start ..< range.lowerBound].firstIndex(of: " ") { start = text.index(after: space) }
        let end = text.index(range.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        let words = text[start ..< end].replacingOccurrences(of: "\n", with: " ")
        return (start > text.startIndex ? "…" : "") + words + (end < text.endIndex ? "…" : "")
    }
}
