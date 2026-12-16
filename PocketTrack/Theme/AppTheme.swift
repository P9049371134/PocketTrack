//
//  AppTheme.swift
//  PocketTrack
//

import SwiftUI

/// User-selectable color appearance persisted locally via `@AppStorage`.
enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Centralized adaptive design tokens and styles for PocketTrack's financial UI.
enum AppTheme {
    // MARK: - Brand Palette (Navy & Emerald)

    /// Signature PocketTrack deep navy surface accent matching the app icon & launch screen.
    static let brandNavy = Color(
        light: Color(red: 0.043, green: 0.090, blue: 0.173),
        dark: Color(red: 0.094, green: 0.176, blue: 0.314)
    )

    /// Signature PocketTrack emerald accent matching the app icon highlight.
    static let brandEmerald = Color(
        light: Color(red: 0.047, green: 0.525, blue: 0.333),
        dark: Color(red: 0.204, green: 0.827, blue: 0.600)
    )

    // MARK: - Semantic Financial Colors

    /// Positive balance / inflow / owed-to-me semantic color.
    static let positive = Color(
        light: Color(red: 0.08, green: 0.56, blue: 0.30),
        dark: Color(red: 0.24, green: 0.80, blue: 0.48)
    )

    /// Negative balance / outflow / I-owe semantic color.
    static let negative = Color(
        light: Color(red: 0.82, green: 0.19, blue: 0.22),
        dark: Color(red: 0.96, green: 0.38, blue: 0.40)
    )

    /// High-contrast warning color (e.g., 80% budget warning & shortcut notices).
    static let warning = Color(
        light: Color(red: 0.78, green: 0.43, blue: 0.00),
        dark: Color(red: 1.00, green: 0.64, blue: 0.20)
    )

    static let neutral = Color.secondary

    // MARK: - Surfaces & Borders

    static let cardBackground = Color(.secondarySystemGroupedBackground)
    static let screenBackground = Color(.systemGroupedBackground)
    static let controlBackground = Color(.tertiarySystemFill)
    static let subtleBorder = Color(.separator).opacity(0.35)

    // MARK: - Layout & Geometry Tokens

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let small: CGFloat = 8
        static let control: CGFloat = 12
        static let card: CGFloat = 16
    }

    static let cardCornerRadius: CGFloat = Radius.card
    static let controlCornerRadius: CGFloat = Radius.control
    static let sectionSpacing: CGFloat = Spacing.lg

    // MARK: - Typography Hierarchy

    enum Typography {
        static let cardTitle: Font = .subheadline.weight(.medium)
        static let fieldLabel: Font = .caption.weight(.medium)
        static let rowTitle: Font = .subheadline.weight(.medium)
        static let rowSubtitle: Font = .caption
        static let badge: Font = .caption2.weight(.semibold)
    }

    // MARK: - Semantic Helpers

    static func balanceColor(for amount: Decimal) -> Color {
        if amount > 0 {
            return positive
        } else if amount < 0 {
            return negative
        } else {
            return neutral
        }
    }

    /// Returns a readable icon/badge tint for `hex` in the active color scheme,
    /// lifting very dark colors (like Navy `#0B172C`) in Dark Mode and darkening
    /// near-white colors in Light Mode so icons always maintain clear contrast.
    static func accessibleCategoryTint(hex: String, colorScheme: ColorScheme) -> Color {
        let base = Color(hex: hex)
        #if canImport(UIKit)
        let uiColor = UIColor(base)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return base
        }

        // Relative luminance approximation in sRGB
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if colorScheme == .dark && luminance < 0.22 {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var br: CGFloat = 0
            if uiColor.getHue(&h, saturation: &s, brightness: &br, alpha: &a) {
                return Color(uiColor: UIColor(hue: h, saturation: min(s, 0.75), brightness: max(br, 0.72), alpha: 1))
            }
            return Color(red: max(r, 0.58), green: max(g, 0.68), blue: max(b, 0.86))
        } else if colorScheme == .light && luminance > 0.85 {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var br: CGFloat = 0
            if uiColor.getHue(&h, saturation: &s, brightness: &br, alpha: &a) {
                return Color(uiColor: UIColor(hue: h, saturation: max(s, 0.55), brightness: min(br, 0.52), alpha: 1))
            }
            return Color(red: min(r, 0.45), green: min(g, 0.45), blue: min(b, 0.45))
        }
        #endif
        return base
    }
}

// MARK: - Motion & Accessibility Helpers

/// Centralized animation helpers respecting `UIAccessibility.isReduceMotionEnabled` and SwiftUI's `accessibilityReduceMotion`.
enum AppMotion {
    static var isReduceMotionEnabled: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #else
        false
        #endif
    }

    static func snappy(_ reduceMotion: Bool? = nil, duration: Double = 0.20) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .snappy(duration: duration)
    }

    static func smooth(_ reduceMotion: Bool? = nil, duration: Double = 0.25) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .easeInOut(duration: duration)
    }

    static func spring(_ reduceMotion: Bool? = nil) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .spring(response: 0.32, dampingFraction: 0.84)
    }
}

/// Runs state changes with `withAnimation` only when Reduce Motion is disabled.
@MainActor
func performMotion(
    _ reduceMotion: Bool? = nil,
    animation: Animation? = .snappy(duration: 0.20),
    _ body: () -> Void
) {
    if reduceMotion ?? AppMotion.isReduceMotionEnabled {
        body()
    } else {
        withAnimation(animation, body)
    }
}

// MARK: - Reusable Button Styles

/// Subtle, tactile press feedback for interactive tiles, chips, and cards while respecting Reduce Motion.
struct TactileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? pressedScale : 1.0))
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(AppMotion.snappy(reduceMotion, duration: 0.16), value: configuration.isPressed)
    }
}

// MARK: - Color Helpers

extension Color {
    /// Creates an adaptive color with distinct light and dark variants.
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { traitCollection in
            traitCollection.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }

    /// Initializes a color from a 6-digit hex string (e.g., `#16A34A`).
    init(hex: String) {
        let sanitized = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: sanitized).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }

    /// Converts a `Color` into a canonical uppercase `#RRGGBB` string using sRGB components.
    func toHexString() -> String? {
        #if canImport(UIKit)
        let uiColor = UIColor(self)
        guard let cgColor = uiColor.cgColor.converted(
            to: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            intent: .defaultIntent,
            options: nil
        ), let components = cgColor.components, components.count >= 3 else {
            return nil
        }
        let r = Int((min(max(components[0], 0), 1) * 255.0).rounded())
        let g = Int((min(max(components[1], 0), 1) * 255.0).rounded())
        let b = Int((min(max(components[2], 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
        #else
        return nil
        #endif
    }
}
