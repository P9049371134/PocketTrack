//
//  FinancialAnalysisService.swift
//  PocketTrack
//
//  Deterministic analytics engine computing monthly cashflow series,
//  category concentration, weekend vs weekday spending patterns, robust
//  statistical outlier detection (median/MAD/IQR), and inferred recurring charges.
//

import Foundation
import SwiftData

nonisolated struct AIMonthlyCashflowPoint: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let monthLabel: String
    let monthISO: String
    let income: Decimal
    let expenses: Decimal
    let netSavings: Decimal
    let expenseCount: Int
}

nonisolated struct AISpendingAnomaly: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let dateISO: String
    let amount: Decimal
    let categoryName: String
    let noteSummary: String
    let baselineMedian: Decimal
    let ratioToMedian: Decimal
    let reason: String
}

nonisolated struct AIInferredRecurringCharge: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let label: String
    let categoryName: String
    let typicalAmount: Decimal
    let occurrenceCount: Int
    let averageIntervalDays: Int
    let isExplicitlyInferredNote: String
}

nonisolated struct AIFinancialAnalysisReport: Codable, Equatable, Sendable {
    let resultID: UUID
    let monthsAnalyzed: Int
    let hasSufficientHistory: Bool
    let dataSufficiencyNote: String
    let monthlySeries: [AIMonthlyCashflowPoint]
    let totalPeriodIncome: Decimal
    let totalPeriodExpenses: Decimal
    let overallSavingsRatePercent: Decimal
    let topCategorySharePercent: Decimal
    let topCategoryName: String?
    let weekdayAverageSpendPerTx: Decimal
    let weekendAverageSpendPerTx: Decimal
    let weekdayTotalSpend: Decimal
    let weekendTotalSpend: Decimal
    let anomalies: [AISpendingAnomaly]
    let inferredRecurringCharges: [AIInferredRecurringCharge]
    let observations: [String]
}

@MainActor
enum FinancialAnalysisService {
    static func analyzeSpendingHistory(
        in context: ModelContext,
        monthsBack: Int = 6,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> AIFinancialAnalysisReport {
        let clampedMonths = max(1, min(12, monthsBack))
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())

        var monthlySeries: [AIMonthlyCashflowPoint] = []
        var periodTransactions: [Transaction] = []

        for offset in stride(from: -(clampedMonths - 1), through: 0, by: 1) {
            let anchor = LedgerCalculator.shiftedAnchorDate(referenceDate, for: .monthly, offset: offset, calendar: calendar)
            let range = LedgerCalculator.dateRange(for: .monthly, anchorDate: anchor, calendar: calendar)
            let monthPersonal = LedgerCalculator.personalTransactions(in: allTransactions, within: range)
            periodTransactions.append(contentsOf: monthPersonal)

            let summary = LedgerCalculator.reportSummary(from: monthPersonal, within: range)
            let comps = calendar.dateComponents([.year, .month], from: range.start)
            let monthISO = String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)
            let label = range.start.formatted(.dateTime.month(.abbreviated).year(.twoDigits))

            monthlySeries.append(
                AIMonthlyCashflowPoint(
                    id: monthISO,
                    monthLabel: label,
                    monthISO: monthISO,
                    income: summary.totalIncome,
                    expenses: summary.totalExpenses,
                    netSavings: summary.netSavings,
                    expenseCount: summary.expenseCount
                )
            )
        }

        let expenses = periodTransactions.filter { $0.type == .expense }
        let totalIncome = periodTransactions.filter { $0.type == .income }.reduce(Decimal.zero) { $0 + $1.amount }
        let totalExpenses = expenses.reduce(Decimal.zero) { $0 + $1.amount }
        let savingsRate = totalIncome > .zero
            ? LedgerCalculator.roundDecimal(((totalIncome - totalExpenses) * Decimal(100)) / totalIncome, scale: 1)
            : .zero

