// The Meetings page: start a meeting (or add a recording), watch it being written down live, then read
// the summary and the conversation, name the speakers, listen back, and copy or export it all.

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct MeetingsPane: View {
    @ObservedObject var store: MeetingStore
    @ObservedObject var recorder: MeetingRecorder

    private enum Screen: Hashable { case home, live(UUID), meeting(UUID) }

    private var screen: Screen {
        if let live = recorder.live { return .live(live.id) }
        if let id = store.open, store.meeting(id) != nil { return .meeting(id) }
        return .home
    }

    var body: some View {
        ZStack {
            switch screen {
            case .home:
                MeetingsHome(store: store, recorder: recorder)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -24)), removal: .opacity))
            case .live:
                if let live = recorder.live {
                    LiveMeetingView(live: live, recorder: recorder)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            case .meeting(let id):
                if let meeting = store.meeting(id) {
                    MeetingDetail(meeting: meeting, store: store, recorder: recorder)
                        .id(id)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 36)), removal: .opacity))
                }
            }
        }
        .animation(.smooth(duration: 0.42), value: screen)
    }
}

// MARK: - Home

struct MeetingsHome: View {
    @ObservedObject var store: MeetingStore
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject private var settings = AppSettings.shared
    @State private var problem: String?
    @State private var dropping = false
    @State private var pendingImport: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                PageHeader(symbol: "person.2.wave.2.fill", tint: .red, title: greeting,
                           subtitle: "Start a meeting and Murmur writes it all down. Or bring in a recording.")

                HStack(spacing: 14) {
                    ForEach(MeetingKind.allCases) { kind in
                        StartCard(kind: kind) { start(kind) }
                    }
                }

                ImportDrop(dropping: dropping) { chooseFile() }

                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .transition(.opacity)
                }

                if store.topLevel.isEmpty {
                    EmptyMeetings()
                } else {
                    ForEach(days, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dayTitle(group.day))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                            VStack(spacing: 2) {
                                ForEach(group.meetings) { meeting in
                                    MeetingRow(meeting: meeting, progress: recorder.progress[meeting.id]) {
                                        store.open = meeting.id
                                    }
                                    .contextMenu {
                                        Button("Copy for Claude") { copy(store.markdown(meeting)) }
                                        Divider()
                                        Button("Delete", role: .destructive) { withAnimation(.smooth) { store.delete(meeting.id) } }
                                    }
                                }
                            }
                            .surface(radius: 16, padding: 6)
                        }
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 40)
            .frame(maxWidth: 940)
            .frame(maxWidth: .infinity)
        }
        .ambientGlow([.red, .orange, .pink])
        .animation(.smooth, value: store.meetings)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { pendingImport = url } }
            }
            return true
        }
        .onChange(of: store.importRequested, initial: true) {
            guard store.importRequested else { return }
            store.importRequested = false
            DispatchQueue.main.async { chooseFile() }
        }
        .confirmationDialog("Who's talking in this recording?", isPresented: Binding(
            get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }
        )) {
            Button("Several people") { importFile(.room) }
            Button("Just me") { importFile(.solo) }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: {
            Text("With several people, Murmur tells the voices apart.")
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        let name = settings.prefs.yourName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? part : "\(part), \(name)"
    }

    private var days: [(day: Date, meetings: [Meeting])] {
        let grouped = Dictionary(grouping: store.topLevel) { Calendar.current.startOfDay(for: $0.started) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.started > $1.started }) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: day, to: Date()).day, days < 7 {
            return day.formatted(.dateTime.weekday(.wide))
        }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func start(_ kind: MeetingKind) {
        do {
            try recorder.start(kind)
            problem = nil
        } catch {
            withAnimation { problem = error.localizedDescription }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mpeg4Movie, .quickTimeMovie]
        panel.message = "Choose a recording: a Voice Memo, .m4a, .mp3 or .wav"
        panel.prompt = "Add"
        if panel.runModal() == .OK { pendingImport = panel.url }
    }

    private func importFile(_ kind: MeetingKind) {
        guard let url = pendingImport else { return }
        pendingImport = nil
        Task {
            do {
                let id = try await recorder.importRecording(url, kind: kind)
                problem = nil
                store.open = id
            } catch {
                withAnimation { problem = "Couldn't read that recording: \(error.localizedDescription)" }
            }
        }
    }
}

