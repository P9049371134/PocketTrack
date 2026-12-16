//
//  PaymentMethodBadge.swift
//  PocketTrack
//

import SwiftUI

/// Compact, single-line badge displaying a transaction's payment method icon and label.
struct PaymentMethodBadge: View {
    let paymentMethod: PaymentMethod

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: paymentMethod.systemImage)
                .imageScale(.small)
            Text(paymentMethod.displayName)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}
