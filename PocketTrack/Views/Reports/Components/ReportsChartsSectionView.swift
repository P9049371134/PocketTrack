//
//  ReportsChartsSectionView.swift
//  PocketTrack
//
//  Unified Emerald Intelligence visual sections for Stage C Reports:
//  - Cashflow (Income, Expenses, Net recorded cashflow & Equivalent Period Comparison)
//  - Daily & Cumulative Spending interactive charts with scrubbing (linear, zero fake smoothing)
//  - Weekly Spending analysis with explicit Partial / In-Progress labels
//  - Payment Habits (UPI & Cash amounts, shares, transaction counts)
//  - Budget Performance rows + Budgets destination
//  - Deterministic Spending Behaviour Insights
//  - Contextual Explore with Intelligence prompts
//

import Charts
import SwiftUI

// MARK: - Shared Axis Formatter

private enum ReportsChartAxisFormatter {
    static func compactAmount(_ value: Double) -> String {
        if value == 0 { return "0" }
        let absVal = abs(value)
        let prefix = value < 0 ? "-" : ""
        if absVal >= 100_000 {
            return prefix + String(format: "%.1fL", absVal / 100_000.0)
        }
        if absVal >= 1_000 {
            return prefix + String(format: "%.0fk", absVal / 1_000.0)
        }
        return prefix + String(format: "%.0f", absVal)
    }
}

// MARK: - 1. Income, Expenses, Net Recorded Cashflow & Period Comparison