/// A big button to start one kind of meeting. Lifts and glows in its colour under the pointer.
struct StartCard: View {
    let kind: MeetingKind
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    GlossyIcon(symbol: kind.symbol, tint: kind.tint, size: 46)
                        .scaleEffect(hovering ? 1.06 : 1)
                        .rotationEffect(.degrees(hovering ? -4 : 0))
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(kind.title).font(.system(size: 17, weight: .semibold, design: .rounded))
                    Text(kind.pitch)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Circle().fill(hovering ? .white : .red).frame(width: 7, height: 7)
                    Text("Start").font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .frame(height: 26)
                .foregroundStyle(hovering ? .white : kind.tint)
                .background(Capsule().fill(hovering ? AnyShapeStyle(kind.tint.gradient) : AnyShapeStyle(kind.tint.opacity(0.12))))
            }
            .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
            .surface(radius: 18, padding: 18, highlighted: hovering, tint: kind.tint)
            .offset(y: hovering ? -3 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressableStyle())
        .onHover { over in withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { hovering = over } }
    }
}

/// "Add a recording": for Voice Memos and anything recorded elsewhere. Glows when a file is dragged over.
struct ImportDrop: View {
    let dropping: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 40, height: 40)
                Image(systemName: dropping ? "arrow.down" : "waveform.badge.plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.tint)
                    .contentTransition(.symbolEffect(.replace))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(dropping ? "Drop it here" : "Add a recording").font(.system(size: 14, weight: .semibold))
                Text("A Voice Memo from your iPhone, or any audio file. Murmur transcribes it like a meeting.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Choose File…", action: choose)
                .buttonStyle(CapsuleButtonStyle(prominent: false))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(dropping ? Color.accentColor.opacity(0.1) : hovering ? Color.primary.opacity(0.03) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(dropping ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: dropping ? 1.6 : 1, dash: [6, 5]))
        )
        .scaleEffect(dropping ? 1.01 : 1)
        .animation(.spring(response: 0.3), value: dropping)
        .onHover { hovering = $0 }
    }
}

