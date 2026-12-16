//
//  DailySpendingWidget.swift
//  PocketTrackWidgets
//
//  Home Screen (`systemSmall`) widget showing today's personal spending total,
//  transaction count, freshness indicator, and deep link into Today's Transactions.
//

import SwiftUI
import WidgetKit

struct DailySpendingWidget: Widget {
    let kind: String = WidgetSharedConfiguration.WidgetKind.dailySpending

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PocketTrackTimelineProvider()) { entry in
            DailySpendingWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(.systemBackground)
                }
        }
        .configurationDisplayName("Today's Spending")
        .description("View today's personal UPI and Cash expenses at a glance.")
        .supportedFamilies([.systemSmall])
    }
}

struct DailySpendingWidgetView: View {
    let entry: PocketTrackFinancialEntry

    var body: some View {
        content
            .widgetURL(WidgetSharedConfiguration.todayTransactionsURL)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.state {
        case .ready(let resolved, let privacy):
            switch resolved.freshness {
            case .staleNeedsAppOpen(let reason):
                WidgetStatusPlaceholderView(
                    iconName: "arrow.trianglehead.2.clockwise.rotate.90",
                    title: "Data needs updating",
                    subtitle: reason,
                    accent: WidgetTheme.warning
                )

            case .current, .rolledOverCleanly:
                readyView(resolved: resolved, showAmounts: privacy.showAmountsOnHomeScreen)
            }

        case .missingSnapshot:
            WidgetStatusPlaceholderView(
                iconName: "wallet.bifold.fill",
                title: "Open PocketTrack to sync",
                subtitle: "Today's expenses will appear once synced."
            )

        case .appGroupUnavailable:
            WidgetStatusPlaceholderView(
                iconName: "lock.shield",
                title: "Sync unavailable",
                subtitle: "App Groups capability required for live totals.",
                accent: WidgetTheme.warning
            )

        case .sharingDisabled:
            WidgetStatusPlaceholderView(
                iconName: "eye.slash",
                title: "Summaries hidden",
                subtitle: "Enable Widget Sharing in Settings."
            )

        case .unsupportedSnapshot:
            WidgetStatusPlaceholderView(
                iconName: "exclamationmark.triangle",
                title: "Update PocketTrack",
                subtitle: "Snapshot format requires a newer app version.",
                accent: WidgetTheme.warning
            )

        case .corrupted:
            WidgetStatusPlaceholderView(
                iconName: "arrow.clockwise.circle",
                title: "Open PocketTrack to sync",
                subtitle: "Unable to read shared summary.",
                accent: WidgetTheme.warning
            )
        }
    }

    private func readyView(resolved: WidgetResolvedPeriodState, showAmounts: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeaderView(
                title: "Today",
                badgeText: resolved.freshness == .rolledOverCleanly ? "New Day" : nil
            )

            Spacer(minLength: 4)

            Text(
                WidgetTheme.displayAmount(
                    resolved.dailyExpenses,
                    showAmounts: showAmounts
                )
            )
            .font(.system(.title2, design: .rounded, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(resolved.dailyExpenses > .zero ? WidgetTheme.negative : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .privacySensitive()

            if !showAmounts {
                Text("Financial amounts hidden")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if resolved.dailyExpenseTransactionCount == 0 {
                Text("No expenses today")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                let noun = resolved.dailyExpenseTransactionCount == 1 ? "expense" : "expenses"
                Text("\(resolved.dailyExpenseTransactionCount) \(noun)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            Text("Updated \(resolved.updatedAt.formatted(date: .omitted, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

#Preview(as: .systemSmall) {
    DailySpendingWidget()
} timeline: {
    PocketTrackFinancialEntry.syntheticPreview()
}
