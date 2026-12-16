//
//  BackupModels.swift
//  PocketTrack
//

import Foundation

/// Versioned, strictly offline JSON backup schema preserving original UUIDs, `Decimal` strings,
/// relationships, and optional compressed photo attachments (v2; backward compatible with v1).
nonisolated struct PocketTrackBackup: Codable, Sendable, Equatable {
    static let currentVersion = 2
    static let supportedVersions: Set<Int> = [1, 2]
    static let expectedApplicationName = "PocketTrack"

    let backupVersion: Int
    let applicationName: String
    let exportedAt: Date
    let categories: [CategoryBackupRecord]
    let friends: [FriendBackupRecord]
    let transactions: [TransactionBackupRecord]
    let friendLedgerEntries: [FriendLedgerEntryBackupRecord]
    let budgets: [BudgetBackupRecord]
    let attachments: [AttachmentBackupRecord]?
    let isIncomplete: Bool?

    init(
        backupVersion: Int,
        applicationName: String,
        exportedAt: Date,
        categories: [CategoryBackupRecord],
        friends: [FriendBackupRecord],
        transactions: [TransactionBackupRecord],
        friendLedgerEntries: [FriendLedgerEntryBackupRecord],
        budgets: [BudgetBackupRecord],
        attachments: [AttachmentBackupRecord]?,
        isIncomplete: Bool? = nil
    ) {
        self.backupVersion = backupVersion
        self.applicationName = applicationName
        self.exportedAt = exportedAt
        self.categories = categories
        self.friends = friends
        self.transactions = transactions
        self.friendLedgerEntries = friendLedgerEntries
        self.budgets = budgets
        self.attachments = attachments
        self.isIncomplete = isIncomplete
    }
}

/// Describes a referenced local photo file missing or unreadable during backup export (F06).
nonisolated struct BackupMissingAttachment: Identifiable, Sendable, Equatable {
    var id: String { "\(ownerDescription)|\(filename)" }
    let ownerDescription: String
    let filename: String
}

/// Full export bundle result reporting whether all referenced attachments were readable.
nonisolated struct BackupBuildResult: Sendable, Equatable {
    let backup: PocketTrackBackup
    let missingAttachments: [BackupMissingAttachment]

    var isComplete: Bool {
        missingAttachments.isEmpty
    }
}

nonisolated struct CategoryBackupRecord: Codable, Sendable, Equatable {
    let id: UUID
    let name: String
    let iconName: String
    let colorHex: String
    let kind: String
    let isDefault: Bool
    let sortOrder: Int
    let isArchived: Bool

    init(
        id: UUID,
        name: String,
        iconName: String,
        colorHex: String,
        kind: String,
        isDefault: Bool,
        sortOrder: Int,
        isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.colorHex = colorHex
        self.kind = kind
        self.isDefault = isDefault
        self.sortOrder = sortOrder
        self.isArchived = isArchived
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        iconName = try container.decode(String.self, forKey: .iconName)
        colorHex = try container.decode(String.self, forKey: .colorHex)
        kind = try container.decode(String.self, forKey: .kind)
        isDefault = try container.decode(Bool.self, forKey: .isDefault)
        sortOrder = try container.decode(Int.self, forKey: .sortOrder)
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
    }
}

nonisolated struct FriendBackupRecord: Codable, Sendable, Equatable {
    let id: UUID
    let name: String
    let phoneNumber: String?
    let note: String
    let createdAt: Date
    let profilePhotoFilename: String?

    init(
        id: UUID,
        name: String,
        phoneNumber: String?,
        note: String,
        createdAt: Date,
        profilePhotoFilename: String? = nil
    ) {
        self.id = id
        self.name = name
        self.phoneNumber = phoneNumber
        self.note = note
        self.createdAt = createdAt
        self.profilePhotoFilename = profilePhotoFilename
    }
}

