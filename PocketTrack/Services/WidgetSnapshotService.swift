//
//  WidgetSnapshotService.swift
//  PocketTrack
//
//  Computes aggregated personal cashflow and overall monthly budget metrics inside
//  the main app using `LedgerCalculator` and `BudgetService`, publishes atomic
//  snapshots to `WidgetSnapshotStore`, and coalesces WidgetKit timeline reloads.
//

import Foundation
import SwiftData
import WidgetKit

@MainActor
enum WidgetSnapshotService {
    private static var pendingRefreshTask: Task<Void, Never>?
    private static var lastPublishedDigest: String?
    static private(set) var scheduledReloadCountForTesting: Int = 0

    static var isAppGroupAvailable: Bool {
        WidgetSnapshotStore.shared.isAppGroupAvailable
    }

    /// Schedules a coalesced post-commit widget snapshot refresh.
    /// Rapid mutations within the same frame/interaction coalesce into a single write & reload.
    static func scheduleRefresh(
        in context: ModelContext,
        store: WidgetSnapshotStore = .shared,
        referenceDate: Date = .now,
        calendar: Calendar = .current,
        delayMilliseconds: UInt64 = 120,
        reloadHandler: (() -> Void)? = nil
    ) {
        // Only auto-refresh the shared production store for the live app container unless
        // an isolated test store was explicitly injected.
        let container = context.container
        if store === WidgetSnapshotStore.shared {
            guard let liveContainer = PersistenceController.activeContainer, container === liveContainer else {
                return
            }
        }

        pendingRefreshTask?.cancel()
        pendingRefreshTask = Task { @MainActor in
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard !Task.isCancelled else { return }
            _ = withExtendedLifetime(container) {
                publishSnapshotNow(
                    in: context,
                    store: store,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    forceReload: false,
                    reloadHandler: reloadHandler
                )
            }
        }
    }

    /// Synchronously builds and publishes the current financial snapshot after confirmed SwiftData persistence.
    @discardableResult
    static func publishSnapshotNow(
        in context: ModelContext,
        store: WidgetSnapshotStore = .shared,
        referenceDate: Date = .now,
        calendar: Calendar = .current,
        forceReload: Bool = false,
        operations: PersistenceContextOperations = .live,
        reloadHandler: (() -> Void)? = nil
    ) -> Bool {
        let preferences = store.loadPrivacyPreferences()

        guard preferences.isFinancialSharingEnabled else {
            store.clearSnapshot()
            let digest = "disabled|\(preferences.showAmountsOnHomeScreen)|\(preferences.showAmountsOnLockScreen)"
            if forceReload || lastPublishedDigest != digest {
                lastPublishedDigest = digest
                triggerReload(using: reloadHandler)
            }
            return true
        }

        // F09: Never fabricate a zero snapshot if SwiftData queries fail; preserve last valid snapshot.
        let transactions: [Transaction]
        let budgets: [Budget]
        do {
            transactions = try operations.fetchTransactions(context)
            budgets = try context.fetch(FetchDescriptor<Budget>())
        } catch {
            return false
        }

        let snapshot = buildSnapshot(
            transactions: transactions,
            budgets: budgets,
            preferences: preferences,
            referenceDate: referenceDate,
            calendar: calendar
        )

        let digest = makeDigest(for: snapshot)
        let didWrite = store.writeSnapshot(snapshot)
        if didWrite && (forceReload || lastPublishedDigest != digest) {
            lastPublishedDigest = digest
            triggerReload(using: reloadHandler)
        }
        return didWrite
    }

    /// Updates widget privacy settings, clearing shared snapshot data if financial sharing is turned off.
    static func updatePrivacyPreferences(
        _ preferences: WidgetPrivacyPreferences,
        in context: ModelContext,
        store: WidgetSnapshotStore = .shared,
        referenceDate: Date = .now,
        calendar: Calendar = .current,
        reloadHandler: (() -> Void)? = nil
    ) {
        store.savePrivacyPreferences(preferences)
        if !preferences.isFinancialSharingEnabled {
            store.clearSnapshot()
            lastPublishedDigest = "disabled|\(preferences.showAmountsOnHomeScreen)|\(preferences.showAmountsOnLockScreen)"
            triggerReload(using: reloadHandler)
        } else {
            _ = publishSnapshotNow(
                in: context,
                store: store,
                referenceDate: referenceDate,
                calendar: calendar,
                forceReload: true,
                reloadHandler: reloadHandler
            )
        }
    }