struct EmptyMeetings: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Your meetings will gather here").font(.system(size: 15, weight: .semibold))
            Text("Each keeps its summary, the whole conversation and the recording.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

struct MeetingRow: View {
    let meeting: Meeting
    let progress: Double?
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                GlossyIcon(symbol: meeting.isCombined ? "rectangle.stack.fill" : meeting.kind.symbol, tint: meeting.kind.tint, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(meeting.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        StageBadge(meeting: meeting, progress: progress)
                        if let parts = meeting.parts, !parts.isEmpty { Tag("\(parts.count) parts", tint: .indigo) }
                    }
                    if let preview {
                        Text(preview).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HStack(spacing: 12) {
                        Label(meeting.started.formatted(date: .omitted, time: .shortened), systemImage: "clock")
                        if meeting.duration > 0 { Label(meeting.durationText, systemImage: "timer") }
                        Label(meeting.kind.title, systemImage: meeting.kind.symbol)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .labelStyle(TightLabel())
                }
                Spacer(minLength: 12)
                if meeting.kind != .solo, !meeting.speakers.isEmpty {
                    AvatarStack(people: meeting.speakers.map { ($0.name, speakerColor($0.id, in: meeting)) })
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .offset(x: hovering ? 2 : 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Color.primary.opacity(0.05) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
    }

    /// The summary's first sentence.
    private var preview: String? {
        guard let summary = meeting.notes?.summary, !summary.isEmpty else { return nil }
        let end = summary.firstIndex(where: { ".!?".contains($0) }).map { summary.index(after: $0) } ?? summary.endIndex
        return String(summary[..<end])
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// "Transcribing 40%", "Summarising…", "Unfinished"; nothing once it's done.
struct StageBadge: View {
    let meeting: Meeting
    let progress: Double?

    var body: some View {
        switch meeting.stage {
        case .ready:
            if meeting.problem != nil { Tag("Needs a look", tint: .orange) }
        case .interrupted:
            Tag("Unfinished", tint: .orange)
        case .recording:
            Tag("Recording", tint: .red)
        default:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        }
    }

    private var text: String {
        switch meeting.stage {
        case .transcribing: progress.map { "Transcribing \(Int($0 * 100))%" } ?? "Transcribing"
        case .speakers: "Finding voices"
        case .notes: "Summarising"
        default: ""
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
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    RecordingDot(size: 9)
                    Text(live.stopping ? "Finishing up" : "Recording · \(live.kind.title)")
                        .font(.system(size: 11.5, weight: .bold))
                        .textCase(.uppercase)
                        .tracking(1)
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(Color.red.opacity(0.1)))

                TextField("Title", text: $live.title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)

                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(clock(context.date.timeIntervalSince(live.started)))
                        .font(.system(size: 64, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.smooth, value: Int(context.date.timeIntervalSince(live.started)))
                }

                VStack(spacing: 10) {
                    WaveRow(title: live.kind == .call ? settings.prefs.yourName : "Microphone", history: live.micHistory, tint: .blue)
                    if live.kind == .call { WaveRow(title: "The call", history: live.callHistory, tint: .purple) }
                }
                .frame(maxWidth: 560)
                .padding(.top, 4)

                if live.kind == .call { CallAudioHint(live: live).frame(maxWidth: 620) }
            }
            .padding(.top, 30)
            .padding(.horizontal, 34)

            HStack(alignment: .top, spacing: 16) {
                LiveTranscript(live: live, you: settings.prefs.yourName)
                LiveNotes(live: live).frame(width: 300)
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 22)

            HStack(spacing: 12) {
                Button("Discard") { confirmDiscard = true }
                    .buttonStyle(CapsuleButtonStyle(tint: .secondary, prominent: false, height: 46))
                    .disabled(live.stopping)
                Button {
                    recorder.stop()
                } label: {
                    HStack(spacing: 9) {
                        if live.stopping {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 12, height: 12)
                        }
                        Text(live.stopping ? "Finishing…" : "Stop and summarise")
                    }
                }
                .buttonStyle(CapsuleButtonStyle(tint: .red, height: 46))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(live.stopping)
            }
            .padding(.bottom, 26)
        }
        .ambientGlow([.red, .pink, .orange], height: 420)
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
            HStack(spacing: 8) {
                Image(systemName: "pencil.and.scribble")
                    .foregroundStyle(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("Your notes").foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .semibold))
            ZStack(alignment: .topLeading) {
                if live.notes.isEmpty {
                    Text("Jot things down as you go. They're kept with the meeting.")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $live.notes)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .surface(radius: 20, padding: 18)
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
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .trailing)
                .lineLimit(1)
            Canvas { context, size in
                let count = history.count
                let step = size.width / CGFloat(count)
                for (i, level) in history.enumerated() {
                    let height = max(3, CGFloat(level) * size.height)
                    let rect = CGRect(x: CGFloat(i) * step + step * 0.2, y: (size.height - height) / 2,
                                      width: step * 0.6, height: height)
                    let fade = 0.25 + 0.75 * Double(i) / Double(count)
                    context.fill(Path(roundedRect: rect, cornerRadius: step * 0.3), with: .color(tint.opacity(fade)))
                }
            }
            .frame(height: 34)
        }
    }
}

struct LiveTranscript: View {
    @ObservedObject var live: LiveMeeting
    let you: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if live.pieces.isEmpty {
                        Text(live.kind == .solo ? "Start talking. Your words appear here every half a minute or so." : "Listening. What's said appears here every half a minute or so.")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(live.lines) { piece in
                        LiveLine(piece: piece, kind: live.kind, you: you)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity))
                    }
                    ListeningDots().id("end")
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.smooth(duration: 0.4), value: live.pieces.count)
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                         .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
            .onChange(of: live.pieces.count) {
                withAnimation(.smooth(duration: 0.5)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .frame(maxHeight: .infinity)
        .surface(radius: 20, padding: 0)
    }
}

struct LiveLine: View {
    let piece: Piece
    let kind: MeetingKind
    let you: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if kind == .call {
                Avatar(name: piece.track == .mic ? you : "C", color: piece.track == .mic ? .blue : .purple, size: 26)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if kind == .call {
                        Text(piece.track == .mic ? you : "The call")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(piece.track == .mic ? Color.blue : Color.purple)
                    }
                    Text(clock(piece.start)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.tertiary)
                }
                Text(piece.text)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Shown when a call has gone quiet for a while: maybe macOS isn't letting Murmur hear it yet.
struct CallAudioHint: View {
    @ObservedObject var live: LiveMeeting

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            if !live.heardCall, context.date.timeIntervalSince(live.started) > 20 {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.slash.fill").foregroundStyle(.orange)
                    Text("Nothing heard from the call yet. If people are talking, allow Murmur under System Audio Recording.")
                        .font(.system(size: 12.5))
                    Spacer()
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                    }
                    .buttonStyle(CapsuleButtonStyle(tint: .orange, prominent: false, height: 26))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.1)))
                .transition(.opacity)
            }
        }
    }
}

