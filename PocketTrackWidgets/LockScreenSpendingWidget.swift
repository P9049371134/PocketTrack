//
//  LockScreenSpendingWidget.swift
//  PocketTrackWidgets
//
//  Lock Screen (`accessoryRectangular`, `accessoryInline`) spending widget
//  respecting lock-screen privacy defaults (amounts hidden by default).
//

import SwiftUI
import WidgetKit

struct LockScreenSpendingWidget: Widget {
    let kind: String = WidgetSharedConfiguration.WidgetKind.lockScreenSpending

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PocketTrackTimelineProvider()) { entry in
            LockScreenSpendingWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color.clear
                }
        }
        .configurationDisplayName("Lock Screen Spending")
        .description("Display today's personal spending on your Lock Screen with privacy protection.")
        .supportedFamilies([.accessoryRectangular, .accessoryInline])
    }
}

struct LockScreenSpendingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PocketTrackFinancialEntry

    var body: some View {
        content
            .widgetURL(WidgetSharedConfiguration.todayTransactionsURL)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.state {
        case .ready(let resolved, let privacy):
            let showAmounts = privacy.showAmountsOnLockScreen
            switch resolved.freshness {
            case .staleNeedsAppOpen:
                if family == .accessoryInline {
                    Label("PocketTrack: Sync", systemImage: "arrow.trianglehead.2.clockwise")
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("PocketTrack", systemImage: "wallet.bifold")
                            .font(.caption2.weight(.semibold))
                        Text("Open app to sync")
                            .font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

            case .current, .rolledOverCleanly:
                if family == .accessoryInline {
                    if showAmounts {
                        Label("Today: \(INRFormatter.string(from: resolved.dailyExpenses))", systemImage: "indianrupeesign.circle")
                    } else {
                        Label("Today: Hidden", systemImage: "lock.fill")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("PocketTrack • Today", systemImage: "wallet.bifold")
                            .font(.caption2.weight(.semibold))

                        Text(
                            showAmounts
                                ? "Today: \(INRFormatter.string(from: resolved.dailyExpenses))"
                                : "Today: \(WidgetTheme.maskedAmountPlaceholder)"
                        )
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .privacySensitive()

                        if !showAmounts {
                            Text("Lock Screen amounts hidden")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if resolved.dailyExpenseTransactionCount == 0 {
                            Text("No expenses today")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            let noun = resolved.dailyExpenseTransactionCount == 1 ? "expense" : "expenses"
                            Text("\(resolved.dailyExpenseTransactionCount) \(noun)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

        case .sharingDisabled:
            if family == .accessoryInline {
                Label("Today: Hidden", systemImage: "eye.slash")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Label("PocketTrack", systemImage: "eye.slash")
                        .font(.caption.weight(.semibold))
                    Text("Summaries hidden")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .appGroupUnavailable:
            if family == .accessoryInline {
                Label("Sync unavailable", systemImage: "lock.shield")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Label("PocketTrack", systemImage: "lock.shield")
                        .font(.caption.weight(.semibold))
                    Text("App Group unavailable")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .missingSnapshot, .unsupportedSnapshot, .corrupted:
            if family == .accessoryInline {
                Label("Open PocketTrack", systemImage: "wallet.bifold")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Label("PocketTrack", systemImage: "wallet.bifold")
                        .font(.caption.weight(.semibold))
                    Text("Open PocketTrack to sync")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