        // Category concentration across whole analyzed window
        let windowStart = monthlySeries.first.flatMap { FinancialQueryService.parseYearMonth($0.monthISO, calendar: calendar) }
            .map { LedgerCalculator.dateRange(for: .monthly, anchorDate: $0, calendar: calendar).start } ?? referenceDate
        let endWindow = LedgerCalculator.dateRange(for: .monthly, anchorDate: referenceDate, calendar: calendar)
        let fullWindow = DateRangeWindow(
            start: windowStart,
            endExclusive: endWindow.endExclusive,
            displayEnd: endWindow.displayEnd,
            dayCount: max(1, calendar.dateComponents([.day], from: windowStart, to: endWindow.endExclusive).day ?? 30),
            title: "\(clampedMonths)-Month Window"
        )
        let breakdown = LedgerCalculator.categoryBreakdown(from: periodTransactions, within: fullWindow)
        let topCat = breakdown.first

        // Weekday vs Weekend split
        var weekdayTotal: Decimal = .zero
        var weekdayCount = 0
        var weekendTotal: Decimal = .zero
        var weekendCount = 0
        for tx in expenses {
            if calendar.isDateInWeekend(tx.date) {
                weekendTotal += tx.amount
                weekendCount += 1
            } else {
                weekdayTotal += tx.amount
                weekdayCount += 1
            }
        }
        let weekdayAvg = weekdayCount > 0 ? LedgerCalculator.roundDecimal(weekdayTotal / Decimal(weekdayCount), scale: 2) : .zero
        let weekendAvg = weekendCount > 0 ? LedgerCalculator.roundDecimal(weekendTotal / Decimal(weekendCount), scale: 2) : .zero

        // Robust statistical anomaly detection (requires >= 8 expenses overall)
        let anomalies = detectAnomalies(in: expenses)

        // Conservative recurring payment inference (explicitly labeled inferred — PocketTrack has no recurring schema)
        let recurring = inferRecurringCharges(in: expenses, calendar: calendar)

        let activeMonthsWithSpend = monthlySeries.filter { $0.expenseCount > 0 }.count
        let sufficient = expenses.count >= 5 && activeMonthsWithSpend >= 1
        let sufficiencyNote: String
        if expenses.isEmpty {
            sufficiencyNote = "No personal expense records found in the selected \(clampedMonths)-month period."
        } else if activeMonthsWithSpend < 2 {
            sufficiencyNote = "Limited history (\(expenses.count) expenses across 1 active month); multi-month trend comparisons will strengthen as more months are logged."
        } else {
            sufficiencyNote = "Analyzed \(expenses.count) personal expenses across \(activeMonthsWithSpend) active month(s)."
        }

        var observations: [String] = []
        if let topCat {
            observations.append("\(topCat.name) is the largest spending category at \(INRFormatter.string(from: topCat.totalSpent)) (\(LedgerCalculator.formattedPercentage(topCat.percentageOfTotal))).")
        }
        if totalIncome > .zero {
            observations.append("Recorded net savings rate over this window is \(LedgerCalculator.formattedPercentage(savingsRate)).")
        }
        if weekendCount > 0 && weekdayCount > 0 && weekendAvg > weekdayAvg {
            observations.append("Average transaction size on weekends (\(INRFormatter.string(from: weekendAvg))) exceeds weekdays (\(INRFormatter.string(from: weekdayAvg))).")
        }
        if !recurring.isEmpty {
            observations.append("Inferred \(recurring.count) repeating payment pattern(s) from merchant/amount frequency (no explicit recurring tag in database).")
        }

