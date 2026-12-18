import SwiftUI

/// Obsidian/ivory backdrop with a faint atomic glow behind the car.
struct AppBackground: View {
    var body: some View {
        ZStack {
            Palette.background
            RadialGradient(colors: [Palette.backgroundGlow, Palette.background.opacity(0)],
                           center: .init(x: 0.5, y: 0.42), startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

struct CardModifier: ViewModifier {
    var padding: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
                    .fill(Palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
    }
}

extension View {
    func card(padding: CGFloat = 18) -> some View { modifier(CardModifier(padding: padding)) }

    func eyebrowStyle() -> some View {
        font(Typeface.eyebrow).tracking(1.6).textCase(.uppercase).foregroundStyle(Palette.textTertiary)
    }
}

/// Small rounded status indicator, optionally breathing while an operation is in progress.
struct StatusPill: View {
    let text: String
    let systemImage: String
    let tint: Color
    var pulsing = false

    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
                .opacity(pulsing && breathe ? 0.35 : 1)
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(Typeface.caption)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Capsule().fill(Palette.surface.opacity(0.85)))
        .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
        .onAppear { updatePulse() }
        .onChange(of: pulsing) { _, _ in updatePulse() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private func updatePulse() {
        guard pulsing, !reduceMotion else { breathe = false; return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true }
    }
}

/// Primary capsule button.
struct PrimaryButtonStyle: ButtonStyle {
    var prominent = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typeface.headline)
            .foregroundStyle(prominent ? Palette.obsidian : Palette.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(
                Capsule().fill(prominent ? Palette.accent : Palette.surfaceRaised)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Press-and-hold confirmation. Deliberately requires a sustained press so a stray tap — in a
/// pocket, while scrolling — can never unlatch a door.
struct HoldToConfirmButton: View {
    let title: String
    let holdingTitle: String
    var duration: Double = 0.75
    var enabled = true
    let action: () -> Void

    @State private var progress: CGFloat = 0
    @State private var holding = false
    @State private var completion: Task<Void, Never>? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Palette.surfaceRaised)
            GeometryReader { geo in
                Capsule()
                    .fill(LinearGradient(colors: [Palette.accent.opacity(0.85), Palette.accent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(54, geo.size.width * progress))
                    .opacity(progress > 0 ? 1 : 0)
            }
            HStack(spacing: 10) {
                Image(systemName: holding ? "door.left.hand.open" : "hand.tap.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(holding ? holdingTitle : title)
                    .font(Typeface.headline)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(progress > 0.45 ? Palette.obsidian : Palette.textPrimary)
            .frame(maxWidth: .infinity)
        }
        .frame(height: 62)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Palette.accent.opacity(enabled ? 0.55 : 0.15), lineWidth: 1))
        .scaleEffect(holding ? 0.98 : 1)
        .opacity(enabled ? 1 : 0.45)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: holding)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in begin() }
                .onEnded { _ in cancel() }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint("Activates immediately with VoiceOver.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if enabled { action() } }
    }

    private func begin() {
        guard enabled, !holding else { return }
        holding = true
        Haptics.tick()
        withAnimation(.linear(duration: duration)) { progress = 1 }
        completion = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, holding else { return }
            Haptics.commit()
            holding = false
            action()
            withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.35)) { progress = 0 }
        }
    }

    private func cancel() {
        completion?.cancel()
        completion = nil
        guard holding else { return }
        holding = false
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { progress = 0 }
    }
}

/// The Openheimer mark (open door + atomic orbits), drawn natively so it can animate.
struct OrbitalMark: View {
    var size: CGFloat = 28
    var spinning = false

    @State private var angle: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Ellipse()
                    .stroke(Palette.atomic, lineWidth: max(1, size * 0.028))
                    .frame(width: size * 0.72, height: size * 0.27)
                    .rotationEffect(.degrees(Double(i) * 60 + angle))
            }
            DoorGlyph()
                .frame(width: size * 0.2, height: size * 0.36)
        }
        .frame(width: size, height: size)
        .onAppear { updateSpin() }
        .onChange(of: spinning) { _, _ in updateSpin() }
        .accessibilityHidden(true)
    }

    private func updateSpin() {
        guard spinning, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.6)) { angle = 0 }
            return
        }
        withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) { angle = 360 }
    }
}

/// Door from the logo: ivory frame with the orange leaf swung open.
struct DoorGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Rectangle()
                    .stroke(Palette.ivory, lineWidth: max(1, w * 0.08))
                // Proportions from Openheimer-Logo.svg: frame 24×42, leaf hinged on the left edge.
                Path { p in
                    p.move(to: .zero)
                    p.addLine(to: CGPoint(x: w * 0.667, y: -h * 0.167))
                    p.addLine(to: CGPoint(x: w * 0.667, y: h * 1.167))
                    p.addLine(to: CGPoint(x: 0, y: h))
                    p.closeSubpath()
                }
                .fill(Palette.atomic)
                Circle()
                    .fill(Palette.obsidian)
                    .frame(width: w * 0.17, height: w * 0.17)
                    .position(x: w * 0.46, y: h * 0.52)
            }
        }
    }
}