struct RecordingDot: View {
    var size: CGFloat = 10
    @State private var on = false

    var body: some View {
        Circle()
            .fill(.red)
            .frame(width: size, height: size)
            .overlay(Circle().stroke(.red.opacity(0.5), lineWidth: 2).scaleEffect(on ? 2.4 : 1).opacity(on ? 0 : 1))
            .onAppear { withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { on = true } }
    }
}

struct ListeningDots: View {
    @State private var phase = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0 ..< 3) { i in
                Circle()
                    .fill(.secondary)
                    .frame(width: 6, height: 6)
                    .scaleEffect(phase ? 1 : 0.5)
                    .opacity(phase ? 0.9 : 0.3)
                    .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.2), value: phase)
            }
        }
        .onAppear { phase = true }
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

    /// A combined meeting's parts, in order; [] for an ordinary meeting.
    private var parts: [Meeting] { store.parts(of: meeting) }
    private var hasSpeech: Bool { !meeting.turns.isEmpty || parts.contains { !$0.turns.isEmpty } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Button { store.open = meeting.partOf } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text(meeting.partOf.flatMap { store.meeting($0)?.title } ?? "Meetings").lineLimit(1)
                    }
                    .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(PressableStyle())
                .foregroundStyle(.tint)

                header
                actions
                if !meeting.isCombined, meeting.kind != .solo, !meeting.speakers.isEmpty {
                    PeopleRow(meeting: meeting, store: store)
                }
                status
                SummaryCard(meeting: meeting, recorder: recorder, hasSpeech: hasSpeech)
                YourNotesCard(meeting: meeting, store: store)
                if meeting.isCombined {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        PartSection(number: index + 1, part: part, store: store, playback: playback)
                    }
                } else {
                    transcript
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 26)
            .padding(.bottom, playback.duration > 0 ? 90 : 36)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity)
            .animation(.smooth, value: meeting)
        }
        .ambientGlow([meeting.kind.tint, .purple, .pink])
        .overlay(alignment: .bottom) {
            if playback.duration > 0, !meeting.isWorking {
                PlayerCapsule(playback: playback, caption: caption)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            title = meeting.title
            playback.load(meeting.isCombined ? parts.first : meeting)
        }
        .onDisappear {
            saveTitle()
            playback.pause()
        }
        .onChange(of: meeting.title) { title = meeting.title }
        .onChange(of: meeting.stage) { if meeting.stage == .ready, !meeting.isCombined { playback.load(meeting) } }
        .confirmationDialog("Delete “\(meeting.title)”?", isPresented: $confirmDelete) {
            Button("Delete Meeting", role: .destructive) { store.delete(meeting.id) }
        } message: {
            Text(meeting.isCombined
                ? "Its \(parts.count) parts go too, with their transcripts and recordings. To keep them, separate the parts instead."
                : "Its summary, your notes, the transcript and the recording are deleted.")
        }
        .sheet(isPresented: $combining) {
            CombineSheet(meeting: meeting, store: store) { others in combine(with: others) }
        }
    }

    /// "Part 2" under the player of a combined meeting, so you know which recording is playing.
    private var caption: String? {
        guard meeting.isCombined, let index = parts.firstIndex(where: { $0.id == playback.loaded }) else { return nil }
        return "Part \(index + 1)"
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 18) {
            GlossyIcon(symbol: meeting.isCombined ? "rectangle.stack.fill" : meeting.kind.symbol, tint: meeting.kind.tint, size: 60)
            VStack(alignment: .leading, spacing: 8) {
                TextField("Title", text: $title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .onSubmit(saveTitle)
                HStack(spacing: 16) {
                    Label(meeting.started.formatted(.dateTime.weekday(.wide).day().month(.wide)), systemImage: "calendar")
                    Label(meeting.started.formatted(date: .omitted, time: .shortened), systemImage: "clock")
                    if meeting.duration > 0 { Label(meeting.durationText, systemImage: "timer") }
                    if meeting.isCombined {
                        Label("\(parts.count) parts", systemImage: "rectangle.stack")
                    } else {
                        Label(meeting.kind.title, systemImage: meeting.kind.symbol)
                    }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .labelStyle(TightLabel())
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                copy(store.markdown(meeting))
                withAnimation(.spring(response: 0.3)) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { withAnimation(.smooth) { copied = false } }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: copied ? "checkmark" : "doc.on.clipboard")
                        .contentTransition(.symbolEffect(.replace))
                    Text(copied ? "Copied" : "Copy for Claude")
                }
                .frame(minWidth: 132)
            }
            .buttonStyle(CapsuleButtonStyle(tint: copied ? .green : .accentColor))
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
            .menuStyle(.button)
            .buttonStyle(CapsuleButtonStyle(prominent: false))
            .fixedSize()

            Spacer()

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
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .menuStyle(.button)
            .buttonStyle(PressableStyle())
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    @ViewBuilder private var status: some View {
        if let problem {
            Banner(symbol: "exclamationmark.triangle.fill", tint: .orange, text: problem) {
                Button("OK") { withAnimation { self.problem = nil } }
                    .buttonStyle(CapsuleButtonStyle(tint: .orange, height: 28))
            }
        }
        if meeting.isWorking {
            ProcessingCard(meeting: meeting, progress: recorder.progress[meeting.id])
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        } else if meeting.stage == .interrupted {
            Banner(symbol: "exclamationmark.triangle.fill", tint: .orange,
                   text: "Murmur stopped before this one was finished. The recording is safe.") {
                Button("Finish It") { Task { await recorder.process(meeting.id) } }
                    .buttonStyle(CapsuleButtonStyle(tint: .orange, height: 28))
                    .disabled(!meeting.hasAudio)
            }
        } else if let problem = meeting.problem {
            Banner(symbol: "exclamationmark.triangle.fill", tint: .orange, text: problem) {
                if problem.contains("summar") || problem.contains("notes") {
                    Button("Try Again") { Task { await recorder.rewriteNotes(meeting.id) } }
                        .buttonStyle(CapsuleButtonStyle(tint: .orange, height: 28))
                } else if problem.contains("voices"), meeting.hasAudio {
                    Button("Try Again") { Task { await recorder.process(meeting.id) } }
                        .buttonStyle(CapsuleButtonStyle(tint: .orange, height: 28))
                }
            }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Transcript").font(.system(size: 20, weight: .bold, design: .rounded))
                if !meeting.turns.isEmpty {
                    Text("\(wordCount(meeting)) words").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
            }
            if meeting.turns.isEmpty {
                Text(meeting.isWorking ? "The conversation will appear here in a moment." : "No speech was heard in this recording.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                TranscriptList(meeting: meeting, playback: playback)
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
                    withAnimation(.spring(response: 0.35)) {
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
}

/// One part of a combined meeting: its own title, people, summary, notes and transcript.
struct PartSection: View {
    let number: Int
    let part: Meeting
    @ObservedObject var store: MeetingStore
    @ObservedObject var playback: Playback

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Text("Part \(number)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Capsule().fill(part.kind.tint.gradient))
                VStack(alignment: .leading, spacing: 3) {
                    Text(part.title).font(.system(size: 20, weight: .bold, design: .rounded))
                    HStack(spacing: 14) {
                        Label(part.started.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()), systemImage: "clock")
                        if part.duration > 0 { Label(part.durationText, systemImage: "timer") }
                        Label(part.kind.title, systemImage: part.kind.symbol)
                        if !part.turns.isEmpty { Text("\(wordCount(part)) words") }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .labelStyle(TightLabel())
                }
                Spacer()
                Button("Open on Its Own") { store.open = part.id }
                    .buttonStyle(CapsuleButtonStyle(prominent: false, height: 28))
            }
            if part.kind != .solo, !part.speakers.isEmpty { PeopleRow(meeting: part, store: store) }
            if let summary = part.notes?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !part.writtenNotes.isEmpty { YourNotesCard(meeting: part, store: store) }
            if part.turns.isEmpty {
                Text(part.isWorking ? "Murmur is still writing this part down." : "No speech was heard in this part.")
                    .foregroundStyle(.secondary)
            } else {
                TranscriptList(meeting: part, playback: playback)
            }
        }
        .padding(.top, 8)
    }
}

/// A meeting's turns; click one to hear it.
struct TranscriptList: View {
    let meeting: Meeting
    @ObservedObject var playback: Playback

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(Array(meeting.turns.enumerated()), id: \.element.id) { index, turn in
                TurnRow(turn: turn, meeting: meeting,
                        continues: index > 0 && meeting.turns[index - 1].speaker == turn.speaker,
                        playing: playback.loaded == meeting.id && playback.playing
                            && playback.time >= turn.start - 0.3 && playback.time < turn.end + 0.5) {
                    if playback.loaded != meeting.id { playback.load(meeting) }
                    playback.play(from: turn.start)
                }
            }
        }
        .surface(radius: 18, padding: 10)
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
            HStack(spacing: 8) {
                Image(systemName: "pencil.and.scribble")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("Your notes").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            }
            NotesEditor(text: $draft, placeholder: "Write anything down: what you decided, what to chase, what to remember.")
                .focused($focused)
        }
        .surface(radius: 20, padding: 20, highlighted: focused, tint: .orange)
        .animation(.easeOut(duration: 0.2), value: focused)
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
    var minHeight: CGFloat = 64

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Sizes the editor: the same text, invisible, laid out at the same width.
            Text(text + "\n")
                .font(.system(size: 14.5))
                .lineSpacing(4)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
                .opacity(0)
                .accessibilityHidden(true)
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 14.5))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(.system(size: 14.5))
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
            HStack(spacing: 14) {
                GlossyIcon(symbol: "rectangle.stack.fill", tint: .indigo, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Combine meetings").font(.system(size: 18, weight: .bold, design: .rounded))
                    Text("“\(meeting.title)” and the meetings you pick become one meeting, with a part for each, in the order they happened. You can separate them again.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(candidates) { other in
                        let on = chosen.contains(other.id)
                        Button {
                            withAnimation(.spring(response: 0.25)) { if on { chosen.remove(other.id) } else { chosen.insert(other.id) } }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(on ? Color.accentColor : .secondary)
                                    .contentTransition(.symbolEffect(.replace))
                                GlossyIcon(symbol: other.isCombined ? "rectangle.stack.fill" : other.kind.symbol, tint: other.kind.tint, size: 30)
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
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? Color.accentColor.opacity(0.1) : .clear))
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
            .surface(radius: 14, padding: 0)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(CapsuleButtonStyle(tint: .secondary, prominent: false))
                    .keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "Combine" : "Combine \(chosen.count + 1) Meetings") {
                    combine(Array(chosen))
                    dismiss()
                }
                .buttonStyle(CapsuleButtonStyle(tint: .indigo))
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 540)
    }
}