        return AIFinancialAnalysisReport(
            resultID: UUID(),
            monthsAnalyzed: clampedMonths,
            hasSufficientHistory: sufficient,
            dataSufficiencyNote: sufficiencyNote,
            monthlySeries: monthlySeries,
            totalPeriodIncome: totalIncome,
            totalPeriodExpenses: totalExpenses,
            overallSavingsRatePercent: savingsRate,
            topCategorySharePercent: topCat?.percentageOfTotal ?? .zero,
            topCategoryName: topCat?.name,
            weekdayAverageSpendPerTx: weekdayAvg,
            weekendAverageSpendPerTx: weekendAvg,
            weekdayTotalSpend: weekdayTotal,
            weekendTotalSpend: weekendTotal,
            anomalies: anomalies,
            inferredRecurringCharges: recurring,
            observations: observations
        )
    }

    private static func detectAnomalies(in expenses: [Transaction]) -> [AISpendingAnomaly] {
        guard expenses.count >= 8 else { return [] }
        let sortedAmounts = expenses.map(\.amount).sorted()
        let median = sortedAmounts[sortedAmounts.count / 2]
        guard median > .zero else { return [] }

        let deviations = sortedAmounts.map { absVal($0 - median) }.sorted()
        let mad = deviations[deviations.count / 2]
        let threshold = max(median * (Decimal(string: "2.5") ?? Decimal(3)), median + mad * Decimal(4))

        return expenses
            .filter { $0.amount >= threshold }
            .sorted { $0.amount > $1.amount }
            .prefix(5)
            .map { tx in
                let ratio = LedgerCalculator.roundDecimal(tx.amount / median, scale: 1)
                return AISpendingAnomaly(
                    id: tx.id,
                    dateISO: FinancialQueryService.isoDayString(tx.date),
                    amount: tx.amount,
                    categoryName: tx.category?.name ?? "Uncategorized",
                    noteSummary: FinancialQueryService.sanitizeUntrustedText(tx.note),
                    baselineMedian: median,
                    ratioToMedian: ratio,
                    reason: "\(INRFormatter.string(from: tx.amount)) is \(ratio)x your typical median expense (\(INRFormatter.string(from: median)))."
                )
            }
    }

    private static func inferRecurringCharges(in expenses: [Transaction], calendar: Calendar) -> [AIInferredRecurringCharge] {
        // Group by normalized note or category + rounded amount bucket when note is empty.
        var buckets: [String: [Transaction]] = [:]
        for tx in expenses {
            let trimmedNote = tx.note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key: String
            if !trimmedNote.isEmpty {
                let firstTokens = trimmedNote.split(separator: " ").prefix(3).joined(separator: " ")
                key = "\(tx.category?.name ?? "Other")|\(firstTokens)"
            } else {
                key = "\(tx.category?.name ?? "Other")|amt-\(LedgerCalculator.roundDecimal(tx.amount, scale: 0))"
            }
            buckets[key, default: []].append(tx)
        }

        var inferred: [AIInferredRecurringCharge] = []
        for (_, txs) in buckets where txs.count >= 2 {
            let sorted = txs.sorted { $0.date < $1.date }
            let amounts = sorted.map(\.amount)
            guard let minAmt = amounts.min(), let maxAmt = amounts.max(), minAmt > .zero else { continue }
            // Amounts within 15% of each other
            guard maxAmt <= minAmt * Decimal(string: "1.15")! else { continue }

            var dayIntervals: [Int] = []
            for idx in 1..<sorted.count {
                let days = calendar.dateComponents([.day], from: sorted[idx - 1].date, to: sorted[idx].date).day ?? 0
                if days >= 5 {
                    dayIntervals.append(days)
                }
            }
            guard !dayIntervals.isEmpty else { continue }
            let avgInterval = dayIntervals.reduce(0, +) / dayIntervals.count
            // Monthly (~25-35d) or weekly (~6-8d) cadence
            guard (6...9).contains(avgInterval) || (24...36).contains(avgInterval) else { continue }

            let typical = LedgerCalculator.roundDecimal(amounts.reduce(.zero, +) / Decimal(amounts.count), scale: 2)
            let sampleNote = FinancialQueryService.sanitizeUntrustedText(sorted.last?.note ?? "", maxLength: 40)
            let catName = sorted.last?.category?.name ?? "Uncategorized"
            let label = sampleNote == "(No note)" ? catName : sampleNote

            inferred.append(
                AIInferredRecurringCharge(
                    id: sorted.last?.id ?? UUID(),
                    label: label,
                    categoryName: catName,
                    typicalAmount: typical,
                    occurrenceCount: sorted.count,
                    averageIntervalDays: avgInterval,
                    isExplicitlyInferredNote: "Inferred from \(sorted.count) similar entries spaced ~\(avgInterval) days apart."
                )
            )
        }

        return inferred.sorted { $0.typicalAmount > $1.typicalAmount }.prefix(6).map { $0 }
    }

    nonisolated private static func absVal(_ d: Decimal) -> Decimal {
        d < .zero ? -d : d
    }
}
