//
//  VoiceBatchPersistenceService.swift
//  PocketTrack
//
//  Validates and atomically persists multi-transaction Voice Capture batches
//  with strict Decimal amount rules, active-category compatibility checks,
//  cumulative friend-repayment balance verification, complete rollback on
//  any validation or storage failure, and idempotent duplicate-save guards.
//

import Foundation
import SwiftData

@MainActor
enum VoiceBatchPersistenceService {
    struct CommitSummary: Sendable, Equatable {
        let savedPersonalCount: Int
        let savedFriendEntryCount: Int

        var totalSavedCount: Int {
            savedPersonalCount + savedFriendEntryCount
        }
    }

    enum BatchCommitError: LocalizedError, Equatable {
        case emptyBatch
        case alreadyCommitted
        case validationFailed(itemID: UUID, message: String)
        case persistenceFailed(String)

        var errorDescription: String? {
            switch self {
            case .emptyBatch:
                return "Add at least one transaction before saving."
            case .alreadyCommitted:
                return "These voice transactions have already been saved."
            case .validationFailed(_, let message):
                return message
            case .persistenceFailed(let detail):
                return "Unable to save transactions: \(detail)"
            }
        }
    }

    /// Validates every item in the batch without mutating SwiftData state.
    /// Returns per-item validation error messages keyed by `VoiceDraftItem.id`.
    static func validateBatch(
        _ items: [VoiceDraftItem],
        in context: ModelContext
    ) -> [UUID: String] {
        guard !items.isEmpty else { return [:] }

        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let friends = (try? context.fetch(FetchDescriptor<Friend>())) ?? []
        let categoryByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let friendByID = Dictionary(uniqueKeysWithValues: friends.map { ($0.id, $0) })

        var projectedFriendBalances = Dictionary(uniqueKeysWithValues: friends.map { ($0.id, $0.balance) })
        var errors: [UUID: String] = [:]

        for item in items {
            if let message = validateSingleItem(
                item,
                categoryByID: categoryByID,
                friendByID: friendByID,
                projectedFriendBalances: &projectedFriendBalances
            ) {
                errors[item.id] = message
            }
        }
        return errors
    }

