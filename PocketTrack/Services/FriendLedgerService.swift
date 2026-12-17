//
//  FriendLedgerService.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Coordinates atomic creation, updating, validation, and deletion of friend ledger entries
/// alongside their linked `Transaction` records so balances and history stay consistent.
@MainActor
enum FriendLedgerService {
    enum LedgerError: LocalizedError, Equatable {
        case missingFriend
        case repaymentExceedsReceivable(outstanding: Decimal)
        case repaymentExceedsPayable(outstanding: Decimal)
        case cannotDeleteFriendWithBalance(balance: Decimal)

        var errorDescription: String? {
            switch self {
            case .missingFriend:
                return "Select a friend before saving."
            case .repaymentExceedsReceivable(let outstanding):
                if outstanding <= .zero {
                    return "This friend does not owe you anything. Record this as a new loan/advance instead."
                }
                return "Repayment exceeds the \(INRFormatter.string(from: outstanding)) this friend owes you. Enable excess-as-advance to record the difference as a loan."
            case .repaymentExceedsPayable(let outstanding):
                if outstanding <= .zero {
                    return "You do not owe this friend anything. Record this as a payment for them instead."
                }
                return "Repayment exceeds the \(INRFormatter.string(from: outstanding)) you owe. Enable excess-as-advance to record the difference as an advance."
            case .cannotDeleteFriendWithBalance(let balance):
                let formatted = INRFormatter.string(from: balance < .zero ? -balance : balance)
                if balance > .zero {
                    return "Cannot delete while this friend still owes you \(formatted). Settle or adjust their ledger first."
                } else {
                    return "Cannot delete while you still owe this friend \(formatted). Settle or adjust their ledger first."
                }
            }
        }
    }

    /// Computes the baseline friend balance excluding a given entry owned by `friend` (used when editing an entry).
    static func baselineBalance(for friend: Friend, excluding entry: FriendLedgerEntry?) -> Decimal {
        guard let entry,
              entry.friend?.id == friend.id || friend.ledgerEntries.contains(where: { $0.id == entry.id }) else {
            return friend.balance
        }
        return friend.balance - entry.signedAmount
    }

    /// Validates whether a repayment of `amount` is allowed against `baselineBalance`.
    static func validateRepayment(
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        baselineBalance: Decimal,
        allowExcessAsAdvance: Bool
    ) -> LedgerError? {
        guard !allowExcessAsAdvance else { return nil }

        switch kind {
        case .repaymentFromFriend:
            let owedToMe = max(Decimal.zero, baselineBalance)
            if amount > owedToMe {
                return .repaymentExceedsReceivable(outstanding: owedToMe)
            }
            return nil
        case .repaymentToFriend:
            let iOwe = max(Decimal.zero, -baselineBalance)
            if amount > iOwe {
                return .repaymentExceedsPayable(outstanding: iOwe)
            }
            return nil
        case .receivable, .payable:
            return nil
        }
    }

    /// Inserts a new ledger entry (splitting excess into an explicit loan/advance if requested)
    /// and creates synchronized linked `Transaction` record(s) excluded from personal totals.
    static func addEntry(
        for friend: Friend,
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        allowExcessAsAdvance: Bool,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live,
        atomicPreSave: AtomicPreSaveHook? = nil
    ) throws {
        if let amountError = FinancialValidationService.validateAmount(amount) {
            throw amountError
        }

        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        if let validationError = validateRepayment(
            amount: amount,
            kind: kind,
            baselineBalance: friend.balance,
            allowExcessAsAdvance: allowExcessAsAdvance
        ) {
            throw validationError
        }

        var insertedEntries: [FriendLedgerEntry] = []
        var insertedTransactions: [Transaction] = []

        if allowExcessAsAdvance && kind == .repaymentFromFriend {
            let owedToMe = max(Decimal.zero, friend.balance)
            if amount > owedToMe {
                if owedToMe > .zero {
                    let pair = insertSingleEntry(
                        for: friend,
                        amount: owedToMe,
                        kind: .repaymentFromFriend,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Settled outstanding balance" : "\(cleanNote) (Settlement)",
                        date: date,
                        in: context
                    )
                    insertedEntries.append(pair.entry)
                    insertedTransactions.append(pair.transaction)
                }
                let excess = amount - owedToMe
                let pair = insertSingleEntry(
                    for: friend,
                    amount: excess,
                    kind: .payable,
                    paymentMethod: paymentMethod,
                    note: cleanNote.isEmpty ? "Advance from \(friend.name)" : "\(cleanNote) (Advance)",
                    date: date,
                    in: context
                )
                insertedEntries.append(pair.entry)
                insertedTransactions.append(pair.transaction)
                try saveOrDiscardInserts(entries: insertedEntries, transactions: insertedTransactions, in: context, operations: operations, atomicPreSave: atomicPreSave)
                return
            }
        }

        if allowExcessAsAdvance && kind == .repaymentToFriend {
            let iOwe = max(Decimal.zero, -friend.balance)
            if amount > iOwe {
                if iOwe > .zero {
                    let pair = insertSingleEntry(
                        for: friend,
                        amount: iOwe,
                        kind: .repaymentToFriend,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Settled amount owed" : "\(cleanNote) (Settlement)",
                        date: date,
                        in: context
                    )
                    insertedEntries.append(pair.entry)
                    insertedTransactions.append(pair.transaction)
                }
                let excess = amount - iOwe
                let pair = insertSingleEntry(
                    for: friend,
                    amount: excess,
                    kind: .receivable,
                    paymentMethod: paymentMethod,
                    note: cleanNote.isEmpty ? "Advance to \(friend.name)" : "\(cleanNote) (Advance)",
                    date: date,
                    in: context
                )
                insertedEntries.append(pair.entry)
                insertedTransactions.append(pair.transaction)
                try saveOrDiscardInserts(entries: insertedEntries, transactions: insertedTransactions, in: context, operations: operations, atomicPreSave: atomicPreSave)
                return
            }
        }

        let pair = insertSingleEntry(
            for: friend,
            amount: amount,
            kind: kind,
            paymentMethod: paymentMethod,
            note: cleanNote,
            date: date,
            in: context
        )
        insertedEntries.append(pair.entry)
        insertedTransactions.append(pair.transaction)
        try saveOrDiscardInserts(entries: insertedEntries, transactions: insertedTransactions, in: context, operations: operations, atomicPreSave: atomicPreSave)
    }

