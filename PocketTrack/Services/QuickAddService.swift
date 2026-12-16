//
//  QuickAddService.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Unified persistence service used by both Quick Add UI and Shortcuts App Intents.
/// Guarantees personal totals and friend ledger integrity stay isolated and validated.
@MainActor
enum QuickAddService {
    enum SaveError: LocalizedError, Equatable {
        case invalidPersonalType
        case incompatibleCategory
        case archivedCategory

        var errorDescription: String? {
            switch self {
            case .invalidPersonalType:
                return "Invalid transaction type."
            case .incompatibleCategory:
                return "Selected category does not match the transaction type."
            case .archivedCategory:
                return "Selected category is archived. Choose an active category before saving."
            }
        }
    }

    @discardableResult
    static func savePersonalTransaction(
        amount: Decimal,
        type: TransactionType,
        paymentMethod: PaymentMethod,
        category: Category?,
        note: String,
        date: Date,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live,
        atomicPreSave: AtomicPreSaveHook? = nil,
        onPostCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws -> Transaction {
        if let validationError = FinancialValidationService.validatePersonalTransaction(
            amount: amount,
            type: type,
            category: category,
            allowArchivedCategory: false
        ) {
            switch validationError {
            case .nonPersonalTransactionType:
                throw SaveError.invalidPersonalType
            case .archivedCategorySelected:
                throw SaveError.archivedCategory
            case .incompatibleCategoryKind:
                throw SaveError.incompatibleCategory
            default:
                throw validationError
            }
        }

        let cleanedNote = QuickAddURLParser.sanitizeNote(note)
        let transaction = Transaction(
            amount: amount,
            type: type,
            paymentMethod: paymentMethod,
            category: category,
            note: cleanedNote,
            date: date,
            friend: nil
        )
        context.insert(transaction)
        do {
            let rollbackHook = try atomicPreSave?(context)
            do {
                try operations.save(context)
                onPostCommit(context)
                return transaction
            } catch {
                rollbackHook?()
                throw error
            }
        } catch {
            PersistenceRecovery.discardPendingInsert(transaction, from: context)
            throw error
        }
    }

    static func saveFriendTransaction(
        friend: Friend?,
        amount: Decimal,
        ledgerKind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        allowExcessAsAdvance: Bool,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) throws {
        guard let friend else {
            throw FriendLedgerService.LedgerError.missingFriend
        }

        try FriendLedgerService.addEntry(
            for: friend,
            amount: amount,
            kind: ledgerKind,
            paymentMethod: paymentMethod,
            note: QuickAddURLParser.sanitizeNote(note),
            date: date,
            allowExcessAsAdvance: allowExcessAsAdvance,
            in: context,
            operations: operations
        )
    }
}
