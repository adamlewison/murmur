// The player's picture of a recording: how loud it is from start to finish, so you can see where the
// talking, the laughter and the arguments are and jump straight there. Plus the speed it plays at.

import Accelerate
import AVFoundation
import SwiftUI

/// How loud a recording is over time, read once from its files.
enum Loudness {
    /// Loudness readings per second of recording.
    static let perSecond = 20.0

    /// The loudness (RMS) of every 1/20 s of a meeting, its tracks (your microphone, the call) mixed.
    /// e.g. a 3-second recording → 60 values, about 0.0005 in silence and 0.05–0.3 while someone talks.
    static func envelope(of files: [URL]) -> [Float] {
        var power: [Float] = []
        for url in files {
            guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else { continue }
            let window = AVAudioFrameCount(max(1, file.processingFormat.sampleRate / perSecond))
            let chunk = window * 400
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { continue }
            var index = 0
            while file.framePosition < file.length, (try? file.read(into: buffer, frameCount: chunk)) != nil {
                let read = Int(buffer.frameLength)
                guard read > 0, let samples = buffer.floatChannelData?[0] else { break }
                for start in stride(from: 0, to: read, by: Int(window)) {
                    let count = min(Int(window), read - start)
                    var squares: Float = 0
                    vDSP_svesq(samples + start, 1, &squares, vDSP_Length(count))
                    let mean = squares / Float(count)
                    if index < power.count { power[index] += mean } else { power.append(mean) }
                    index += 1
                }
            }
        }
        return power.map { $0.squareRoot() }
    }

    /// The envelope squeezed into `count` bar heights from 0 to 1, on a loudness (decibel) scale set by
    /// the recording itself: its loudest moments reach the top, and silence lies flat.
    /// e.g. bars(of: envelope, count: 200) → [0.02, 0.61, 0.74, …] (200 values).
    static func bars(of envelope: [Float], count: Int) -> [CGFloat] {
        guard count > 0, !envelope.isEmpty else { return [] }
        let decibels: [Float] = (0 ..< count).map { i in
            let lo = i * envelope.count / count
            let hi = min(envelope.count, max(lo + 1, (i + 1) * envelope.count / count))
            let slice = envelope[lo ..< hi]
            // Half the loudest instant, half the average: a shout stands out, and so does a busy stretch.
            let level = 0.5 * slice.max()! + 0.5 * slice.reduce(0, +) / Float(slice.count)
            return 20 * log10(max(level, 0.00001))
        }
        let ceiling = decibels.sorted()[Int(Double(count - 1) * 0.98)] // a click or a cough isn't the top
        let range: Float = 42
        return decibels.map { CGFloat(pow(min(1, max(0, ($0 - ceiling + range) / range)), 2.2)) }
    }
}

/// The recording drawn as bars of loudness, across the whole meeting. What has been played is in colour;
/// hover to see a time, click or drag to go there.
struct WaveformScrubber: View {
    @ObservedObject var playback: Playback
    /// Where the pointer is, in seconds, while it's over the waveform.
    @State private var hovering: Double?
    /// Where the playhead is being dragged to, in seconds.
    @State private var dragging: Double?

    private let pitch: CGFloat = 3 // a bar and its gap

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let bars = playback.envelope.map { Loudness.bars(of: $0, count: max(1, Int(width / pitch))) }
            ZStack {
                if let bars {
                    TimelineView(.animation(paused: !playback.playing || dragging != nil)) { _ in
                        waveform(bars, playhead: dragging ?? playback.now)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .center)))
                } else {
                    Capsule().fill(Color.primary.opacity(0.12)).frame(height: 3).shimmer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase { hovering = seconds(at: point.x, width: width) } else { hovering = nil }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { dragging = seconds(at: $0.location.x, width: width) }
                    .onEnded {
                        playback.seek(to: seconds(at: $0.location.x, width: width))
                        dragging = nil
                    }
            )
            .overlay(alignment: .topLeading) {
                if let shown = dragging ?? hovering {
                    TimeBubble(seconds: shown)
                        .position(x: min(max(x(of: shown, width: width), 24), width - 24), y: -16)
                        .allowsHitTesting(false)
                }
            }
            .animation(.smooth(duration: 0.5), value: bars == nil)
        }
        .accessibilityElement()
        .accessibilityLabel("Recording")
        .accessibilityValue(clock(playback.time))
        .accessibilityAdjustableAction { direction in
            playback.seek(to: min(playback.duration, max(0, playback.time + (direction == .increment ? 15 : -15))))
        }
    }

    private func waveform(_ bars: [CGFloat], playhead: Double) -> some View {
        Canvas { context, size in
            let shape = Path { path in
                let barWidth = pitch - 1.2
                for (i, height) in bars.enumerated() {
                    let h = max(2, height * size.height)
                    path.addRoundedRect(in: CGRect(x: CGFloat(i) * pitch, y: (size.height - h) / 2, width: barWidth, height: h),
                                        cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
                }
            }
            let played = x(of: playhead, width: size.width)
            let accent = Color.accentColor

            context.fill(shape, with: .color(.primary.opacity(0.2)))
            // Where a click would take you, lit faintly from the playhead.
            if let hovering, dragging == nil {
                let to = x(of: hovering, width: size.width)
                var ahead = context
                ahead.clip(to: Path(CGRect(x: min(played, to), y: 0, width: abs(to - played), height: size.height)))
                ahead.fill(shape, with: .color(accent.opacity(0.32)))
            }
            var heard = context
            heard.clip(to: Path(CGRect(x: 0, y: 0, width: played, height: size.height)))
            heard.fill(shape, with: .linearGradient(Gradient(colors: [accent.mix(with: .white, by: 0.25), accent, accent.mix(with: .black, by: 0.1)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            // The playhead.
            context.fill(Path(roundedRect: CGRect(x: played - 1, y: 0, width: 2, height: size.height), cornerRadius: 1), with: .color(accent))
        }
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(x / width, 0), 1)) * playback.duration
    }

    private func x(of seconds: Double, width: CGFloat) -> CGFloat {
        playback.duration > 0 ? CGFloat(seconds / playback.duration) * width : 0
    }
}

/// The small "12:34" label that follows the pointer over the waveform.
private struct TimeBubble: View {
    let seconds: Double

    var body: some View {
        Text(clock(seconds))
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
            .fixedSize()
    }
}

/// "1.5×": the speed the recording plays at. Click for 1×, 1.25×, 1.5×, 1.75× or 2×.
struct SpeedMenu: View {
    @ObservedObject var playback: Playback

    var body: some View {
        Menu {
            Picker("Speed", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                ForEach(Playback.rates, id: \.self) { Text(Self.label($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(Self.label(playback.rate))
        }
        .menuStyle(.button)
        .buttonStyle(SpeedChipStyle(fast: playback.rate != 1))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback speed")
    }

    /// e.g. 1 → "1×", 1.25 → "1.25×".
    static func label(_ rate: Float) -> String {
        (rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate)) + "×"
    }
}

/// The speed's little chip: quiet at 1×, tinted when it's faster.
private struct SpeedChipStyle: ButtonStyle {
    let fast: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(fast ? Color.accentColor : .secondary)
            .frame(minWidth: 44, minHeight: 24)
            .background(Capsule().fill(fast ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.2), value: fast)
    }
}
