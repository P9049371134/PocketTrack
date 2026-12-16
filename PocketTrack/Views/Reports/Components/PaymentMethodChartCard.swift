//
//  PaymentMethodChartCard.swift
//  PocketTrack
//

import Charts
import SwiftUI

/// Payment rail report comparing UPI vs Cash across personal expenses and income.
struct PaymentMethodChartCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let summary: PeriodReportSummary

    private struct PaymentChartRow: Identifiable {
        let id: String
        let method: String
        let flow: String
        let amount: Decimal
    }

    private var rows: [PaymentChartRow] {
        [
            PaymentChartRow(id: "upi-exp", method: "UPI", flow: "Expenses", amount: summary.upiExpenses),
            PaymentChartRow(id: "cash-exp", method: "Cash", flow: "Expenses", amount: summary.cashExpenses),
            PaymentChartRow(id: "upi-inc", method: "UPI", flow: "Income", amount: summary.upiIncome),
            PaymentChartRow(id: "cash-inc", method: "Cash", flow: "Income", amount: summary.cashIncome)
        ]
    }

    private var hasData: Bool {
        summary.totalExpenses > .zero || summary.totalIncome > .zero
    }

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 14) {
                Text("UPI vs Cash Analysis")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                if !hasData {
                    ContentUnavailableView(
                        "No Payment Method Data",
                        systemImage: "qrcode",
                        description: Text("UPI and Cash percentages for the selected period will appear here.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    Chart(rows) { row in
                        BarMark(
                            x: .value("Method", row.method),
                            y: .value("Amount", row.amount)
                        )
                        .foregroundStyle(by: .value("Flow", row.flow))
                        .position(by: .value("Flow", row.flow))
                        .cornerRadius(4)
                    }
                    .chartForegroundStyleScale([
                        "Expenses": AppTheme.negative,
                        "Income": AppTheme.positive
                    ])
                    .frame(height: 165)
                    .animation(AppMotion.smooth(reduceMotion, duration: 0.25), value: summary.totalExpenses + summary.totalIncome)

                    Divider()

                    VStack(spacing: 8) {
                        paymentRow(
                            title: "UPI Expenses",
                            amount: summary.upiExpenses,
                            percentage: summary.upiExpensePercentage,
                            color: summary.upiExpenses > .zero ? AppTheme.negative : AppTheme.neutral
                        )
                        paymentRow(
                            title: "Cash Expenses",
                            amount: summary.cashExpenses,
                            percentage: summary.cashExpensePercentage,
                            color: summary.cashExpenses > .zero ? AppTheme.negative : AppTheme.neutral
                        )
                        Divider()
                        paymentRow(
                            title: "UPI Income",
                            amount: summary.upiIncome,
                            percentage: summary.upiIncomePercentage,
                            color: summary.upiIncome > .zero ? AppTheme.positive : AppTheme.neutral
                        )
                        paymentRow(
                            title: "Cash Income",
                            amount: summary.cashIncome,
                            percentage: summary.cashIncomePercentage,
                            color: summary.cashIncome > .zero ? AppTheme.positive : AppTheme.neutral
                        )
                    }
                }
            }
        }
    }

    private func paymentRow(
        title: String,
        amount: Decimal,
        percentage: Decimal,
        color: Color
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            Text(LedgerCalculator.formattedPercentage(percentage))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.trailing, 6)
            AmountText(
                amount: amount,
                colorOverride: color,
                font: .subheadline.weight(.semibold)
            )
        }
    }
}