nonisolated struct TransactionBackupRecord: Codable, Sendable, Equatable {
    let id: UUID
    let amount: String
    let type: String
    let paymentMethod: String
    let categoryID: UUID?
    let friendID: UUID?
    let note: String
    let date: Date
    let receiptPhotoFilename: String?

    init(
        id: UUID,
        amount: String,
        type: String,
        paymentMethod: String,
        categoryID: UUID?,
        friendID: UUID?,
        note: String,
        date: Date,
        receiptPhotoFilename: String? = nil
    ) {
        self.id = id
        self.amount = amount
        self.type = type
        self.paymentMethod = paymentMethod
        self.categoryID = categoryID
        self.friendID = friendID
        self.note = note
        self.date = date
        self.receiptPhotoFilename = receiptPhotoFilename
    }
}

nonisolated struct FriendLedgerEntryBackupRecord: Codable, Sendable, Equatable {
    let id: UUID
    let amount: String
    let kind: String
    let paymentMethod: String
    let friendID: UUID?
    let linkedTransactionID: UUID?
    let note: String
    let date: Date
}

nonisolated struct BudgetBackupRecord: Codable, Sendable, Equatable {
    let id: UUID
    let amount: String
    let kind: String
    let categoryID: UUID?
    let startDate: Date
    let endDate: Date
    let createdAt: Date
    let notified80At: Date?
    let notified100At: Date?
}

nonisolated struct AttachmentBackupRecord: Codable, Sendable, Equatable {
    let filename: String
    let mimeType: String
    let base64Data: String
}

/// Pre-restore inspection summary showing new vs duplicate records before modifying SwiftData.
nonisolated struct BackupRestorePreview: Identifiable, Sendable, Equatable {
    let id = UUID()
    let backup: PocketTrackBackup
    let newCategories: Int
    let duplicateCategories: Int
    let newFriends: Int
    let duplicateFriends: Int
    let newTransactions: Int
    let duplicateTransactions: Int
    let newLedgerEntries: Int
    let duplicateLedgerEntries: Int
    let newBudgets: Int
    let duplicateBudgets: Int
    let newAttachments: Int
    let duplicateAttachments: Int
    let isIncompleteBackup: Bool

    init(
        backup: PocketTrackBackup,
        newCategories: Int,
        duplicateCategories: Int,
        newFriends: Int,
        duplicateFriends: Int,
        newTransactions: Int,
        duplicateTransactions: Int,
        newLedgerEntries: Int,
        duplicateLedgerEntries: Int,
        newBudgets: Int,
        duplicateBudgets: Int,
        newAttachments: Int,
        duplicateAttachments: Int,
        isIncompleteBackup: Bool = false
    ) {
        self.backup = backup
        self.newCategories = newCategories
        self.duplicateCategories = duplicateCategories
        self.newFriends = newFriends
        self.duplicateFriends = duplicateFriends
        self.newTransactions = newTransactions
        self.duplicateTransactions = duplicateTransactions
        self.newLedgerEntries = newLedgerEntries
        self.duplicateLedgerEntries = duplicateLedgerEntries
        self.newBudgets = newBudgets
        self.duplicateBudgets = duplicateBudgets
        self.newAttachments = newAttachments
        self.duplicateAttachments = duplicateAttachments
        self.isIncompleteBackup = isIncompleteBackup
    }

    var totalNewRecords: Int {
        newCategories + newFriends + newTransactions + newLedgerEntries + newBudgets
    }

    var totalDuplicateRecords: Int {
        duplicateCategories + duplicateFriends + duplicateTransactions + duplicateLedgerEntries + duplicateBudgets
    }
}

/// Post-restore report returned after atomic persistence completes.
nonisolated struct BackupRestoreSummary: Sendable, Equatable {
    let insertedCategories: Int
    let skippedCategories: Int
    let insertedFriends: Int
    let skippedFriends: Int
    let insertedTransactions: Int
    let skippedTransactions: Int
    let insertedLedgerEntries: Int
    let skippedLedgerEntries: Int
    let insertedBudgets: Int
    let skippedBudgets: Int
    let restoredAttachments: Int

    var totalInserted: Int {
        insertedCategories + insertedFriends + insertedTransactions + insertedLedgerEntries + insertedBudgets
    }

    var totalSkipped: Int {
        skippedCategories + skippedFriends + skippedTransactions + skippedLedgerEntries + skippedBudgets
    }
}
