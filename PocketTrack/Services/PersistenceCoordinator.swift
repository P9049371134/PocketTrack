//
//  PersistenceCoordinator.swift
//  PocketTrack
//
//  Centralizes testable SwiftData persistence seams, operation-specific state snapshots,
//  isolated recovery helpers, and F02 receipt replacement/removal coordination.
//

import Foundation
import SwiftData

/// Executed right before `ModelContext.save()` inside the exact same persistence transaction;
/// may return a cleanup closure to undo transient inserts if `save()` throws.
typealias AtomicPreSaveHook = @MainActor (_ saveContext: ModelContext) throws -> (@MainActor () -> Void)?

/// Injectable SwiftData persistence operations used to support fault-injection tests
/// while defaulting to direct `ModelContext` calls in production.
nonisolated struct PersistenceContextOperations: Sendable {
    var save: @MainActor @Sendable (ModelContext) throws -> Void
    var fetchFriends: @MainActor @Sendable (ModelContext) throws -> [Friend]
    var fetchTransactions: @MainActor @Sendable (ModelContext) throws -> [Transaction]

    static let live = PersistenceContextOperations(
        save: { context in
            try context.save()
        },
        fetchFriends: { context in
            try context.fetch(FetchDescriptor<Friend>())
        },
        fetchTransactions: { context in
            try context.fetch(FetchDescriptor<Transaction>())
        }
    )
}

/// Captures pre-mutation state for an edited `Transaction` so failed saves can restore
/// exact original properties and relationships without touching unrelated pending edits.
@MainActor
struct TransactionMutationSnapshot {
    let amount: Decimal
    let typeRawValue: String
    let paymentMethodRawValue: String
    let category: Category?
    let date: Date
    let note: String
    let receiptPhotoFilename: String?
    let friend: Friend?
    let ledgerEntry: FriendLedgerEntry?

    init(transaction: Transaction) {
        self.amount = transaction.amount
        self.typeRawValue = transaction.typeRawValue
        self.paymentMethodRawValue = transaction.paymentMethodRawValue
        self.category = transaction.category
        self.date = transaction.date
        self.note = transaction.note
        self.receiptPhotoFilename = transaction.receiptPhotoFilename
        self.friend = transaction.friend
        self.ledgerEntry = transaction.ledgerEntry
    }

    func restore(onto transaction: Transaction) {
        transaction.amount = amount
        transaction.typeRawValue = typeRawValue
        transaction.paymentMethodRawValue = paymentMethodRawValue
        transaction.category = category
        transaction.date = date
        transaction.note = note
        transaction.receiptPhotoFilename = receiptPhotoFilename
        transaction.friend = friend
        transaction.ledgerEntry = ledgerEntry
    }
}

/// Captures pre-mutation state for an edited `Friend` so failed saves restore original properties.
@MainActor
struct FriendMutationSnapshot {
    let name: String
    let phoneNumber: String?
    let note: String
    let profilePhotoFilename: String?

    init(friend: Friend) {
        self.name = friend.name
        self.phoneNumber = friend.phoneNumber
        self.note = friend.note
        self.profilePhotoFilename = friend.profilePhotoFilename
    }

    func restore(onto friend: Friend) {
        friend.name = name
        friend.phoneNumber = phoneNumber
        friend.note = note
        friend.profilePhotoFilename = profilePhotoFilename
    }
}

/// Coordinates failure-safe SwiftData mutations, deletions, and F02 receipt operations.
@MainActor
enum PersistenceRecovery {
    /// Discards a newly inserted transient `Transaction` if `save` failed.
    static func discardPendingInsert(_ transaction: Transaction, from context: ModelContext) {
        transaction.category = nil
        transaction.friend = nil
        transaction.ledgerEntry = nil
        context.delete(transaction)
    }

    /// Discards a newly inserted transient `Friend` if `save` failed.
    static func discardPendingInsert(_ friend: Friend, from context: ModelContext) {
        context.delete(friend)
    }

    /// Deletes a `Transaction` safely:
    /// - When `context` has no prior unrelated pending changes, deletes on `context` and calls
    ///   `context.rollback()` on failure so the target transaction returns cleanly.
    /// - When `context` already holds unrelated unsaved edits, executes the deletion in a separate
    ///   `ModelContext` sharing the same `ModelContainer` so unrelated edits are never discarded.
    static func deleteTransaction(
        _ transaction: Transaction,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live,
        atomicPreSave: AtomicPreSaveHook? = nil
    ) throws {
        let hadPriorChanges = context.hasChanges
        if !hadPriorChanges {
            context.delete(transaction)
            let rollbackHook = try atomicPreSave?(context)
            do {
                try operations.save(context)
            } catch {
                rollbackHook?()
                context.rollback()
                throw error
            }
            return
        }

        let targetID = transaction.id
        let isolatedContext = ModelContext(context.container)
        isolatedContext.autosaveEnabled = false
        let descriptor = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == targetID })
        if let isolatedTarget = try isolatedContext.fetch(descriptor).first {
            isolatedContext.delete(isolatedTarget)
            _ = try atomicPreSave?(isolatedContext)
            try operations.save(isolatedContext)
        } else {
            // Unpersisted transient insert with prior changes elsewhere on `context`.
            let rollbackHook = try atomicPreSave?(context)
            discardPendingInsert(transaction, from: context)
            do {
                try operations.save(context)
            } catch {
                rollbackHook?()
                throw error
            }
        }
    }

    /// Replaces a transaction's receipt photo safely (F02):
    /// writes the new image first, saves SwiftData, and deletes the old file only after persistence succeeds.
    static func replaceReceipt(
        on transaction: Transaction,
        with rawData: Data,
        in context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        operations: PersistenceContextOperations = .live,
        onPostCommit: @MainActor (ModelContext) -> Void = { _ in }
    ) throws {
        guard transaction.type == .expense else { return }

        let oldFilename = transaction.receiptPhotoFilename
        let newFilename = try attachmentStorage.saveImageData(rawData, kind: .expenseReceipt)
        let snapshot = TransactionMutationSnapshot(transaction: transaction)

        transaction.receiptPhotoFilename = newFilename

        do {
            try operations.save(context)
        } catch {
            snapshot.restore(onto: transaction)
            attachmentStorage.deleteFileIfUnreferenced(newFilename, in: context, operations: operations)
            throw error
        }

        if let oldFilename, oldFilename != newFilename {
            attachmentStorage.deleteFileIfUnreferenced(oldFilename, in: context, operations: operations)
        }
        onPostCommit(context)
    }

    /// Removes a transaction's receipt reference safely (F02):
    /// persists `receiptPhotoFilename = nil` first, then deletes the file only after confirmed
    /// persistence and reference verification.
    static func removeReceipt(
        from transaction: Transaction,
        in context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        operations: PersistenceContextOperations = .live,
        onPostCommit: @MainActor (ModelContext) -> Void = { _ in }
    ) throws {
        let oldFilename = transaction.receiptPhotoFilename
        let snapshot = TransactionMutationSnapshot(transaction: transaction)
        transaction.receiptPhotoFilename = nil

        do {
            try operations.save(context)
        } catch {
            snapshot.restore(onto: transaction)
            throw error
        }

        if let oldFilename {
            attachmentStorage.deleteFileIfUnreferenced(oldFilename, in: context, operations: operations)
        }
        onPostCommit(context)
    }
}
