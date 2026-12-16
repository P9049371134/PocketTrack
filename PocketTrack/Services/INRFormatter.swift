//
//  INRFormatter.swift
//  PocketTrack
//

import Foundation

/// Centralized Indian Rupee (INR) formatter using the Indian numbering system (`en_IN`).
nonisolated enum INRFormatter {
    static let indianLocale = Locale(identifier: "en_IN")
    private static let defaultStyle = Decimal.FormatStyle.Currency(code: "INR", locale: indianLocale)
        .precision(.fractionLength(0...2))
    private static let alwaysDecimalsStyle = Decimal.FormatStyle.Currency(code: "INR", locale: indianLocale)
        .precision(.fractionLength(2...2))

    /// Formats a non-negative or signed `Decimal` amount in INR (e.g., `₹1,25,000` or `₹1,250.50`).
    static func string(
        from amount: Decimal,
        signed: Bool = false,
        alwaysShowDecimals: Bool = false
    ) -> String {
        let style = alwaysShowDecimals ? alwaysDecimalsStyle : defaultStyle

        if !signed {
            return amount.formatted(style)
        }

        if amount > 0 {
            return "+" + amount.formatted(style)
        } else if amount < 0 {
            let absAmount = -amount
            return "-" + absAmount.formatted(style)
        } else {
            return Decimal.zero.formatted(style)
        }
    }
}
