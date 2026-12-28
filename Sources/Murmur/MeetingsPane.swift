// The Meetings page: start a meeting (or add a recording), watch it being written down live, then read
// the summary and the conversation, name the speakers, listen back, and copy or export it all.

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct MeetingsPane: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var store: MeetingStore
    @ObservedObject var recorder: MeetingRecorder

    var body: some View {
        if let meeting = navigator.openMeeting {
            MeetingDetail(meeting: meeting, store: store, recorder: recorder, find: navigator.search).id(meeting.id)
        } else if let live = recorder.live {
            LiveMeetingView(live: live, recorder: recorder)
        } else {
            StartPage(navigator: navigator, store: store)
        }
    }
}

// MARK: - Start

struct StartPage: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var store: MeetingStore
    @ObservedObject private var settings = AppSettings.shared

    private var latest: [Meeting] { Array(store.topLevel.filter { $0.stage != .recording }.prefix(5)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(greeting).font(.system(size: 26, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 12) {
                        ForEach(MeetingKind.allCases) { kind in
                            StartButton(kind: kind) { navigator.start(kind) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Image(systemName: "waveform").foregroundStyle(.secondary)
                        Text("Already recorded? Drop a Voice Memo or audio file anywhere here.").foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Choose File…") { store.importRequested = true }
                            .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
                            .help("Add a recording (⌘O)")
                    }
                    .font(.system(size: 13))
                }

                if latest.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionTitle("Nothing recorded yet")
                        Text("Your first meeting shows up here and in the sidebar, with its summary, who said what, and the recording.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionTitle("Latest").padding(.bottom, 4)
                        ForEach(latest) { meeting in
                            LatestRow(meeting: meeting) { store.open = meeting.id }
                            if meeting.id != latest.last?.id { Divider() }
                        }
                    }
                }
            }
            .pageColumn()
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        let name = settings.prefs.yourName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? part : "\(part), \(name)"
    }
}

/// Starts recording one kind of meeting.
private struct StartButton: View {
    let kind: MeetingKind
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: kind.symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(Color.brand)
                    Spacer()
                    Text(kind.shortcut).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .frame(height: 22)
                Text(kind.title).font(.system(size: 14, weight: .semibold)).padding(.top, 4)
                Text(kind.pitch)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .panel(active: hovering)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .help("Start recording now")
    }
}

/// A recent meeting with the start of its summary, so you can catch up without opening it.
private struct LatestRow: View {
    let meeting: Meeting
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(meeting.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(hovering ? Color.brand : .primary)
                    Spacer(minLength: 8)
                    Text(when).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
                if let summary = meeting.notes?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                } else if let stage = meeting.stageText(progress: nil) {
                    Text(stage).font(.system(size: 13)).foregroundStyle(meeting.isWorking ? Color.secondary : .orange)
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
    }

    /// e.g. "Today, 10:00", "Sunday, 14:30", "9 Dec, 14:30".
    private var when: String {
        let group = MeetingGroup.groups(of: [meeting])[0]
        let day = group.dated ? meeting.started.formatted(.dateTime.day().month(.abbreviated)) : group.title
        return "\(day), \(meeting.started.formatted(date: .omitted, time: .shortened))"
    }
}

