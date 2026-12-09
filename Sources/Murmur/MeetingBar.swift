// The meeting bar: a small dark-glass capsule floating at the top of the screen while a meeting records,
// over Teams or whatever you're in, with the time, a live waveform and Stop. When the summary is ready it
// says so for a few seconds; click it to open the meeting.

import AppKit
import SwiftUI

@MainActor
final class MeetingBarModel: ObservableObject {
    enum Phase: Equatable {
        case hidden, recording(LiveMeeting), working(String), ready(Meeting)

        static func == (a: Phase, b: Phase) -> Bool {
            switch (a, b) {
            case (.hidden, .hidden): true
            case (.recording(let x), .recording(let y)): x === y
            case (.working(let x), .working(let y)): x == y
            case (.ready(let x), .ready(let y)): x.id == y.id
            default: false
            }
        }
    }

    @Published var phase = Phase.hidden
}

@MainActor
final class MeetingBar {
    private static let size = NSSize(width: 380, height: 86) // room around the capsule for its shadow
    private let model = MeetingBarModel()
    private let panel: NSPanel
    private var pendingHide: DispatchWorkItem?

    init(stop: @escaping () -> Void, open: @escaping (UUID?) -> Void) {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false // the capsule draws its own
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: MeetingBarView(model: model, stop: stop, open: open))
    }

    func recording(_ live: LiveMeeting) { show(.recording(live)) }
    func working(_ text: String) { show(.working(text)) }

    /// "Summary ready" for 8 seconds.
    func ready(_ meeting: Meeting) {
        show(.ready(meeting))
        let hide = DispatchWorkItem { [weak self] in self?.hide() }
        pendingHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: hide)
    }

    func hide() {
        pendingHide?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.phase = .hidden }
        let panel = self.panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if self?.model.phase == .hidden { panel.orderOut(nil) }
        }
    }

    private func show(_ phase: MeetingBarModel.Phase) {
        pendingHide?.cancel()
        if !panel.isVisible, let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - Self.size.width / 2, y: frame.maxY - Self.size.height + 8))
        }
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) { model.phase = phase }
    }
}

struct MeetingBarView: View {
    @ObservedObject var model: MeetingBarModel
    let stop: () -> Void
    let open: (UUID?) -> Void

    var body: some View {
        ZStack {
            switch model.phase {
            case .hidden:
                Color.clear
            case .recording(let live):
                RecordingBar(live: live, stop: stop, open: { open(nil) })
                    .transition(.scale(scale: 0.6, anchor: .top).combined(with: .opacity))
            case .working(let text):
                glass {
                    Spinner(tint: .pink).scaleEffect(0.6).frame(width: 20, height: 20)
                    Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            case .ready(let meeting):
                glass {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [.purple, .pink], startPoint: .top, endPoint: .bottom))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(meeting.notes == nil ? "Transcript ready" : "Summary ready")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        Text(meeting.title).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text("Open")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(Capsule().fill(.white.opacity(0.18)))
                        .foregroundStyle(.white)
                }
                .frame(width: 320)
                .onTapGesture { open(meeting.id) }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(width: 380, height: 86, alignment: .top)
        .padding(.top, 6)
    }

    private func glass<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10, content: content)
            .padding(.horizontal, 16)
            .frame(height: 46)
            .background(BarGlass())
    }
}

/// Dark frosted glass with a hairline edge and a soft shadow, like the Dynamic Island.
struct BarGlass: View {
    var body: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0.05)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            .environment(\.colorScheme, .dark)
    }
}

struct RecordingBar: View {
    @ObservedObject var live: LiveMeeting
    let stop: () -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 11) {
            RecordingDot(size: 8)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(clock(context.date.timeIntervalSince(live.started)))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.white)
            }
            MiniWave(history: Array(live.micHistory.suffix(live.kind == .call ? 10 : 16)), tint: .blue)
            if live.kind == .call { MiniWave(history: Array(live.callHistory.suffix(10)), tint: .purple) }
            Spacer(minLength: 0)
            Button(action: stop) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 8, height: 8)
                    Text(live.stopping ? "Saving" : "Stop").font(.system(size: 12, weight: .semibold))
                }
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(LinearGradient(colors: [.red.mix(with: .white, by: 0.1), .red], startPoint: .top, endPoint: .bottom)))
                .foregroundStyle(.white)
                .shadow(color: .red.opacity(0.4), radius: 6, y: 2)
            }
            .buttonStyle(PressableStyle())
            .disabled(live.stopping)
            .help("Stop recording and summarise")
        }
        .padding(.leading, 16)
        .padding(.trailing, 9)
        .frame(width: live.kind == .call ? 310 : 280, height: 46)
        .background(BarGlass())
        .scaleEffect(hovering ? 1.03 : 1)
        .contentShape(Capsule())
        .onTapGesture(perform: open)
        .onHover { over in withAnimation(.spring(response: 0.3)) { hovering = over } }
        .help("Click to see the live transcript")
    }
}

/// A tiny live waveform for the meeting bar.
struct MiniWave: View {
    let history: [Float]
    let tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(history.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(tint.mix(with: .white, by: 0.25))
                    .frame(width: 2.5, height: max(3, CGFloat(level) * 20))
            }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.08), value: history)
    }
}