/// The summary, front and centre: what the meeting was about, in a few sentences.
struct SummaryCard: View {
    let meeting: Meeting
    let recorder: MeetingRecorder
    /// Whether there's anything to summarise (in a combined meeting, in any of its parts).
    let hasSpeech: Bool
    @ObservedObject private var settings = AppSettings.shared
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .symbolEffect(.pulse, isActive: meeting.stage == .notes)
                Text("Summary").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let summary = meeting.notes?.summary, !summary.isEmpty {
                    Button {
                        copy(summary)
                        withAnimation { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { copied = false } }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(copied ? .green : .secondary)
                    }
                    .buttonStyle(PressableStyle())
                    .help("Copy the summary")
                }
            }
            content
        }
        .surface(radius: 20, padding: 24)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.purple.opacity(0.45), .pink.opacity(0.25), .clear, .clear],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        )
    }

    @ViewBuilder private var content: some View {
        if let summary = meeting.notes?.summary, !summary.isEmpty {
            Text(summary)
                .font(.system(size: 15.5))
                .lineSpacing(6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .offset(y: 6)))
            Text("Written by \(meeting.notes?.writtenBy ?? "AI") from the transcript")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        } else if meeting.isWorking {
            VStack(alignment: .leading, spacing: 10) {
                ForEach([1.0, 0.94, 0.97, 0.6], id: \.self) { width in
                    GeometryReader { geo in
                        Capsule().fill(Color.primary.opacity(0.07)).frame(width: geo.size.width * width)
                    }
                    .frame(height: 12)
                }
            }
            .shimmer()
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

/// What's happening after you press Stop, with the current step spinning and a sweep of light.
struct ProcessingCard: View {
    let meeting: Meeting
    let progress: Double?

    private var steps: [(stage: Meeting.Stage, title: String)] {
        [(.transcribing, "Transcribing"), (.speakers, meeting.kind == .solo ? "Tidying up" : "Telling voices apart"), (.notes, "Summarising")]
    }

    var body: some View {
        let order: [Meeting.Stage] = [.recording, .transcribing, .speakers, .notes, .ready]
        let now = order.firstIndex(of: meeting.stage) ?? 0
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Spinner(tint: meeting.kind.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.system(size: 15, weight: .semibold))
                        .contentTransition(.opacity)
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 14) {
                    ForEach(steps, id: \.stage) { step in
                        let index = order.firstIndex(of: step.stage) ?? 0
                        HStack(spacing: 5) {
                            Image(systemName: index < now ? "checkmark.circle.fill" : index == now ? "circle.dotted" : "circle")
                                .foregroundStyle(index < now ? .green : index == now ? meeting.kind.tint : .secondary.opacity(0.5))
                            Text(step.title).foregroundStyle(index <= now ? .primary : .tertiary)
                        }
                        .font(.system(size: 12))
                    }
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.06))
                    Capsule()
                        .fill(LinearGradient(colors: [meeting.kind.tint, .purple], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * fraction)
                        .animation(.smooth(duration: 0.6), value: fraction)
                        .shimmer()
                }
            }
            .frame(height: 5)
        }
        .surface(radius: 18, padding: 18)
    }

    private var headline: String {
        switch meeting.stage {
        case .transcribing: "Writing down every word"
        case .speakers: meeting.kind == .solo ? "Tidying up" : "Working out who said what"
        case .notes: "Writing the summary"
        default: "Getting ready"
        }
    }

    private var detail: String {
        switch meeting.stage {
        case .transcribing: progress.map { "\(Int($0 * 100))% of the recording, on this Mac" } ?? "On this Mac"
        case .speakers: "Listening for each voice, on this Mac"
        case .notes: "A title and a summary, by \(AppSettings.shared.prefs.tidyModel)"
        default: ""
        }
    }

    /// How far along the whole thing is, 0 to 1.
    private var fraction: Double {
        switch meeting.stage {
        case .transcribing: 0.05 + 0.55 * (progress ?? 0.5)
        case .speakers: 0.7
        case .notes: 0.88
        default: 0.02
        }
    }
}