/// Adding a recording from a file: by dropping it anywhere on the page, or from File › Add a Recording….
struct AddRecording: ViewModifier {
    @ObservedObject var navigator: Navigator
    @ObservedObject var store: MeetingStore
    let recorder: MeetingRecorder
    @State private var dropping = false
    @State private var chosen: URL?

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { chosen = url } }
                }
                return true
            }
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.brand, lineWidth: 2))
                        .overlay(Label("Drop to transcribe it", systemImage: "waveform").font(.system(size: 17, weight: .semibold)))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: store.importRequested, initial: true) {
                guard store.importRequested else { return }
                store.importRequested = false
                DispatchQueue.main.async(execute: chooseFile)
            }
            .confirmationDialog("Who's talking in this recording?", isPresented: Binding(
                get: { chosen != nil }, set: { if !$0 { chosen = nil } }
            )) {
                Button("Several People") { add(.room) }
                Button("Just Me") { add(.solo) }
                Button("Cancel", role: .cancel) { chosen = nil }
            } message: {
                Text("With several people, Murmur tells the voices apart.")
            }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mpeg4Movie, .quickTimeMovie]
        panel.message = "Choose a recording: a Voice Memo, .m4a, .mp3 or .wav"
        panel.prompt = "Add"
        if panel.runModal() == .OK { chosen = panel.url }
    }

    private func add(_ kind: MeetingKind) {
        guard let url = chosen else { return }
        chosen = nil
        Task {
            do {
                navigator.go(to: .meeting(try await recorder.importRecording(url, kind: kind)))
            } catch {
                navigator.problem = "Couldn't read that recording: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Live

struct LiveMeetingView: View {
    @ObservedObject var live: LiveMeeting
    let recorder: MeetingRecorder
    @ObservedObject private var settings = AppSettings.shared
    @State private var confirmDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    TextField("Title", text: $live.title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .semibold))
                    RecordingDot(size: 10)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(clock(context.date.timeIntervalSince(live.started)))
                            .font(.system(size: 22, weight: .regular))
                            .monospacedDigit()
                    }
                }
                VStack(spacing: 6) {
                    WaveRow(title: live.kind == .call ? settings.prefs.yourName : "Microphone", history: live.micHistory, tint: .brand)
                    if live.kind == .call { WaveRow(title: "The call", history: live.callHistory, tint: .theCall) }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .padding(.bottom, 18)
            if live.kind == .call { CallAudioHint(live: live).padding(.horizontal, 28) }

            Divider()
            GeometryReader { geo in
                HStack(spacing: 0) {
                    LiveTranscript(live: live, you: settings.prefs.yourName)
                    Divider()
                    LiveNotes(live: live).frame(width: min(290, geo.size.width * 0.34))
                }
            }
            Divider()

            HStack(spacing: 12) {
                Button("Discard…") { confirmDiscard = true }
                    .buttonStyle(CapsuleButtonStyle(prominent: false, height: 36))
                    .disabled(live.stopping)
                Spacer()
                Button { recorder.stop() } label: {
                    HStack(spacing: 8) {
                        if live.stopping {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 10, height: 10)
                        }
                        Text(live.stopping ? "Finishing…" : "Stop and Summarise")
                    }
                }
                .buttonStyle(CapsuleButtonStyle(tint: .recording, height: 36))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(live.stopping)
                .help("Stop recording and summarise (⌘↩)")
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
        }
        .confirmationDialog("Throw this recording away?", isPresented: $confirmDiscard) {
            Button("Discard Recording", role: .destructive) { recorder.discard() }
        } message: {
            Text("The audio and transcript so far are deleted.")
        }
    }
}

/// Your notes beside the live transcript; they're saved with the meeting as you type.
struct LiveNotes: View {
    @ObservedObject var live: LiveMeeting

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Your notes")
            ZStack(alignment: .topLeading) {
                if live.notes.isEmpty {
                    Text("Jot things down as you go. The summary takes them into account.")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $live.notes)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .padding(.leading, -5) // the editor's own inset, so text lines up with the heading
                    .accessibilityLabel("Your notes")
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.025))
        .task(id: live.notes) {
            // Saved as you go, so nothing is lost if Murmur stops mid-meeting.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let notes = live.notes
            MeetingStore.shared.update(live.id) { $0.yourNotes = notes.isEmpty ? nil : notes }
        }
    }
}

/// A scrolling, mirrored waveform of the last few seconds, newest on the right.
struct WaveRow: View {
    let title: String
    let history: [Float]
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 76, alignment: .leading)
                .lineLimit(1)
            Canvas { context, size in
                let count = history.count
                let step = size.width / CGFloat(count)
                for (i, level) in history.enumerated() {
                    let height = max(2, CGFloat(level) * size.height)
                    let width = min(3, step * 0.6)
                    let rect = CGRect(x: CGFloat(i) * step + (step - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                    let fade = 0.25 + 0.75 * Double(i) / Double(count)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(tint.opacity(fade)))
                }
            }
            .frame(height: 24)
            .accessibilityHidden(true)
        }
    }
}

