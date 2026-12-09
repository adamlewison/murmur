// Murmur's look: the pieces every page shares, so the whole window feels like one considered thing.
// A soft coloured glow at the top of each page, a big page header, raised cards, buttons that press
// and spring back, and stacks of speaker avatars.

import SwiftUI

// MARK: - Page backdrop

/// A slow-moving wash of colour behind the top of a page, fading into the window.
struct AmbientGlow: View {
    let colors: [Color]
    var height: CGFloat = 340
    @State private var drift = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = colors + colors
        MeshGradient(
            width: 3, height: 2,
            points: [
                [0, 0], [drift ? 0.62 : 0.38, 0], [1, 0],
                [0, 1], [drift ? 0.3 : 0.7, 1], [1, 1],
            ],
            colors: [
                c[0], c[1], c[2],
                c[1].opacity(0.6), c[2].opacity(0.4), c[0].opacity(0.6),
            ]
        )
        .opacity(scheme == .dark ? 0.32 : 0.22)
        .blur(radius: 40)
        .frame(height: height)
        .mask(LinearGradient(colors: [.white, .white.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
        .frame(maxWidth: .infinity, alignment: .top)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { drift = true } }
    }
}

extension View {
    /// Puts an `AmbientGlow` behind the page.
    func ambientGlow(_ colors: [Color], height: CGFloat = 340) -> some View {
        background(alignment: .top) { AmbientGlow(colors: colors, height: height) }
    }
}

// MARK: - Page header

extension View {
    /// Undoes a Form section header's small grey caps, so a `PageHeader` there looks like a page title.
    func pageHeaderInForm() -> some View {
        self.foregroundStyle(.primary).textCase(nil).padding(.top, 8).padding(.bottom, 6)
    }
}

/// The large title at the top of a page: a glossy icon, the page name and a line about it.
struct PageHeader<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            GlossyIcon(symbol: symbol, tint: tint, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.bottom, 4)
    }
}

extension PageHeader where Accessory == EmptyView {
    init(symbol: String, tint: Color, title: String, subtitle: String) {
        self.init(symbol: symbol, tint: tint, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// An app-icon-like tile: a gradient square with a soft highlight, a coloured shadow and a white symbol.
struct GlossyIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 44

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.25), tint, tint.mix(with: .black, by: 0.18)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .center))
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(.white.opacity(0.25), lineWidth: 0.5)
            )
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            )
            .shadow(color: tint.opacity(0.35), radius: size * 0.18, y: size * 0.08)
    }
}

// MARK: - Cards

/// A raised surface: rounded, softly shadowed, with a hairline edge.
struct Surface: ViewModifier {
    var radius: CGFloat = 16
    var padding: CGFloat = 18
    var highlighted = false
    var tint: Color = .accentColor

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: highlighted ? tint.opacity(0.28) : .black.opacity(0.06), radius: highlighted ? 18 : 10, y: highlighted ? 8 : 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(highlighted ? tint.opacity(0.5) : Color.primary.opacity(0.07), lineWidth: highlighted ? 1 : 0.5)
            )
    }
}

extension View {
    func surface(radius: CGFloat = 16, padding: CGFloat = 18, highlighted: Bool = false, tint: Color = .accentColor) -> some View {
        modifier(Surface(radius: radius, padding: padding, highlighted: highlighted, tint: tint))
    }
}

/// Buttons that sink slightly when pressed and spring back.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// A big rounded call-to-action, e.g. "Copy for Claude" or "Stop".
struct CapsuleButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    var prominent = true
    var height: CGFloat = 34
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height > 40 ? 15 : 13, weight: .semibold))
            .padding(.horizontal, height > 40 ? 24 : 16)
            .frame(height: height)
            .foregroundStyle(prominent ? .white : tint)
            .background(
                Capsule().fill(prominent
                    ? AnyShapeStyle(LinearGradient(colors: [tint.mix(with: .white, by: 0.12), tint], startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(tint.opacity(0.12)))
            )
            .overlay(Capsule().strokeBorder(.white.opacity(prominent ? 0.2 : 0), lineWidth: 0.5))
            .shadow(color: prominent ? tint.opacity(configuration.isPressed ? 0.15 : 0.3) : .clear, radius: 8, y: 3)
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - People

struct Avatar: View {
    let name: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [color.mix(with: .white, by: 0.2), color], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(
                Text(initials)
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            )
    }

    private var initials: String {
        if name.hasPrefix("Speaker "), let n = name.split(separator: " ").last { return String(n) }
        return String(name.prefix(1)).uppercased()
    }
}

/// Overlapping avatars, e.g. for everyone in a meeting.
struct AvatarStack: View {
    let people: [(name: String, color: Color)]
    var size: CGFloat = 24

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(Array(people.prefix(4).enumerated()), id: \.offset) { _, person in
                Avatar(name: person.name, color: person.color, size: size)
                    .overlay(Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 2))
            }
            if people.count > 4 {
                Text("+\(people.count - 4)")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color.secondary.opacity(0.2)))
            }
        }
    }
}

// MARK: - Motion

/// A soft band of light sweeping across, for "working on it".
struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.5)
                        .offset(x: phase * geo.size.width * 1.5)
                }
                .mask(content)
                .allowsHitTesting(false)
            )
            .onAppear { withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 } }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }
}
