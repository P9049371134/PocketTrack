//
//  FinancialForecastService.swift
//  PocketTrack
//
//  Deterministic multi-horizon expense & cashflow projection engine using a
//  common active observation window (preserving genuine ₹0 income months, P6-10)
//  and clearly distinguishing completed months from the current partial month.
//

import Foundation
import SwiftData

nonisolated struct AIForecastMonthProjection: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let monthLabel: String
    let monthISO: String
    let expectedExpense: Decimal
    let conservativeExpense: Decimal
    let higherExpense: Decimal
    let expectedIncome: Decimal
    let expectedNetCashflow: Decimal
}

nonisolated struct AIForecastReport: Codable, Equatable, Sendable {
    let resultID: UUID
    let horizonMonths: Int
    let categoryFilter: String?
    let methodology: String
    let sampleMonthCount: Int
    let completedSampleMonthCount: Int
    let includesCurrentPartialMonth: Bool
    let confidenceLabel: String
    let historicalPoints: [AIMonthlyCashflowPoint]
    let projectedMonths: [AIForecastMonthProjection]
    let assumptions: [String]
}

@MainActor
enum FinancialForecastService {
    static func forecastSpending(
        in context: ModelContext,
        horizonMonths: Int = 3,
        categoryNameFilter: String? = nil,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> AIForecastReport {
        let clampedHorizon = max(1, min(6, horizonMonths))
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())

        var historical: [AIMonthlyCashflowPoint] = []
        for offset in stride(from: -5, through: 0, by: 1) {
            let anchor = LedgerCalculator.shiftedAnchorDate(referenceDate, for: .monthly, offset: offset, calendar: calendar)
            let range = LedgerCalculator.dateRange(for: .monthly, anchorDate: anchor, calendar: calendar)
            var monthTx = LedgerCalculator.personalTransactions(in: allTransactions, within: range)
            if let catFilter = categoryNameFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !catFilter.isEmpty {
                monthTx = monthTx.filter {
                    ($0.category?.name ?? "").localizedCaseInsensitiveContains(catFilter)
                }
            }
            let summary = LedgerCalculator.reportSummary(from: monthTx, within: range)
            let comps = calendar.dateComponents([.year, .month], from: range.start)
            let iso = String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)
            let label = range.start.formatted(.dateTime.month(.abbreviated).year(.twoDigits))

            historical.append(
                AIMonthlyCashflowPoint(
                    id: iso,
                    monthLabel: label,
                    monthISO: iso,
                    income: summary.totalIncome,
                    expenses: summary.totalExpenses,
                    netSavings: summary.netSavings,
                    expenseCount: summary.expenseCount
                )
            )
        }

        // Drop ONLY leading months before first activity; retain interior zero-spend or zero-income months (P6-10).
        let activeHistory = Array(historical.drop { $0.expenseCount == 0 && $0.income == .zero })

        // Distinguish completed historical months vs incomplete current month.
        let currentDay = calendar.component(.day, from: referenceDate)
        let daysInCurrentMonth = calendar.range(of: .day, in: .month, for: referenceDate)?.count ?? 30
        let currentMonthIsPartial = currentDay < daysInCurrentMonth

        let baselineWindow: [AIMonthlyCashflowPoint]
        let includesPartialCurrentInBaseline: Bool
        if currentMonthIsPartial && activeHistory.count >= 3 {
            // Prefer complete prior months when >= 2 completed months precede an incomplete current month.
            baselineWindow = Array(activeHistory.dropLast())
            includesPartialCurrentInBaseline = false
        } else {
            baselineWindow = activeHistory
            includesPartialCurrentInBaseline = currentMonthIsPartial && !activeHistory.isEmpty
        }

        let expenseSeries = baselineWindow.map(\.expenses)
        let incomeSeries = baselineWindow.map(\.income)