    /// Atomically validates and persists all items in ONE `ModelContext.save()` transaction.
    /// If any validation rule or `save()` fails, zero transactions or friend ledger entries are committed.
    @discardableResult
    static func commitBatch(
        _ items: [VoiceDraftItem],
        batchID: UUID,
        committedBatchIDs: inout Set<UUID>,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live,
        atomicPreSave: AtomicPreSaveHook? = nil,
        onPostCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws -> CommitSummary {
        guard !items.isEmpty else {
            throw BatchCommitError.emptyBatch
        }
        guard !committedBatchIDs.contains(batchID) else {
            throw BatchCommitError.alreadyCommitted
        }

        let categories = try context.fetch(FetchDescriptor<Category>())
        let friends = try operations.fetchFriends(context)
        let categoryByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let friendByID = Dictionary(uniqueKeysWithValues: friends.map { ($0.id, $0) })

        var projectedBalances = Dictionary(uniqueKeysWithValues: friends.map { ($0.id, $0.balance) })

        // Pre-validate every item before inserting any model into SwiftData.
        for item in items {
            if let message = validateSingleItem(
                item,
                categoryByID: categoryByID,
                friendByID: friendByID,
                projectedFriendBalances: &projectedBalances
            ) {
                throw BatchCommitError.validationFailed(itemID: item.id, message: message)
            }
        }

        var insertedTransactions: [Transaction] = []
        var insertedEntries: [FriendLedgerEntry] = []
        var personalCount = 0
        var friendEntryCount = 0

        func cleanupAllBatchInserts() {
            for entry in insertedEntries {
                entry.linkedTransaction = nil
                entry.friend = nil
                context.delete(entry)
            }
            for tx in insertedTransactions {
                PersistenceRecovery.discardPendingInsert(tx, from: context)
            }
        }

        // Insert all validated entries in memory so one single `save` commits the entire batch atomically.
        var runtimeBalances = Dictionary(uniqueKeysWithValues: friends.map { ($0.id, $0.balance) })

        for item in items {
            guard let operation = item.operation,
                  case .success(let validAmount) = DecimalAmountParser.parse(item.amountText),
                  let paymentMethod = item.paymentMethod else {
                cleanupAllBatchInserts()
                throw BatchCommitError.validationFailed(itemID: item.id, message: "Incomplete transaction details.")
            }

            let cleanNote = QuickAddURLParser.sanitizeNote(item.note)

            if let personalType = operation.personalTransactionType {
                let category = item.categoryID.flatMap { categoryByID[$0] }
                let tx = Transaction(
                    amount: validAmount,
                    type: personalType,
                    paymentMethod: paymentMethod,
                    category: category,
                    note: cleanNote,
                    date: item.date,
                    friend: nil
                )
                context.insert(tx)
                insertedTransactions.append(tx)
                personalCount += 1
            } else if let ledgerKind = operation.friendLedgerKind,
                      let friendID = item.friendID,
                      let friend = friendByID[friendID] {
                let baselineBalance = runtimeBalances[friendID] ?? friend.balance
                let createdPairs = buildFriendLedgerInserts(
                    friend: friend,
                    amount: validAmount,
                    kind: ledgerKind,
                    baselineBalance: baselineBalance,
                    paymentMethod: paymentMethod,
                    note: cleanNote,
                    date: item.date,
                    allowExcessAsAdvance: item.allowExcessAsAdvance,
                    in: context
                )
                for pair in createdPairs {
                    runtimeBalances[friendID, default: .zero] += pair.entry.signedAmount
                    insertedEntries.append(pair.entry)
                    insertedTransactions.append(pair.transaction)
                    friendEntryCount += 1
                }
            } else {
                cleanupAllBatchInserts()
                throw BatchCommitError.validationFailed(itemID: item.id, message: "Select a friend before saving.")
            }
        }

        do {
            let rollbackHook = try atomicPreSave?(context)
            do {
                try operations.save(context)
                committedBatchIDs.insert(batchID)
                onPostCommit(context)
                return CommitSummary(
                    savedPersonalCount: personalCount,
                    savedFriendEntryCount: friendEntryCount
                )
            } catch {
                rollbackHook?()
                cleanupAllBatchInserts()
                throw BatchCommitError.persistenceFailed(error.localizedDescription)
            }
        } catch let batchError as BatchCommitError {
            cleanupAllBatchInserts()
            throw batchError
        } catch {
            cleanupAllBatchInserts()
            throw BatchCommitError.persistenceFailed(error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private static func validateSingleItem(
        _ item: VoiceDraftItem,
        categoryByID: [UUID: Category],
        friendByID: [UUID: Friend],
        projectedFriendBalances: inout [UUID: Decimal]
    ) -> String? {
        guard let operation = item.operation else {
            return "Select a transaction type for \"\(item.note.isEmpty ? item.sourceSegment : item.note)\"."
        }

        let validAmount: Decimal
        switch DecimalAmountParser.parse(item.amountText) {
        case .success(let decimal):
            validAmount = decimal
        case .failure(let error):
            return error.errorDescription ?? "Enter a valid amount."
        }

        guard item.paymentMethod != nil else {
            return "Select UPI or Cash for \(INRFormatter.string(from: validAmount))."
        }

        if let personalType = operation.personalTransactionType {
            let resolvedCategory = item.categoryID.flatMap { categoryByID[$0] }
            if let expectedID = item.categoryID, resolvedCategory == nil {
                _ = expectedID
                return "Selected category no longer exists. Choose another category."
            }
            if let validationError = FinancialValidationService.validatePersonalTransaction(
                amount: validAmount,
                type: personalType,
                category: resolvedCategory,
                allowArchivedCategory: false
            ) {
                return validationError.errorDescription
            }
            return nil
        }

        if let ledgerKind = operation.friendLedgerKind {
            guard let friendID = item.friendID, let friend = friendByID[friendID] else {
                return FriendLedgerService.LedgerError.missingFriend.localizedDescription
            }
            let currentBalance = projectedFriendBalances[friendID] ?? friend.balance
            if let ledgerError = FriendLedgerService.validateRepayment(
                amount: validAmount,
                kind: ledgerKind,
                baselineBalance: currentBalance,
                allowExcessAsAdvance: item.allowExcessAsAdvance
            ) {
                return ledgerError.errorDescription
            }
            // Project updated friend balance sequentially across this batch
            let delta: Decimal
            switch ledgerKind {
            case .receivable: delta = validAmount
            case .repaymentFromFriend: delta = -validAmount
            case .payable: delta = -validAmount
            case .repaymentToFriend: delta = validAmount
            }
            projectedFriendBalances[friendID] = currentBalance + delta
            return nil
        }

        return "Unsupported transaction configuration."
    }

    private static func buildFriendLedgerInserts(
        friend: Friend,
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        baselineBalance: Decimal,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        allowExcessAsAdvance: Bool,
        in context: ModelContext
    ) -> [(entry: FriendLedgerEntry, transaction: Transaction)] {
        func insertOne(
            amount: Decimal,
            kind: FriendLedgerEntryKind,
            note: String
        ) -> (entry: FriendLedgerEntry, transaction: Transaction) {
            let entry = FriendLedgerEntry(
                amount: amount,
                kind: kind,
                paymentMethod: paymentMethod,
                note: note,
                date: date,
                friend: friend
            )
            let linked = Transaction(
                amount: entry.amount,
                type: entry.linkedTransactionType,
                paymentMethod: entry.paymentMethod,
                category: nil,
                note: entry.note,
                date: entry.date,
                friend: friend
            )
            linked.ledgerEntry = entry
            entry.linkedTransaction = linked
            context.insert(entry)
            context.insert(linked)
            return (entry, linked)
        }

        if allowExcessAsAdvance && kind == .repaymentFromFriend {
            let owedToMe = max(Decimal.zero, baselineBalance)
            if amount > owedToMe {
                var pairs: [(FriendLedgerEntry, Transaction)] = []
                if owedToMe > .zero {
                    pairs.append(insertOne(
                        amount: owedToMe,
                        kind: .repaymentFromFriend,
                        note: note.isEmpty ? "Settled outstanding balance" : "\(note) (Settlement)"
                    ))
                }
                let excess = amount - owedToMe
                pairs.append(insertOne(
                    amount: excess,
                    kind: .payable,
                    note: note.isEmpty ? "Advance from \(friend.name)" : "\(note) (Advance)"
                ))
                return pairs
            }
        }

        if allowExcessAsAdvance && kind == .repaymentToFriend {
            let iOwe = max(Decimal.zero, -baselineBalance)
            if amount > iOwe {
                var pairs: [(FriendLedgerEntry, Transaction)] = []
                if iOwe > .zero {
                    pairs.append(insertOne(
                        amount: iOwe,
                        kind: .repaymentToFriend,
                        note: note.isEmpty ? "Settled amount owed" : "\(note) (Settlement)"
                    ))
                }
                let excess = amount - iOwe
                pairs.append(insertOne(
                    amount: excess,
                    kind: .receivable,
                    note: note.isEmpty ? "Advance to \(friend.name)" : "\(note) (Advance)"
                ))
                return pairs
            }
        }

        return [insertOne(amount: amount, kind: kind, note: note)]
    }
}
