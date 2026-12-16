//
//  BudgetService.swift
//  PocketTrack
//
//  Coordinates monthly budget creation, editing, deletion, evaluation, and
//  failure-safe deduplicated local notifications (F07, F08, F11).
//

import Foundation
import SwiftData

/// Threshold alert severity for a monthly budget.
enum BudgetAlertState: Sendable, Equatable {
    case normal
    case warning80
    case exceeded100
}

/// Snapshot evaluating a single `Budget` against eligible personal expenses in its month window.
struct BudgetEvaluation: Identifiable, Sendable, Equatable {
    let id: UUID
    let kind: BudgetKind
    let categoryID: UUID?
    let title: String
    let iconName: String
    let colorHex: String
    let limit: Decimal
    let spent: Decimal
    let remaining: Decimal
    let usagePercentage: Decimal
    let alertState: BudgetAlertState
    let startDate: Date
    let endDate: Date

    var isOverBudget: Bool {
        remaining < .zero
    }
}

/// Coordinates monthly budget creation, editing, deletion, evaluation, and deduplicated local alerts.
@MainActor
enum BudgetService {
    enum BudgetError: LocalizedError, Equatable {
        case missingCategory
        case invalidAmount

        var errorDescription: String? {
            switch self {
            case .missingCategory:
                return "Select a category for a category budget."
            case .invalidAmount:
                return "Enter a valid budget amount greater than ₹0."
            }
        }
    }

    private static var isEvaluatingAlerts = false
    private static var pendingAlertEvaluationTask: Task<Void, Never>?

    static func monthWindow(for date: Date, calendar: Calendar = .current) -> DateRangeWindow {
        LedgerCalculator.dateRange(for: .monthly, anchorDate: date, calendar: calendar)
    }

    static func budgets(
        in monthDate: Date,
        from allBudgets: [Budget],
        calendar: Calendar = .current
    ) -> [Budget] {
        allBudgets.filter { budget in
            calendar.isDate(budget.startDate, equalTo: monthDate, toGranularity: .month)
        }
    }

    /// Evaluates a `Budget` strictly using personal `.expense` transactions within `[budget.startDate, budget.endDate]`.
    static func evaluate(
        _ budget: Budget,
        transactions: [Transaction],
        calendar: Calendar = .current
    ) -> BudgetEvaluation {
        let endExclusive = calendar.date(byAdding: .second, value: 1, to: budget.endDate) ?? budget.endDate.addingTimeInterval(1)
        let window = DateRangeWindow(
            start: budget.startDate,
            endExclusive: endExclusive,
            displayEnd: budget.endDate,
            dayCount: max(1, calendar.dateComponents([.day], from: budget.startDate, to: endExclusive).day ?? 30),
            title: ""
        )

        let personalExpenses = LedgerCalculator
            .personalTransactions(in: transactions, within: window)
            .filter { $0.type == .expense }

        let eligibleExpenses: [Transaction]
        switch budget.kind {
        case .overall:
            eligibleExpenses = personalExpenses
        case .category:
            let targetCategoryID = budget.category?.id
            eligibleExpenses = personalExpenses.filter { $0.category?.id == targetCategoryID }
        }

        let spent = eligibleExpenses.reduce(Decimal.zero) { $0 + $1.amount }
        let limit = budget.amount
        let remaining = limit - spent
        let usage = LedgerCalculator.decimalPercentage(spent, of: limit)

        let alertState: BudgetAlertState
        if usage >= Decimal(100) || spent > limit {
            alertState = .exceeded100
        } else if usage >= Decimal(80) {
            alertState = .warning80
        } else {
            alertState = .normal
        }

        let title: String
        let iconName: String
        let colorHex: String
        if budget.kind == .overall {
            title = "Overall Monthly Budget"
            iconName = "wallet.bifold.fill"
            colorHex = "#2563EB"
        } else {
            title = budget.category?.name ?? "Category Budget"
            iconName = budget.category?.iconName ?? "square.grid.2x2.fill"
            colorHex = budget.category?.colorHex ?? "#64748B"
        }

        return BudgetEvaluation(
            id: budget.id,
            kind: budget.kind,
            categoryID: budget.category?.id,
            title: title,
            iconName: iconName,
            colorHex: colorHex,
            limit: limit,
            spent: spent,
            remaining: remaining,
            usagePercentage: usage,
            alertState: alertState,
            startDate: budget.startDate,
            endDate: budget.endDate
        )
    }