    /// Updates an existing ledger entry and keeps its linked `Transaction` synchronized.
    static func updateEntry(
        _ entry: FriendLedgerEntry,
        friend: Friend,
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        allowExcessAsAdvance: Bool,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) throws {
        if let amountError = FinancialValidationService.validateAmount(amount) {
            throw amountError
        }

        let baseline = baselineBalance(for: friend, excluding: entry)
        if let validationError = validateRepayment(
            amount: amount,
            kind: kind,
            baselineBalance: baseline,
            allowExcessAsAdvance: allowExcessAsAdvance
        ) {
            throw validationError
        }

        let originalEntryFriend = entry.friend
        let originalEntryAmount = entry.amount
        let originalEntryKindRaw = entry.kindRawValue
        let originalEntryPaymentRaw = entry.paymentMethodRawValue
        let originalEntryNote = entry.note
        let originalEntryDate = entry.date
        let originalLinked = entry.linkedTransaction
        let originalLinkedSnapshot = originalLinked.map { TransactionMutationSnapshot(transaction: $0) }

        var newlyInsertedEntries: [FriendLedgerEntry] = []
        var newlyInsertedTransactions: [Transaction] = []

        func restoreUpdateState() {
            for insertedEntry in newlyInsertedEntries {
                insertedEntry.linkedTransaction = nil
                insertedEntry.friend = nil
                context.delete(insertedEntry)
            }
            for insertedTransaction in newlyInsertedTransactions {
                PersistenceRecovery.discardPendingInsert(insertedTransaction, from: context)
            }

            entry.friend = originalEntryFriend
            entry.amount = originalEntryAmount
            entry.kindRawValue = originalEntryKindRaw
            entry.paymentMethodRawValue = originalEntryPaymentRaw
            entry.note = originalEntryNote
            entry.date = originalEntryDate
            entry.linkedTransaction = originalLinked

            if let originalLinked, let originalLinkedSnapshot {
                originalLinkedSnapshot.restore(onto: originalLinked)
            }
        }

        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        if allowExcessAsAdvance && kind == .repaymentFromFriend {
            let owedToMe = max(Decimal.zero, baseline)
            if amount > owedToMe {
                let excess = amount - owedToMe
                if owedToMe > .zero {
                    if let created = applyEntryUpdate(
                        entry,
                        friend: friend,
                        amount: owedToMe,
                        kind: .repaymentFromFriend,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Settled outstanding balance" : "\(cleanNote) (Settlement)",
                        date: date,
                        in: context
                    ) {
                        newlyInsertedTransactions.append(created)
                    }
                    let pair = insertSingleEntry(
                        for: friend,
                        amount: excess,
                        kind: .payable,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Advance from \(friend.name)" : "\(cleanNote) (Advance)",
                        date: date,
                        in: context
                    )
                    newlyInsertedEntries.append(pair.entry)
                    newlyInsertedTransactions.append(pair.transaction)
                } else {
                    if let created = applyEntryUpdate(
                        entry,
                        friend: friend,
                        amount: excess,
                        kind: .payable,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Advance from \(friend.name)" : "\(cleanNote) (Advance)",
                        date: date,
                        in: context
                    ) {
                        newlyInsertedTransactions.append(created)
                    }
                }
                do {
                    try operations.save(context)
                    return
                } catch {
                    restoreUpdateState()
                    throw error
                }
            }
        }

        if allowExcessAsAdvance && kind == .repaymentToFriend {
            let iOwe = max(Decimal.zero, -baseline)
            if amount > iOwe {
                let excess = amount - iOwe
                if iOwe > .zero {
                    if let created = applyEntryUpdate(
                        entry,
                        friend: friend,
                        amount: iOwe,
                        kind: .repaymentToFriend,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Settled amount owed" : "\(cleanNote) (Settlement)",
                        date: date,
                        in: context
                    ) {
                        newlyInsertedTransactions.append(created)
                    }
                    let pair = insertSingleEntry(
                        for: friend,
                        amount: excess,
                        kind: .receivable,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Advance to \(friend.name)" : "\(cleanNote) (Advance)",
                        date: date,
                        in: context
                    )
                    newlyInsertedEntries.append(pair.entry)
                    newlyInsertedTransactions.append(pair.transaction)
                } else {
                    if let created = applyEntryUpdate(
                        entry,
                        friend: friend,
                        amount: excess,
                        kind: .receivable,
                        paymentMethod: paymentMethod,
                        note: cleanNote.isEmpty ? "Advance to \(friend.name)" : "\(cleanNote) (Advance)",
                        date: date,
                        in: context
                    ) {
                        newlyInsertedTransactions.append(created)
                    }
                }
                do {
                    try operations.save(context)
                    return
                } catch {
                    restoreUpdateState()
                    throw error
                }
            }
        }

        if let created = applyEntryUpdate(
            entry,
            friend: friend,
            amount: amount,
            kind: kind,
            paymentMethod: paymentMethod,
            note: cleanNote,
            date: date,
            in: context
        ) {
            newlyInsertedTransactions.append(created)
        }

        do {
            try operations.save(context)
        } catch {
            restoreUpdateState()
            throw error
        }
    }