        let baselineExpense: Decimal
        let spreadFactor: Decimal
        if expenseSeries.isEmpty {
            baselineExpense = .zero
            spreadFactor = Decimal(string: "0.20")!
        } else {
            var weightedSum = Decimal.zero
            var weightTotal = Decimal.zero
            for (idx, val) in expenseSeries.enumerated() {
                let w = Decimal(idx + 1)
                weightedSum += val * w
                weightTotal += w
            }
            baselineExpense = LedgerCalculator.roundDecimal(weightedSum / max(1, weightTotal), scale: 2)

            let mean = expenseSeries.reduce(.zero, +) / Decimal(expenseSeries.count)
            let maxDev = expenseSeries.map { FinancialQueryService.absDecimal($0 - mean) }.max() ?? .zero
            let relVol = mean > .zero ? min(Decimal(string: "0.35")!, max(Decimal(string: "0.10")!, maxDev / mean)) : Decimal(string: "0.20")!
            spreadFactor = LedgerCalculator.roundDecimal(relVol, scale: 2)
        }

        // Common observation window includes genuine ₹0 income months rather than inflating average income (P6-10).
        let avgIncome: Decimal = incomeSeries.isEmpty
            ? .zero
            : LedgerCalculator.roundDecimal(incomeSeries.reduce(.zero, +) / Decimal(incomeSeries.count), scale: 2)

        var monthlySlope: Decimal = .zero
        if expenseSeries.count >= 3, let first = expenseSeries.first, let last = expenseSeries.last {
            let rawSlope = (last - first) / Decimal(expenseSeries.count - 1)
            monthlySlope = LedgerCalculator.roundDecimal(rawSlope * Decimal(string: "0.35")!, scale: 2)
        }

        var projections: [AIForecastMonthProjection] = []
        for step in 1...clampedHorizon {
            let futureDate = LedgerCalculator.shiftedAnchorDate(referenceDate, for: .monthly, offset: step, calendar: calendar)
            let comps = calendar.dateComponents([.year, .month], from: futureDate)
            let iso = String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)
            let label = futureDate.formatted(.dateTime.month(.abbreviated).year(.twoDigits))

            let expected = max(.zero, LedgerCalculator.roundDecimal(baselineExpense + monthlySlope * Decimal(step), scale: 2))
            let conservative = max(.zero, LedgerCalculator.roundDecimal(expected * (Decimal(1) - spreadFactor), scale: 2))
            let higher = max(expected, LedgerCalculator.roundDecimal(expected * (Decimal(1) + spreadFactor), scale: 2))

            projections.append(
                AIForecastMonthProjection(
                    id: iso,
                    monthLabel: label,
                    monthISO: iso,
                    expectedExpense: expected,
                    conservativeExpense: conservative,
                    higherExpense: higher,
                    expectedIncome: avgIncome,
                    expectedNetCashflow: avgIncome - expected
                )
            )
        }

        let confidence: String
        if baselineWindow.count >= 4 {
            confidence = "Moderate (based on \(baselineWindow.count) observation months)"
        } else if baselineWindow.count >= 2 {
            confidence = "Low-to-Moderate (based on \(baselineWindow.count) observation months)"
        } else {
            confidence = "Low (fewer than 2 months of recorded history)"
        }

        var assumptions = [
            "Projections reflect recorded personal cashflow across a common \(baselineWindow.count)-month window (excluding friend ledger transfers).",
            "Income average includes zero-income months within the observation window (\(baselineWindow.filter { $0.income == .zero }.count) zero-income month(s)).",
            "Conservative and higher-expense bands reflect +/- \(LedgerCalculator.formattedPercentage(spreadFactor * Decimal(100))) variance."
        ]
        if includesPartialCurrentInBaseline {
            assumptions.append("Current month is still in progress (day \(currentDay)/\(daysInCurrentMonth)), so baseline averages include partial-month activity.")
        } else if currentMonthIsPartial && !activeHistory.isEmpty {
            assumptions.append("Current in-progress month (day \(currentDay)/\(daysInCurrentMonth)) was excluded from the baseline denominator to avoid partial-month downward bias.")
        }

        return AIForecastReport(
            resultID: UUID(),
            horizonMonths: clampedHorizon,
            categoryFilter: categoryNameFilter,
            methodology: "Recency-weighted average over common active window with dampened trend slope",
            sampleMonthCount: activeHistory.count,
            completedSampleMonthCount: baselineWindow.count,
            includesCurrentPartialMonth: includesPartialCurrentInBaseline,
            confidenceLabel: confidence,
            historicalPoints: activeHistory,
            projectedMonths: projections,
            assumptions: assumptions
        )
    }
}
