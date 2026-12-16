//
//  DecimalAmountParser.swift
//  PocketTrack
//

import Foundation

/// Parses and validates INR currency input strictly using `Decimal` (never `Double`).
nonisolated enum DecimalAmountParser {
    enum ValidationError: LocalizedError, Equatable {
        case empty
        case invalidFormat
        case mustBePositive
        case tooManyDecimalPlaces
        case exceedsMaximum

        var errorDescription: String? {
            switch self {
            case .empty:
                return "Enter an amount in INR."
            case .invalidFormat:
                return "Enter a valid numeric amount."
            case .mustBePositive:
                return "Amount must be greater than ₹0."
            case .tooManyDecimalPlaces:
                return "Enter up to 2 decimal places."
            case .exceedsMaximum:
                return "Amount is too large."
            }
        }
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    static let maxAllowedAmount = Decimal(string: "999999999.99", locale: posixLocale) ?? Decimal(999_999_999)

    /// Sanitizes live keyboard / pasted input while preserving leading `-` so invalid
    /// negative amounts cannot silently flip to positive.
    static func sanitizeInput(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: "₹", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var result = ""
        var hasLeadingSign = false
        var hasDecimalPoint = false
        var fractionDigits = 0

        for character in stripped {
            if character == "-" && result.isEmpty && !hasLeadingSign {
                hasLeadingSign = true
                result.append("-")
            } else if character.isASCII && character >= "0" && character <= "9" {
                if hasDecimalPoint {
                    guard fractionDigits < 2 else { continue }
                    fractionDigits += 1
                }
                result.append(character)
            } else if character == "." && !hasDecimalPoint {
                hasDecimalPoint = true
                if result.isEmpty || result == "-" {
                    result.append("0")
                }
                result.append(".")
            }
        }

        return result
    }

    /// Formats an existing `Decimal` into a plain editable string (e.g. `1250` or `1250.5`).
    static func editableString(from amount: Decimal) -> String {
        var value = amount
        return NSDecimalString(&value, posixLocale)
    }

    /// Parses and validates an amount string strictly as a positive INR `Decimal` (max 2 decimals).
    /// Rejects negative numbers, zero, scientific notation (`1e5`), non-ASCII numerals,
    /// multiple separators, and trailing decimal dots.
    static func parse(_ raw: String) -> Result<Decimal, ValidationError> {
        let trimmed = raw
            .replacingOccurrences(of: "₹", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }

        if trimmed.hasPrefix("-") {
            let unsignedBody = String(trimmed.dropFirst())
            guard isStrictASCIIAmountBody(unsignedBody) else {
                return .failure(.invalidFormat)
            }
            return .failure(.mustBePositive)
        }

        guard isStrictASCIIAmountBody(trimmed) else {
            return .failure(.invalidFormat)
        }

        let components = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        if components.count == 2 && components[1].count > 2 {
            return .failure(.tooManyDecimalPlaces)
        }

        guard let decimal = Decimal(string: trimmed, locale: posixLocale),
              !decimal.isNaN,
              !decimal.isInfinite else {
            return .failure(.invalidFormat)
        }

        guard decimal > .zero else {
            return .failure(.mustBePositive)
        }

        guard decimal <= maxAllowedAmount else {
            return .failure(.exceedsMaximum)
        }

        return .success(decimal)
    }

    /// Checks strictly ASCII `digits[.digits]` format (no whitespace inside, no `e`/`+`, no trailing dot).
    private static func isStrictASCIIAmountBody(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let components = text.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count <= 2 else { return false }

        let integerPart = components[0]
        guard !integerPart.isEmpty,
              integerPart.allSatisfy({ $0.isASCII && $0 >= "0" && $0 <= "9" }) else {
            return false
        }

        if components.count == 2 {
            let fractionPart = components[1]
            guard !fractionPart.isEmpty,
                  fractionPart.allSatisfy({ $0.isASCII && $0 >= "0" && $0 <= "9" }) else {
                return false
            }
        }
        return true
    }
}
