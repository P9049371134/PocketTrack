//
//  SummaryCardView.swift
//  PocketTrack
//

import SwiftUI

/// Minimal financial card container adapting seamlessly to light and dark appearances.
struct SummaryCardView<Content: View>: View {
    private let content: Content
    private let padding: CGFloat

    init(padding: CGFloat = AppTheme.Spacing.lg, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.cardCornerRadius, style: .continuous)
                    .fill(AppTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cardCornerRadius, style: .continuous)
                    .strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75)
            )
    }
}