    @discardableResult
    static func upsertOverallBudget(
        amount: Decimal,
        monthDate: Date,
        in context: ModelContext,
        calendar: Calendar = .current,
        operations: PersistenceContextOperations = .live,
        atomicPreSave: AtomicPreSaveHook? = nil,
        postCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws -> Budget {
        let window = monthWindow(for: monthDate, calendar: calendar)
        if let validationError = FinancialValidationService.validateBudget(
            amount: amount,
            kind: .overall,
            category: nil,
            startDate: window.start,
            endDate: window.displayEnd
        ) {
            if case .amountError = validationError {
                throw BudgetError.invalidAmount
            }
            throw validationError
        }

        let allBudgets = try context.fetch(FetchDescriptor<Budget>())
        if let existing = budgets(in: monthDate, from: allBudgets, calendar: calendar).first(where: { $0.kind == .overall }) {
            let previousAmount = existing.amount
            existing.amount = amount
            var rollbackHook: (@MainActor () -> Void)?
            do {
                rollbackHook = try atomicPreSave?(context)
                try operations.save(context)
                postCommit(context)
                return existing
            } catch {
                rollbackHook?()
                existing.amount = previousAmount
                throw error
            }
        }

        let budget = Budget(
            amount: amount,
            kind: .overall,
            category: nil,
            startDate: window.start,
            endDate: window.displayEnd
        )
        context.insert(budget)
        var rollbackHook: (@MainActor () -> Void)?
        do {
            rollbackHook = try atomicPreSave?(context)
            try operations.save(context)
            postCommit(context)
            return budget
        } catch {
            rollbackHook?()
            budget.category = nil
            context.delete(budget)
            throw error
        }
    }

    @discardableResult
    static func upsertCategoryBudget(
        category: Category,
        amount: Decimal,
        monthDate: Date,
        in context: ModelContext,
        calendar: Calendar = .current,
        operations: PersistenceContextOperations = .live,
        atomicPreSave: AtomicPreSaveHook? = nil,
        postCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws -> Budget {
        let window = monthWindow(for: monthDate, calendar: calendar)
        if let validationError = FinancialValidationService.validateBudget(
            amount: amount,
            kind: .category,
            category: category,
            startDate: window.start,
            endDate: window.displayEnd
        ) {
            if case .amountError = validationError {
                throw BudgetError.invalidAmount
            }
            throw validationError
        }

        let allBudgets = try context.fetch(FetchDescriptor<Budget>())
        if let existing = budgets(in: monthDate, from: allBudgets, calendar: calendar).first(where: {
            $0.kind == .category && $0.category?.id == category.id
        }) {
            let previousAmount = existing.amount
            existing.amount = amount
            var rollbackHook: (@MainActor () -> Void)?
            do {
                rollbackHook = try atomicPreSave?(context)
                try operations.save(context)
                postCommit(context)
                return existing
            } catch {
                rollbackHook?()
                existing.amount = previousAmount
                throw error
            }
        }

        let budget = Budget(
            amount: amount,
            kind: .category,
            category: category,
            startDate: window.start,
            endDate: window.displayEnd
        )
        context.insert(budget)
        var rollbackHook: (@MainActor () -> Void)?
        do {
            rollbackHook = try atomicPreSave?(context)
            try operations.save(context)
            postCommit(context)
            return budget
        } catch {
            rollbackHook?()
            budget.category = nil
            context.delete(budget)
            throw error
        }
    }

    static func updateBudget(
        _ budget: Budget,
        amount: Decimal,
        transactions: [Transaction] = [],
        in context: ModelContext,
        calendar: Calendar = .current,
        operations: PersistenceContextOperations = .live,
        postCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws {
        if let validationError = FinancialValidationService.validateBudget(
            amount: amount,
            kind: budget.kind,
            category: budget.category,
            startDate: budget.startDate,
            endDate: budget.endDate,
            allowArchivedCategory: true
        ) {
            if case .amountError = validationError {
                throw BudgetError.invalidAmount
            }
            throw validationError
        }

        let previousAmount = budget.amount
        let previousNotified80 = budget.notified80At
        let previousNotified100 = budget.notified100At

        budget.amount = amount
        let evaluation = evaluate(budget, transactions: transactions, calendar: calendar)
        if evaluation.alertState == .normal {
            budget.notified80At = nil
            budget.notified100At = nil
        } else if evaluation.alertState == .warning80 {
            budget.notified100At = nil
        }

        do {
            try operations.save(context)
            postCommit(context)
        } catch {
            budget.amount = previousAmount
            budget.notified80At = previousNotified80
            budget.notified100At = previousNotified100
            throw error
        }
    }

    static func deleteBudget(
        _ budget: Budget,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live,
        postCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws {
        let hadPriorChanges = context.hasChanges
        if !hadPriorChanges {
            budget.category = nil
            context.delete(budget)
            do {
                try operations.save(context)
                postCommit(context)
            } catch {
                context.rollback()
                throw error
            }
            return
        }

        let targetID = budget.id
        let isolatedContext = ModelContext(context.container)
        isolatedContext.autosaveEnabled = false
        let descriptor = FetchDescriptor<Budget>(predicate: #Predicate { $0.id == targetID })
        if let isolatedTarget = try isolatedContext.fetch(descriptor).first {
            isolatedTarget.category = nil
            isolatedContext.delete(isolatedTarget)
            try operations.save(isolatedContext)
            postCommit(isolatedContext)
        } else {
            budget.category = nil
            context.delete(budget)
            try operations.save(context)
            postCommit(context)
        }
    }

    /// Schedules asynchronous post-commit alert evaluation for all saved personal transactions and budgets (F08).
    /// Coalesces rapid mutations and ignores isolated test containers unless executed synchronously via `evaluateAndNotifyIfNeeded`.
    static func scheduleAlertEvaluationIfNeeded(
        in context: ModelContext,
        scheduler: BudgetNotificationScheduling? = nil,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) {
        let container = context.container
        if scheduler == nil {
            guard let liveContainer = PersistenceController.activeContainer, container === liveContainer else {
                return
            }
        }

        pendingAlertEvaluationTask?.cancel()
        pendingAlertEvaluationTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            defer { _ = container }
            guard let budgets = try? context.fetch(FetchDescriptor<Budget>()),
                  let transactions = try? context.fetch(FetchDescriptor<Transaction>()) else {
                return
            }
            await evaluateAndNotifyIfNeeded(
                budgets: budgets,
                transactions: transactions,
                referenceDate: referenceDate,
                in: context,
                scheduler: scheduler,
                calendar: calendar
            )
        }
    }

    /// Evaluates active-month budgets and sends deduplicated local notifications when 80% or 100% is reached (F07, F08).
    /// Threshold timestamps (`notified80At` / `notified100At`) are persisted ONLY after scheduling succeeds.
    static func evaluateAndNotifyIfNeeded(
        budgets: [Budget],
        transactions: [Transaction],
        referenceDate: Date = .now,
        in context: ModelContext,
        scheduler: BudgetNotificationScheduling? = nil,
        calendar: Calendar = .current,
        operations: PersistenceContextOperations = .live
    ) async {
        let shouldGuardReentrancy = (scheduler == nil)
        if shouldGuardReentrancy {
            guard !isEvaluatingAlerts else { return }
            isEvaluatingAlerts = true
        }
        defer {
            if shouldGuardReentrancy {
                isEvaluatingAlerts = false
            }
        }

        let activeScheduler = scheduler ?? LocalBudgetNotificationScheduler.shared
        guard await activeScheduler.isAuthorized() else {
            // Permission not granted yet: keep flags unset so authorization granted later can trigger alerts.
            return
        }

        let currentMonthBudgets = Self.budgets(in: referenceDate, from: budgets, calendar: calendar)
        var modifiedNotificationStates: [(Budget, Date?, Date?)] = []

        for budget in currentMonthBudgets {
            let evaluation = evaluate(budget, transactions: transactions, calendar: calendar)
            let periodTag = budget.startDate.formatted(.iso8601.year().month())

            switch evaluation.alertState {
            case .exceeded100:
                if budget.notified100At == nil {
                    let identifier = "pockettrack.budget.\(budget.id.uuidString).\(periodTag).100"
                    let title = "\(evaluation.title) Exceeded"
                    let body = "You have spent \(INRFormatter.string(from: evaluation.spent)) of your \(INRFormatter.string(from: evaluation.limit)) limit (\(LedgerCalculator.formattedPercentage(evaluation.usagePercentage)))."
                    let result = await activeScheduler.scheduleBudgetAlert(identifier: identifier, title: title, body: body)
                    if result == .scheduled {
                        modifiedNotificationStates.append((budget, budget.notified80At, budget.notified100At))
                        budget.notified100At = referenceDate
                        if budget.notified80At == nil {
                            budget.notified80At = referenceDate
                        }
                    }
                }

            case .warning80:
                if budget.notified80At == nil {
                    let identifier = "pockettrack.budget.\(budget.id.uuidString).\(periodTag).80"
                    let title = "\(evaluation.title) at \(LedgerCalculator.formattedPercentage(evaluation.usagePercentage))"
                    let body = "You have spent \(INRFormatter.string(from: evaluation.spent)) out of \(INRFormatter.string(from: evaluation.limit))."
                    let result = await activeScheduler.scheduleBudgetAlert(identifier: identifier, title: title, body: body)
                    if result == .scheduled {
                        modifiedNotificationStates.append((budget, budget.notified80At, budget.notified100At))
                        budget.notified80At = referenceDate
                    }
                }

            case .normal:
                break
            }
        }

        if !modifiedNotificationStates.isEmpty {
            do {
                try operations.save(context)
            } catch {
                for (budget, prev80, prev100) in modifiedNotificationStates {
                    budget.notified80At = prev80
                    budget.notified100At = prev100
                }
            }
        }
    }
}