struct LiveTranscript: View {
    @ObservedObject var live: LiveMeeting
    let you: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if live.pieces.isEmpty {
                        Text(live.kind == .solo ? "Start talking. Your words appear here every half a minute or so." : "Listening. What's said appears here every half a minute or so.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(live.lines) { piece in
                        SpokenLine(name: live.kind == .call ? (piece.track == .mic ? you : "The call") : nil,
                                   color: piece.track == .mic ? .brand : .theCall) {
                            Text(clock(piece.start)).foregroundStyle(.secondary)
                        } text: {
                            Text(piece.text)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: live.pieces.count) {
                withAnimation(.smooth(duration: 0.4)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

/// Shown when a call has gone quiet for a while: maybe macOS isn't letting Murmur hear it yet.
struct CallAudioHint: View {
    @ObservedObject var live: LiveMeeting

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            if !live.heardCall, context.date.timeIntervalSince(live.started) > 20 {
                Banner(symbol: "speaker.slash", tint: .orange,
                       text: "Nothing heard from the call yet. If people are talking, allow Murmur under System Audio Recording.") {
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                    }
                    .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
                }
                .padding(.bottom, 18)
            }
        }
    }
}

/// Pulses with a symbol effect, not a repeating `withAnimation`: that would sweep up the layout around it too.
struct RecordingDot: View {
    var size: CGFloat = 10

    var body: some View {
        Image(systemName: "circle.fill")
            .resizable()
            .frame(width: size, height: size)
            .foregroundStyle(Color.recording)
            .symbolEffect(.pulse, options: .repeating)
            .accessibilityHidden(true)
    }
}

// MARK: - A meeting

struct MeetingDetail: View {
    let meeting: Meeting
    @ObservedObject var store: MeetingStore
    @ObservedObject var recorder: MeetingRecorder
    @StateObject private var playback = Playback()
    @State private var title = ""
    @State private var copied = false
    @State private var confirmDelete = false
    @State private var combining = false
    @State private var problem: String?
    /// Narrows the transcript to the lines containing this; starts as whatever the sidebar searched for.
    @State private var find: String
    @FocusState private var finding: Bool

    init(meeting: Meeting, store: MeetingStore, recorder: MeetingRecorder, find: String) {
        self.meeting = meeting
        self.store = store
        self.recorder = recorder
        // Only when something was said that matches: a search that found the title shows the whole transcript.
        let query = find.trimmingCharacters(in: .whitespaces)
        let said = ([meeting] + store.parts(of: meeting)).contains { $0.turns.contains { $0.text.localizedStandardContains(query) } }
        _find = State(initialValue: said ? query : "")
        _title = State(initialValue: meeting.title)
    }

    /// A combined meeting's parts, in order; [] for an ordinary meeting.
    private var parts: [Meeting] { store.parts(of: meeting) }
    private var hasSpeech: Bool { !meeting.turns.isEmpty || parts.contains { !$0.turns.isEmpty } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    status
                    SummarySection(meeting: meeting, recorder: recorder, hasSpeech: hasSpeech)
                    YourNotesCard(meeting: meeting, store: store)
                    VStack(alignment: .leading, spacing: 14) {
                        if hasSpeech || !meeting.isWorking { transcriptHeader }
                        if meeting.isCombined {
                            ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                                PartSection(number: index + 1, part: part, store: store, playback: playback, find: find)
                            }
                        } else if !meeting.turns.isEmpty {
                            TranscriptList(meeting: meeting, playback: playback, find: find)
                        } else if !meeting.isWorking {
                            Text("No speech was heard in this recording.").foregroundStyle(.secondary)
                        }
                    }
                }
                .pageColumn()
            }
            .onChange(of: playback.seeks) {
                // Jumped along the waveform: bring what was being said there into view.
                guard find.isEmpty, let playing = store.meeting(playback.loaded),
                      let turn = playing.turns.last(where: { $0.start <= playback.time + 0.3 }) else { return }
                withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(turn.id, anchor: .center) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if playback.duration > 0, !meeting.isWorking {
                PlayerBar(playback: playback, meeting: store.meeting(playback.loaded), caption: caption)
            }
        }
        .toolbar { actions }
        .onAppear { playback.load(meeting.isCombined ? parts.first : meeting) }
        .onDisappear {
            saveTitle()
            playback.pause()
        }
        .onChange(of: meeting.title) { title = meeting.title }
        .onChange(of: meeting.stage) { if meeting.stage == .ready, !meeting.isCombined { playback.load(meeting) } }
        .confirmationDialog("Delete “\(meeting.title)”?", isPresented: $confirmDelete) {
            Button("Delete Meeting", role: .destructive) { store.delete(meeting.id) }
        } message: {
            Text(meeting.deleteWarning)
        }
        .sheet(isPresented: $combining) {
            CombineSheet(meeting: meeting, store: store) { others in combine(with: others) }
        }
    }

    /// "Part 2" in the player of a combined meeting, so you know which recording is playing.
    private var caption: String? {
        guard meeting.isCombined, let index = parts.firstIndex(where: { $0.id == playback.loaded }) else { return nil }
        return "Part \(index + 1)"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let parent = store.meeting(meeting.partOf) {
                Button { store.open = parent.id } label: {
                    Label("Part of “\(parent.title)”", systemImage: "chevron.left").lineLimit(1)
                }
                .buttonStyle(PressableStyle())
                .font(.system(size: 13))
                .foregroundStyle(Color.brand)
            }
            TextField("Title", text: $title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .semibold))
                .onSubmit(saveTitle)
            Text(facts).font(.system(size: 13)).foregroundStyle(.secondary)
            if !meeting.isCombined, meeting.kind != .solo, !meeting.speakers.isEmpty {
                PeopleRow(meeting: meeting, store: store).padding(.top, 6)
            }
        }
    }

    /// e.g. "Wednesday 9 December at 10:00 · 32 min · Call".
    private var facts: String {
        var facts = ["\(meeting.started.formatted(.dateTime.weekday(.wide).day().month(.wide))) at \(meeting.started.formatted(date: .omitted, time: .shortened))"]
        if meeting.duration > 0 { facts.append(meeting.durationText) }
        facts.append(meeting.isCombined ? "\(parts.count) parts" : meeting.kind.title)
        return facts.joined(separator: " · ")
    }

    private var transcriptHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            SectionTitle("Transcript")
            if hasSpeech {
                Text(find.isEmpty ? "\(([meeting] + parts).reduce(0) { $0 + wordCount($1) }.formatted()) words" : "\(matches) \(matches == 1 ? "match" : "matches")")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find in transcript", text: $find)
                        .textFieldStyle(.plain)
                        .focused($finding)
                        .onExitCommand { find = ""; finding = false }
                    if !find.isEmpty {
                        Button { find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel("Clear")
                    }
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 10)
                .frame(width: 210, height: 28)
                .panel(radius: 14, active: finding)
                .background { // ⌘F
                    Button("Find") { finding = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
                }
            }
        }
    }

    private var matches: Int {
        ([meeting] + parts).reduce(0) { $0 + $1.turns.count { $0.text.localizedStandardContains(find) } }
    }

    @ToolbarContentBuilder private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Spacer() // pushes them to the right: the window has no title to do it
            Button {
                copy(store.markdown(meeting))
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy for Claude", systemImage: copied ? "checkmark" : "doc.on.clipboard")
                    .labelStyle(.titleAndIcon)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!hasSpeech && meeting.writtenNotes.isEmpty)
            .help("The summary, your notes and the whole transcript as Markdown, ready to paste into Claude Code (⇧⌘C)")

            Menu {
                Button("Save as Markdown…") { export(store.markdown(meeting), type: "md") }
                Button("Save as Text…") { export(meeting.plainTranscript(parts: parts), type: "txt") }
                Divider()
                Button("Copy Summary") { copy(meeting.notes?.summary ?? "") }.disabled(meeting.notes == nil)
                Button("Copy Transcript") { copy(meeting.plainTranscript(parts: parts)) }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export")

            Menu {
                Button("Summarise Again") { Task { await recorder.rewriteNotes(meeting.id) } }
                    .disabled(!hasSpeech || meeting.isWorking)
                if !meeting.isCombined {
                    Button("Transcribe Again from the Recording") { Task { await recorder.process(meeting.id) } }
                        .disabled(!meeting.hasAudio || meeting.isWorking)
                }
                Divider()
                if meeting.partOf == nil {
                    Button("Combine with Other Meetings…") { combining = true }
                        .disabled(meeting.isWorking)
                }
                if meeting.isCombined {
                    Button("Separate the Parts") { separate() }
                        .disabled(meeting.isWorking)
                }
                Divider()
                if !meeting.isCombined {
                    Button("Show Files in Finder") { NSWorkspace.shared.activateFileViewerSelecting([meeting.folder]) }
                }
                Button("Delete Meeting…", role: .destructive) { confirmDelete = true }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .help("More")
        }
    }

    @ViewBuilder private var status: some View {
        if let problem {
            Banner(symbol: "exclamationmark.triangle", tint: .orange, text: problem) {
                Button("OK") { withAnimation { self.problem = nil } }
                    .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
            }
        }
        if meeting.isWorking {
            ProcessingCard(meeting: meeting, progress: recorder.progress[meeting.id])
        } else if meeting.stage == .interrupted {
            Banner(symbol: "exclamationmark.triangle", tint: .orange,
                   text: "Murmur stopped before this one was finished. The recording is safe.") {
                Button("Finish It") { Task { await recorder.process(meeting.id) } }
                    .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
                    .disabled(!meeting.hasAudio)
            }
        } else if let problem = meeting.problem {
            Banner(symbol: "exclamationmark.triangle", tint: .orange, text: problem) {
                if problem.contains("summar") || problem.contains("notes") {
                    Button("Try Again") { Task { await recorder.rewriteNotes(meeting.id) } }
                        .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
                } else if problem.contains("voices"), meeting.hasAudio {
                    Button("Try Again") { Task { await recorder.process(meeting.id) } }
                        .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
                }
            }
        }
    }

    private func saveTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != meeting.title, store.meeting(meeting.id) != nil else { return }
        store.update(meeting.id) {
            $0.title = trimmed
            $0.titleFromUser = true
        }
    }

    private func combine(with others: [UUID]) {
        do {
            let combined = try store.combine([meeting.id] + others)
            Task { await recorder.rewriteNotes(combined.id) }
        } catch {
            withAnimation { problem = error.localizedDescription }
        }
    }

    private func separate() {
        do {
            try store.separate(meeting.id)
        } catch {
            withAnimation { problem = error.localizedDescription }
        }
    }

    private func export(_ text: String, type: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(meeting.title).\(type)"
        panel.allowedContentTypes = [type == "md" ? UTType(filenameExtension: "md") ?? .plainText : .plainText]
        if panel.runModal() == .OK, let url = panel.url { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }
}

