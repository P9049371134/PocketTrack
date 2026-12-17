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
    // MARK: - Brand Palette (Midnight Navy & Emerald)

    /// Signature PocketTrack deep navy anchor matching app icon & launch screen.
    static let brandNavy = Color(
        light: Color(hex: "#0B172C"),
        dark: Color(hex: "#162338")
    )

    /// Signature PocketTrack emerald accent (#08734A light, #34D399 dark).
    static let brandEmerald = Color(
        light: Color(hex: "#08734A"),
        dark: Color(hex: "#34D399")
    )

    /// High-contrast foreground ink on filled `brandEmerald` surfaces (#FFFFFF light, #061912 dark).
    static let onBrandEmerald = Color(
        light: .white,
        dark: Color(hex: "#061912")
    )

    /// Resolves accessible button label ink (#061912 vs .white) for a dynamic fill tint.
    static func contrastingForeground(for background: Color, colorScheme: ColorScheme) -> Color {
        #if canImport(UIKit)
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        let resolved = UIColor(background).resolvedColor(with: traits)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance > 0.42 ? Color(hex: "#061912") : .white
        #else
        return colorScheme == .dark ? Color(hex: "#061912") : .white
        #endif
    }

    // MARK: - Semantic Financial Colors

    /// Positive balance / inflow / owed-to-me semantic color.
    static let positive = Color(
        light: Color(hex: "#08734A"),
        dark: Color(hex: "#34D399")
    )

    /// Negative balance / outflow / error / destructive semantic color.
    static let negative = Color(
        light: Color(hex: "#C92A35"),
        dark: Color(hex: "#F87171")
    )

    /// High-contrast warning color (e.g., 80% budget warning & shortcut notices).
    static let warning = Color(
        light: Color(hex: "#9F5300"),
        dark: Color(hex: "#FBBF24")
    )

    static let neutral = textSecondary

    // MARK: - Surfaces, Text Hierarchy & Separators

    /// Warm porcelain light canvas (#F5F4F0) and deep midnight dark canvas (#070B12).
    static let canvas = Color(
        light: Color(hex: "#F5F4F0"),
        dark: Color(hex: "#070B12")
    )

    /// Crisp matte primary content surface (#FFFFFF light, #0F1622 dark).
    static let surface = Color(
        light: Color(hex: "#FFFFFF"),
        dark: Color(hex: "#0F1622")
    )

    /// Subtle emerald atmospheric surface (#EEF5F1 light, #101E1A dark).
    static let atmosphericSurface = Color(
        light: Color(hex: "#EEF5F1"),
        dark: Color(hex: "#101E1A")
    )

    /// Secondary elevated control/group surface (#ECE9E1 light, #182232 dark).
    static let secondarySurface = Color(
        light: Color(hex: "#ECE9E1"),
        dark: Color(hex: "#182232")
    )

    static let elevatedSurface = secondarySurface

    static let textPrimary = Color(
        light: Color(hex: "#0B172C"),
        dark: Color(hex: "#F2F5F8")
    )

    static let textSecondary = Color(
        light: Color(hex: "#626A70"),
        dark: Color(hex: "#A1ADBC")
    )

    static let textTertiary = Color(
        light: Color(hex: "#6D767D"),
        dark: Color(hex: "#8896A8")
    )

    static let separator = Color(
        light: Color(hex: "#DDD9CE"),
        dark: Color(white: 1.0, opacity: 0.10)
    )

    /// Delicate top-edge catchlight border for atmospheric surfaces.
    static let atmosphericHighlight = Color(
        light: Color(hex: "#08734A").opacity(0.14),
        dark: Color(hex: "#34D399").opacity(0.18)
    )

    // Backward-compatible surface aliases
    static let cardBackground = surface
    static let screenBackground = canvas
    static let controlBackground = secondarySurface
    static let subtleBorder = separator

    // MARK: - Layout & Geometry Tokens (4, 8, 12, 16, 20, 24, 32, 40)

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let gutter: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let xxxl: CGFloat = 40
    }

    enum Radius {
        static let compact: CGFloat = 10
        static let group: CGFloat = 16
        static let hero: CGFloat = 24

        // Backward-compatible radius aliases
        static let small: CGFloat = 8
        static let control: CGFloat = 12
        static let card: CGFloat = group
    }

    static let cardCornerRadius: CGFloat = Radius.group
    static let controlCornerRadius: CGFloat = Radius.control
    static let sectionSpacing: CGFloat = Spacing.lg

    // MARK: - Typography Hierarchy (SF Pro + SF Pro Rounded + New York)

    enum Typography {
        static let heroAmount: Font = .system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit()
        static let editorialDisplay: Font = .system(.title2, design: .serif, weight: .semibold)
        static let editorialSection: Font = .system(.subheadline, design: .serif, weight: .semibold)
        static let primaryMetric: Font = .title3.weight(.semibold).monospacedDigit()
        static let screenTitle: Font = .title2.weight(.bold)
        static let sectionTitle: Font = .subheadline.weight(.semibold)
        static let transactionTitle: Font = .subheadline.weight(.medium)
        static let metadata: Font = .footnote
        static let caption: Font = .caption

        // Existing token aliases
        static let cardTitle: Font = .subheadline.weight(.medium)
        static let fieldLabel: Font = .caption.weight(.medium)
        static let rowTitle: Font = transactionTitle
        static let rowSubtitle: Font = caption
        static let rowAmount: Font = .subheadline.weight(.semibold).monospacedDigit()
        static let badge: Font = .caption2.weight(.semibold)
    }

    // MARK: - Financial Visualization Tokens (Swift Charts)

    enum ChartTokens {
        static let barCornerRadius: CGFloat = 6
        static let donutInnerRatio: Double = 0.64
        static let donutAngularInset: CGFloat = 1.5
        static let gridLineColor: Color = separator.opacity(0.65)
        static let axisLabelColor: Color = textSecondary
        static let selectionRuleColor: Color = brandEmerald.opacity(0.45)
        static let emptyTrackColor: Color = secondarySurface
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

    static func snappy(_ reduceMotion: Bool? = nil, duration: Double = 0.24) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .spring(response: duration, dampingFraction: 1.0)
    }

    static func smooth(_ reduceMotion: Bool? = nil, duration: Double = 0.32) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .spring(response: duration, dampingFraction: 1.0)
    }

    static func buoyant(_ reduceMotion: Bool? = nil, duration: Double = 0.38) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .spring(response: duration, dampingFraction: 0.86)
    }

    static func spring(_ reduceMotion: Bool? = nil) -> Animation? {
        (reduceMotion ?? isReduceMotionEnabled) ? nil : .spring(response: 0.32, dampingFraction: 0.86)
    }
}

/// Runs state changes with `withAnimation` only when Reduce Motion is disabled.
@MainActor
func performMotion(
    _ reduceMotion: Bool? = nil,
    animation: Animation? = .spring(response: 0.24, dampingFraction: 1.0),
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
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(AppMotion.snappy(reduceMotion, duration: 0.18), value: configuration.isPressed)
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
