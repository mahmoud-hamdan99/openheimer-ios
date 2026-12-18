import SwiftUI

/// Visual state of one door in the illustration.
enum DoorVisual: Equatable {
    case unknown, closed, open, busy
}

/// Top-down Model Y drawn in a 200 × 440 design grid (front at the top), scaled to fit.
/// Each door is an independent view so it can be highlighted, pulsed and swung open.
struct VehicleIllustration: View {
    nonisolated static let designSize = CGSize(width: 200, height: 440)

    let doors: [Door: DoorVisual]
    let selected: Door?
    let onSelect: (Door) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / Self.designSize.width, geo.size.height / Self.designSize.height)
            let origin = CGPoint(x: (geo.size.width - Self.designSize.width * s) / 2,
                                 y: (geo.size.height - Self.designSize.height * s) / 2)
            ZStack(alignment: .topLeading) {
                // Soft shadow under the car
                Ellipse()
                    .fill(Palette.obsidian.opacity(0.22))
                    .frame(width: 210 * s, height: 420 * s)
                    .blur(radius: 26 * s)
                    .position(x: origin.x + 100 * s, y: origin.y + 226 * s)

                carLayer(s)
                    .frame(width: Self.designSize.width * s, height: Self.designSize.height * s)
                    .offset(x: origin.x, y: origin.y)

                ForEach(Door.allCases) { door in
                    doorPanel(door, s: s, origin: origin)
                }
            }
        }
        .aspectRatio(Self.designSize, contentMode: .fit)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Model Y, top view")
    }

    // MARK: Body

    @ViewBuilder
    private func carLayer(_ s: CGFloat) -> some View {
        ZStack {
            // Mirrors
            DesignShape { p in
                p.addEllipse(in: CGRect(x: 3, y: 142, width: 16, height: 9))
                p.addEllipse(in: CGRect(x: 181, y: 142, width: 16, height: 9))
            }
            .fill(Palette.carBody)
            DesignShape(build: Self.bodyPath)
                .fill(LinearGradient(colors: [Palette.carBody, Palette.carBody.opacity(0.92)],
                                     startPoint: .top, endPoint: .bottom))
            DesignShape(build: Self.bodyPath)
                .stroke(Palette.carBodyEdge, lineWidth: 1.2)
            // Panoramic glass
            DesignShape(build: Self.glassPath)
                .fill(LinearGradient(colors: [Palette.carGlass.opacity(0.96), Palette.carGlass.opacity(0.82),
                                              Palette.carGlass.opacity(0.96)],
                                     startPoint: .top, endPoint: .bottom))
            DesignShape { p in
                // Subtle reflection streak across the roof glass
                p.move(to: CGPoint(x: 62, y: 190)); p.addLine(to: CGPoint(x: 80, y: 190))
                p.addLine(to: CGPoint(x: 66, y: 310)); p.addLine(to: CGPoint(x: 56, y: 310)); p.closeSubpath()
            }
            .fill(Color.white.opacity(0.06))
            // Roof cross-member between windshield and roof glass
            DesignShape { p in
                p.move(to: CGPoint(x: 46, y: 172)); p.addQuadCurve(to: CGPoint(x: 154, y: 172), control: CGPoint(x: 100, y: 166))
            }
            .stroke(Palette.carBody.opacity(0.9), lineWidth: 3)
            // Headlights
            DesignShape { p in
                p.move(to: CGPoint(x: 34, y: 34)); p.addQuadCurve(to: CGPoint(x: 66, y: 16), control: CGPoint(x: 44, y: 20))
                p.move(to: CGPoint(x: 166, y: 34)); p.addQuadCurve(to: CGPoint(x: 134, y: 16), control: CGPoint(x: 156, y: 20))
            }
            .stroke(Palette.ivory.opacity(0.9), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            // Rear light bar
            DesignShape { p in
                p.move(to: CGPoint(x: 40, y: 418)); p.addQuadCurve(to: CGPoint(x: 160, y: 418), control: CGPoint(x: 100, y: 430))
            }
            .stroke(Palette.atomic.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

    // MARK: Doors

    private func doorFrame(_ door: Door) -> CGRect {
        let x: CGFloat = door.isLeft ? 12 : 154
        return door.isFront ? CGRect(x: x, y: 150, width: 34, height: 97)
                            : CGRect(x: x, y: 250, width: 34, height: 90)
    }

    @ViewBuilder
    private func doorPanel(_ door: Door, s: CGFloat, origin: CGPoint) -> some View {
        let frame = doorFrame(door)
        let visual = doors[door] ?? .unknown
        let isSelected = selected == door
        let isOpen = visual == .open
        let isBusy = visual == .busy
        let highlight = isSelected || isOpen || isBusy
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: (door.isLeft ? 10 : 3) * s, bottomLeadingRadius: (door.isLeft ? 10 : 3) * s,
            bottomTrailingRadius: (door.isLeft ? 3 : 10) * s, topTrailingRadius: (door.isLeft ? 3 : 10) * s,
            style: .continuous)

        ZStack {
            shape.fill(highlight ? Palette.accent.opacity(isOpen ? 0.95 : (isBusy && pulse ? 0.45 : 0.75))
                                 : Palette.carDoor)
            shape.strokeBorder(highlight ? Palette.accent : Palette.carBodyEdge, lineWidth: highlight ? 1.6 : 1)
            // Door handle, flush with the outer edge near the rear of the panel
            Capsule()
                .fill(highlight ? Palette.obsidian.opacity(0.55) : Palette.carBodyEdge)
                .frame(width: 3 * s, height: 14 * s)
                .offset(x: (door.isLeft ? -11 : 11) * s, y: (door.isFront ? 28 : 22) * s)
        }
        .frame(width: frame.width * s, height: frame.height * s)
        .shadow(color: highlight ? Palette.accent.opacity(isSelected ? 0.55 : 0.35) : .clear, radius: 14 * s)
        // Hinged at the front edge: the rear of the door swings outward when unlatched.
        .rotationEffect(.degrees(isOpen ? (door.isLeft ? 16 : -16) : 0),
                        anchor: door.isLeft ? .topLeading : .topTrailing)
        .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.72), value: isOpen)
        .animation(.easeOut(duration: 0.2), value: isSelected)
        .position(x: origin.x + frame.midX * s, y: origin.y + frame.midY * s)
        .contentShape(Rectangle())
        .onTapGesture { onSelect(door) }
        .accessibilityElement()
        .accessibilityLabel("\(door.title) door")
        .accessibilityValue(isOpen ? "Open" : (visual == .closed ? "Closed" : "Status unknown"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Paths (design units)

    nonisolated static func bodyPath(_ p: inout Path) {
        p.move(to: CGPoint(x: 100, y: 6))
        p.addCurve(to: CGPoint(x: 176, y: 42), control1: CGPoint(x: 142, y: 6), control2: CGPoint(x: 170, y: 16))
        p.addCurve(to: CGPoint(x: 186, y: 130), control1: CGPoint(x: 183, y: 66), control2: CGPoint(x: 186, y: 96))
        p.addLine(to: CGPoint(x: 187, y: 336))
        p.addCurve(to: CGPoint(x: 164, y: 424), control1: CGPoint(x: 187, y: 384), control2: CGPoint(x: 182, y: 412))
        p.addCurve(to: CGPoint(x: 36, y: 424), control1: CGPoint(x: 140, y: 436), control2: CGPoint(x: 60, y: 436))
        p.addCurve(to: CGPoint(x: 13, y: 336), control1: CGPoint(x: 18, y: 412), control2: CGPoint(x: 13, y: 384))
        p.addLine(to: CGPoint(x: 14, y: 130))
        p.addCurve(to: CGPoint(x: 24, y: 42), control1: CGPoint(x: 14, y: 96), control2: CGPoint(x: 17, y: 66))
        p.addCurve(to: CGPoint(x: 100, y: 6), control1: CGPoint(x: 30, y: 16), control2: CGPoint(x: 58, y: 6))
        p.closeSubpath()
    }

    nonisolated static func glassPath(_ p: inout Path) {
        p.move(to: CGPoint(x: 58, y: 116))
        p.addQuadCurve(to: CGPoint(x: 142, y: 116), control: CGPoint(x: 100, y: 104))
        p.addQuadCurve(to: CGPoint(x: 155, y: 170), control: CGPoint(x: 152, y: 136))
        p.addLine(to: CGPoint(x: 156, y: 330))
        p.addQuadCurve(to: CGPoint(x: 144, y: 378), control: CGPoint(x: 156, y: 360))
        p.addQuadCurve(to: CGPoint(x: 56, y: 378), control: CGPoint(x: 100, y: 388))
        p.addQuadCurve(to: CGPoint(x: 44, y: 330), control: CGPoint(x: 44, y: 360))
        p.addLine(to: CGPoint(x: 45, y: 170))
        p.addQuadCurve(to: CGPoint(x: 58, y: 116), control: CGPoint(x: 48, y: 136))
        p.closeSubpath()
    }
}

/// A Shape authored in the 200 × 440 design grid and scaled uniformly into its frame.
struct DesignShape: Shape {
    let build: @Sendable (inout Path) -> Void

    func path(in rect: CGRect) -> Path {
        var p = Path()
        build(&p)
        let s = min(rect.width / VehicleIllustration.designSize.width,
                    rect.height / VehicleIllustration.designSize.height)
        return p.applying(CGAffineTransform(scaleX: s, y: s)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}
