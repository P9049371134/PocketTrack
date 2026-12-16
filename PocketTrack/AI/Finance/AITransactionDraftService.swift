//
//  AITransactionDraftService.swift
//  PocketTrack
//
//  Prepares validated, review-first action drafts and commits them only upon
//  explicit user confirmation with live privacy/App-Lock verification (P6-03),
//  durable atomic replay prevention (P6-04), and full commit-time revalidation (P6-06).
//

import Foundation
import SwiftData

nonisolated enum AIActionCommitError: LocalizedError, Equatable, Sendable {
    case targetRecordNotFound
    case targetRecordModifiedExternally
    case actionAlreadyResolved
    case draftPreparationDisabled
    case appLockedOrUnauthorized

    var errorDescription: String? {
        switch self {
        case .targetRecordNotFound:
            return "The original transaction could not be found in your database."
        case .targetRecordModifiedExternally:
            return "This record or budget changed elsewhere since the AI draft was prepared. Refresh and ask again before applying changes."
        case .actionAlreadyResolved:
            return "This action has already been confirmed or dismissed."
        case .draftPreparationDisabled:
            return "AI transaction & budget drafts are currently disabled in Privacy Settings."
        case .appLockedOrUnauthorized:
            return "PocketTrack is locked or financial AI access was turned off."
        }
    }
}

@MainActor
enum AITransactionDraftService {
    // MARK: - Draft Builders (Zero Side Effects)

    static func preparePersonalTransactionDraft(
        amount: Decimal,
        type: TransactionType,
        paymentMethod: PaymentMethod,
        categoryNameHint: String?,
        note: String,
        date: Date,
        in context: ModelContext
    ) throws -> AIPendingActionDraft {
        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let activeMatching = activeMatchingCategories(for: type, from: categories)
        let matchedCategory = matchCategory(hint: categoryNameHint, in: activeMatching)
            ?? activeMatching.first

        if let validationErr = FinancialValidationService.validatePersonalTransaction(
            amount: amount,
            type: type,
            category: matchedCategory,
            allowArchivedCategory: false
        ) {
            throw validationErr
        }

        let formattedAmt = INRFormatter.string(from: amount)
        let catLabel = matchedCategory?.name ?? "Uncategorized"
        let title = type == .income ? "Review Income Draft (\(formattedAmt))" : "Review Expense Draft (\(formattedAmt))"
        let subtitle = "\(catLabel) • \(paymentMethod.displayName) • \(FinancialQueryService.isoDayString(date))"

        return AIPendingActionDraft(
            title: title,
            subtitle: subtitle,
            warningMessage: nil,
            payload: .createPersonalTransaction(
                amount: amount,
                typeRaw: type.rawValue,
                paymentMethodRaw: paymentMethod.rawValue,
                categoryID: matchedCategory?.id,
                categoryName: matchedCategory?.name,
                note: QuickAddURLParser.sanitizeNote(note),
                date: date
            )
        )
    }