private func wordCount(_ meeting: Meeting) -> Int { meeting.turns.reduce(0) { $0 + $1.text.split(separator: " ").count } }

/// Who was there, as chips you can click to rename.
struct PeopleRow: View {
    let meeting: Meeting
    @ObservedObject var store: MeetingStore

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(meeting.speakers) { speaker in
                SpeakerChip(speaker: speaker, color: speakerColor(speaker.id, in: meeting)) { name in
                    store.update(meeting.id) { m in
                        guard let i = m.speakers.firstIndex(where: { $0.id == speaker.id }) else { return }
                        m.speakers[i].name = name
                        m.speakers[i].suggestion = nil
                    }
                }
            }
        }
    }
}

/// One part of a combined meeting: its own title, people, summary, notes and transcript.
struct PartSection: View {
    let number: Int
    let part: Meeting
    @ObservedObject var store: MeetingStore
    @ObservedObject var playback: Playback
    let find: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Part \(number): \(part.title)").font(.system(size: 17, weight: .semibold))
                    Text(facts).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open") { store.open = part.id }
                    .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
                    .help("Open this part on its own")
            }
            if part.kind != .solo, !part.speakers.isEmpty { PeopleRow(meeting: part, store: store) }
            if find.isEmpty {
                if let summary = part.notes?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !part.writtenNotes.isEmpty { YourNotesCard(meeting: part, store: store) }
            }
            if part.turns.isEmpty {
                Text(part.isWorking ? "Murmur is still writing this part down." : "No speech was heard in this part.")
                    .foregroundStyle(.secondary)
            } else {
                TranscriptList(meeting: part, playback: playback, find: find)
            }
        }
        .padding(.top, 6)
    }

    private var facts: String {
        var facts = [part.started.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())]
        if part.duration > 0 { facts.append(part.durationText) }
        facts.append(part.kind.title)
        return facts.joined(separator: " · ")
    }
}

