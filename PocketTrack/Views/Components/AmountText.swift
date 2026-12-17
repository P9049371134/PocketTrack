//
//  AmountText.swift
//  PocketTrack
//

import SwiftUI

/// Displays a currency amount formatted in INR with monospaced digits and semantic balance coloring.
struct AmountText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let amount: Decimal
    var signed: Bool = false
    var alwaysShowDecimals: Bool = false
    var colorOverride: Color? = nil
    var font: Font = .body.weight(.semibold)

    var body: some View {
        Text(INRFormatter.string(from: amount, signed: signed, alwaysShowDecimals: alwaysShowDecimals))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(colorOverride ?? AppTheme.balanceColor(for: amount))
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: amount < .zero))
            .animation(AppMotion.snappy(reduceMotion, duration: 0.22), value: amount)
    }
}
