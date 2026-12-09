// Murmur's window: a sidebar of pages (Meetings, History, then General, Speech, Tidy-up), like System Settings.

import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case meetings, history, general, speech, tidy

    static let yours: [Pane] = [.meetings, .history]
    static let settings: [Pane] = [.general, .speech, .tidy]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .meetings: "Meetings"
        case .general: "General"
        case .speech: "Speech"
        case .tidy: "Tidy-up"
        case .history: "History"
        }
    }

    var symbol: String {
        switch self {
        case .meetings: "person.2.wave.2.fill"
        case .general: "gearshape.fill"
        case .speech: "waveform"
        case .tidy: "sparkles"
        case .history: "clock.fill"
        }
    }

    var tint: Color {
        switch self {
        case .meetings: .red
        case .general: .gray
        case .speech: .blue
        case .tidy: .purple
        case .history: .orange
        }
    }
}

@MainActor
final class Navigator: ObservableObject {
    @Published var pane: Pane? = .meetings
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
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Murmur"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden // each page has its own big title
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 820, height: 560)
            w.contentView = NSHostingView(rootView: MurmurView(navigator: navigator))
            w.setFrameAutosaveName("MurmurWindow2") // a new name, so it opens at the new, larger size once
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
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $navigator.pane) {
                Section {
                    SidebarBrand()
                }
                Section {
                    ForEach(Pane.yours) { row($0) }
                }
                Section("Settings") {
                    ForEach(Pane.settings) { row($0) }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
            .safeAreaInset(edge: .bottom) {
                if let live = recorder.live {
                    SidebarRecording(live: live) { navigator.pane = .meetings }
                        .padding(10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.4), value: recorder.live?.id)
        } detail: {
            Group {
                switch navigator.pane ?? .general {
                case .meetings: MeetingsPane(store: .shared, recorder: .shared)
                case .general: GeneralPane(settings: .shared)
                case .speech: SpeechPane(settings: .shared, library: .shared)
                case .tidy: TidyPane(settings: .shared)
                case .history: HistoryPane(history: .shared, settings: .shared)
                }
            }
            .navigationTitle((navigator.pane ?? .general).title)
        }
    }

    private func row(_ pane: Pane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            IconBadge(symbol: pane.symbol, tint: pane.tint)
        }
        .tag(pane)
        .padding(.vertical, 2)
    }
}

// MARK: - Shared pieces

/// A white symbol on a rounded, gradient-filled square, like System Settings' sidebar icons.
struct IconBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}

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

/// A small coloured tag, e.g. Tag("Recommended", tint: .blue).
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

/// Murmur's name at the top of the sidebar.
struct SidebarBrand: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
            Text("Murmur").font(.system(size: 15, weight: .bold, design: .rounded))
        }
        .padding(.vertical, 4)
        .selectionDisabled()
    }
}

/// While a meeting records: a small card at the foot of the sidebar with the time. Click to go to it.
struct SidebarRecording: View {
    @ObservedObject var live: LiveMeeting
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                RecordingDot(size: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recording").font(.system(size: 12, weight: .semibold))
                    Text(live.title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(clock(context.date.timeIntervalSince(live.started)))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.red)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(PressableStyle())
    }
}