/// A meeting's turns, or only those containing `find`; click a time to hear it.
struct TranscriptList: View {
    let meeting: Meeting
    @ObservedObject var playback: Playback
    let find: String

    var body: some View {
        let turns = find.isEmpty ? meeting.turns : meeting.turns.filter { $0.text.localizedStandardContains(find) }
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
                TurnRow(turn: turn, meeting: meeting,
                        continues: index > 0 && turns[index - 1].speaker == turn.speaker,
                        playing: playback.loaded == meeting.id && playback.playing
                            && playback.time >= turn.start - 0.3 && playback.time < turn.end + 0.5,
                        find: find) {
                    if playback.loaded != meeting.id { playback.load(meeting) }
                    playback.play(from: turn.start)
                }
            }
            if turns.isEmpty {
                Text("Nobody says “\(find)” here.").foregroundStyle(.secondary).padding(.vertical, 8)
            }
        }
        .padding(.horizontal, -10) // rows have their own inset for the highlight; the text lines up with the page
    }
}

/// Your own notes on a meeting. Saves as you type; the summary and Claude both read them.
struct YourNotesCard: View {
    let meeting: Meeting
    @ObservedObject var store: MeetingStore
    @State private var draft: String
    @FocusState private var focused: Bool

    init(meeting: Meeting, store: MeetingStore) {
        self.meeting = meeting
        self.store = store
        _draft = State(initialValue: meeting.yourNotes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Your notes")
            NotesEditor(text: $draft, placeholder: "What you decided, what to chase, what to remember")
                .focused($focused)
                .padding(.horizontal, 9)
                .padding(.vertical, 11)
                .panel(active: focused)
        }
        .onChange(of: meeting.yourNotes) {
            // Changed elsewhere (by Claude, say): show it, unless you're typing here.
            if !focused, (meeting.yourNotes ?? "") != draft { draft = meeting.yourNotes ?? "" }
        }
        .task(id: draft) {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { save() }
        }
        .onDisappear(perform: save)
    }

    private func save() {
        let value: String? = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
        guard let current = store.meeting(meeting.id), current.yourNotes != value else { return }
        store.update(meeting.id) { $0.yourNotes = value }
    }
}

/// A borderless text editor that grows with what's written, with a placeholder.
struct NotesEditor: View {
    @Binding var text: String
    let placeholder: String
    var minHeight: CGFloat = 20

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Sizes the editor: the same text, invisible, laid out at the same width.
            Text(text.isEmpty || text.hasSuffix("\n") ? text + " " : text)
                .font(.system(size: 14))
                .lineSpacing(4)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
                .opacity(0)
                .accessibilityHidden(true)
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(.system(size: 14))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
        }
    }
}

