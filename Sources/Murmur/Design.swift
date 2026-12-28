// Murmur's look: the pieces every page shares. A plain page like a document, one violet (the icon's) for
// anything you can press, red only for recording, and a colour per voice. Nothing glows.

import AppKit
import SwiftUI

// MARK: - Colour

extension Color {
    /// A colour with a light-mode and a dark-mode value, e.g. Color(light: 0x5E3BC7, dark: 0xA993FF).
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    /// The icon's violet: links, selection, and you in a transcript.
    static let brand = Color(light: 0x5E3BC7, dark: 0xA993FF)
    /// The same violet behind white text, dark enough to read in either mode.
    static let brandFill = Color(light: 0x5E3BC7, dark: 0x7656E0)
    /// Recording, and nothing else.
    static let recording = Color(light: 0xD42C2C, dark: 0xE5484D)
    /// The other side of a call, before its voices are told apart.
    static let theCall = voices[0]

    /// One per voice in a meeting, after yours (`brand`); readable as text in either mode.
    static let voices: [Color] = [
        Color(light: 0x0B757C, dark: 0x4FC1C7), // teal
        Color(light: 0x9A570A, dark: 0xE8A650), // ochre
        Color(light: 0xB02E64, dark: 0xF07FA6), // rose
        Color(light: 0x36752B, dark: 0x84C873), // green
        Color(light: 0x2566B8, dark: 0x78B0F5), // blue
        Color(light: 0xA33F2B, dark: 0xEE8E78), // brick
        Color(light: 0x566577, dark: 0xA3B3C4), // slate
    ]
}

// MARK: - Page

/// The width text is comfortable to read at; pages keep to it however wide the window is.
let pageWidth: CGFloat = 760

extension View {
    /// Lays a page out as a centred column with the same margins everywhere.
    func pageColumn() -> some View {
        self.padding(.horizontal, 36)
            .padding(.top, 20)
            .padding(.bottom, 40)
            .frame(maxWidth: pageWidth + 72, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    /// The plain page colour behind a whole page, and behind the toolbar so text doesn't scroll under its buttons.
    func pageBackground() -> some View {
        let page = Color(nsColor: .textBackgroundColor)
        return safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 0).background(page, ignoresSafeAreaEdges: .top)
        }
        .background(page.ignoresSafeArea())
    }
}

/// A heading within a page, e.g. "Summary".
struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Surfaces

extension View {
    /// A quiet filled panel: for things you type in or press. `active` outlines it, e.g. while it has focus.
    func panel(radius: CGFloat = 12, active: Bool = false) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(active ? Color.brand.opacity(0.7) : Color.primary.opacity(0.07), lineWidth: 1))
    }
}

/// A meeting's kind (or a stack, when it's combined) as a plain symbol on a small tile.
struct KindIcon: View {
    let symbol: String
    var size: CGFloat = 32

    init(_ meeting: Meeting, size: CGFloat = 32) {
        symbol = meeting.symbol
        self.size = size
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(Color.primary.opacity(0.06)))
            .accessibilityHidden(true)
    }
}

// MARK: - Buttons

/// Buttons with no look of their own that dim while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A capsule button: filled when it's the main thing to do, quiet otherwise.
struct CapsuleButtonStyle: ButtonStyle {
    var tint: Color = .brandFill
    var prominent = true
    var height: CGFloat = 30
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height > 34 ? 14 : 13, weight: .medium))
            .padding(.horizontal, height > 34 ? 20 : 14)
            .frame(height: height)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(Capsule().fill(prominent ? tint : Color.primary.opacity(0.07)))
            .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.12 : 0)))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
    }
}
