// The floating pill at the bottom of the screen: a live level meter while listening,
// pulsing dots while transcribing, and a short message when something needs saying.

import AppKit
import SwiftUI

@MainActor
final class PillModel: ObservableObject {
    enum Phase: Equatable {
        case hidden
        case listening(handsFree: Bool)
        case transcribing
        case tidying
        case message(String)
    }

    static let barCount = 18

    @Published var phase = Phase.hidden
    /// The last `barCount` loudness readings, oldest first, each 0 (silence) to 1 (loud).
    @Published var levels = [CGFloat](repeating: 0, count: barCount)
}

/// Owns the pill's window. It floats above everything, on every Space, and never takes focus or clicks.
@MainActor
final class Pill {
    private let model = PillModel()
    private let panel: NSPanel
    private var pendingHide: DispatchWorkItem?
    /// When false (the “Show the listening pill” setting is off), nothing is shown.
    var enabled = true

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 56),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false // the capsule draws its own
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: PillView(model: model))
    }

    func listening(handsFree: Bool) { show(.listening(handsFree: handsFree)) }
    func transcribing() { show(.transcribing) }
    func tidying() { show(.tidying) }

    /// Shows `text` (e.g. "Didn't catch that") for a moment, then hides.
    func say(_ text: String) {
        show(.message(text))
        let hide = DispatchWorkItem { [weak self] in self?.hide() }
        pendingHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: hide)
    }

    func hide() {
        pendingHide?.cancel()
        model.phase = .hidden
        panel.orderOut(nil)
    }

    /// Adds one loudness reading (0–1) to the meter; the oldest scrolls off the left.
    func level(_ value: CGFloat) {
        model.levels.removeFirst()
        model.levels.append(value)
    }

    private func show(_ phase: PillModel.Phase) {
        pendingHide?.cancel()
        guard enabled else { return }
        if model.phase == .hidden {
            model.levels = [CGFloat](repeating: 0, count: PillModel.barCount)
            placeOnScreenWithMouse()
        }
        model.phase = phase
        panel.orderFrontRegardless()
    }

    /// Bottom centre of whichever screen the mouse is on, just above the Dock.
    private func placeOnScreenWithMouse() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let area = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 20))
    }
}

// MARK: - Views

struct PillView: View {
    @ObservedObject var model: PillModel

    var body: some View {
        ZStack {
            if model.phase != .hidden {
                content
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Capsule().fill(Color.black.opacity(0.85)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(duration: 0.25), value: model.phase)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .listening(let handsFree):
            HStack(spacing: 10) {
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Meter(levels: model.levels)
                if handsFree {
                    Text("tap ⌥ to finish")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .fixedSize()
                }
            }
        case .transcribing:
            ThinkingDots().frame(width: 60)
        case .tidying:
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.78, green: 0.62, blue: 1))
                ThinkingDots()
            }
        case .message(let text):
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).fixedSize()
        case .hidden:
            EmptyView()
        }
    }
}

/// White bars whose heights follow the recent loudness readings.
private struct Meter: View {
    let levels: [CGFloat]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule().fill(Color.white).frame(width: 3, height: 3 + levels[i] * 17)
            }
        }
        .frame(height: 20)
        .animation(.linear(duration: 0.05), value: levels)
    }
}

/// Three dots pulsing in turn.
private struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Color.white).frame(width: 6, height: 6)
                        .opacity(0.3 + 0.7 * max(0, sin(t * 6 - Double(i) * 0.9)))
                }
            }
        }
    }
}
