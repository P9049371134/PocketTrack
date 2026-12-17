//
//  BudgetViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

struct BudgetDailyAllowance: Sendable, Equatable {
    let dailyAmount: Decimal
    let daysRemaining: Int
}

@Observable
final class BudgetViewModel {
    var selectedMonth: Date
    var deleteErrorMessage: String?
    private(set) var failedDeleteBudget: Budget?

    init(initialMonth: Date = .now) {
        self.selectedMonth = initialMonth
    }

    func moveMonth(by offset: Int, calendar: Calendar = .current) {
        selectedMonth = calendar.date(byAdding: .month, value: offset, to: selectedMonth) ?? selectedMonth
    }

    func monthTitle() -> String {
        selectedMonth.formatted(.dateTime.month(.wide).year())
    }

    /// Computes a mathematically meaningful daily allowance only when `referenceDate`
    /// falls inside the budget's active calendar month and positive remaining balance exists.
    func remainingDailyAllowance(
        for evaluation: BudgetEvaluation,
        calendar: Calendar = .current,
        referenceDate: Date = .now
    ) -> BudgetDailyAllowance? {
        guard evaluation.remaining > .zero else { return nil }
        guard calendar.isDate(referenceDate, equalTo: evaluation.startDate, toGranularity: .month),
              let daysRange = calendar.range(of: .day, in: .month, for: evaluation.startDate) else {
            return nil
        }

        let currentDay = calendar.component(.day, from: referenceDate)
        let daysRemaining = max(1, daysRange.count - currentDay + 1)
        let perDay = LedgerCalculator.roundDecimal(
            evaluation.remaining / Decimal(daysRemaining),
            scale: 2
        )
        guard perDay > .zero else { return nil }
        return BudgetDailyAllowance(dailyAmount: perDay, daysRemaining: daysRemaining)
    }

    func overallBudget(from allBudgets: [Budget], calendar: Calendar = .current) -> Budget? {
        BudgetService
            .budgets(in: selectedMonth, from: allBudgets, calendar: calendar)
            .first { $0.kind == .overall }
    }

    func categoryBudgets(from allBudgets: [Budget], calendar: Calendar = .current) -> [Budget] {
        BudgetService
            .budgets(in: selectedMonth, from: allBudgets, calendar: calendar)
            .filter { $0.kind == .category }
            .sorted { ($0.category?.name ?? "") < ($1.category?.name ?? "") }
    }

    func overallEvaluation(
        from allBudgets: [Budget],
        transactions: [Transaction],
        calendar: Calendar = .current
    ) -> BudgetEvaluation? {
        guard let overall = overallBudget(from: allBudgets, calendar: calendar) else { return nil }
        return BudgetService.evaluate(overall, transactions: transactions, calendar: calendar)
    }

    func categoryEvaluations(
        from allBudgets: [Budget],
        transactions: [Transaction],
        calendar: Calendar = .current
    ) -> [BudgetEvaluation] {
        categoryBudgets(from: allBudgets, calendar: calendar).map {
            BudgetService.evaluate($0, transactions: transactions, calendar: calendar)
        }
    }

    func activeAlerts(
        from allBudgets: [Budget],
        transactions: [Transaction],
        monthDate: Date = .now,
        calendar: Calendar = .current
    ) -> [BudgetEvaluation] {
        BudgetService
            .budgets(in: monthDate, from: allBudgets, calendar: calendar)
            .map { BudgetService.evaluate($0, transactions: transactions, calendar: calendar) }
            .filter { $0.alertState != .normal }
            .sorted { $0.usagePercentage > $1.usagePercentage }
    }

    @discardableResult
    func delete(_ budget: Budget, in context: ModelContext) -> Bool {
        deleteErrorMessage = nil
        failedDeleteBudget = nil
        do {
            try BudgetService.deleteBudget(budget, in: context)
            return true
        } catch {
            deleteErrorMessage = "The budget could not be deleted. Your existing records have not been changed."
            failedDeleteBudget = budget
            return false
        }
    }

    @discardableResult
    func retryFailedDelete(in context: ModelContext) -> Bool {
        guard let budget = failedDeleteBudget else { return false }
        return delete(budget, in: context)
    }

    func clearDeleteError() {
        deleteErrorMessage = nil
        failedDeleteBudget = nil
    }
}