    static func prepareFriendLedgerDraft(
        friendNameQuery: String,
        amount: Decimal,
        ledgerKind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        in context: ModelContext
    ) throws -> AIPendingActionDraft {
        if let amountError = FinancialValidationService.validateAmount(amount) {
            throw amountError
        }

        let friends = try context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))
        let trimmed = friendNameQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = friends.filter { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        let partial = friends.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }

        guard let targetFriend = exact.first ?? (partial.count == 1 ? partial.first : nil) else {
            if partial.count > 1 {
                let names = partial.prefix(4).map(\.name).joined(separator: ", ")
                throw NSError(
                    domain: "PocketTrackAI",
                    code: 101,
                    userInfo: [NSLocalizedDescriptionKey: "Multiple friends match '\(trimmed)' (\(names)). Specify the exact friend name."]
                )
            }
            throw FriendLedgerService.LedgerError.missingFriend
        }

        var warning: String?
        if let repayErr = FriendLedgerService.validateRepayment(
            amount: amount,
            kind: ledgerKind,
            baselineBalance: targetFriend.balance,
            allowExcessAsAdvance: false
        ) {
            warning = repayErr.errorDescription
        }

        let formattedAmt = INRFormatter.string(from: amount)
        return AIPendingActionDraft(
            title: "Review Friend Entry (\(formattedAmt))",
            subtitle: "\(targetFriend.name) • \(ledgerKind.displayName) • \(paymentMethod.displayName)",
            warningMessage: warning,
            payload: .createFriendLedger(
                friendID: targetFriend.id,
                friendName: targetFriend.name,
                amount: amount,
                ledgerKindRaw: ledgerKind.rawValue,
                paymentMethodRaw: paymentMethod.rawValue,
                note: QuickAddURLParser.sanitizeNote(note),
                date: date
            )
        )
    }

    static func prepareEditTransactionDraft(
        transactionID: UUID,
        newAmount: Decimal?,
        newPaymentMethod: PaymentMethod?,
        newCategoryNameHint: String?,
        newNote: String?,
        newDate: Date?,
        in context: ModelContext
    ) throws -> AIPendingActionDraft {
        let all = try context.fetch(FetchDescriptor<Transaction>())
        guard let target = all.first(where: { $0.id == transactionID }) else {
            throw AIActionCommitError.targetRecordNotFound
        }
        guard target.isPersonalCashflow else {
            throw FinancialValidationError.nonPersonalTransactionType
        }

        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let resolvedCategory: Category?
        if let hint = newCategoryNameHint, !hint.isEmpty {
            let candidates = activeMatchingCategories(for: target.type, from: categories)
            resolvedCategory = matchCategory(hint: hint, in: candidates) ?? target.category
        } else {
            resolvedCategory = target.category
        }

        let resolvedAmount = newAmount ?? target.amount
        let resolvedMethod = newPaymentMethod ?? target.paymentMethod
        let resolvedNote = newNote.map { QuickAddURLParser.sanitizeNote($0) } ?? target.note
        let resolvedDate = newDate ?? target.date

        let allowArchived = (resolvedCategory?.id == target.category?.id)
        if let validationErr = FinancialValidationService.validatePersonalTransaction(
            amount: resolvedAmount,
            type: target.type,
            category: resolvedCategory,
            allowArchivedCategory: allowArchived
        ) {
            throw validationErr
        }

        let snapshot = AIEditTargetSnapshot(
            transactionID: target.id,
            originalAmount: target.amount,
            originalTypeRaw: target.typeRawValue,
            originalPaymentMethodRaw: target.paymentMethodRawValue,
            originalCategoryID: target.category?.id,
            originalDate: target.date,
            originalNote: target.note
        )

        return AIPendingActionDraft(
            title: "Confirm Transaction Edit",
            subtitle: "\(INRFormatter.string(from: target.amount)) → \(INRFormatter.string(from: resolvedAmount)) • \(resolvedCategory?.name ?? "Uncategorized")",
            warningMessage: "Verify changes before updating this record.",
            payload: .editTransaction(
                snapshot: snapshot,
                newAmount: resolvedAmount,
                newPaymentMethodRaw: resolvedMethod.rawValue,
                newCategoryID: resolvedCategory?.id,
                newCategoryName: resolvedCategory?.name,
                newNote: resolvedNote,
                newDate: resolvedDate
            )
        )
    }

    static func prepareDeleteTransactionDraft(
        transactionID: UUID,
        in context: ModelContext
    ) throws -> AIPendingActionDraft {
        let all = try context.fetch(FetchDescriptor<Transaction>())
        guard let target = all.first(where: { $0.id == transactionID }) else {
            throw AIActionCommitError.targetRecordNotFound
        }
        guard target.isPersonalCashflow else {
            throw FinancialValidationError.nonPersonalTransactionType
        }

        let snapshot = AIEditTargetSnapshot(
            transactionID: target.id,
            originalAmount: target.amount,
            originalTypeRaw: target.typeRawValue,
            originalPaymentMethodRaw: target.paymentMethodRawValue,
            originalCategoryID: target.category?.id,
            originalDate: target.date,
            originalNote: target.note
        )

        return AIPendingActionDraft(
            title: "Confirm Transaction Deletion",
            subtitle: "\(INRFormatter.string(from: target.amount)) • \(target.category?.name ?? "Uncategorized") • \(FinancialQueryService.isoDayString(target.date))",
            warningMessage: "Deleting this transaction permanently removes it from reports and budgets.",
            payload: .deleteTransaction(snapshot: snapshot, categoryName: target.category?.name)
        )
    }

    static func prepareBudgetDraft(
        amount: Decimal,
        kind: BudgetKind,
        categoryNameHint: String?,
        monthAnchorDate: Date,
        in context: ModelContext
    ) throws -> AIPendingActionDraft {
        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let targetCategory: Category?
        if kind == .category {
            let expenseCategories = activeMatchingCategories(for: .expense, from: categories)
            guard let matched = matchCategory(hint: categoryNameHint, in: expenseCategories) else {
                throw FinancialValidationError.missingBudgetCategory
            }
            targetCategory = matched
        } else {
            targetCategory = nil
        }

        let window = BudgetService.monthWindow(for: monthAnchorDate)
        if let err = FinancialValidationService.validateBudget(
            amount: amount,
            kind: kind,
            category: targetCategory,
            startDate: window.start,
            endDate: window.displayEnd
        ) {
            throw err
        }

        let existingBudgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        let monthBudgets = BudgetService.budgets(in: monthAnchorDate, from: existingBudgets)
        let existing = monthBudgets.first {
            if kind == .overall { return $0.kind == .overall }
            return $0.kind == .category && $0.category?.id == targetCategory?.id
        }

        let actionWord = existing == nil ? "Create" : "Update"
        let scopeTitle = kind == .overall ? "Overall Monthly Budget" : "\(targetCategory?.name ?? "Category") Budget"

        return AIPendingActionDraft(
            title: "\(actionWord) \(scopeTitle)",
            subtitle: "\(INRFormatter.string(from: amount)) for \(window.title)",
            warningMessage: existing.map { "Replaces current limit of \(INRFormatter.string(from: $0.amount))." },
            payload: .upsertBudget(
                existingBudgetID: existing?.id,
                existingBudgetAmount: existing?.amount,
                amount: amount,
                kindRaw: kind.rawValue,
                categoryID: targetCategory?.id,
                categoryName: targetCategory?.name,
                monthAnchorDate: monthAnchorDate
            )
        )
    }

    // MARK: - Explicit User-Confirmed Commits Only

    static func commitDraft(
        _ draft: AIPendingActionDraft,
        in context: ModelContext,
        privacy: AIPrivacySettings? = nil,
        isAppLocked: Bool? = nil,
        committedLedger: AICommittedDraftLedger? = nil,
        operations: PersistenceContextOperations = .live
    ) throws -> AIPendingActionDraft {
        let resolvedPrivacy = privacy ?? AIChatStorageService.shared.privacySettings
        let resolvedLocked = isAppLocked ?? (AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked)
        let ledger = committedLedger ?? AICommittedDraftLedger.shared

        // Live authorization & App Lock check at exact commit boundary (P6-03).
        guard resolvedPrivacy.allowFinancialDataAccess else {
            throw AIActionCommitError.appLockedOrUnauthorized
        }
        guard resolvedPrivacy.allowDraftPreparation else {
            throw AIActionCommitError.draftPreparationDisabled
        }
        if resolvedPrivacy.requireAppUnlockForAI && resolvedLocked {
            throw AIActionCommitError.appLockedOrUnauthorized
        }

        // Durable idempotency guard checked across BOTH primary SwiftData SQLite store and secondary ledger (P7.1-21).
        let targetDraftID = draft.id
        let existingSQLiteCommits = try context.fetch(
            FetchDescriptor<AICommittedActionRecord>(predicate: #Predicate { $0.draftID == targetDraftID })
        )
        guard draft.status == .awaitingConfirmation,
              existingSQLiteCommits.isEmpty,
              !ledger.hasCommitted(draft.id) else {
            throw AIActionCommitError.actionAlreadyResolved
        }

        func makeAtomicMarkerHook(actionKind: String, targetRecordID: UUID?) -> AtomicPreSaveHook {
            { saveContext in
                let dupCheck = try saveContext.fetch(
                    FetchDescriptor<AICommittedActionRecord>(predicate: #Predicate { $0.draftID == targetDraftID })
                )
                guard dupCheck.isEmpty else {
                    throw AIActionCommitError.actionAlreadyResolved
                }
                let marker = AICommittedActionRecord(
                    draftID: targetDraftID,
                    actionKind: actionKind,
                    targetRecordID: targetRecordID
                )
                saveContext.insert(marker)
                return { saveContext.delete(marker) }
            }
        }

        var resolved = draft
        let targetRecordID: UUID?
        let actionKindLabel: String

        switch draft.payload {
        case let .createPersonalTransaction(amount, typeRaw, paymentMethodRaw, categoryID, _, note, date):
            let txType = TransactionType(rawValue: typeRaw) ?? .expense
            let method = PaymentMethod(rawValue: paymentMethodRaw) ?? .upi
            let categories = try context.fetch(FetchDescriptor<Category>())
            let category = categoryID.flatMap { cid in categories.first { $0.id == cid } }
            if let categoryID, category == nil {
                _ = categoryID
                throw AIActionCommitError.targetRecordModifiedExternally
            }
            if let validationErr = FinancialValidationService.validatePersonalTransaction(
                amount: amount,
                type: txType,
                category: category,
                allowArchivedCategory: false
            ) {
                throw validationErr
            }
            let createdTx = try QuickAddService.savePersonalTransaction(
                amount: amount,
                type: txType,
                paymentMethod: method,
                category: category,
                note: note,
                date: date,
                in: context,
                operations: operations,
                atomicPreSave: makeAtomicMarkerHook(actionKind: "create_personal_transaction", targetRecordID: nil)
            )
            targetRecordID = createdTx.id
            actionKindLabel = "create_personal_transaction"

        case let .createFriendLedger(friendID, _, amount, ledgerKindRaw, paymentMethodRaw, note, date):
            let friends = try context.fetch(FetchDescriptor<Friend>())
            guard let friend = friends.first(where: { $0.id == friendID }) else {
                throw FriendLedgerService.LedgerError.missingFriend
            }
            let kind = FriendLedgerEntryKind(rawValue: ledgerKindRaw) ?? .receivable
            let method = PaymentMethod(rawValue: paymentMethodRaw) ?? .upi
            try FriendLedgerService.addEntry(
                for: friend,
                amount: amount,
                kind: kind,
                paymentMethod: method,
                note: note,
                date: date,
                allowExcessAsAdvance: false,
                in: context,
                operations: operations,
                atomicPreSave: makeAtomicMarkerHook(actionKind: "create_friend_ledger", targetRecordID: friend.id)
            )
            targetRecordID = friend.id
            actionKindLabel = "create_friend_ledger"

        case let .editTransaction(snapshot, newAmount, newPaymentMethodRaw, newCategoryID, _, newNote, newDate):
            let all = try context.fetch(FetchDescriptor<Transaction>())
            guard let target = all.first(where: { $0.id == snapshot.transactionID }) else {
                throw AIActionCommitError.targetRecordNotFound
            }
            guard matchesSnapshot(target, snapshot: snapshot) else {
                throw AIActionCommitError.targetRecordModifiedExternally
            }
            let categories = try context.fetch(FetchDescriptor<Category>())
            let newCat = newCategoryID.flatMap { cid in categories.first { $0.id == cid } }
            if let missingCategoryID = newCategoryID, newCat == nil {
                _ = missingCategoryID
                throw AIActionCommitError.targetRecordModifiedExternally
            }
            let allowArchived = (newCategoryID == snapshot.originalCategoryID)
            if let validationErr = FinancialValidationService.validatePersonalTransaction(
                amount: newAmount,
                type: target.type,
                category: newCat,
                allowArchivedCategory: allowArchived
            ) {
                throw validationErr
            }

            let method = PaymentMethod(rawValue: newPaymentMethodRaw) ?? target.paymentMethod
            let rollbackSnapshot = TransactionMutationSnapshot(transaction: target)
            target.amount = newAmount
            target.paymentMethod = method
            target.category = newCat
            target.note = newNote
            target.date = newDate

            let hook = makeAtomicMarkerHook(actionKind: "edit_transaction", targetRecordID: target.id)
            var markerRollback: (@MainActor () -> Void)?
            do {
                markerRollback = try hook(context)
                try operations.save(context)
                WidgetSnapshotService.scheduleRefresh(in: context)
                BudgetService.scheduleAlertEvaluationIfNeeded(in: context)
            } catch {
                markerRollback?()
                rollbackSnapshot.restore(onto: target)
                throw error
            }
            targetRecordID = target.id
            actionKindLabel = "edit_transaction"

        case let .deleteTransaction(snapshot, _):
            let all = try context.fetch(FetchDescriptor<Transaction>())
            guard let target = all.first(where: { $0.id == snapshot.transactionID }) else {
                throw AIActionCommitError.targetRecordNotFound
            }
            guard matchesSnapshot(target, snapshot: snapshot) else {
                throw AIActionCommitError.targetRecordModifiedExternally
            }
            try PersistenceRecovery.deleteTransaction(
                target,
                in: context,
                operations: operations,
                atomicPreSave: makeAtomicMarkerHook(actionKind: "delete_transaction", targetRecordID: snapshot.transactionID)
            )
            WidgetSnapshotService.scheduleRefresh(in: context)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: context)
            targetRecordID = snapshot.transactionID
            actionKindLabel = "delete_transaction"

        case let .upsertBudget(existingBudgetID, existingBudgetAmount, amount, kindRaw, categoryID, _, monthAnchorDate):
            let kind = BudgetKind(rawValue: kindRaw) ?? .overall
            let categories = try context.fetch(FetchDescriptor<Category>())
            let resolvedCategory: Category? = categoryID.flatMap { cid in categories.first { $0.id == cid } }
            if kind == .category {
                guard resolvedCategory != nil else {
                    throw FinancialValidationError.missingBudgetCategory
                }
            }

            let window = BudgetService.monthWindow(for: monthAnchorDate)
            if let err = FinancialValidationService.validateBudget(
                amount: amount,
                kind: kind,
                category: resolvedCategory,
                startDate: window.start,
                endDate: window.displayEnd
            ) {
                throw err
            }

            let currentBudgets = try context.fetch(FetchDescriptor<Budget>())
            let monthBudgets = BudgetService.budgets(in: monthAnchorDate, from: currentBudgets)
            let currentMatching = monthBudgets.first {
                if kind == .overall { return $0.kind == .overall }
                return $0.kind == .category && $0.category?.id == resolvedCategory?.id
            }

            if let expectedID = existingBudgetID {
                guard let currentMatching,
                      currentMatching.id == expectedID,
                      (existingBudgetAmount == nil || currentMatching.amount == existingBudgetAmount) else {
                    throw AIActionCommitError.targetRecordModifiedExternally
                }
            } else if currentMatching != nil {
                throw AIActionCommitError.targetRecordModifiedExternally
            }

            let hook = makeAtomicMarkerHook(actionKind: "upsert_budget", targetRecordID: existingBudgetID)
            if kind == .overall {
                let b = try BudgetService.upsertOverallBudget(
                    amount: amount,
                    monthDate: monthAnchorDate,
                    in: context,
                    operations: operations,
                    atomicPreSave: hook
                )
                targetRecordID = b.id
            } else if let category = resolvedCategory {
                let b = try BudgetService.upsertCategoryBudget(
                    category: category,
                    amount: amount,
                    monthDate: monthAnchorDate,
                    in: context,
                    operations: operations,
                    atomicPreSave: hook
                )
                targetRecordID = b.id
            } else {
                throw FinancialValidationError.missingBudgetCategory
            }
            actionKindLabel = "upsert_budget"
        }

        // Secondary JSON ledger mirror is best-effort ONLY after atomic SQLite commit succeeded,
        // so a secondary JSON write error never masks or destabilizes the committed transaction (P7.1-21).
        try? ledger.recordCommitted(
            draftID: draft.id,
            actionKind: actionKindLabel,
            targetRecordID: targetRecordID,
            excludeFromBackup: resolvedPrivacy.excludeAIChatsFromCloudBackup
        )
        resolved.status = .confirmed
        return resolved
    }

    private static func activeMatchingCategories(for type: TransactionType, from categories: [Category]) -> [Category] {
        categories.filter { category in
            guard !category.isArchived else { return false }
            switch type {
            case .expense:
                return category.kind == .expense || category.kind == .both
            case .income:
                return category.kind == .income || category.kind == .both
            case .friendPayment, .friendRepayment:
                return false
            }
        }
    }

    private static func matchesSnapshot(_ tx: Transaction, snapshot: AIEditTargetSnapshot) -> Bool {
        tx.amount == snapshot.originalAmount
            && tx.typeRawValue == snapshot.originalTypeRaw
            && tx.paymentMethodRawValue == snapshot.originalPaymentMethodRaw
            && tx.category?.id == snapshot.originalCategoryID
            && tx.note == snapshot.originalNote
            && abs(tx.date.timeIntervalSince(snapshot.originalDate)) < 1.0
    }

    private static func matchCategory(hint: String?, in categories: [Category]) -> Category? {
        guard let hint = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty else {
            return nil
        }
        if let exact = categories.first(where: { $0.name.caseInsensitiveCompare(hint) == .orderedSame }) {
            return exact
        }
        if let partial = categories.first(where: {
            $0.name.localizedCaseInsensitiveContains(hint) || hint.localizedCaseInsensitiveContains($0.name)
        }) {
            return partial
        }
        let lower = hint.lowercased()
        let keywordMatches: [(String, String)] = [
            ("lunch", "Food"), ("dinner", "Food"), ("breakfast", "Food"), ("coffee", "Food"),
            ("chai", "Food"), ("zomato", "Food"), ("swiggy", "Food"), ("restaurant", "Food"),
            ("grocery", "Grocer"), ("vegetable", "Grocer"), ("milk", "Grocer"),
            ("petrol", "Transport"), ("diesel", "Transport"), ("uber", "Transport"), ("ola", "Transport"),
            ("metro", "Transport"), ("cab", "Transport"), ("auto", "Transport"),
            ("medicine", "Health"), ("doctor", "Health"), ("pharmacy", "Health"),
            ("electricity", "Bill"), ("wifi", "Bill"), ("internet", "Bill"), ("recharge", "Bill"),
            ("rent", "Rent"), ("movie", "Entertainment"), ("netflix", "Entertainment"),
            ("amazon", "Shopping"), ("flipkart", "Shopping"), ("salary", "Salary")
        ]
        for (kw, catPrefix) in keywordMatches where lower.contains(kw) {
            if let hit = categories.first(where: { $0.name.localizedCaseInsensitiveContains(catPrefix) }) {
                return hit
            }
        }
        return nil
    }
}