struct Spinner: View {
    let tint: Color
    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0.1, to: 0.85)
            .stroke(AngularGradient(colors: [tint.opacity(0.1), tint, .purple], center: .center),
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            .frame(width: 30, height: 30)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spinning = true } }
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
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
    }
}

/// A speaker's name with a coloured initial. Click to rename; offers a name heard in the conversation.
struct SpeakerChip: View {
    let speaker: Speaker
    let color: Color
    let rename: (String) -> Void
    @State private var editing = false
    @State private var hovering = false
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 8) {
            Button {
                draft = speaker.name.hasPrefix("Speaker") ? "" : speaker.name
                editing = true
            } label: {
                HStack(spacing: 7) {
                    Avatar(name: speaker.name, color: color, size: 24)
                    Text(speaker.name).font(.system(size: 13, weight: .semibold))
                    if speaker.isYou { Text("you").font(.system(size: 11)).foregroundStyle(.secondary) }
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .opacity(hovering ? 1 : 0)
                }
            }
            .buttonStyle(PressableStyle())
            .popover(isPresented: $editing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Avatar(name: draft.isEmpty ? speaker.name : draft, color: color, size: 32)
                        Text("Who is \(speaker.name)?").font(.headline)
                    }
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
                Button { rename(suggestion) } label: {
                    HStack(spacing: 4) {
                        Text("\(suggestion)?").font(.system(size: 12, weight: .semibold))
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(Capsule().fill(color.opacity(0.15)))
                    .foregroundStyle(color)
                }
                .buttonStyle(PressableStyle())
                .help("Sounds like \(speaker.name) is \(suggestion). Click to use that name.")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, 12)
        .frame(height: 34)
        .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.05), radius: 4, y: 1))
        .overlay(Capsule().strokeBorder(hovering ? color.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 0.5))
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
    }

    private func save() {
        let name = draft.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        rename(name)
        editing = false
    }
}

