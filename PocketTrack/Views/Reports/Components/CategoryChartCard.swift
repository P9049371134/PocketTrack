//
//  CategoryChartCard.swift
//  PocketTrack
//

import Charts
import SwiftUI

/// Interactive donut chart and tappable category breakdown list for personal expenses.
struct CategoryChartCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let items: [CategoryBreakdownItem]
    let totalExpenses: Decimal
    let range: DateRangeWindow

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Category Breakdown")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let highest = items.first {
                        let highestTint = AppTheme.accessibleCategoryTint(hex: highest.colorHex, colorScheme: colorScheme)
                        Label("Top: \(highest.name)", systemImage: "flame.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(highestTint)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(highestTint.opacity(0.14)))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if items.isEmpty {
                    ContentUnavailableView(
                        "No Expenses in Period",
                        systemImage: "chart.pie",
                        description: Text("Personal expenses for \(range.title) will appear here.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ZStack {
                        Chart(items) { item in
                            SectorMark(
                                angle: .value("Spent", item.totalSpent),
                                innerRadius: .ratio(0.62),
                                angularInset: 1.5
                            )
                            .cornerRadius(4)
                            .foregroundStyle(Color(hex: item.colorHex))
                        }
                        .frame(height: 210)
                        .animation(AppMotion.smooth(reduceMotion, duration: 0.28), value: totalExpenses)

                        VStack(spacing: 2) {
                            Text("Total Spent")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            AmountText(
                                amount: totalExpenses,
                                colorOverride: .primary,
                                font: .headline.weight(.bold)
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        }
                        .padding(.horizontal, 36)
                    }

                    Divider()

                    VStack(spacing: 10) {
                        ForEach(items) { item in
                            NavigationLink {
                                CategoryTransactionsView(
                                    categoryID: item.categoryID,
                                    categoryName: item.name,
                                    range: range
                                )
                            } label: {
                                categoryRow(item)
                            }
                            .buttonStyle(TactileButtonStyle(pressedScale: 0.99))

                            if item.id != items.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func categoryRow(_ item: CategoryBreakdownItem) -> some View {
        let tint = AppTheme.accessibleCategoryTint(hex: item.colorHex, colorScheme: colorScheme)
        let symbol = CategoryCatalog.safeSymbolName(item.iconName)

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\(item.transactionCount) \(item.transactionCount == 1 ? "transaction" : "transactions") • \(LedgerCalculator.formattedPercentage(item.percentageOfTotal))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            AmountText(
                amount: item.totalSpent,
                colorOverride: .primary,
                font: .subheadline.weight(.semibold)
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