/// Picks the meetings to combine with this one; each becomes a part, in the order they happened.
struct CombineSheet: View {
    let meeting: Meeting
    @ObservedObject var store: MeetingStore
    let combine: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<UUID> = []

    /// Every other meeting, nearest in time first.
    private var candidates: [Meeting] {
        store.topLevel
            .filter { $0.id != meeting.id && !$0.isWorking }
            .sorted { abs($0.started.timeIntervalSince(meeting.started)) < abs($1.started.timeIntervalSince(meeting.started)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Combine meetings").font(.system(size: 17, weight: .semibold))
                Text("“\(meeting.title)” and the meetings you pick become one meeting, with a part for each, in the order they happened. You can separate them again.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(candidates) { other in
                        let on = chosen.contains(other.id)
                        Button {
                            if on { chosen.remove(other.id) } else { chosen.insert(other.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(on ? Color.brand : .secondary)
                                    .contentTransition(.symbolEffect(.replace))
                                KindIcon(other, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(other.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                                    Text(other.started.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                                         + (other.duration > 0 ? " · \(other.durationText)" : "")
                                         + (other.isCombined ? " · \(other.parts?.count ?? 0) parts" : ""))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? Color.brand.opacity(0.1) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                    }
                    if candidates.isEmpty {
                        Text("There are no other meetings to combine with yet.")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 30)
                    }
                }
                .padding(6)
            }
            .frame(height: 300)
            .panel()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(CapsuleButtonStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "Combine" : "Combine \(chosen.count + 1) Meetings") {
                    combine(Array(chosen))
                    dismiss()
                }
                .buttonStyle(CapsuleButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 540)
    }
}

/// What the meeting was about, in a few sentences.
struct SummarySection: View {
    let meeting: Meeting
    let recorder: MeetingRecorder
    /// Whether there's anything to summarise (in a combined meeting, in any of its parts).
    let hasSpeech: Bool
    @ObservedObject private var settings = AppSettings.shared
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionTitle("Summary")
                Spacer()
                if let summary = meeting.notes?.summary, !summary.isEmpty {
                    Button {
                        copy(summary)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12))
                    }
                    .buttonStyle(PressableStyle())
                    .foregroundStyle(.secondary)
                    .help("Copy the summary")
                }
            }
            content
        }
    }

    @ViewBuilder private var content: some View {
        if let summary = meeting.notes?.summary, !summary.isEmpty {
            Text(summary)
                .font(.system(size: 15))
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text("Written by \(meeting.notes?.writtenBy ?? "AI") from the transcript")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        } else if meeting.isWorking {
            Text("Murmur writes this once the transcript is done.").foregroundStyle(.secondary)
        } else if !hasSpeech {
            Text("There's no speech in this recording to summarise.").foregroundStyle(.secondary)
        } else if Keychain.read(settings.prefs.provider.rawValue) == nil {
            HStack(spacing: 14) {
                Text("Add an \(settings.prefs.provider.title) key in Tidy-up, and Murmur gives every meeting a clear title and a summary.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open Tidy-up") { MurmurWindow.shared.show(.tidy) }
                    .buttonStyle(CapsuleButtonStyle(prominent: false))
            }
        } else {
            HStack {
                Text("No summary yet.").foregroundStyle(.secondary)
                Spacer()
                Button("Summarise") {
                    settings.prefs.meetingNotes = true
                    Task { await recorder.rewriteNotes(meeting.id) }
                }
                .buttonStyle(CapsuleButtonStyle())
            }
        }
    }
}

/// What's happening after you press Stop: the three steps, with the current one filling up.
struct ProcessingCard: View {
    let meeting: Meeting
    let progress: Double?

    private static let order: [Meeting.Stage] = [.recording, .transcribing, .speakers, .notes, .ready]
    private var steps: [(stage: Meeting.Stage, title: String)] {
        [(.transcribing, "Transcribing"), (.speakers, meeting.kind == .solo ? "Tidying up" : "Telling voices apart"), (.notes, "Summarising")]
    }

