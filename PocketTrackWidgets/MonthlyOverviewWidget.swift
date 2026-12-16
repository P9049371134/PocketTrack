//
//  MonthlyOverviewWidget.swift
//  PocketTrackWidgets
//
//  Home Screen (`systemMedium`, `systemLarge`) widget summarizing monthly personal
//  Income, Expenses, and Net Cashflow with safe proportional bars and direct links.
//

import SwiftUI
import WidgetKit

struct MonthlyOverviewWidget: Widget {
    let kind: String = WidgetSharedConfiguration.WidgetKind.monthlyOverview

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PocketTrackTimelineProvider()) { entry in
            MonthlyOverviewWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(.systemBackground)
                }
        }
        .configurationDisplayName("Monthly Financial Overview")
        .description("Track monthly income, expenses, and net cashflow.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct MonthlyOverviewWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PocketTrackFinancialEntry

    var body: some View {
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
                .widgetURL(WidgetSharedConfiguration.reportsURL)

            case .current, .rolledOverCleanly:
                readyContent(resolved: resolved, showAmounts: privacy.showAmountsOnHomeScreen)
            }

        case .missingSnapshot:
            WidgetStatusPlaceholderView(
                iconName: "chart.bar.fill",
                title: "Open PocketTrack to sync",
                subtitle: "Monthly income, expenses, and net cashflow will appear once synced."
            )
            .widgetURL(WidgetSharedConfiguration.reportsURL)

        case .appGroupUnavailable:
            WidgetStatusPlaceholderView(
                iconName: "lock.shield",
                title: "Shared data unavailable",
                subtitle: "App Groups signing capability is needed to show financial summaries.",
                accent: WidgetTheme.warning
            )
            .widgetURL(WidgetSharedConfiguration.reportsURL)

        case .sharingDisabled:
            WidgetStatusPlaceholderView(
                iconName: "eye.slash",
                title: "Financial summaries disabled",
                subtitle: "Turn on Widget Summary Sharing in PocketTrack Settings."
            )
            .widgetURL(WidgetSharedConfiguration.reportsURL)

        case .unsupportedSnapshot:
            WidgetStatusPlaceholderView(
                iconName: "exclamationmark.triangle",
                title: "Update PocketTrack",
                subtitle: "Snapshot format requires an updated app version.",
                accent: WidgetTheme.warning
            )
            .widgetURL(WidgetSharedConfiguration.reportsURL)

        case .corrupted:
            WidgetStatusPlaceholderView(
                iconName: "arrow.clockwise.circle",
                title: "Open PocketTrack to sync",
                subtitle: "Unable to load shared monthly overview.",
                accent: WidgetTheme.warning
            )
            .widgetURL(WidgetSharedConfiguration.reportsURL)
        }
    }

    private func readyContent(resolved: WidgetResolvedPeriodState, showAmounts: Bool) -> some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 12 : 8) {
            WidgetHeaderView(
                title: resolved.monthDisplayTitle,
                badgeText: "Excludes friends"
            )

            // Net Cashflow hero metric (clearly labeled Net Cashflow, never Bank Balance)
            VStack(alignment: .leading, spacing: 2) {
                Text("Net Cashflow")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)

                Text(
                    WidgetTheme.displayAmount(
                        resolved.monthlyNetCashflow,
                        signed: resolved.monthlyNetCashflow != .zero,
                        showAmounts: showAmounts
                    )
                )
                .font(.system(family == .systemLarge ? .title : .title2, design: .rounded, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(netCashflowColor(resolved.monthlyNetCashflow))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .privacySensitive()
            }

            // Two-column Income vs Expenses
            HStack(spacing: 12) {
                Link(destination: WidgetSharedConfiguration.reportsURL) {
                    metricBlock(
                        label: "Income",
                        icon: "arrow.down.left",
                        amount: resolved.monthlyIncome,
                        color: resolved.monthlyIncome > .zero ? WidgetTheme.positive : .secondary,
                        showAmounts: showAmounts
                    )
                }

                Link(destination: WidgetSharedConfiguration.monthTransactionsURL) {
                    metricBlock(
                        label: "Expenses",
                        icon: "arrow.up.right",
                        amount: resolved.monthlyExpenses,
                        color: resolved.monthlyExpenses > .zero ? WidgetTheme.negative : .secondary,
                        showAmounts: showAmounts
                    )
                }
            }

            // Proportional Income vs Expense comparison bar (safe for 0 income or overspending)
            cashflowComparisonBar(
                income: resolved.monthlyIncome,
                expenses: resolved.monthlyExpenses,
                showAmounts: showAmounts
            )

            if family == .systemLarge {
                Divider()

                HStack {
                    Link(destination: WidgetSharedConfiguration.todayTransactionsURL) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Today's Spend")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(WidgetTheme.displayAmount(resolved.dailyExpenses, showAmounts: showAmounts))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(resolved.dailyExpenses > .zero ? WidgetTheme.negative : .primary)
                                .privacySensitive()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Link(destination: WidgetSharedConfiguration.budgetsURL) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Monthly Budget")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if resolved.budgetState == .configured, let util = resolved.budgetUtilizationPercentage {
                                Text(showAmounts ? "\(WidgetTheme.formattedPercentage(util)) used" : "Hidden")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(util >= 100 ? WidgetTheme.negative : (util >= 80 ? WidgetTheme.warning : WidgetTheme.brandEmerald))
                            } else {
                                Text("Set Budget")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(WidgetTheme.brandEmerald)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(WidgetSharedConfiguration.reportsURL)
    }

    private func metricBlock(
        label: String,
        icon: String,
        amount: Decimal,
        color: Color,
        showAmounts: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: icon)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)

            Text(WidgetTheme.displayAmount(amount, showAmounts: showAmounts))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .privacySensitive()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func cashflowComparisonBar(income: Decimal, expenses: Decimal, showAmounts: Bool) -> some View {
        let incD = max(0, NSDecimalNumber(decimal: income).doubleValue)
        let expD = max(0, NSDecimalNumber(decimal: expenses).doubleValue)
        let peak = max(incD, expD)

        if !showAmounts {
            Text("Financial amounts hidden")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if peak <= 0 {
            Text("No personal income or expenses recorded this month.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let incWidth = width * CGFloat(incD / peak)
                let expWidth = width * CGFloat(expD / peak)

                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(WidgetTheme.positive.opacity(0.85))
                        .frame(width: max(incD > 0 ? 4 : 0, incWidth), height: 5)
                        .widgetAccentable()

                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(WidgetTheme.negative.opacity(0.85))
                        .frame(width: max(expD > 0 ? 4 : 0, expWidth), height: 5)
                }
            }
            .frame(height: 15)
        }
    }

    private func netCashflowColor(_ net: Decimal) -> Color {
        if net > .zero { return WidgetTheme.positive }
        if net < .zero { return WidgetTheme.negative }
        return .primary
    }
}

#Preview(as: .systemMedium) {
    MonthlyOverviewWidget()
} timeline: {
    PocketTrackFinancialEntry.syntheticPreview()
}