func speakerColor(_ id: String, in meeting: Meeting) -> Color {
    let palette: [Color] = [.blue, .purple, .orange, .green, .pink, .teal, .indigo, .brown, .mint, .red]
    let index = meeting.speakers.firstIndex { $0.id == id } ?? 0
    return palette[index % palette.count]
}

// MARK: - Transcript

struct TurnRow: View {
    let turn: Turn
    let meeting: Meeting
    /// Same speaker as the turn before: no repeated avatar and name.
    let continues: Bool
    let playing: Bool
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if meeting.kind != .solo {
                Group {
                    if continues { Color.clear } else { Avatar(name: name, color: color, size: 30) }
                }
                .frame(width: 30, height: continues ? 1 : 30)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if meeting.kind != .solo, !continues {
                        Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                    }
                    Button(action: play) {
                        HStack(spacing: 4) {
                            Image(systemName: playing ? "speaker.wave.2.fill" : "play.fill")
                                .font(.system(size: 8, weight: .bold))
                                .opacity(hovering || playing ? 1 : 0)
                            Text(clock(turn.start)).font(.system(size: 11).monospacedDigit())
                        }
                        .foregroundStyle(playing ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!meeting.hasAudio)
                    .help("Play from here")
                }
                Text(turn.text)
                    .font(.system(size: 14.5))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(playing ? Color.accentColor.opacity(0.09) : hovering ? Color.primary.opacity(0.035) : .clear)
        )
        .animation(.easeOut(duration: 0.2), value: playing)
        .onHover { over in withAnimation(.easeOut(duration: 0.12)) { hovering = over } }
    }

    private var name: String { meeting.name(of: turn.speaker) }
    private var color: Color { speakerColor(turn.speaker, in: meeting) }
}

/// The floating player at the bottom of a meeting: play/pause, where you are, the recording's waveform
/// to scrub along, and its speed.
struct PlayerCapsule: View {
    @ObservedObject var playback: Playback
    /// e.g. "Part 2", when a combined meeting's part is loaded.
    var caption: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Button { playback.playing ? playback.pause() : playback.play(from: nil) } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.accentColor.gradient))
                    .foregroundStyle(.white)
                    .shadow(color: .accentColor.opacity(0.35), radius: 6, y: 2)
            }
            .buttonStyle(PressableStyle())
            if let caption {
                Text(caption).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
            }
            Text(clock(playback.time)).font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .frame(width: 46, alignment: .trailing)
            WaveformScrubber(playback: playback)
                .frame(height: 32)
            Text(clock(playback.duration)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            SpeedMenu(playback: playback)
        }
        .padding(.leading, 9)
        .padding(.trailing, 14)
        .frame(height: 58)
        .frame(maxWidth: 720)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 18, y: 6)
        .padding(.horizontal, 28)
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
    }
}

@MainActor
func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
