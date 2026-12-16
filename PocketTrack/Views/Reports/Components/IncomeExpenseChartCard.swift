//
//  IncomeExpenseChartCard.swift
//  PocketTrack
//

import Charts
import SwiftUI

/// Swift Charts comparison bar chart for personal Income vs Expenses with Net Savings summary.
struct IncomeExpenseChartCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var granularity: ComparisonGranularity
    let buckets: [ComparisonBucket]
    let summary: PeriodReportSummary

    private struct ChartSeriesPoint: Identifiable {
        let id: String
        let bucketLabel: String
        let kind: String
        let amount: Decimal
    }

    private var chartPoints: [ChartSeriesPoint] {
        buckets.flatMap { bucket in
            [
                ChartSeriesPoint(id: "\(bucket.id)-income", bucketLabel: bucket.label, kind: "Income", amount: bucket.income),
                ChartSeriesPoint(id: "\(bucket.id)-expense", bucketLabel: bucket.label, kind: "Expense", amount: bucket.expenses)
            ]
        }
    }

    private var hasAnyData: Bool {
        buckets.contains { $0.income > .zero || $0.expenses > .zero }
    }

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Income vs Expenses")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                Picker("Comparison Granularity", selection: $granularity) {
                    ForEach(ComparisonGranularity.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if !hasAnyData {
                    ContentUnavailableView(
                        "No Comparison Data",
                        systemImage: "chart.bar",
                        description: Text("Add personal income or expenses to compare trends over time.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    Chart(chartPoints) { point in
                        BarMark(
                            x: .value("Period", point.bucketLabel),
                            y: .value("Amount", point.amount)
                        )
                        .foregroundStyle(by: .value("Type", point.kind))
                        .position(by: .value("Type", point.kind))
                        .cornerRadius(4)
                    }
                    .chartForegroundStyleScale([
                        "Income": AppTheme.positive,
                        "Expense": AppTheme.negative
                    ])
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                    .frame(height: 190)
                    .animation(AppMotion.smooth(reduceMotion, duration: 0.25), value: granularity)
                    .animation(AppMotion.smooth(reduceMotion, duration: 0.25), value: summary.totalIncome + summary.totalExpenses)
                }

                Divider()

                HStack(spacing: 12) {
                    comparisonMetric(title: "Income", amount: summary.totalIncome, color: summary.totalIncome > .zero ? AppTheme.positive : AppTheme.neutral)
                    comparisonMetric(title: "Expenses", amount: summary.totalExpenses, color: summary.totalExpenses > .zero ? AppTheme.negative : AppTheme.neutral)
                    comparisonMetric(title: "Net Savings", amount: summary.netSavings, signed: summary.netSavings != .zero, color: AppTheme.balanceColor(for: summary.netSavings))
                }
            }
        }
    }

    private func comparisonMetric(
        title: String,
        amount: Decimal,
        signed: Bool = false,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            AmountText(
                amount: amount,
                signed: signed,
                colorOverride: color,
                font: .caption.weight(.bold)
            )
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
