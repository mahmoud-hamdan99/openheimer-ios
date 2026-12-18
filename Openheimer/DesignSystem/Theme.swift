import SwiftUI
import UIKit

/// Openheimer design tokens. Brand: obsidian #141414, atomic orange #FF974D, ivory #FFF0DE.
/// Every colour adapts to light/dark mode; text colours meet WCAG AA against their backgrounds.
enum Palette {
    static let obsidian = Color(hex: 0x141414)
    static let atomic = Color(hex: 0xFF974D)
    static let ivory = Color(hex: 0xFFF0DE)

    /// App background.
    static let background = Color.dynamic(light: 0xFBF6EE, dark: 0x0E0E0E)
    /// Secondary background gradient stop.
    static let backgroundGlow = Color.dynamic(light: 0xFFF0DE, dark: 0x1B1611)
    /// Elevated surfaces (cards, sheets).
    static let surface = Color.dynamic(light: 0xFFFFFF, dark: 0x1A1A1A)
    static let surfaceRaised = Color.dynamic(light: 0xF4ECE1, dark: 0x232323)
    static let hairline = Color.dynamic(light: 0x141414, dark: 0xFFF0DE, lightAlpha: 0.08, darkAlpha: 0.08)

    static let textPrimary = Color.dynamic(light: 0x141414, dark: 0xFFF0DE)
    static let textSecondary = Color.dynamic(light: 0x5C554D, dark: 0xB9AE9F)
    static let textTertiary = Color.dynamic(light: 0x8A8178, dark: 0x7D746A)

    /// Brand accent for fills and glows (orange on obsidian is 8.6:1).
    static let accent = Color.dynamic(light: 0xF2822F, dark: 0xFF974D)
    /// Accent used for *text* on light backgrounds, darkened for contrast (≥ 4.5:1 on ivory).
    static let accentText = Color.dynamic(light: 0xA84E12, dark: 0xFFB27A)
    static let accentSoft = Color.dynamic(light: 0xF2822F, dark: 0xFF974D, lightAlpha: 0.14, darkAlpha: 0.16)

    static let success = Color.dynamic(light: 0x1F8A4C, dark: 0x5BD48C)
    static let caution = Color.dynamic(light: 0x9A6A00, dark: 0xF5C542)
    static let danger = Color.dynamic(light: 0xC2362F, dark: 0xFF6B61)

    // Vehicle illustration
    static let carBody = Color.dynamic(light: 0xE9E1D6, dark: 0x262626)
    static let carBodyEdge = Color.dynamic(light: 0x141414, dark: 0xFFF0DE, lightAlpha: 0.22, darkAlpha: 0.18)
    static let carGlass = Color.dynamic(light: 0x2A2A2A, dark: 0x0B0B0B)
    static let carDoor = Color.dynamic(light: 0xDDD3C6, dark: 0x2E2E2E)
}

enum Metrics {
    static let radiusSmall: CGFloat = 12
    static let radius: CGFloat = 20
    static let radiusLarge: CGFloat = 28
    static let gutter: CGFloat = 20
    static let spacing: CGFloat = 12
}

enum Typeface {
    static func wordmark(_ size: CGFloat = 15) -> Font { .system(size: size, weight: .semibold, design: .default) }
    static let display = Font.system(size: 30, weight: .semibold, design: .default)
    static let title = Font.system(size: 22, weight: .semibold, design: .default)
    static let headline = Font.system(size: 17, weight: .semibold, design: .default)
    static let body = Font.system(size: 16, weight: .regular, design: .default)
    static let callout = Font.system(size: 14, weight: .medium, design: .default)
    static let caption = Font.system(size: 12, weight: .medium, design: .default)
    /// Small uppercase labels with wide tracking.
    static let eyebrow = Font.system(size: 11, weight: .semibold, design: .default)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let alpha = traits.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: alpha)
        })
    }
}

/// Haptic vocabulary.
@MainActor
enum Haptics {
    static func select() {
        guard Preferences.hapticsEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func tick() {
        guard Preferences.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5)
    }

    static func commit() {
        guard Preferences.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    static func outcome(_ tone: DoorOutcome.Tone) {
        guard Preferences.hapticsEnabled else { return }
        let generator = UINotificationFeedbackGenerator()
        switch tone {
        case .success: generator.notificationOccurred(.success)
        case .caution: generator.notificationOccurred(.warning)
        case .failure: generator.notificationOccurred(.error)
        }
    }
}

extension DoorOutcome.Tone {
    var color: Color {
        switch self {
        case .success: return Palette.success
        case .caution: return Palette.caution
        case .failure: return Palette.danger
        }
    }

    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .caution: return "exclamationmark.circle.fill"
        case .failure: return "xmark.circle.fill"
        }
    }
}