    /// Pure deterministic builder reusing `LedgerCalculator` and `BudgetService`.
    /// Never exposes friend ledger totals, friend names, notes, or raw transactions.
    static func buildSnapshot(
        transactions: [Transaction],
        budgets: [Budget],
        preferences: WidgetPrivacyPreferences = .default,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> WidgetFinancialSnapshot {
        let personalTransactions = transactions.filter { $0.isPersonalCashflow }

        // Today window & metrics (matching `LedgerCalculator.personalSummary`)
        let todayWindow = LedgerCalculator.dateRange(
            for: .daily,
            anchorDate: referenceDate,
            calendar: calendar
        )
        let todayPersonal = LedgerCalculator.personalTransactions(in: personalTransactions, within: todayWindow)
        let todayExpensesList = todayPersonal.filter { $0.type == .expense }
        let dailyExpenses = todayExpensesList.reduce(Decimal.zero) { $0 + $1.amount }
        let dailyIncome = todayPersonal
            .filter { $0.type == .income }
            .reduce(Decimal.zero) { $0 + $1.amount }

        // Current month window & metrics (income, expenses, net cashflow)
        let monthWindow = LedgerCalculator.dateRange(
            for: .monthly,
            anchorDate: referenceDate,
            calendar: calendar
        )
        let monthSummary = LedgerCalculator.reportSummary(from: personalTransactions, within: monthWindow)

        // Overall monthly budget (explicitly requires `.overall` budget; never invents from category budgets)
        let overallBudget = BudgetService
            .budgets(in: referenceDate, from: budgets, calendar: calendar)
            .first { $0.kind == .overall }

        let budgetState: WidgetBudgetAvailabilityState
        let budgetLimit: Decimal?
        let budgetSpent: Decimal?
        let budgetRemaining: Decimal?
        let budgetUtilization: Decimal?

        if let overallBudget {
            let eval = BudgetService.evaluate(overallBudget, transactions: personalTransactions, calendar: calendar)
            budgetState = .configured
            budgetLimit = eval.limit
            budgetSpent = eval.spent
            budgetRemaining = eval.remaining
            budgetUtilization = eval.usagePercentage
        } else {
            budgetState = .noMonthlyBudget
            budgetLimit = nil
            budgetSpent = nil
            budgetRemaining = nil
            budgetUtilization = nil
        }

        // Bounded rollover aggregates: today + next 7 days and current + next month
        var rolloverDays: [String: WidgetDailyRolloverBucket] = [:]
        for offset in 0...7 {
            guard let targetDay = calendar.date(byAdding: .day, value: offset, to: referenceDate) else { continue }
            let dayID = WidgetFinancialSnapshot.makeDayIdentifier(for: targetDay, calendar: calendar)
            let dayRange = LedgerCalculator.dateRange(for: .daily, anchorDate: targetDay, calendar: calendar)
            let dayTxs = LedgerCalculator.personalTransactions(in: personalTransactions, within: dayRange)
            let dayExpTxs = dayTxs.filter { $0.type == .expense }
            let expSum = dayExpTxs.reduce(Decimal.zero) { $0 + $1.amount }
            let incSum = dayTxs.filter { $0.type == .income }.reduce(Decimal.zero) { $0 + $1.amount }
            rolloverDays[dayID] = WidgetDailyRolloverBucket(
                expenses: expSum,
                income: incSum,
                expenseTransactionCount: dayExpTxs.count
            )
        }

        var rolloverMonths: [String: WidgetMonthlyRolloverBucket] = [:]
        for monthOffset in 0...1 {
            guard let targetMonth = calendar.date(byAdding: .month, value: monthOffset, to: referenceDate) else { continue }
            let monthID = WidgetFinancialSnapshot.makeMonthIdentifier(for: targetMonth, calendar: calendar)
            let targetRange = LedgerCalculator.dateRange(for: .monthly, anchorDate: targetMonth, calendar: calendar)
            let targetSummary = LedgerCalculator.reportSummary(from: personalTransactions, within: targetRange)
            let targetBudget = BudgetService
                .budgets(in: targetMonth, from: budgets, calendar: calendar)
                .first { $0.kind == .overall }

            rolloverMonths[monthID] = WidgetMonthlyRolloverBucket(
                monthDisplayTitle: WidgetFinancialSnapshot.makeMonthTitle(for: targetMonth, calendar: calendar),
                income: targetSummary.totalIncome,
                expenses: targetSummary.totalExpenses,
                transactionCount: targetSummary.transactionCount,
                budgetState: targetBudget != nil ? .configured : .noMonthlyBudget,
                budgetLimit: targetBudget?.amount
            )
        }

        return WidgetFinancialSnapshot(
            updatedAt: referenceDate,
            calendar: calendar,
            dailyExpenses: dailyExpenses,
            dailyIncome: dailyIncome,
            dailyExpenseTransactionCount: todayExpensesList.count,
            monthlyIncome: monthSummary.totalIncome,
            monthlyExpenses: monthSummary.totalExpenses,
            monthlyNetCashflow: monthSummary.netSavings,
            monthlyTransactionCount: monthSummary.transactionCount,
            budgetState: budgetState,
            budgetLimit: budgetLimit,
            budgetSpent: budgetSpent,
            budgetRemaining: budgetRemaining,
            budgetUtilizationPercentage: budgetUtilization,
            rolloverDays: rolloverDays,
            rolloverMonths: rolloverMonths,
            privacy: preferences
        )
    }

    private static func triggerReload(using reloadHandler: (() -> Void)?) {
        scheduledReloadCountForTesting += 1
        if let reloadHandler {
            reloadHandler()
        } else {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    static func resetCoalescingStateForTesting() {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil
        lastPublishedDigest = nil
        scheduledReloadCountForTesting = 0
    }

    /// F10: Includes all display-relevant totals, counts, budget progress, rollover buckets,
    /// calendar context, and privacy flags while intentionally excluding `updatedAt`.
    private static func makeDigest(for snapshot: WidgetFinancialSnapshot) -> String {
        let dayBucketsDigest = snapshot.rolloverDays
            .sorted { $0.key < $1.key }
            .map { key, value in
                "\(key):\(DecimalAmountParser.editableString(from: value.expenses.value))/\(DecimalAmountParser.editableString(from: value.income.value))/\(value.expenseTransactionCount)"
            }
            .joined(separator: ",")

        let monthBucketsDigest = snapshot.rolloverMonths
            .sorted { $0.key < $1.key }
            .map { key, value in
                let limitStr = value.budgetLimit.map { DecimalAmountParser.editableString(from: $0.value) } ?? "nil"
                return "\(key):\(value.monthDisplayTitle)/\(DecimalAmountParser.editableString(from: value.income.value))/\(DecimalAmountParser.editableString(from: value.expenses.value))/\(value.transactionCount)/\(value.budgetState.rawValue)/\(limitStr)"
            }
            .joined(separator: ",")

        return [
            snapshot.calendarIdentifier,
            snapshot.dayIdentifier,
            snapshot.monthIdentifier,
            snapshot.monthDisplayTitle,
            snapshot.timeZoneIdentifier,
            DecimalAmountParser.editableString(from: snapshot.dailyExpenses.value),
            DecimalAmountParser.editableString(from: snapshot.dailyIncome.value),
            String(snapshot.dailyExpenseTransactionCount),
            DecimalAmountParser.editableString(from: snapshot.monthlyIncome.value),
            DecimalAmountParser.editableString(from: snapshot.monthlyExpenses.value),
            DecimalAmountParser.editableString(from: snapshot.monthlyNetCashflow.value),
            String(snapshot.monthlyTransactionCount),
            snapshot.budgetState.rawValue,
            snapshot.budgetLimit.map { DecimalAmountParser.editableString(from: $0.value) } ?? "nil",
            snapshot.budgetSpent.map { DecimalAmountParser.editableString(from: $0.value) } ?? "nil",
            snapshot.budgetRemaining.map { DecimalAmountParser.editableString(from: $0.value) } ?? "nil",
            snapshot.budgetUtilizationPercentage.map { DecimalAmountParser.editableString(from: $0.value) } ?? "nil",
            dayBucketsDigest,
            monthBucketsDigest,
            String(snapshot.privacy.showAmountsOnHomeScreen),
            String(snapshot.privacy.showAmountsOnLockScreen),
            String(snapshot.privacy.isFinancialSharingEnabled)
        ].joined(separator: "|")
    }
}
