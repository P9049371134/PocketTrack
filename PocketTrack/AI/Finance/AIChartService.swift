//
//  AIChartService.swift
//  PocketTrack
//
//  Deterministic Swift Charts specification builder. Every chart point is
//  sourced exclusively from verified deterministic service results (never from
//  ungrounded LLM numbers).
//

import Foundation

nonisolated enum AIChartService {
    static func buildCategoryBreakdownChart(
        from queryResult: AIFinancialSnapshotQueryResult,
        preferredKind: AIChartKind = .bar,
        title: String? = nil
    ) -> AIChartSpec {
        let topCategories = queryResult.categoryBreakdown
        let points = topCategories.enumerated().map { idx, cat in
            AIChartPoint(
                label: cat.name,
                series: "Spent",
                value: cat.totalSpent,
                sortIndex: idx,
                colorHex: cat.colorHex,
                isProjected: false
            )
        }

        let resolvedKind: AIChartKind = (preferredKind == .donut || preferredKind == .bar) ? preferredKind : .bar
        let datasetKey = canonicalKey(scope: "category_breakdown", period: "\(queryResult.startISO)_\(queryResult.endISO)", extra: queryResult.requestedFiltersSummary, points: points)
        return AIChartSpec(
            sourceResultID: queryResult.resultID,
            canonicalDatasetKey: datasetKey,
            dataClassification: .recordedActual,
            title: title ?? "Spending by Category",
            subtitle: queryResult.periodLabel,
            kind: resolvedKind,
            valueUnit: "INR",
            points: points,
            emptyReason: points.isEmpty ? "No personal expenses recorded in \(queryResult.periodLabel)." : nil
        )
    }

    static func buildMonthlyComparisonChart(
        from comparison: AIPeriodComparisonResult
    ) -> AIChartSpec {
        var points: [AIChartPoint] = [
            AIChartPoint(label: comparison.comparisonLabel, series: "Income", value: comparison.comparisonIncome, sortIndex: 0, colorHex: "#0C8655"),
            AIChartPoint(label: comparison.comparisonLabel, series: "Expenses", value: comparison.comparisonExpenses, sortIndex: 1, colorHex: "#DC2626"),
            AIChartPoint(label: comparison.primaryLabel, series: "Income", value: comparison.primaryIncome, sortIndex: 2, colorHex: "#0C8655"),
            AIChartPoint(label: comparison.primaryLabel, series: "Expenses", value: comparison.primaryExpenses, sortIndex: 3, colorHex: "#DC2626")
        ]
        if comparison.comparisonIncome == .zero && comparison.comparisonExpenses == .zero && comparison.primaryIncome == .zero && comparison.primaryExpenses == .zero {
            points = []
        }

        let datasetKey = canonicalKey(scope: "period_comparison", period: "\(comparison.comparisonLabel)_vs_\(comparison.primaryLabel)", extra: "", points: points)
        return AIChartSpec(
            sourceResultID: comparison.resultID,
            canonicalDatasetKey: datasetKey,
            dataClassification: .recordedActual,
            title: "Period Comparison",
            subtitle: "\(comparison.comparisonLabel) vs \(comparison.primaryLabel)",
            kind: .comparison,
            valueUnit: "INR",
            points: points,
            emptyReason: points.isEmpty ? "No personal transactions found in either period." : nil
        )
    }

    static func buildCashflowTrendChart(
        from analysis: AIFinancialAnalysisReport,
        preferredKind: AIChartKind = .area
    ) -> AIChartSpec {
        var points: [AIChartPoint] = []
        var idx = 0
        for item in analysis.monthlySeries {
            points.append(
                AIChartPoint(
                    label: item.monthLabel,
                    series: "Income",
                    value: item.income,
                    sortIndex: idx,
                    colorHex: "#0C8655",
                    isProjected: false
                )
            )
            idx += 1
            points.append(
                AIChartPoint(
                    label: item.monthLabel,
                    series: "Expenses",
                    value: item.expenses,
                    sortIndex: idx,
                    colorHex: "#DC2626",
                    isProjected: false
                )
            )
            idx += 1
        }

        let hasAnyData = analysis.monthlySeries.contains { $0.income > .zero || $0.expenses > .zero }
        let kind: AIChartKind = (preferredKind == .line || preferredKind == .area || preferredKind == .bar) ? preferredKind : .area
        let datasetKey = canonicalKey(scope: "cashflow_trend", period: "last_\(analysis.monthsAnalyzed)m", extra: "", points: points)
        return AIChartSpec(
            sourceResultID: analysis.resultID,
            canonicalDatasetKey: datasetKey,
            dataClassification: .recordedActual,
            title: "Income vs Expenses Trend",
            subtitle: "Last \(analysis.monthsAnalyzed) Months",
            kind: kind,
            valueUnit: "INR",
            points: hasAnyData ? points : [],
            emptyReason: hasAnyData ? nil : "No recorded monthly cashflow available yet."
        )
    }

    static func buildForecastChart(from report: AIForecastReport) -> AIChartSpec {
        var points: [AIChartPoint] = []
        var idx = 0

        for hist in report.historicalPoints {
            points.append(
                AIChartPoint(
                    label: hist.monthLabel,
                    series: "Actual",
                    value: hist.expenses,
                    sortIndex: idx,
                    colorHex: "#2563EB",
                    isProjected: false
                )
            )
            idx += 1
        }

        for proj in report.projectedMonths {
            points.append(
                AIChartPoint(
                    label: proj.monthLabel,
                    series: "Projected",
                    value: proj.expectedExpense,
                    lowerBound: proj.conservativeExpense,
                    upperBound: proj.higherExpense,
                    sortIndex: idx,
                    colorHex: "#0C8655",
                    isProjected: true
                )
            )
            idx += 1
        }

        let datasetKey = canonicalKey(scope: "forecast", period: "h\(report.horizonMonths)", extra: report.categoryFilter ?? "", points: points)
        return AIChartSpec(
            sourceResultID: report.resultID,
            canonicalDatasetKey: datasetKey,
            dataClassification: .projectedForecast,
            title: report.categoryFilter.map { "\($0) Forecast" } ?? "Expense Forecast",
            subtitle: "\(report.horizonMonths)-Month Projection (\(report.confidenceLabel))",
            kind: .forecast,
            valueUnit: "INR",
            points: points,
            emptyReason: points.isEmpty ? "Insufficient history to render forecast." : nil
        )
    }

    static func buildBudgetProgressChart(from queryResult: AIFinancialSnapshotQueryResult) -> AIChartSpec {
        var points: [AIChartPoint] = []
        var idx = 0
        for budget in queryResult.budgetStatuses {
            points.append(
                AIChartPoint(label: budget.title, series: "Spent", value: budget.spent, sortIndex: idx, colorHex: "#DC2626")
            )
            idx += 1
            points.append(
                AIChartPoint(label: budget.title, series: "Limit", value: budget.limit, sortIndex: idx, colorHex: "#2563EB")
            )
            idx += 1
        }
        let datasetKey = canonicalKey(scope: "budget_usage", period: "\(queryResult.startISO)_\(queryResult.endISO)", extra: "", points: points)
        return AIChartSpec(
            sourceResultID: queryResult.resultID,
            canonicalDatasetKey: datasetKey,
            dataClassification: .recordedActual,
            title: "Budget Usage Overview",
            subtitle: queryResult.periodLabel,
            kind: .comparison,
            valueUnit: "INR",
            points: points,
            emptyReason: points.isEmpty ? "No monthly budgets configured yet." : nil
        )
    }

    static func buildPlanScenarioChart(from plan: AIPlanGoal) -> AIChartSpec {
        var points: [AIChartPoint] = []
        var idx = 0
        for scenario in plan.scenarios {
            let shortName = scenario.title.components(separatedBy: " (").first ?? scenario.title
            points.append(
                AIChartPoint(
                    label: shortName,
                    series: "Required/mo",
                    value: max(.zero, scenario.monthlyRequiredSaving),
                    sortIndex: idx,
                    colorHex: "#2563EB"
                )
            )
            idx += 1
            let effectiveSurplus = max(.zero, scenario.monthlySurplusAfterGoal)
            points.append(
                AIChartPoint(
                    label: shortName,
                    series: "Post-Goal Surplus",
                    value: effectiveSurplus,
                    sortIndex: idx,
                    colorHex: "#0C8655"
                )
            )
            idx += 1
        }

        let datasetKey = canonicalKey(scope: "plan_scenarios", period: "h\(plan.horizonMonths)", extra: plan.title, points: points)
        return AIChartSpec(
            sourceResultID: plan.id,
            canonicalDatasetKey: datasetKey,
            dataClassification: .scenarioPlan,
            title: "\(plan.title) — Scenario Comparison",
            subtitle: "Target \(INRFormatter.string(from: plan.targetAmount)) over \(plan.horizonMonths) mo",
            kind: .comparison,
            valueUnit: "INR",
            points: points,
            emptyReason: points.isEmpty ? "No scenarios available to chart." : nil
        )
    }

    /// Re-renders an existing verified chart in another presentation format (e.g., bar <-> donut, line <-> area)
    /// while preserving all underlying verified dataset points, sourceResultID, and dataClassification (P7.1-08).
    static func transformChartPresentation(
        from existing: AIChartSpec,
        to targetKind: AIChartKind
    ) -> AIChartSpec? {
        guard !existing.points.isEmpty else { return nil }
        switch (existing.kind, targetKind) {
        case (.bar, .donut), (.donut, .bar), (.line, .area), (.area, .line), (.line, .bar), (.area, .bar):
            break
        default:
            return nil
        }

        let transformedPoints = existing.points.map { pt in
            AIChartPoint(
                label: pt.label,
                series: pt.series,
                value: pt.value,
                lowerBound: pt.lowerBound,
                upperBound: pt.upperBound,
                sortIndex: pt.sortIndex,
                colorHex: pt.colorHex,
                isProjected: pt.isProjected
            )
        }
        return AIChartSpec(
            sourceResultID: existing.sourceResultID,
            canonicalDatasetKey: existing.canonicalDatasetKey,
            dataClassification: existing.dataClassification,
            title: existing.title,
            subtitle: existing.subtitle,
            kind: targetKind,
            valueUnit: existing.valueUnit,
            points: transformedPoints,
            emptyReason: existing.emptyReason
        )
    }

    private static func canonicalKey(
        scope: String,
        period: String,
        extra: String,
        points: [AIChartPoint]
    ) -> String {
        let pts = points.map { "\($0.label)=\($0.series):\($0.value)" }.joined(separator: ";")
        return "\(scope)|\(period)|\(extra)|\(pts)"
    }
}
