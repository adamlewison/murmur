// Murmur's window: the sidebar (Sidebar.swift) beside one page: a meeting, your dictations, or settings.

import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case meetings, history, general, speech, tidy

    static let settings: [Pane] = [.general, .speech, .tidy]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .meetings: "Meetings"
        case .general: "General"
        case .speech: "Speech"
        case .tidy: "Tidy-up"
        case .history: "Dictations"
        }
    }
}

/// Which page the window is on. Which meeting is open lives in `MeetingStore.open`, so links and the menu
/// bar can set it too.
@MainActor
final class Navigator: ObservableObject {
    @Published var pane = Pane.meetings
    /// What's typed in the sidebar's search.
    @Published var search = ""
    /// Why the last recording couldn't start, or be added; shown as an alert.
    @Published var problem: String?
    private let store = MeetingStore.shared
    private let recorder = MeetingRecorder.shared

    /// The meeting to read, if one's open. The one being recorded has its own view, not this one.
    var openMeeting: Meeting? {
        store.open == recorder.live?.id ? nil : store.meeting(store.open)
    }

    var place: Place {
        switch pane {
        case .history: .dictations
        case .general, .speech, .tidy: .settings
        case .meetings:
            if let meeting = openMeeting { .meeting(meeting.partOf ?? meeting.id) }
            else if recorder.live != nil { .live }
            else { .start }
        }
    }

    func go(to place: Place) {
        switch place {
        case .start, .live: store.open = nil; pane = .meetings
        case .meeting(let id): store.open = id; pane = .meetings
        case .dictations: pane = .history
        case .settings: if !Pane.settings.contains(pane) { pane = .general }
        }
    }

    func start(_ kind: MeetingKind) {
        do {
            try recorder.start(kind)
            go(to: .live)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Opens (or brings forward) the one Murmur window, optionally on a given page.
@MainActor
final class MurmurWindow {
    static let shared = MurmurWindow()
    private let navigator = Navigator()
    private var window: NSWindow?

    func show(_ pane: Pane? = nil) {
        if let pane { navigator.pane = pane }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Murmur"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden // each page says what it is
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 820, height: 560)
            w.contentView = NSHostingView(rootView: MurmurView(navigator: navigator, store: .shared, recorder: .shared))
            w.setFrameAutosaveName("MurmurWindow2")
            if !w.setFrameUsingName("MurmurWindow2") { w.center() }
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless() // even when macOS won't let Murmur take focus (opened from a link)
    }
}

struct MurmurView: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var store: MeetingStore
    @ObservedObject var recorder: MeetingRecorder

    var body: some View {
        NavigationSplitView {
            Sidebar(navigator: navigator, store: store, recorder: recorder)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            Group {
                switch navigator.pane {
                case .meetings: MeetingsPane(navigator: navigator, store: store, recorder: recorder)
                case .history: HistoryPane(history: .shared, settings: .shared)
                case .general, .speech, .tidy: SettingsPane(navigator: navigator)
                }
            }
            .pageBackground()
            .modifier(AddRecording(navigator: navigator, store: store, recorder: recorder))
        }
        .tint(.brand)
        .alert("That didn’t work", isPresented: Binding(
            get: { navigator.problem != nil }, set: { if !$0 { navigator.problem = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(navigator.problem ?? "")
        }
    }
}

/// Murmur's settings, one tab per subject.
struct SettingsPane: View {
    @ObservedObject var navigator: Navigator
    @State private var margin: CGFloat = 0

    var body: some View {
        Group {
            switch navigator.pane {
            case .speech: SpeechPane(settings: .shared, library: .shared)
            case .tidy: TidyPane(settings: .shared)
            default: GeneralPane(settings: .shared)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // Margins inside the scroll view, not a narrower one, so its scroller stays at the window's edge.
        .contentMargins(.horizontal, margin, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { margin = max(16, ($0 - pageWidth) / 2) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Settings", selection: $navigator.pane) {
                    ForEach(Pane.settings) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }
}

// MARK: - Shared pieces

/// A keyboard key, e.g. Keycap("⌥").
struct Keycap: View {
    let label: String

    init(_ label: String) { self.label = label }

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.18), radius: 0, y: 1)
            )
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.secondary.opacity(0.3)))
    }
}

/// A small coloured tag, e.g. Tag("Recommended", tint: .brand).
struct Tag: View {
    let text: String
    let tint: Color

    init(_ text: String, tint: Color) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}

/// A row with a title and a quieter line of explanation under it.
struct TitledLabel: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Lays children out left to right, wrapping onto new lines, like words in a paragraph.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (index, point) in rows.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, widest, y + rowHeight)
    }
}