struct ReportsCashflowSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let summary: PeriodReportSummary
    let comparison: PeriodComparisonSnapshot
    let comparisonBuckets: [ComparisonBucket]
    let comparisonGranularity: ComparisonGranularity
    let isPrivacyMasked: Bool

    @State private var showMultiPeriodTrend = false

    private var netCashflow: Decimal {
        summary.totalIncome - summary.totalExpenses
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cashflow")
                        .font(AppTheme.Typography.editorialDisplay)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Recorded personal totals · not a bank balance")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                Spacer(minLength: 8)

                if !isPrivacyMasked && !comparisonBuckets.isEmpty {
                    Button {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            showMultiPeriodTrend.toggle()
                        }
                    } label: {
                        Text(showMultiPeriodTrend ? "Selected" : "Trend")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(Capsule().fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.10)))
                    }
                    .buttonStyle(TactileButtonStyle())
                    .frame(minHeight: 44)
                    .accessibilityLabel(showMultiPeriodTrend ? "Show selected period summary" : "Show multi-period cashflow trend")
                }
            }

            if isPrivacyMasked {
                maskedCashflowSummary
            } else {
                openCashflowMetricsRow

                if showMultiPeriodTrend {
                    multiPeriodComparisonChart
                } else {
                    selectedPeriodBalanceBar
                }

                equivalentPeriodComparisonCallout
            }
        }
    }

    private var openCashflowMetricsRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    FinancialMetricColumn(
                        label: "Income",
                        systemImage: "arrow.down.left",
                        amount: summary.totalIncome,
                        signed: false,
                        colorOverride: AppTheme.positive
                    )
                    FinancialMetricColumn(
                        label: "Expenses",
                        systemImage: "arrow.up.right",
                        amount: summary.totalExpenses,
                        signed: false,
                        colorOverride: AppTheme.textPrimary
                    )
                    FinancialMetricColumn(
                        label: "Net recorded cashflow",
                        amount: netCashflow,
                        signed: true,
                        colorOverride: netCashflow >= .zero ? AppTheme.positive : AppTheme.negative
                    )
                }
            } else {
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    FinancialMetricColumn(
                        label: "Income",
                        systemImage: "arrow.down.left",
                        amount: summary.totalIncome,
                        signed: false,
                        colorOverride: AppTheme.positive
                    )
                    FinancialMetricColumn(
                        label: "Expenses",
                        systemImage: "arrow.up.right",
                        amount: summary.totalExpenses,
                        signed: false,
                        colorOverride: AppTheme.textPrimary
                    )
                    FinancialMetricColumn(
                        label: "Net cashflow",
                        amount: netCashflow,
                        signed: true,
                        colorOverride: netCashflow >= .zero ? AppTheme.positive : AppTheme.negative
                    )
                }
            }
        }
    }

    private var selectedPeriodBalanceBar: some View {
        let incomeVal = max(0, NSDecimalNumber(decimal: summary.totalIncome).doubleValue)
        let expenseVal = max(0, NSDecimalNumber(decimal: summary.totalExpenses).doubleValue)
        let maxVal = max(incomeVal, expenseVal, 1.0)
        let incFraction = incomeVal / maxVal
        let expFraction = expenseVal / maxVal

        return VStack(spacing: 8) {
            comparisonBarRow(title: "Income", amount: summary.totalIncome, fraction: incFraction, tint: AppTheme.positive)
            comparisonBarRow(title: "Expenses", amount: summary.totalExpenses, fraction: expFraction, tint: colorScheme == .dark ? Color(hex: "#64748B") : Color(hex: "#788591"))
        }
        .padding(.vertical, 6)
    }

    private func comparisonBarRow(title: String, amount: Decimal, fraction: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AppTheme.secondarySurface.opacity(0.6))
                    if amount > .zero {
                        Capsule()
                            .fill(tint)
                            .frame(width: max(8, geo.size.width * fraction))
                            .animation(AppMotion.smooth(reduceMotion), value: fraction)
                    }
                }
            }
            .frame(height: 7)
        }
        .accessibilityHidden(true)
    }

    private var multiPeriodComparisonChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(comparisonBuckets) { bucket in
                    BarMark(
                        x: .value("Period", bucket.label),
                        y: .value("Amount", NSDecimalNumber(decimal: bucket.income).doubleValue)
                    )
                    .foregroundStyle(by: .value("Flow", "Income"))
                    .position(by: .value("Flow", "Income"))
                    .cornerRadius(4)

                    BarMark(
                        x: .value("Period", bucket.label),
                        y: .value("Amount", NSDecimalNumber(decimal: bucket.expenses).doubleValue)
                    )
                    .foregroundStyle(by: .value("Flow", "Expenses"))
                    .position(by: .value("Flow", "Expenses"))
                    .cornerRadius(4)
                }
            }
            .chartForegroundStyleScale([
                "Income": AppTheme.positive,
                "Expenses": colorScheme == .dark ? Color(hex: "#64748B") : Color(hex: "#788591")
            ])
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                        .foregroundStyle(AppTheme.ChartTokens.gridLineColor)
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(ReportsChartAxisFormatter.compactAmount(amount))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                }
            }
            .frame(height: 158)
            .accessibilityLabel("Multi-period \(comparisonGranularity.rawValue) income versus expenses chart")
        }
        .padding(.top, 4)
    }

    private var equivalentPeriodComparisonCallout: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
            Image(systemName: comparisonIconName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(comparisonTint)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(comparison.currentLabel) vs \(comparison.previousLabel)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)

                    if comparison.isEquivalentPartialPeriod {
                        Text("Period-to-date")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.10)))
                    }
                }

                Text(comparison.statusDescription)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            if let pct = comparison.percentageChange {
                let sign = comparison.deltaAmount > .zero ? "+" : ""
                Text("\(sign)\(LedgerCalculator.formattedPercentage(pct))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(comparisonTint)
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .strokeBorder(AppTheme.separator.opacity(0.6), lineWidth: 0.6)
        )
        .accessibilityElement(children: .combine)
    }

    private var comparisonIconName: String {
        if comparison.isFuturePeriod || comparison.percentageChange == nil {
            return "calendar.badge.clock"
        }
        if comparison.deltaAmount > .zero {
            return "arrow.up.right"
        } else if comparison.deltaAmount < .zero {
            return "arrow.down.right"
        }
        return "equal"
    }

    private var comparisonTint: Color {
        if comparison.isFuturePeriod || comparison.percentageChange == nil {
            return AppTheme.textSecondary
        }
        if comparison.deltaAmount > .zero {
            return AppTheme.warning
        } else if comparison.deltaAmount < .zero {
            return AppTheme.positive
        }
        return AppTheme.textSecondary
    }

    private var maskedCashflowSummary: some View {
        HStack {
            Image(systemName: "eye.slash")
                .foregroundStyle(AppTheme.textSecondary)
            Text("Income, expenses, and cashflow comparison hidden in Privacy Mode")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .fill(AppTheme.surface.opacity(0.75))
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 2. Daily & Cumulative Spending Charts

struct ReportsDailyCumulativeSection: View {
    enum ChartMode: String, CaseIterable, Identifiable {
        case daily = "Daily"
        case cumulative = "Cumulative"
        var id: String { rawValue }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let dailySeries: [ReportsDailySpendPoint]
    let rangeTitle: String
    let isPrivacyMasked: Bool

    @State private var chartMode: ChartMode = .daily
    @State private var selectedDate: Date?
    @State private var hapticTrigger = 0

    private var inspectedPoint: ReportsDailySpendPoint? {
        guard !isPrivacyMasked, let selectedDate else { return nil }
        let cal = Calendar.current
        return dailySeries.first { cal.isDate($0.date, inSameDayAs: selectedDate) }
    }

    private var hasSpend: Bool {
        dailySeries.contains { $0.dailyAmount > .zero }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chartMode == .daily ? "Daily spending" : "Cumulative spending")
                        .font(AppTheme.Typography.editorialDisplay)
                        .foregroundStyle(AppTheme.textPrimary)

                    if let point = inspectedPoint {
                        let shown = chartMode == .daily ? point.dailyAmount : point.cumulativeAmount
                        let suffix = chartMode == .daily
                            ? " · \(point.transactionCount) \(point.transactionCount == 1 ? "tx" : "txs")"
                            : " running total"
                        Text("\(point.date.formatted(.dateTime.month(.abbreviated).day())) · \(INRFormatter.string(from: shown))\(suffix)")
                            .font(AppTheme.Typography.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.brandEmerald)
                    } else if !isPrivacyMasked && hasSpend {
                        Text(chartMode == .daily
                            ? "Drag across bars to inspect exact daily totals"
                            : "Linear running total through recorded days")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                Spacer(minLength: 8)

                Picker("Chart mode", selection: $chartMode) {
                    ForEach(ChartMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 186)
            }

            if isPrivacyMasked {
                RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                    .fill(AppTheme.surface.opacity(0.75))
                    .frame(height: 164)
                    .overlay {
                        Label("Daily and cumulative charts hidden in Privacy Mode", systemImage: "eye.slash")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.horizontal)
                    }
                    .accessibilityLabel("Spending trend charts hidden in Privacy Mode")
            } else if dailySeries.isEmpty || !hasSpend {
                Text("No personal expenses recorded to plot in \(rangeTitle).")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.vertical, AppTheme.Spacing.md)
            } else {
                let ticks = xAxisTicks(for: dailySeries)

                Chart(dailySeries) { point in
                    if chartMode == .daily {
                        BarMark(
                            x: .value("Date", point.date, unit: .day),
                            y: .value("Spent", point.dailyNumericAmount),
                            width: .ratio(dailySeries.count > 20 ? 0.65 : 0.56)
                        )
                        .cornerRadius(4)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    AppTheme.brandEmerald,
                                    AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.55 : 0.72)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .opacity(inspectedPoint == nil || inspectedPoint?.id == point.id ? 1.0 : 0.34)
                    } else {
                        AreaMark(
                            x: .value("Date", point.date, unit: .day),
                            y: .value("Cumulative", point.cumulativeNumericAmount)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.28 : 0.20),
                                    AppTheme.brandEmerald.opacity(0.02)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Date", point.date, unit: .day),
                            y: .value("Cumulative", point.cumulativeNumericAmount)
                        )
                        .interpolationMethod(.linear)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(AppTheme.brandEmerald)

                        if inspectedPoint?.id == point.id {
                            PointMark(
                                x: .value("Date", point.date, unit: .day),
                                y: .value("Cumulative", point.cumulativeNumericAmount)
                            )
                            .symbolSize(64)
                            .foregroundStyle(AppTheme.brandEmerald)
                        }
                    }

                    if let inspectedPoint, inspectedPoint.id == point.id {
                        RuleMark(x: .value("Selected", point.date, unit: .day))
                            .foregroundStyle(AppTheme.brandEmerald.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartXAxis {
                    AxisMarks(values: ticks) { value in
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(date.formatted(.dateTime.month(.abbreviated).day()))
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                            .foregroundStyle(AppTheme.ChartTokens.gridLineColor)
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(ReportsChartAxisFormatter.compactAmount(amount))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                    }
                }
                .chartXSelection(value: $selectedDate)
                .frame(height: 176)
                .animation(AppMotion.smooth(reduceMotion, duration: 0.28), value: chartMode)
                .animation(AppMotion.smooth(reduceMotion, duration: 0.25), value: dailySeries.last?.cumulativeAmount ?? .zero)
                .onChange(of: inspectedPoint?.id) { oldVal, newVal in
                    if newVal != nil && newVal != oldVal {
                        hapticTrigger += 1
                    }
                }
                .sensoryFeedback(.selection, trigger: hapticTrigger) { _, _ in
                    AppAppearanceSettings.shared.hapticsEnabled
                }
                .accessibilityLabel("\(chartMode.rawValue) spending chart for \(rangeTitle)")
            }
        }
    }

    private func xAxisTicks(for points: [ReportsDailySpendPoint]) -> [Date] {
        guard let first = points.first?.date, let last = points.last?.date else { return [] }
        if points.count <= 3 { return points.map(\.date) }
        let mid = points[points.count / 2].date
        return [first, mid, last]
    }
}

// MARK: - 3. Weekly Spending Analysis

struct ReportsWeeklySpendingSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let weeklyBuckets: [WeeklySpendBucket]
    let isPrivacyMasked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Weekly breakdown")
                    .font(AppTheme.Typography.editorialDisplay)
                    .foregroundStyle(AppTheme.textPrimary)
                Text("Boundary-accurate weeks · Partial periods labeled")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            if isPrivacyMasked {
                RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                    .fill(AppTheme.surface.opacity(0.75))
                    .frame(height: 92)
                    .overlay {
                        Label("Weekly spending breakdown hidden", systemImage: "eye.slash")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
            } else if weeklyBuckets.isEmpty || !weeklyBuckets.contains(where: { $0.totalSpent > .zero }) {
                Text("No weekly expense activity recorded in this period.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                Chart(weeklyBuckets) { bucket in
                    BarMark(
                        x: .value("Week", bucket.label),
                        y: .value("Spent", bucket.numericTotal),
                        width: .ratio(0.48)
                    )
                    .cornerRadius(5)
                    .foregroundStyle(
                        bucket.isPartialWeek || bucket.isInProgress
                            ? AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.56 : 0.65)
                            : AppTheme.brandEmerald
                    )
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                            .foregroundStyle(AppTheme.ChartTokens.gridLineColor)
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(ReportsChartAxisFormatter.compactAmount(amount))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                    }
                }
                .frame(height: 144)
                .animation(AppMotion.smooth(reduceMotion), value: weeklyBuckets.map(\.totalSpent))

                VStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(weeklyBuckets) { bucket in
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text(bucket.rangeLabel)
                                .font(AppTheme.Typography.rowTitle)
                                .foregroundStyle(AppTheme.textPrimary)

                            if let badge = bucket.badgeText {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(AppTheme.secondarySurface))
                            }

                            Spacer(minLength: 8)

                            AmountText(
                                amount: bucket.totalSpent,
                                colorOverride: AppTheme.textPrimary,
                                font: .subheadline.weight(.semibold)
                            )
                        }
                        .accessibilityElement(children: .combine)

                        if bucket.id != weeklyBuckets.last?.id {
                            Divider()
                                .overlay(AppTheme.separator.opacity(0.5))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 4. Payment Habits (UPI & Cash)

struct ReportsPaymentHabitsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let habits: PaymentHabitsSnapshot
    let isPrivacyMasked: Bool

    private var totalExpenses: Decimal {
        habits.upi.expenseAmount + habits.cash.expenseAmount
    }

    private var hasIncome: Bool {
        habits.upi.incomeAmount + habits.cash.incomeAmount > .zero
    }

    var body: some View {
        let upiDouble = NSDecimalNumber(decimal: habits.upi.expenseAmount).doubleValue
        let cashDouble = NSDecimalNumber(decimal: habits.cash.expenseAmount).doubleValue
        let totalDouble = max(upiDouble + cashDouble, 0.0)
        let upiFraction = totalDouble > 0 ? upiDouble / totalDouble : 0.0
        let cashBarColor = colorScheme == .dark ? Color(hex: "#64748B") : Color(hex: "#94A3B8")

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Payment habits")
                .font(AppTheme.Typography.editorialDisplay)
                .foregroundStyle(AppTheme.textPrimary)

            if isPrivacyMasked {
                Text("UPI and Cash payment proportions are hidden in Privacy Mode.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else if totalExpenses <= .zero && !hasIncome {
                Text("UPI and Cash payment distribution will appear once personal transactions are recorded.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                if totalExpenses > .zero {
                    GeometryReader { geo in
                        HStack(spacing: 3) {
                            if upiDouble > 0 {
                                Capsule()
                                    .fill(AppTheme.brandEmerald)
                                    .frame(width: max(8, (geo.size.width - (cashDouble > 0 ? 3 : 0)) * upiFraction))
                            }
                            if cashDouble > 0 {
                                Capsule()
                                    .fill(cashBarColor)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .frame(height: 8)
                    .animation(AppMotion.smooth(reduceMotion), value: upiFraction)
                    .accessibilityHidden(true)

                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                            railDetailColumn(stat: habits.upi, tint: AppTheme.brandEmerald)
                            railDetailColumn(stat: habits.cash, tint: cashBarColor)
                        }
                    } else {
                        HStack(alignment: .top, spacing: AppTheme.Spacing.lg) {
                            railDetailColumn(stat: habits.upi, tint: AppTheme.brandEmerald)
                            railDetailColumn(stat: habits.cash, tint: cashBarColor)
                        }
                    }
                }

                if hasIncome {
                    Divider()
                        .overlay(AppTheme.separator.opacity(0.6))

                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Income received")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text("UPI \(INRFormatter.string(from: habits.upi.incomeAmount)) (\(LedgerCalculator.formattedPercentage(habits.upi.incomePercentage))) · Cash \(INRFormatter.string(from: habits.cash.incomeAmount)) (\(LedgerCalculator.formattedPercentage(habits.cash.incomePercentage)))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AppTheme.positive)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func railDetailColumn(stat: PaymentRailStat, tint: Color) -> some View {
        let txWord = stat.expenseCount == 1 ? "expense" : "expenses"

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)

                Text(stat.method.displayName)
                    .font(AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.textSecondary)

                Text(LedgerCalculator.formattedPercentage(stat.expensePercentage))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
            }

            AmountText(
                amount: stat.expenseAmount,
                colorOverride: AppTheme.textPrimary,
                font: AppTheme.Typography.primaryMetric
            )

            Text("\(stat.expenseCount) \(txWord)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 5. Budget Performance

struct ReportsBudgetPerformanceSection: View {
    let evaluations: [BudgetEvaluation]
    let monthAnchor: Date
    let isPrivacyMasked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Budget performance")
                        .font(AppTheme.Typography.editorialDisplay)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(monthAnchor.formatted(.dateTime.month(.wide).year()))
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                Spacer(minLength: 8)

                NavigationLink {
                    BudgetView(initialMonth: monthAnchor)
                } label: {
                    Text(evaluations.isEmpty ? "Set budgets" : "Manage")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .frame(minHeight: 44)
                }
            }

            if evaluations.isEmpty {
                Text("No budgets configured for \(monthAnchor.formatted(.dateTime.month(.wide).year())).")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    ForEach(evaluations) { evaluation in
                        QuietBudgetProgressRow(
                            evaluation: evaluation,
                            isPrivacyMasked: isPrivacyMasked
                        )
                        if evaluation.id != evaluations.last?.id {
                            Divider()
                                .overlay(AppTheme.separator.opacity(0.6))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 6. Deterministic Spending Behaviour Intelligence

struct ReportsInsightsSection: View {
    let insights: SpendingBehaviourInsights
    let budgetEvaluations: [BudgetEvaluation]
    let isPrivacyMasked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Spending behaviour")
                    .font(AppTheme.Typography.editorialDisplay)
                    .foregroundStyle(AppTheme.textPrimary)
                Text("Deterministic analysis computed on-device")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            if isPrivacyMasked {
                Text("Deterministic spending insights are hidden in Privacy Mode.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                if let note = insights.insufficientDataNote {
                    InlineNoticeView(message: note, tone: .info)
                }

                VStack(spacing: AppTheme.Spacing.sm) {
                    if let topCat = insights.highestCategory {
                        insightRow(
                            icon: "chart.pie.fill",
                            title: "Highest category",
                            value: "\(topCat.name) · \(INRFormatter.string(from: topCat.totalSpent)) (\(LedgerCalculator.formattedPercentage(topCat.percentageOfTotal)))"
                        )
                    }

                    if let peakDay = insights.highestSpendingDay {
                        insightRow(
                            icon: "flame.fill",
                            title: "Peak spending day",
                            value: "\(peakDay.date.formatted(.dateTime.month(.abbreviated).day())) · \(INRFormatter.string(from: peakDay.dailyAmount))"
                        )
                    }

                    if insights.elapsedDayCount > 0 {
                        insightRow(
                            icon: "speedometer",
                            title: "Average daily spend",
                            value: "\(INRFormatter.string(from: insights.averageDailySpend)) across \(insights.elapsedDayCount) \(insights.elapsedDayCount == 1 ? "day" : "days")"
                        )
                    }

                    if insights.completedDayCount > 0 {
                        insightRow(
                            icon: "leaf.fill",
                            title: "Completed no-spend days",
                            value: "\(insights.noSpendDaysCount) of \(insights.completedDayCount)"
                        )
                    }

                    if insights.weekdayVsWeekend.hasSufficientData {
                        insightRow(
                            icon: "calendar",
                            title: "Weekly rhythm",
                            value: weekdayWeekendPatternText(insights.weekdayVsWeekend)
                        )
                    }

                    if let rail = insights.mostUsedPaymentMethod {
                        let txWord = rail.expenseCount == 1 ? "expense" : "expenses"
                        insightRow(
                            icon: rail.method.systemImage,
                            title: "Primary payment method",
                            value: "\(rail.method.displayName) · \(rail.expenseCount) \(txWord) (\(INRFormatter.string(from: rail.expenseAmount)))"
                        )
                    }

                    if !budgetEvaluations.isEmpty {
                        insightRow(
                            icon: "target",
                            title: "Budget status",
                            value: budgetStatusText(budgetEvaluations)
                        )
                    }

                    insightRow(
                        icon: "arrow.left.arrow.right",
                        title: "Period comparison",
                        value: insights.periodComparison.statusDescription
                    )
                }
            }
        }
    }

    private func weekdayWeekendPatternText(_ wk: WeekdayWeekendSummary) -> String {
        if wk.weekendDailyAverage > wk.weekdayDailyAverage {
            return "Weekends average \(INRFormatter.string(from: wk.weekendDailyAverage))/day vs \(INRFormatter.string(from: wk.weekdayDailyAverage))/day weekdays"
        } else if wk.weekdayDailyAverage > wk.weekendDailyAverage {
            return "Weekdays average \(INRFormatter.string(from: wk.weekdayDailyAverage))/day vs \(INRFormatter.string(from: wk.weekendDailyAverage))/day weekends"
        }
        return "Balanced at \(INRFormatter.string(from: wk.weekdayDailyAverage))/day across weekdays & weekends"
    }

    private func budgetStatusText(_ evaluations: [BudgetEvaluation]) -> String {
        let exceeded = evaluations.filter { $0.alertState == .exceeded100 }.count
        let near = evaluations.filter { $0.alertState == .warning80 }.count
        if exceeded > 0 {
            return "\(exceeded) \(exceeded == 1 ? "budget" : "budgets") over limit"
        } else if near > 0 {
            return "\(near) \(near == 1 ? "budget" : "budgets") near 80% threshold"
        } else if let overall = evaluations.first(where: { $0.kind == .overall }) ?? evaluations.first {
            return "\(overall.title) at \(LedgerCalculator.formattedPercentage(overall.usagePercentage))"
        }
        return "All budgets within limit"
    }

    private func insightRow(icon: String, title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.brandEmerald)
                .frame(width: 24, height: 24)
                .background(Circle().fill(AppTheme.brandEmerald.opacity(0.12)))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
                Text(value)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(AppTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)
        }
        .padding(AppTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                .strokeBorder(AppTheme.separator.opacity(0.55), lineWidth: 0.55)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 7. Explore with Intelligence

struct ReportsExploreIntelligenceSection: View {
    @Environment(\.colorScheme) private var colorScheme

    let range: DateRangeWindow
    let selectedCategoryName: String?
    var isPrivacyMasked: Bool = false
    let onSelectPrompt: (String) -> Void

    static func promptItems(
        range: DateRangeWindow,
        selectedCategoryName: String?,
        isPrivacyMasked: Bool
    ) -> [(title: String, prompt: String)] {
        let rangeDesc = "\(range.title) (\(range.start.formatted(.dateTime.year().month(.abbreviated).day())) to \(range.displayEnd.formatted(.dateTime.year().month(.abbreviated).day())))"
        let effectiveCategory = isPrivacyMasked ? nil : selectedCategoryName
        let categoryClause = effectiveCategory.map { " focusing especially on \($0)" } ?? ""

        return [
            (
                "Why did I spend more this period?",
                "Why did my personal spending change during \(rangeDesc)\(categoryClause)? Compare against my previous equivalent period."
            ),
            (
                "Where can I reduce my expenses?",
                "Based on \(rangeDesc)\(categoryClause), where are the clearest opportunities to reduce my personal expenses?"
            ),
            (
                "Analyze my weekend spending",
                "Analyze my weekday versus weekend personal spending pattern for \(rangeDesc)\(categoryClause)."
            ),
            (
                "Help me improve my spending habits",
                "Review my spending rhythm and payment habits across \(rangeDesc)\(categoryClause) and suggest practical improvements."
            ),
            (
                "Create a savings plan based on this period",
                "Create a realistic personal savings plan grounded in my recorded income and expenses during \(rangeDesc)\(categoryClause)."
            )
        ]
    }

    private var prompts: [(title: String, prompt: String)] {
        Self.promptItems(
            range: range,
            selectedCategoryName: selectedCategoryName,
            isPrivacyMasked: isPrivacyMasked
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Explore with Intelligence", systemImage: "sparkles")
                    .font(AppTheme.Typography.editorialDisplay)
                    .foregroundStyle(AppTheme.textPrimary)

                Text({
                    if isPrivacyMasked {
                        return "Passes \(range.title) date context into PocketTrack Intelligence. No model loads until you send."
                    }
                    if let selectedCategoryName {
                        return "Passes \(range.title) and \(selectedCategoryName) into PocketTrack Intelligence. No model loads until you send."
                    }
                    return "Passes \(range.title) date context into PocketTrack Intelligence. No model loads until you send."
                }())
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: AppTheme.Spacing.sm) {
                ForEach(Array(prompts.enumerated()), id: \.offset) { index, item in
                    Button {
                        onSelectPrompt(item.prompt)
                    } label: {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Text(String(format: "%02d", index + 1))
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(AppTheme.brandEmerald)

                            Text(item.title)
                                .font(AppTheme.Typography.rowTitle)
                                .foregroundStyle(AppTheme.textPrimary)
                                .multilineTextAlignment(.leading)

                            Spacer(minLength: 8)

                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.vertical, 12)
                        .frame(minHeight: 46)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                                .fill(AppTheme.surface.opacity(colorScheme == .dark ? 0.92 : 1.0))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                                .strokeBorder(AppTheme.separator.opacity(0.65), lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(TactileButtonStyle())
                }
            }
        }
    }
}