    var body: some View {
        let now = Self.order.firstIndex(of: meeting.stage) ?? 0
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(steps, id: \.stage) { step in
                    let index = Self.order.firstIndex(of: step.stage) ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        GeometryReader { geo in
                            Capsule().fill(Color.primary.opacity(0.1))
                            Capsule().fill(Color.brand)
                                .frame(width: geo.size.width * (index < now ? 1 : index == now ? current : 0))
                                .animation(.smooth(duration: 0.6), value: current)
                        }
                        .frame(height: 4)
                        HStack(spacing: 6) {
                            if index < now {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.brand)
                            } else if index == now {
                                ProgressView().controlSize(.mini)
                            }
                            Text(step.title).foregroundStyle(index <= now ? .primary : .secondary)
                        }
                        .font(.system(size: 13, weight: index == now ? .semibold : .regular))
                    }
                }
            }
            Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .padding(16)
        .panel()
    }

    /// How far through the current step it is, 0 to 1; only transcribing can say.
    private var current: Double { meeting.stage == .transcribing ? max(0.04, progress ?? 0.04) : 0.5 }

    private var detail: String {
        switch meeting.stage {
        case .transcribing: progress.map { "\(Int($0 * 100))% of the recording written down, on this Mac. You can carry on with something else." } ?? "Writing down every word, on this Mac."
        case .speakers: "Listening for each voice, on this Mac."
        case .notes: "A title and a summary, by \(AppSettings.shared.prefs.tidyModel)."
        default: "Getting ready."
        }
    }
}

struct Banner<Actions: View>: View {
    let symbol: String
    let tint: Color
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(tint)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.1)))
    }
}