    private static func saveOrDiscardInserts(
        entries: [FriendLedgerEntry],
        transactions: [Transaction],
        in context: ModelContext,
        operations: PersistenceContextOperations,
        atomicPreSave: AtomicPreSaveHook? = nil
    ) throws {
        var rollbackHook: (@MainActor () -> Void)?
        do {
            rollbackHook = try atomicPreSave?(context)
            try operations.save(context)
        } catch {
            rollbackHook?()
            for entry in entries {
                entry.linkedTransaction = nil
                entry.friend = nil
                context.delete(entry)
            }
            for tx in transactions {
                PersistenceRecovery.discardPendingInsert(tx, from: context)
            }
            throw error
        }
    }

    @discardableResult
    private static func applyEntryUpdate(
        _ entry: FriendLedgerEntry,
        friend: Friend,
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        in context: ModelContext
    ) -> Transaction? {
        entry.friend = friend
        entry.amount = amount
        entry.kind = kind
        entry.paymentMethod = paymentMethod
        entry.note = note
        entry.date = date

        if let linked = entry.linkedTransaction {
            linked.amount = amount
            linked.type = entry.linkedTransactionType
            linked.paymentMethod = paymentMethod
            linked.note = note
            linked.date = date
            linked.friend = friend
            return nil
        } else {
            let linked = makeLinkedTransaction(for: entry, friend: friend)
            context.insert(linked)
            entry.linkedTransaction = linked
            return linked
        }
    }

