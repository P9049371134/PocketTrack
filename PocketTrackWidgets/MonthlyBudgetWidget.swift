//
//  MonthlyBudgetWidget.swift
//  PocketTrackWidgets
//
//  Home Screen (`systemSmall`, `systemMedium`) & Lock Screen (`accessoryCircular`,
//  `accessoryRectangular`) overall monthly budget tracker using PocketTrack's
//  80% warning / 100% exceeded rules without fabricating budgets.
//

import SwiftUI
import WidgetKit

struct MonthlyBudgetWidget: Widget {
    let kind: String = WidgetSharedConfiguration.WidgetKind.monthlyBudget

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PocketTrackTimelineProvider()) { entry in
            MonthlyBudgetWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(.systemBackground)
                }
        }
        .configurationDisplayName("Monthly Budget")
        .description("Monitor your overall monthly budget utilization and remaining balance.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct MonthlyBudgetWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PocketTrackFinancialEntry

    private var isLockScreenFamily: Bool {
        family == .accessoryCircular || family == .accessoryRectangular
    }

    var body: some View {
        content
            .widgetURL(WidgetSharedConfiguration.budgetsURL)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.state {
        case .ready(let resolved, let privacy):
            let showAmounts = isLockScreenFamily ? privacy.showAmountsOnLockScreen : privacy.showAmountsOnHomeScreen
            switch resolved.freshness {
            case .staleNeedsAppOpen(let reason):
                unavailableContent(
                    icon: "arrow.trianglehead.2.clockwise.rotate.90",
                    title: "Sync needed",
                    subtitle: reason
                )

            case .current, .rolledOverCleanly:
                if resolved.budgetState == .configured,
                   let limit = resolved.budgetLimit,
                   let spent = resolved.budgetSpent,
                   let remaining = resolved.budgetRemaining,
                   let utilization = resolved.budgetUtilizationPercentage {
                    budgetView(
                        monthTitle: resolved.monthDisplayTitle,
                        limit: limit,
                        spent: spent,
                        remaining: remaining,
                        utilization: utilization,
                        showAmounts: showAmounts
                    )
                } else {
                    noBudgetView
                }
            }

        case .missingSnapshot:
            unavailableContent(
                icon: "gauge.with.dots.needle.bottom.50percent",
                title: "Open PocketTrack",
                subtitle: "Sync to track your monthly budget."
            )

        case .appGroupUnavailable:
            unavailableContent(
                icon: "lock.shield",
                title: "Sync unavailable",
                subtitle: "App Groups required for budget totals."
            )

        case .sharingDisabled:
            unavailableContent(
                icon: "eye.slash",
                title: "Hidden",
                subtitle: "Enable Widget Sharing in Settings."
            )

        case .unsupportedSnapshot:
            unavailableContent(
                icon: "exclamationmark.triangle",
                title: "Update App",
                subtitle: "Open PocketTrack to sync."
            )

        case .corrupted:
            unavailableContent(
                icon: "arrow.clockwise.circle",
                title: "Sync needed",
                subtitle: "Open PocketTrack to refresh."
            )
        }
    }

    @ViewBuilder
    private func budgetView(
        monthTitle: String,
        limit: Decimal,
        spent: Decimal,
        remaining: Decimal,
        utilization: Decimal,
        showAmounts: Bool
    ) -> some View {
        let clamped = WidgetTheme.clampedProgress(utilizationPercentage: utilization)
        let pctLabel = WidgetTheme.formattedPercentage(utilization)
        let statusColor = thresholdColor(for: utilization)
        let isExceeded = remaining < .zero
        let statusText = isExceeded ? "Exceeded" : (utilization >= 80 ? "Warning" : "On Track")

        switch family {
        case .accessoryCircular:
            Gauge(value: clamped, in: 0...1) {
                Image(systemName: "indianrupeesign")
            } currentValueLabel: {
                Text(showAmounts ? pctLabel : "•••")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
            }
            .gaugeStyle(.accessoryCircular)

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: statusIcon(for: utilization))
                        .font(.caption2.weight(.semibold))
                    Text("Budget • \(showAmounts ? pctLabel : "Hidden")")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                }

                if showAmounts {
                    Text(
                        isExceeded
                            ? "Over by \(INRFormatter.string(from: -remaining))"
                            : "\(INRFormatter.string(from: remaining)) left"
                    )
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                } else {
                    Text("Amount hidden")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: clamped, total: 1)
                    .progressViewStyle(.linear)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .systemSmall:
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeaderView(title: "Budget", badgeText: statusText)

                HStack(spacing: 8) {
                    Gauge(value: clamped, in: 0...1) {
                        EmptyView()
                    } currentValueLabel: {
                        Text(showAmounts ? pctLabel : "••")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(statusColor)
                    .scaleEffect(0.95)
                    .widgetAccentable()

                    VStack(alignment: .leading, spacing: 2) {
                        Text(showAmounts ? (isExceeded ? "Exceeded by" : "Remaining") : "Hidden")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Text(
                            WidgetTheme.displayAmount(
                                isExceeded ? -remaining : remaining,
                                showAmounts: showAmounts
                            )
                        )
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(isExceeded ? WidgetTheme.negative : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .privacySensitive()
                    }
                }

                Spacer(minLength: 2)

                Text(
                    showAmounts
                        ? "\(INRFormatter.string(from: spent)) of \(INRFormatter.string(from: limit))"
                        : "Financial amounts hidden"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .privacySensitive()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

        default: // systemMedium
            HStack(spacing: 14) {
                Gauge(value: clamped, in: 0...1) {
                    Text("Used")
                } currentValueLabel: {
                    Text(showAmounts ? pctLabel : "••")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(statusColor)
                .scaleEffect(1.25)
                .frame(width: 68, height: 68)
                .widgetAccentable()

                VStack(alignment: .leading, spacing: 5) {
                    WidgetHeaderView(title: monthTitle, badgeText: statusText)

                    Text(
                        showAmounts
                            ? (isExceeded
                                ? "Exceeded by \(INRFormatter.string(from: -remaining))"
                                : "\(INRFormatter.string(from: remaining)) remaining")
                            : "Financial amounts hidden"
                    )
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(isExceeded ? WidgetTheme.negative : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .privacySensitive()

                    HStack(spacing: 12) {
                        Label(
                            "Spent \(WidgetTheme.displayAmount(spent, showAmounts: showAmounts))",
                            systemImage: statusIcon(for: utilization)
                        )
                        .font(.caption)
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                        Text("Limit \(WidgetTheme.displayAmount(limit, showAmounts: showAmounts))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .privacySensitive()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var noBudgetView: some View {
        switch family {
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "slider.horizontal.3")
                Text("Set")
                    .font(.caption2.weight(.semibold))
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label("No Monthly Budget", systemImage: "wallet.bifold")
                    .font(.caption.weight(.semibold))
                Text("Tap to set limit")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            WidgetStatusPlaceholderView(
                iconName: "wallet.bifold",
                title: "Set Monthly Budget",
                subtitle: "Tap to configure an overall spending limit in PocketTrack."
            )
        }
    }

    @ViewBuilder
    private func unavailableContent(icon: String, title: String, subtitle: String) -> some View {
        switch family {
        case .accessoryCircular:
            Image(systemName: icon)
                .font(.title3)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: icon)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            WidgetStatusPlaceholderView(iconName: icon, title: title, subtitle: subtitle)
        }
    }

    private func thresholdColor(for utilization: Decimal) -> Color {
        if utilization >= 100 { return WidgetTheme.negative }
        if utilization >= 80 { return WidgetTheme.warning }
        return WidgetTheme.brandEmerald
    }

    private func statusIcon(for utilization: Decimal) -> String {
        if utilization >= 100 { return "exclamationmark.octagon.fill" }
        if utilization >= 80 { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }
}

#Preview(as: .systemSmall) {
    MonthlyBudgetWidget()
} timeline: {
    PocketTrackFinancialEntry.syntheticPreview()
}