/// A speaker's name in their colour. Click to rename; offers a name heard in the conversation.
struct SpeakerChip: View {
    let speaker: Speaker
    let color: Color
    let rename: (String) -> Void
    @State private var editing = false
    @State private var hovering = false
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 0) {
            Button {
                draft = speaker.name.hasPrefix("Speaker") ? "" : speaker.name
                editing = true
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(speaker.isYou ? "\(speaker.name) (you)" : speaker.name)
                }
                .padding(.horizontal, 11)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .help("Click to rename")
            .popover(isPresented: $editing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Who is \(speaker.name)?").font(.headline)
                    TextField("Name", text: $draft, prompt: Text("e.g. Priya"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .onSubmit(save)
                    HStack {
                        Spacer()
                        Button("Cancel") { editing = false }
                        Button("Save", action: save).keyboardShortcut(.defaultAction)
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(16)
            }
            if let suggestion = speaker.suggestion {
                Divider().frame(height: 14)
                Button { rename(suggestion) } label: {
                    Text("Is this \(suggestion)?")
                        .foregroundStyle(Color.brand)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .help("Sounds like \(speaker.name) is \(suggestion). Click to use that name.")
            }
        }
        .font(.system(size: 13))
        .panel(radius: 14, active: hovering)
    }

    private func save() {
        let name = draft.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        rename(name)
        editing = false
    }
}

/// Yours is always the violet; everyone else gets the next voice colour, in the order they're listed.
func speakerColor(_ id: String, in meeting: Meeting) -> Color {
    if id == "you" { return .brand }
    let index = meeting.speakers.filter { !$0.isYou }.firstIndex { $0.id == id } ?? 0
    return Color.voices[index % Color.voices.count]
}

// MARK: - Transcript

/// Something said, laid out like a script: who and when in the margin, the words beside it.
struct SpokenLine<Time: View, Words: View>: View {
    /// Nil when there's nobody to name: notes to self, or the same person carrying on.
    let name: String?
    let color: Color
    @ViewBuilder let time: Time
    @ViewBuilder let text: Words

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                if let name { Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).lineLimit(1) }
                time.font(.system(size: 11.5).monospacedDigit())
            }
            .frame(width: 84, alignment: .leading)
            text
                .font(.system(size: 14))
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TurnRow: View {
    let turn: Turn
    let meeting: Meeting
    /// Same speaker as the turn before: the name isn't repeated.
    let continues: Bool
    let playing: Bool
    /// Marked in the text wherever it's said.
    let find: String
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        SpokenLine(name: meeting.kind == .solo || continues ? nil : meeting.name(of: turn.speaker),
                   color: speakerColor(turn.speaker, in: meeting)) {
            Button(action: play) {
                HStack(spacing: 4) {
                    Text(clock(turn.start))
                    Image(systemName: playing ? "speaker.wave.2.fill" : "play.fill")
                        .font(.system(size: 8))
                        .opacity(hovering || playing ? 1 : 0)
                }
                .foregroundStyle(playing || hovering ? Color.brand : .secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .disabled(!meeting.hasAudio)
            .help("Play from here")
            .accessibilityLabel("Play from \(clock(turn.start))")
        } text: {
            Text(words)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(playing ? Color.brand.opacity(0.1) : Color.primary.opacity(hovering ? 0.03 : 0))
        )
        .onHover { hovering = $0 }
    }

    private var words: AttributedString {
        var words = AttributedString(turn.text)
        guard !find.isEmpty else { return words }
        var from = turn.text.startIndex
        while let match = turn.text.range(of: find, options: [.caseInsensitive, .diacriticInsensitive], range: from ..< turn.text.endIndex),
              !match.isEmpty {
            if let range = Range(match, in: words) { words[range].backgroundColor = .yellow.opacity(0.45) }
            from = match.upperBound
        }
        return words
    }
}

/// The player along the bottom of a meeting: play/pause, where you are, the recording's waveform in each
/// speaker's colour to scrub along, and its speed.
struct PlayerBar: View {
    @ObservedObject var playback: Playback
    /// The meeting whose recording is loaded, for who's speaking when.
    let meeting: Meeting?
    /// e.g. "Part 2", when a combined meeting's part is loaded.
    var caption: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Button { playback.playing ? playback.pause() : playback.play(from: nil) } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.brandFill))
                    .foregroundStyle(.white)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(playback.playing ? "Pause" : "Play")
            if let caption { Text(caption).font(.system(size: 12, weight: .medium)).fixedSize() }
            Text(clock(playback.time)).frame(minWidth: 40, alignment: .trailing)
            WaveformScrubber(playback: playback, meeting: meeting).frame(height: 30)
            Text(clock(playback.duration)).foregroundStyle(.secondary).frame(minWidth: 40, alignment: .leading)
            SpeedMenu(playback: playback)
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(.horizontal, 36)
        .frame(maxWidth: pageWidth + 72)
        .frame(height: 58)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Plays a meeting's recording: on calls, your microphone and the call together, in step.
@MainActor
final class Playback: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    /// The meeting whose recording is loaded (in a combined meeting, one of its parts).
    @Published private(set) var loaded: UUID?
    /// How fast it plays, one of `rates`; remembered for every meeting.
    @Published private(set) var rate: Float = Playback.savedRate
    /// The loaded recording's loudness, 20 readings a second (`Loudness.envelope`); nil while it's read.
    @Published private(set) var envelope: [Float]?
    /// Counts jumps along the waveform, so the transcript can follow them.
    @Published private(set) var seeks = 0
    private var players: [AVAudioPlayer] = []
    private var timer: Timer?
    private var reading: Task<Void, Never>?

    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2]
    private static let rateKey = "playbackRate"
    private static var savedRate: Float {
        let saved = UserDefaults.standard.float(forKey: rateKey)
        return rates.contains(saved) ? saved : 1
    }
    /// Envelopes already read, by meeting, with the length they were read at (a recording still
    /// being made grows), so going back to one draws it at once.
    private static var envelopes: [UUID: (duration: Double, levels: [Float])] = [:]

    /// Where playback is right now, read from the players (smoother than `time`, for the playhead).
    var now: Double { players.first?.currentTime ?? time }

    func load(_ meeting: Meeting?) {
        pause()
        time = 0
        loaded = meeting?.id
        let files = (meeting.map { [$0.micFile, $0.callFile] } ?? []).filter { FileManager.default.fileExists(atPath: $0.path) }
        players = files.compactMap { try? AVAudioPlayer(contentsOf: $0) }
        players.forEach {
            $0.enableRate = true // must be set before prepareToPlay
            $0.rate = rate
            $0.prepareToPlay()
        }
        duration = players.map(\.duration).max() ?? 0

        reading?.cancel()
        let length = duration
        envelope = meeting.flatMap { Self.envelopes[$0.id] }.flatMap { $0.duration == length ? $0.levels : nil }
        guard let id = meeting?.id, envelope == nil, !files.isEmpty else { return }
        reading = Task {
            let envelope = await Task.detached(priority: .userInitiated) { Loudness.envelope(of: files) }.value
            guard !Task.isCancelled, loaded == id else { return }
            Self.envelopes[id] = (length, envelope)
            self.envelope = envelope
        }
    }

    /// Plays at `rate` (e.g. 1.5) from now on, without losing your place or the tracks' step.
    func setRate(_ rate: Float) {
        self.rate = rate
        UserDefaults.standard.set(rate, forKey: Self.rateKey)
        let wasPlaying = playing
        let at = now
        pause()
        players.forEach {
            $0.rate = rate
            $0.currentTime = at
        }
        if wasPlaying { play(from: nil) }
    }

    func play(from start: Double?) {
        guard let first = players.first else { return }
        if let start { players.forEach { $0.currentTime = max(0, start - 0.3) } }
        let at = first.deviceCurrentTime + 0.05
        players.forEach { $0.play(atTime: at) }
        playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let first = self.players.first else { return }
                self.time = first.currentTime
                if !self.players.contains(where: \.isPlaying) { self.pause() }
            }
        }
    }

    func pause() {
        players.forEach { $0.pause() }
        playing = false
        timer?.invalidate()
        timer = nil
    }

    func seek(to seconds: Double) {
        time = seconds
        let wasPlaying = playing
        pause()
        players.forEach { $0.currentTime = seconds }
        if wasPlaying { play(from: nil) }
        seeks += 1
    }
}

@MainActor
func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
