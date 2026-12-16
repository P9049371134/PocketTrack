//
//  WidgetTheme.swift
//  PocketTrackWidgets
//
//  Lightweight widget-safe design tokens preserving PocketTrack's Navy & Emerald
//  brand language across Light, Dark, Tinted, and Lock Screen rendering modes.
//

import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

enum WidgetTheme {
    static let brandNavy = Color(
        light: Color(red: 0.043, green: 0.090, blue: 0.173),
        dark: Color(red: 0.094, green: 0.176, blue: 0.314)
    )

    static let brandEmerald = Color(
        light: Color(red: 0.047, green: 0.525, blue: 0.333),
        dark: Color(red: 0.204, green: 0.827, blue: 0.600)
    )

    static let positive = Color(
        light: Color(red: 0.08, green: 0.56, blue: 0.30),
        dark: Color(red: 0.24, green: 0.80, blue: 0.48)
    )

    static let negative = Color(
        light: Color(red: 0.82, green: 0.19, blue: 0.22),
        dark: Color(red: 0.96, green: 0.38, blue: 0.40)
    )

    static let warning = Color(
        light: Color(red: 0.78, green: 0.43, blue: 0.00),
        dark: Color(red: 1.00, green: 0.64, blue: 0.20)
    )

    static let maskedAmountPlaceholder = "₹••••"

    static func displayAmount(
        _ amount: Decimal,
        signed: Bool = false,
        showAmounts: Bool
    ) -> String {
        guard showAmounts else {
            return maskedAmountPlaceholder
        }
        return INRFormatter.string(from: amount, signed: signed)
    }

    static func clampedProgress(utilizationPercentage: Decimal) -> Double {
        let doubleValue = NSDecimalNumber(decimal: utilizationPercentage).doubleValue
        guard doubleValue.isFinite else { return 0 }
        return min(max(doubleValue / 100.0, 0), 1)
    }

    static func formattedPercentage(_ percentage: Decimal) -> String {
        let doubleValue = NSDecimalNumber(decimal: percentage).doubleValue
        if !doubleValue.isFinite { return "0%" }
        if abs(doubleValue.rounded() - doubleValue) < 0.05 {
            return "\(Int(doubleValue.rounded()))%"
        }
        return String(format: "%.1f%%", doubleValue)
    }
}

private extension Color {
    init(light: Color, dark: Color) {
        #if canImport(UIKit)
        self.init(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
            }
        )
        #else
        self = light
        #endif
    }
}

/// Reusable empty/unavailable card view distinguishing missing/disabled states cleanly from zero balances.
struct WidgetStatusPlaceholderView: View {
    let iconName: String
    let title: String
    let subtitle: String
    var accent: Color = WidgetTheme.brandEmerald

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: iconName)
                .font(.title3.weight(.semibold))
                .foregroundStyle(accent)
                .widgetAccentable()

            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Compact PocketTrack widget brand header.
struct WidgetHeaderView: View {
    let title: String
    var badgeText: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "wallet.bifold.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetTheme.brandEmerald)
                .widgetAccentable()

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 2)

            if let badgeText {
                Text(badgeText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