    /// Safely deletes a ledger entry along with its linked `Transaction` (if any).
    static func deleteEntry(
        _ entry: FriendLedgerEntry,
        in context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        operations: PersistenceContextOperations = .live
    ) throws {
        let hadPriorChanges = context.hasChanges
        let receiptFilename: String?

        if !hadPriorChanges {
            receiptFilename = entry.linkedTransaction?.receiptPhotoFilename
            if let linked = entry.linkedTransaction {
                entry.linkedTransaction = nil
                linked.ledgerEntry = nil
                context.delete(linked)
            }
            entry.friend = nil
            context.delete(entry)
            do {
                try operations.save(context)
            } catch {
                context.rollback()
                throw error
            }
            attachmentStorage.deleteFileIfUnreferenced(receiptFilename, in: context, operations: operations)
            return
        }

        let targetID = entry.id
        let isolatedContext = ModelContext(context.container)
        isolatedContext.autosaveEnabled = false
        let descriptor = FetchDescriptor<FriendLedgerEntry>(predicate: #Predicate { $0.id == targetID })
        guard let isolatedEntry = try isolatedContext.fetch(descriptor).first else {
            // Transient unpersisted entry when unrelated edits exist on `context`.
            receiptFilename = entry.linkedTransaction?.receiptPhotoFilename
            if let linked = entry.linkedTransaction {
                entry.linkedTransaction = nil
                PersistenceRecovery.discardPendingInsert(linked, from: context)
            }
            entry.friend = nil
            context.delete(entry)
            try operations.save(context)
            attachmentStorage.deleteFileIfUnreferenced(receiptFilename, in: context, operations: operations)
            return
        }

        receiptFilename = isolatedEntry.linkedTransaction?.receiptPhotoFilename
        if let linked = isolatedEntry.linkedTransaction {
            isolatedEntry.linkedTransaction = nil
            linked.ledgerEntry = nil
            isolatedContext.delete(linked)
        }
        isolatedEntry.friend = nil
        isolatedContext.delete(isolatedEntry)
        try operations.save(isolatedContext)
        attachmentStorage.deleteFileIfUnreferenced(receiptFilename, in: isolatedContext, operations: operations)
    }

    /// Deletes a friend only when their outstanding balance is zero, cleaning up all settled ledger entries and linked transactions.
    static func deleteFriend(
        _ friend: Friend,
        in context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        operations: PersistenceContextOperations = .live
    ) throws {
        guard friend.balance == .zero else {
            throw LedgerError.cannotDeleteFriendWithBalance(balance: friend.balance)
        }

        let hadPriorChanges = context.hasChanges
        if !hadPriorChanges {
            let photoFilename = friend.profilePhotoFilename
            var receiptFilenames: [String] = []

            for entry in friend.ledgerEntries {
                if let linked = entry.linkedTransaction {
                    if let receipt = linked.receiptPhotoFilename {
                        receiptFilenames.append(receipt)
                    }
                    entry.linkedTransaction = nil
                    linked.ledgerEntry = nil
                    context.delete(linked)
                }
                context.delete(entry)
            }

            for transaction in friend.transactions {
                transaction.friend = nil
            }

            context.delete(friend)
            do {
                try operations.save(context)
            } catch {
                context.rollback()
                throw error
            }

            attachmentStorage.deleteFileIfUnreferenced(photoFilename, in: context, operations: operations)
            for receipt in receiptFilenames {
                attachmentStorage.deleteFileIfUnreferenced(receipt, in: context, operations: operations)
            }
            return
        }

        let friendID = friend.id
        let isolatedContext = ModelContext(context.container)
        isolatedContext.autosaveEnabled = false
        let descriptor = FetchDescriptor<Friend>(predicate: #Predicate { $0.id == friendID })
        guard let isolatedFriend = try isolatedContext.fetch(descriptor).first else {
            context.delete(friend)
            try operations.save(context)
            return
        }

        let photoFilename = isolatedFriend.profilePhotoFilename
        var receiptFilenames: [String] = []

        for entry in isolatedFriend.ledgerEntries {
            if let linked = entry.linkedTransaction {
                if let receipt = linked.receiptPhotoFilename {
                    receiptFilenames.append(receipt)
                }
                entry.linkedTransaction = nil
                linked.ledgerEntry = nil
                isolatedContext.delete(linked)
            }
            isolatedContext.delete(entry)
        }

        for transaction in isolatedFriend.transactions {
            transaction.friend = nil
        }

        isolatedContext.delete(isolatedFriend)
        try operations.save(isolatedContext)

        attachmentStorage.deleteFileIfUnreferenced(photoFilename, in: isolatedContext, operations: operations)
        for receipt in receiptFilenames {
            attachmentStorage.deleteFileIfUnreferenced(receipt, in: isolatedContext, operations: operations)
        }
    }

    @discardableResult
    private static func insertSingleEntry(
        for friend: Friend,
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        in context: ModelContext
    ) -> (entry: FriendLedgerEntry, transaction: Transaction) {
        let entry = FriendLedgerEntry(
            amount: amount,
            kind: kind,
            paymentMethod: paymentMethod,
            note: note,
            date: date,
            friend: friend
        )
        let linked = makeLinkedTransaction(for: entry, friend: friend)
        entry.linkedTransaction = linked

        context.insert(entry)
        context.insert(linked)
        return (entry, linked)
    }

    private static func makeLinkedTransaction(for entry: FriendLedgerEntry, friend: Friend) -> Transaction {
        let transaction = Transaction(
            amount: entry.amount,
            type: entry.linkedTransactionType,
            paymentMethod: entry.paymentMethod,
            category: nil,
            note: entry.note,
            date: entry.date,
            friend: friend
        )
        transaction.ledgerEntry = entry
        return transaction
    }
}
