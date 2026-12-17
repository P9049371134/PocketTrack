//
//  SummaryCardView.swift
//  PocketTrack
//

import SwiftUI

/// Minimal matte financial group container adapting seamlessly to light and dark appearances.
struct SummaryCardView<Content: View>: View {
    private let content: Content
    private let padding: CGFloat
    private let cornerRadius: CGFloat

    init(
        padding: CGFloat = AppTheme.Spacing.lg,
        cornerRadius: CGFloat = AppTheme.Radius.group,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(AppTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(AppTheme.separator, lineWidth: 0.55)
            )
    }
}

/// Atmospheric hero financial surface with 24pt geometry, subtle emerald depth,
/// and a quiet top-edge catchlight that preserves high contrast for financial figures.
struct HeroSurfaceView<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    private let content: Content
    private let padding: CGFloat

    init(padding: CGFloat = AppTheme.Spacing.gutter, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous)
                        .fill(AppTheme.surface)

                    if !reduceTransparency {
                        RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        AppTheme.atmosphericSurface.opacity(colorScheme == .dark ? 0.92 : 0.65),
                                        AppTheme.surface.opacity(0.0)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )

                        StaticFineGrainOverlay(opacity: colorScheme == .dark ? 0.025 : 0.015)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                AppTheme.atmosphericHighlight,
                                AppTheme.separator
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
    }
}
