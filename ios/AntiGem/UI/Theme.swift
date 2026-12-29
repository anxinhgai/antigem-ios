// Swift 5 · iOS 15.0+ · Theme
// Android side: app/src/main/java/ai/antigem/theme (Compose Material3 colour
// schemes + dynamic colour). iOS has no Material3, so this is the equivalent
// surface: a handful of semantic colours that read the same in both schemes.

import SwiftUI
import UIKit

enum Theme {
    // Palette lifted from the AntiGem Compose dark scheme so screenshots match.
    static let accent = Color(red: 0.45, green: 0.72, blue: 1.00)
    static let accentSoft = Color(red: 0.28, green: 0.52, blue: 0.86)

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.07, green: 0.08, blue: 0.10)
            : Color(red: 0.97, green: 0.97, blue: 0.98)
    }

    static func elevated(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.12, green: 0.13, blue: 0.16)
            : .white
    }

    static func dimText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.5)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        // Menlo ships on every iOS; no bundled font, no download.
        .custom("Menlo", size: size).weight(weight)
    }

    /// Applied from AntiGemApp so the whole tree follows the user's pick in
    /// Settings — the iOS stand-in for Android's AppCompatDelegate mode switch.
    static func applyAppearance(_ style: Appearance) {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        for window in windows {
            switch style {
            case .system:
                window.overrideUserInterfaceStyle = .unspecified
            case .light:
                window.overrideUserInterfaceStyle = .light
            case .dark:
                window.overrideUserInterfaceStyle = .dark
            }
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}
