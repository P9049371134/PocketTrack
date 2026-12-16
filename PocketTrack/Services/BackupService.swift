//
//  BackupService.swift
//  PocketTrack
//
//  Handles complete offline JSON & encrypted backup creation, strict F04/F05/F06
//  graph & duplicate validation, size caps, off-main-actor encoding/decoding,
//  progress/cancellation hooks, and atomic merge-based restoration.
//

import Foundation
import SwiftData

/// Handles complete offline JSON backup creation, strict validation, duplicate detection,
/// attachment bundling, and atomic restoration.
@MainActor
enum BackupService {
    enum BackupError: LocalizedError, Equatable {
        case invalidJSON
        case invalidApplicationName
        case unsupportedVersion(Int)
        case fileTooLarge(maxMB: Int)
        case tooManyRecords(max: Int)
        case duplicateIdentifierInBackup(String)
        case emptyRequiredField(String)
        case invalidEnumValue(String)
        case invalidDecimalAmount(String)
        case missingRelationshipTarget(String)
        case invalidBudgetPeriod
        case relationshipMismatch(String)
        case invalidAttachmentData(String)
        case missingAttachmentFile(String)
        case missingLocalAttachments([BackupMissingAttachment])

        var errorDescription: String? {
            switch self {
            case .invalidJSON:
                return "The selected file is not a valid PocketTrack JSON backup."
            case .invalidApplicationName:
                return "This backup file does not belong to PocketTrack."
            case .unsupportedVersion(let version):
                return "Backup version \(version) is not supported by this version of PocketTrack."
            case .fileTooLarge(let maxMB):
                return "Backup exceeds the \(maxMB) MB safety size limit."
            case .tooManyRecords(let max):
                return "Backup exceeds the maximum supported record count (\(max))."
            case .duplicateIdentifierInBackup(let entity):
                return "Backup contains duplicate \(entity) IDs and was rejected to prevent corruption."
            case .emptyRequiredField(let field):
                return "Backup is missing a required \(field) value."
            case .invalidEnumValue(let field):
                return "Backup contains an unsupported \(field) value."
            case .invalidDecimalAmount(let contextLabel):
                return "Backup contains an invalid monetary amount in \(contextLabel)."
            case .missingRelationshipTarget(let detail):
                return "Backup references a missing \(detail)."
            case .invalidBudgetPeriod:
                return "Backup contains a budget whose end date precedes its start date."
            case .relationshipMismatch(let detail):
                return "Backup contains inconsistent relationship data (\(detail))."
            case .invalidAttachmentData(let detail):
                return "Backup contains corrupted or invalid photo attachment data (\(detail))."
            case .missingAttachmentFile(let detail):
                return "Backup references a missing photo attachment (\(detail))."
            case .missingLocalAttachments(let items):
                return "Cannot create a complete backup because \(items.count) local photo attachment(s) could not be read."
            }
        }
    }

    private nonisolated static let posixLocale = Locale(identifier: "en_US_POSIX")

    // MARK: - Immutable Export Snapshot Extraction (Safe for Background Encoding)

    private struct ExportPlan: Sendable {
        let categories: [CategoryBackupRecord]
        let friends: [FriendBackupRecord]
        let transactions: [TransactionBackupRecord]
        let friendLedgerEntries: [FriendLedgerEntryBackupRecord]
        let budgets: [BudgetBackupRecord]
        let candidateAttachments: [(ownerDescription: String, filename: String)]
    }

    private static func extractExportPlan(from context: ModelContext) throws -> ExportPlan {
        let categories = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))
        let friends = try context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.createdAt)]))
        let transactions = try context.fetch(FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
        let ledgerEntries = try context.fetch(FetchDescriptor<FriendLedgerEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)]))
        let budgets = try context.fetch(FetchDescriptor<Budget>(sortBy: [SortDescriptor(\.createdAt)]))

        var candidates: [(String, String)] = []

        let friendRecords = friends.map { friend in
            if let photo = friend.profilePhotoFilename {
                candidates.append(("Friend photo (\(friend.name))", photo))
            }
            return FriendBackupRecord(
                id: friend.id,
                name: friend.name,
                phoneNumber: friend.phoneNumber,
                note: friend.note,
                createdAt: friend.createdAt,
                profilePhotoFilename: friend.profilePhotoFilename
            )
        }

        let transactionRecords = transactions.map { tx in
            let receiptFilename = tx.type == .expense ? tx.receiptPhotoFilename : nil
            if let receiptFilename {
                candidates.append(("Expense receipt (\(INRFormatter.string(from: tx.amount)))", receiptFilename))
            }
            return TransactionBackupRecord(
                id: tx.id,
                amount: canonicalDecimalString(tx.amount),
                type: tx.typeRawValue,
                paymentMethod: tx.paymentMethodRawValue,
                categoryID: tx.category?.id,
                friendID: tx.friend?.id,
                note: tx.note,
                date: tx.date,
                receiptPhotoFilename: receiptFilename
            )
        }

        return ExportPlan(
            categories: categories.map {
                CategoryBackupRecord(
                    id: $0.id,
                    name: $0.name,
                    iconName: $0.iconName,
                    colorHex: $0.colorHex,
                    kind: $0.kindRawValue,
                    isDefault: $0.isDefault,
                    sortOrder: $0.sortOrder,
                    isArchived: $0.isArchived
                )
            },
            friends: friendRecords,
            transactions: transactionRecords,
            friendLedgerEntries: ledgerEntries.map {
                FriendLedgerEntryBackupRecord(
                    id: $0.id,
                    amount: canonicalDecimalString($0.amount),
                    kind: $0.kindRawValue,
                    paymentMethod: $0.paymentMethodRawValue,
                    friendID: $0.friend?.id,
                    linkedTransactionID: $0.linkedTransaction?.id,
                    note: $0.note,
                    date: $0.date
                )
            },
            budgets: budgets.map {
                BudgetBackupRecord(
                    id: $0.id,
                    amount: canonicalDecimalString($0.amount),
                    kind: $0.kindRawValue,
                    categoryID: $0.category?.id,
                    startDate: $0.startDate,
                    endDate: $0.endDate,
                    createdAt: $0.createdAt,
                    notified80At: $0.notified80At,
                    notified100At: $0.notified100At
                )
            },
            candidateAttachments: candidates
        )
    }

    nonisolated private static func assembleBackup(
        from plan: ExportPlan,
        exportedAt: Date,
        attachmentStorage: AttachmentStorageService,
        allowIncompleteAttachments: Bool
    ) throws -> BackupBuildResult {
        var attachmentRecords: [AttachmentBackupRecord] = []
        var exportedFilenames = Set<String>()
        var missingAttachments: [BackupMissingAttachment] = []
        var missingFilenames = Set<String>()

        for (owner, filename) in plan.candidateAttachments {
            if exportedFilenames.contains(filename) || missingFilenames.contains(filename) {
                continue
            }
            if AttachmentStorageService.isSafeFilename(filename),
               let data = attachmentStorage.loadImageData(filename: filename) {
                exportedFilenames.insert(filename)
                attachmentRecords.append(
                    AttachmentBackupRecord(
                        filename: filename,
                        mimeType: "image/jpeg",
                        base64Data: data.base64EncodedString()
                    )
                )
            } else {
                missingFilenames.insert(filename)
                missingAttachments.append(BackupMissingAttachment(ownerDescription: owner, filename: filename))
            }
        }

        if !allowIncompleteAttachments && !missingAttachments.isEmpty {
            throw BackupError.missingLocalAttachments(missingAttachments)
        }

        let cleanedFriends = plan.friends.map { friend in
            guard let photo = friend.profilePhotoFilename, missingFilenames.contains(photo) else {
                return friend
            }
            return FriendBackupRecord(
                id: friend.id,
                name: friend.name,
                phoneNumber: friend.phoneNumber,
                note: friend.note,
                createdAt: friend.createdAt,
                profilePhotoFilename: nil
            )
        }

        let cleanedTransactions = plan.transactions.map { tx in
            guard let receipt = tx.receiptPhotoFilename, missingFilenames.contains(receipt) else {
                return tx
            }
            return TransactionBackupRecord(
                id: tx.id,
                amount: tx.amount,
                type: tx.type,
                paymentMethod: tx.paymentMethod,
                categoryID: tx.categoryID,
                friendID: tx.friendID,
                note: tx.note,
                date: tx.date,
                receiptPhotoFilename: nil
            )
        }

        let isIncomplete = !missingAttachments.isEmpty
        let backup = PocketTrackBackup(
            backupVersion: PocketTrackBackup.currentVersion,
            applicationName: PocketTrackBackup.expectedApplicationName,
            exportedAt: exportedAt,
            categories: plan.categories,
            friends: cleanedFriends,
            transactions: cleanedTransactions,
            friendLedgerEntries: plan.friendLedgerEntries,
            budgets: plan.budgets,
            attachments: attachmentRecords.sorted { $0.filename < $1.filename },
            isIncomplete: isIncomplete ? true : nil
        )
        return BackupBuildResult(backup: backup, missingAttachments: missingAttachments)
    }

    // MARK: - Export JSON & Encrypted Backups

    static func buildBackupReport(
        from context: ModelContext,
        exportedAt: Date = .now,
        attachmentStorage: AttachmentStorageService = .shared,
        allowIncompleteAttachments: Bool = false
    ) throws -> BackupBuildResult {
        let plan = try extractExportPlan(from: context)
        return try assembleBackup(
            from: plan,
            exportedAt: exportedAt,
            attachmentStorage: attachmentStorage,
            allowIncompleteAttachments: allowIncompleteAttachments
        )
    }

    static func buildBackup(
        from context: ModelContext,
        exportedAt: Date = .now,
        attachmentStorage: AttachmentStorageService = .shared,
        allowIncompleteAttachments: Bool = false
    ) throws -> PocketTrackBackup {
        try buildBackupReport(
            from: context,
            exportedAt: exportedAt,
            attachmentStorage: attachmentStorage,
            allowIncompleteAttachments: allowIncompleteAttachments
        ).backup
    }

    nonisolated static func encodeBackup(_ backup: PocketTrackBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    static func exportJSONData(
        from context: ModelContext,
        exportedAt: Date = .now,
        attachmentStorage: AttachmentStorageService = .shared,
        allowIncompleteAttachments: Bool = false
    ) throws -> Data {
        let result = try buildBackupReport(
            from: context,
            exportedAt: exportedAt,
            attachmentStorage: attachmentStorage,
            allowIncompleteAttachments: allowIncompleteAttachments
        )
        return try encodeBackup(result.backup)
    }

    /// Offloads base64 image bundling, JSON encoding, and optional encryption away from `@MainActor`.
    static func exportBackupDataAsync(
        from context: ModelContext,
        exportedAt: Date = .now,
        attachmentStorage: AttachmentStorageService = .shared,
        allowIncompleteAttachments: Bool = false,
        password: String? = nil
    ) async throws -> (data: Data, isIncomplete: Bool) {
        let plan = try extractExportPlan(from: context)
        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let report = try assembleBackup(
                from: plan,
                exportedAt: exportedAt,
                attachmentStorage: attachmentStorage,
                allowIncompleteAttachments: allowIncompleteAttachments
            )
            try Task.checkCancellation()
            let jsonData = try encodeBackup(report.backup)
            try Task.checkCancellation()
            if let password {
                let encrypted = try EncryptedBackupService.encrypt(plaintextJSON: jsonData, password: password)
                return (encrypted, !report.isComplete)
            }
            return (jsonData, !report.isComplete)
        }.value
    }

    // MARK: - Validate & Preview

    static func decodeAndValidate(
        _ data: Data,
        against context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared
    ) throws -> BackupRestorePreview {
        let validated = try decodeAndValidateWithAttachments(
            data,
            against: context,
            attachmentStorage: attachmentStorage
        )
        return validated.preview
    }

    /// Performs size checks, optional decryption, JSON decoding, and base64 image decoding off `@MainActor`,
    /// then validates full SwiftData relationships on `@MainActor`.
    static func prepareRestorePreviewAsync(
        from fileData: Data,
        password: String? = nil,
        against context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared
    ) async throws -> (preview: BackupRestorePreview, resolvedJSONData: Data) {
        let (backup, decodedAttachments, plaintextJSON) = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let jsonData: Data
            if let password {
                jsonData = try EncryptedBackupService.decrypt(encryptedData: fileData, password: password)
            } else {
                jsonData = fileData
            }
            try Task.checkCancellation()
            let (decodedBackup, decodedMap) = try decodeAndVerifyPayloadStructure(
                jsonData,
                attachmentStorage: attachmentStorage
            )
            return (decodedBackup, decodedMap, jsonData)
        }.value

        try Task.checkCancellation()
        let validated = try validateGraphAndBuildPlan(
            backup: backup,
            decodedAttachments: decodedAttachments,
            against: context,
            attachmentStorage: attachmentStorage
        )
        return (validated.preview, plaintextJSON)
    }

    // MARK: - Shared Validation & Duplicate Resolution Core (F04 & F05)

    private struct BudgetPeriodKey: Hashable {
        let kindRawValue: String
        let categoryID: UUID?
        let year: Int
        let month: Int
    }

    private struct PlannedCategoryCandidate {
        let id: UUID
        let name: String
        let kind: CategoryKind
        let isDefault: Bool
        let isArchived: Bool
    }

    private struct ValidatedRestorePackage {
        let preview: BackupRestorePreview
        let decodedAttachments: [String: Data]
        let remappedCategoryIDs: [UUID: UUID]
        let skippedDuplicateBudgetIDs: Set<UUID>
    }

    nonisolated private static func decodeAndVerifyPayloadStructure(
        _ data: Data,
        attachmentStorage: AttachmentStorageService
    ) throws -> (PocketTrackBackup, [String: Data]) {
        guard data.count <= BackupServiceLimits.maxImportFileBytes else {
            throw BackupError.fileTooLarge(maxMB: BackupServiceLimits.maxImportFileBytes / (1024 * 1024))
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let backup: PocketTrackBackup
        do {
            backup = try decoder.decode(PocketTrackBackup.self, from: data)
        } catch {
            throw BackupError.invalidJSON
        }

        guard backup.applicationName == PocketTrackBackup.expectedApplicationName else {
            throw BackupError.invalidApplicationName
        }
        guard PocketTrackBackup.supportedVersions.contains(backup.backupVersion) else {
            throw BackupError.unsupportedVersion(backup.backupVersion)
        }

        let totalRecords = backup.categories.count
            + backup.friends.count
            + backup.transactions.count
            + backup.friendLedgerEntries.count
            + backup.budgets.count
        guard totalRecords <= BackupServiceLimits.maxRecordCount else {
            throw BackupError.tooManyRecords(max: BackupServiceLimits.maxRecordCount)
        }

        let rawAttachments = backup.attachments ?? []
        guard rawAttachments.count <= BackupServiceLimits.maxAttachmentCount else {
            throw BackupError.tooManyRecords(max: BackupServiceLimits.maxAttachmentCount)
        }

        var decodedAttachments: [String: Data] = [:]
        var cumulativeDecodedBytes = 0
        for attachment in rawAttachments {
            guard AttachmentStorageService.isSafeFilename(attachment.filename) else {
                throw BackupError.invalidAttachmentData("invalid filename")
            }
            guard attachment.mimeType.lowercased() == "image/jpeg" || attachment.mimeType.lowercased() == "image/png" else {
                throw BackupError.invalidAttachmentData("unsupported attachment MIME type")
            }
            guard decodedAttachments[attachment.filename] == nil else {
                throw BackupError.duplicateIdentifierInBackup("attachment")
            }
            guard let rawBytes = Data(base64Encoded: attachment.base64Data),
                  rawBytes.count <= BackupServiceLimits.maxDecodedAttachmentBytes,
                  AttachmentStorageService.isValidImageData(rawBytes) else {
                throw BackupError.invalidAttachmentData(attachment.filename)
            }
            cumulativeDecodedBytes += rawBytes.count
            guard cumulativeDecodedBytes <= BackupServiceLimits.maxTotalAttachmentBytes else {
                throw BackupError.fileTooLarge(maxMB: BackupServiceLimits.maxTotalAttachmentBytes / (1024 * 1024))
            }
            decodedAttachments[attachment.filename] = rawBytes
        }

        return (backup, decodedAttachments)
    }

    private static func decodeAndValidateWithAttachments(
        _ data: Data,
        against context: ModelContext,
        attachmentStorage: AttachmentStorageService
    ) throws -> ValidatedRestorePackage {
        let (backup, decodedAttachments) = try decodeAndVerifyPayloadStructure(
            data,
            attachmentStorage: attachmentStorage
        )
        return try validateGraphAndBuildPlan(
            backup: backup,
            decodedAttachments: decodedAttachments,
            against: context,
            attachmentStorage: attachmentStorage
        )
    }

    private static func validateGraphAndBuildPlan(
        backup: PocketTrackBackup,
        decodedAttachments: [String: Data],
        against context: ModelContext,
        attachmentStorage: AttachmentStorageService
    ) throws -> ValidatedRestorePackage {
        func validateAttachmentReference(_ filename: String?, ownerLabel: String) throws {
            guard let filename else { return }
            guard AttachmentStorageService.isSafeFilename(filename) else {
                throw BackupError.invalidAttachmentData("unsafe filename on \(ownerLabel)")
            }
            let existsInBackup = decodedAttachments[filename] != nil
            let existsOnDisk = attachmentStorage.fileExists(filename: filename)
            guard existsInBackup || existsOnDisk else {
                throw BackupError.missingAttachmentFile("\(ownerLabel): \(filename)")
            }
        }

        let existingCategories = try context.fetch(FetchDescriptor<Category>())
        let existingFriends = try context.fetch(FetchDescriptor<Friend>())
        let existingTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let existingEntries = try context.fetch(FetchDescriptor<FriendLedgerEntry>())
        let existingBudgets = try context.fetch(FetchDescriptor<Budget>())

        let existingCategoryMap = Dictionary(uniqueKeysWithValues: existingCategories.map { ($0.id, $0) })
        let existingFriendIDs = Set(existingFriends.map(\.id))
        let existingTransactionMap = Dictionary(uniqueKeysWithValues: existingTransactions.map { ($0.id, $0) })
        let existingEntryMap = Dictionary(uniqueKeysWithValues: existingEntries.map { ($0.id, $0) })
        let existingBudgetIDs = Set(existingBudgets.map(\.id))

        // Map of existing linkedTransactionID -> owning FriendLedgerEntry ID
        var existingLinkedTxOwner: [UUID: UUID] = [:]
        for entry in existingEntries {
            if let linkedID = entry.linkedTransaction?.id {
                existingLinkedTxOwner[linkedID] = entry.id
            }
        }

        // 1. Validate Categories & Compute Logical Deduplication Plan (F05)
        var backupCategoryMap: [UUID: CategoryBackupRecord] = [:]
        var acceptedCategoryPool: [PlannedCategoryCandidate] = existingCategories.map {
            PlannedCategoryCandidate(
                id: $0.id,
                name: $0.name,
                kind: $0.kind,
                isDefault: $0.isDefault,
                isArchived: $0.isArchived
            )
        }
        var remappedCategoryIDs: [UUID: UUID] = [:]
        var resolvedCategoryKindsByID: [UUID: CategoryKind] = existingCategoryMap.mapValues(\.kind)
        var newCategories = 0
        var dupCategories = 0

        for record in backup.categories {
            guard backupCategoryMap[record.id] == nil else {
                throw BackupError.duplicateIdentifierInBackup("category")
            }
            backupCategoryMap[record.id] = record

            let cleanedName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedName.isEmpty else {
                throw BackupError.emptyRequiredField("category name")
            }
            guard let kind = CategoryKind(rawValue: record.kind) else {
                throw BackupError.invalidEnumValue("category kind")
            }

            if let existing = existingCategoryMap[record.id] {
                dupCategories += 1
                remappedCategoryIDs[record.id] = existing.id
                resolvedCategoryKindsByID[record.id] = existing.kind
            } else if let matched = matchingCategoryCandidate(
                name: cleanedName,
                kind: kind,
                isDefault: record.isDefault,
                isArchived: record.isArchived,
                in: acceptedCategoryPool
            ) {
                dupCategories += 1
                remappedCategoryIDs[record.id] = matched.id
                resolvedCategoryKindsByID[record.id] = matched.kind
            } else {
                newCategories += 1
                resolvedCategoryKindsByID[record.id] = kind
                acceptedCategoryPool.append(
                    PlannedCategoryCandidate(
                        id: record.id,
                        name: cleanedName,
                        kind: kind,
                        isDefault: record.isDefault,
                        isArchived: record.isArchived
                    )
                )
            }
        }

        // 2. Validate Friends
        var backupFriendIDs = Set<UUID>()
        for record in backup.friends {
            guard backupFriendIDs.insert(record.id).inserted else {
                throw BackupError.duplicateIdentifierInBackup("friend")
            }
            guard !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BackupError.emptyRequiredField("friend name")
            }
            try validateAttachmentReference(record.profilePhotoFilename, ownerLabel: "friend profile photo")
        }

        let allKnownCategoryIDs = Set(existingCategoryMap.keys).union(backupCategoryMap.keys)
        let allKnownFriendIDs = existingFriendIDs.union(backupFriendIDs)

        // 3. Validate Transactions (Amounts via strict FinancialValidationService + F04 constraints)
        var backupTransactionMap: [UUID: TransactionBackupRecord] = [:]
        var parsedTransactionAmounts: [UUID: Decimal] = [:]
        for record in backup.transactions {
            guard backupTransactionMap[record.id] == nil else {
                throw BackupError.duplicateIdentifierInBackup("transaction")
            }
            backupTransactionMap[record.id] = record

            guard let validAmount = parsePositiveDecimal(record.amount) else {
                throw BackupError.invalidDecimalAmount("transaction")
            }
            parsedTransactionAmounts[record.id] = validAmount

            guard let txType = TransactionType(rawValue: record.type) else {
                throw BackupError.invalidEnumValue("transaction type")
            }
            guard PaymentMethod(rawValue: record.paymentMethod) != nil else {
                throw BackupError.invalidEnumValue("payment method")
            }

            if txType.isPersonalTransaction {
                guard record.friendID == nil else {
                    throw BackupError.relationshipMismatch("personal transaction cannot reference a friend")
                }
                if let categoryID = record.categoryID {
                    guard allKnownCategoryIDs.contains(categoryID),
                          let catKind = resolvedCategoryKindsByID[categoryID] else {
                        throw BackupError.missingRelationshipTarget("category for transaction")
                    }
                    let expectedKind: CategoryKind = txType == .income ? .income : .expense
                    guard CategoryService.kindsOverlap(catKind, expectedKind) else {
                        throw BackupError.relationshipMismatch("transaction category kind does not match \(txType.displayName)")
                    }
                }
            } else {
                guard record.categoryID == nil else {
                    throw BackupError.relationshipMismatch("friend transaction cannot carry a personal category")
                }
                if let friendID = record.friendID, !allKnownFriendIDs.contains(friendID) {
                    throw BackupError.missingRelationshipTarget("friend for transaction")
                }
            }

            // P6-07: If UUID collides with an existing retained transaction, enforce identical immutable identity
            // so the merged graph does not rebind incoming ledger entries onto incompatible records.
            if let existingTx = existingTransactionMap[record.id] {
                guard existingTx.type == txType,
                      existingTx.amount == validAmount,
                      existingTx.friend?.id == record.friendID else {
                    throw BackupError.relationshipMismatch("incoming transaction UUID collides with an existing transaction of different type, amount, or friend")
                }
            }

            if let receiptFile = record.receiptPhotoFilename {
                guard txType == .expense else {
                    throw BackupError.relationshipMismatch("receipt photo attached to non-expense transaction")
                }
                try validateAttachmentReference(receiptFile, ownerLabel: "expense receipt")
            }
        }

        let allKnownTransactionIDs = Set(existingTransactionMap.keys).union(backupTransactionMap.keys)

        // 4. Validate Friend Ledger Entries & Accounting Graph (F04 & P6-07)
        var backupEntryIDs = Set<UUID>()
        var seenLinkedTransactionIDs = Set<UUID>()
        for record in backup.friendLedgerEntries {
            guard backupEntryIDs.insert(record.id).inserted else {
                throw BackupError.duplicateIdentifierInBackup("friend ledger entry")
            }
            guard let entryAmount = parsePositiveDecimal(record.amount) else {
                throw BackupError.invalidDecimalAmount("friend ledger entry")
            }
            guard let entryKind = FriendLedgerEntryKind(rawValue: record.kind) else {
                throw BackupError.invalidEnumValue("ledger entry kind")
            }
            guard PaymentMethod(rawValue: record.paymentMethod) != nil else {
                throw BackupError.invalidEnumValue("ledger entry payment method")
            }
            guard let friendID = record.friendID, allKnownFriendIDs.contains(friendID) else {
                throw BackupError.missingRelationshipTarget("friend for ledger entry")
            }

            if let linkedTxID = record.linkedTransactionID {
                guard seenLinkedTransactionIDs.insert(linkedTxID).inserted else {
                    throw BackupError.relationshipMismatch("multiple ledger entries claim the same linked transaction")
                }
                guard allKnownTransactionIDs.contains(linkedTxID) else {
                    throw BackupError.missingRelationshipTarget("linked transaction for ledger entry")
                }
                if let ownerID = existingLinkedTxOwner[linkedTxID], ownerID != record.id {
                    throw BackupError.relationshipMismatch("linked transaction is already owned by another ledger entry")
                }

                // Prefer existing retained transaction first because merge restore keeps existing rows (P6-07).
                if let existingLinkedTx = existingTransactionMap[linkedTxID] {
                    guard !existingLinkedTx.isPersonalCashflow else {
                        throw BackupError.relationshipMismatch("ledger entry linked to an existing personal transaction")
                    }
                    guard existingLinkedTx.type == expectedLinkedTransactionType(for: entryKind) else {
                        throw BackupError.relationshipMismatch("ledger entry direction disagrees with existing linked transaction type")
                    }
                    guard existingLinkedTx.amount == entryAmount else {
                        throw BackupError.relationshipMismatch("ledger entry amount disagrees with existing linked transaction amount")
                    }
                    if let existingFriendID = existingLinkedTx.friend?.id, existingFriendID != friendID {
                        throw BackupError.relationshipMismatch("ledger entry friend disagrees with existing linked transaction friend")
                    }
                } else if let linkedBackupTx = backupTransactionMap[linkedTxID] {
                    guard let linkedType = TransactionType(rawValue: linkedBackupTx.type),
                          !linkedType.isPersonalTransaction else {
                        throw BackupError.relationshipMismatch("ledger entry linked to a personal transaction")
                    }
                    guard linkedType == expectedLinkedTransactionType(for: entryKind) else {
                        throw BackupError.relationshipMismatch("ledger entry direction disagrees with linked transaction type")
                    }
                    guard parsedTransactionAmounts[linkedTxID] == entryAmount else {
                        throw BackupError.relationshipMismatch("ledger entry amount disagrees with linked transaction amount")
                    }
                    if let linkedFriendID = linkedBackupTx.friendID {
                        guard linkedFriendID == friendID else {
                            throw BackupError.relationshipMismatch("ledger entry friend disagrees with linked transaction friend")
                        }
                    } else {
                        throw BackupError.relationshipMismatch("linked transaction is missing friend association")
                    }
                }
            }
        }

        // 5. Validate Budgets & Compute Intra-Backup Logical Duplicates (F04 & F05)
        var backupBudgetIDs = Set<UUID>()
        var acceptedBudgetPeriods = Set<BudgetPeriodKey>()
        let calendar = Calendar.current
        for existingBudget in existingBudgets {
            let comps = calendar.dateComponents([.year, .month], from: existingBudget.startDate)
            if let year = comps.year, let month = comps.month {
                acceptedBudgetPeriods.insert(
                    BudgetPeriodKey(
                        kindRawValue: existingBudget.kindRawValue,
                        categoryID: existingBudget.category?.id,
                        year: year,
                        month: month
                    )
                )
            }
        }

        var newBudgets = 0
        var dupBudgets = 0
        var skippedDuplicateBudgetIDs = Set<UUID>()

        for record in backup.budgets {
            guard backupBudgetIDs.insert(record.id).inserted else {
                throw BackupError.duplicateIdentifierInBackup("budget")
            }
            guard parsePositiveDecimal(record.amount) != nil else {
                throw BackupError.invalidDecimalAmount("budget")
            }
            guard let budgetKind = BudgetKind(rawValue: record.kind) else {
                throw BackupError.invalidEnumValue("budget kind")
            }
            guard record.endDate >= record.startDate else {
                throw BackupError.invalidBudgetPeriod
            }

            var resolvedCategoryID: UUID? = nil
            switch budgetKind {
            case .overall:
                guard record.categoryID == nil else {
                    throw BackupError.relationshipMismatch("overall budget cannot reference a category")
                }
            case .category:
                guard let rawCategoryID = record.categoryID,
                      allKnownCategoryIDs.contains(rawCategoryID),
                      let resolvedKind = resolvedCategoryKindsByID[rawCategoryID] else {
                    throw BackupError.missingRelationshipTarget("category for category budget")
                }
                guard resolvedKind != .income else {
                    throw BackupError.relationshipMismatch("category budget cannot reference an income-only category")
                }
                resolvedCategoryID = remappedCategoryIDs[rawCategoryID] ?? rawCategoryID
            }

            if existingBudgetIDs.contains(record.id) {
                dupBudgets += 1
                skippedDuplicateBudgetIDs.insert(record.id)
                continue
            }

            let comps = calendar.dateComponents([.year, .month], from: record.startDate)
            if let year = comps.year, let month = comps.month {
                let periodKey = BudgetPeriodKey(
                    kindRawValue: record.kind,
                    categoryID: resolvedCategoryID,
                    year: year,
                    month: month
                )
                if acceptedBudgetPeriods.contains(periodKey) {
                    dupBudgets += 1
                    skippedDuplicateBudgetIDs.insert(record.id)
                } else {
                    acceptedBudgetPeriods.insert(periodKey)
                    newBudgets += 1
                }
            } else {
                newBudgets += 1
            }
        }

        let newFriends = backup.friends.filter { !existingFriendIDs.contains($0.id) }.count
        let dupFriends = backup.friends.count - newFriends

        let newTransactions = backup.transactions.filter { !existingTransactionMap.keys.contains($0.id) }.count
        let dupTransactions = backup.transactions.count - newTransactions

        let newEntries = backup.friendLedgerEntries.filter { existingEntryMap[$0.id] == nil }.count
        let dupEntries = backup.friendLedgerEntries.count - newEntries

        var newAttachments = 0
        var dupAttachments = 0
        for filename in decodedAttachments.keys {
            if attachmentStorage.fileExists(filename: filename) {
                dupAttachments += 1
            } else {
                newAttachments += 1
            }
        }

        let preview = BackupRestorePreview(
            backup: backup,
            newCategories: newCategories,
            duplicateCategories: dupCategories,
            newFriends: newFriends,
            duplicateFriends: dupFriends,
            newTransactions: newTransactions,
            duplicateTransactions: dupTransactions,
            newLedgerEntries: newEntries,
            duplicateLedgerEntries: dupEntries,
            newBudgets: newBudgets,
            duplicateBudgets: dupBudgets,
            newAttachments: newAttachments,
            duplicateAttachments: dupAttachments,
            isIncompleteBackup: backup.isIncomplete == true
        )
        return ValidatedRestorePackage(
            preview: preview,
            decodedAttachments: decodedAttachments,
            remappedCategoryIDs: remappedCategoryIDs,
            skippedDuplicateBudgetIDs: skippedDuplicateBudgetIDs
        )
    }

    // MARK: - Atomic Safe Restore

    static func restore(
        from data: Data,
        into context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        onPostCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) throws -> BackupRestoreSummary {
        let validated = try decodeAndValidateWithAttachments(
            data,
            against: context,
            attachmentStorage: attachmentStorage
        )
        return try applyValidatedRestore(
            validated,
            into: context,
            attachmentStorage: attachmentStorage,
            onPostCommit: onPostCommit
        )
    }

    static func restoreAsync(
        from resolvedJSONData: Data,
        into context: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        onPostCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) async throws -> BackupRestoreSummary {
        let (backup, decodedAttachments) = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try decodeAndVerifyPayloadStructure(resolvedJSONData, attachmentStorage: attachmentStorage)
        }.value

        try Task.checkCancellation()
        let validated = try validateGraphAndBuildPlan(
            backup: backup,
            decodedAttachments: decodedAttachments,
            against: context,
            attachmentStorage: attachmentStorage
        )
        try Task.checkCancellation()
        return try applyValidatedRestore(
            validated,
            into: context,
            attachmentStorage: attachmentStorage,
            onPostCommit: onPostCommit
        )
    }

    private static func applyValidatedRestore(
        _ validated: ValidatedRestorePackage,
        into context: ModelContext,
        attachmentStorage: AttachmentStorageService,
        onPostCommit: @MainActor (ModelContext) -> Void
    ) throws -> BackupRestoreSummary {
        let backup = validated.preview.backup

        let existingCategories = try context.fetch(FetchDescriptor<Category>())
        let existingFriends = try context.fetch(FetchDescriptor<Friend>())
        let existingTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let existingEntries = try context.fetch(FetchDescriptor<FriendLedgerEntry>())

        var categoryByID = Dictionary(uniqueKeysWithValues: existingCategories.map { ($0.id, $0) })
        var friendByID = Dictionary(uniqueKeysWithValues: existingFriends.map { ($0.id, $0) })
        var transactionByID = Dictionary(uniqueKeysWithValues: existingTransactions.map { ($0.id, $0) })
        let existingEntryIDs = Set(existingEntries.map(\.id))

        var insertedCategories = 0
        var skippedCategories = 0
        var insertedFriends = 0
        var skippedFriends = 0
        var insertedTransactions = 0
        var skippedTransactions = 0
        var insertedLedgerEntries = 0
        var skippedLedgerEntries = 0
        var insertedBudgets = 0
        var skippedBudgets = 0
        var restoredAttachments = 0
        var newlyWrittenFiles: [String] = []

        var newlyInsertedCategories: [Category] = []
        var newlyInsertedFriends: [Friend] = []
        var newlyInsertedTransactions: [Transaction] = []
        var newlyInsertedEntries: [FriendLedgerEntry] = []
        var newlyInsertedBudgets: [Budget] = []
        var modifiedExistingFriends: [(Friend, String?)] = []
        var modifiedExistingTransactions: [(Transaction, String?)] = []

        do {
            for (filename, imageBytes) in validated.decodedAttachments {
                if !attachmentStorage.fileExists(filename: filename) {
                    try attachmentStorage.writeValidatedData(imageBytes, filename: filename)
                    newlyWrittenFiles.append(filename)
                    restoredAttachments += 1
                }
            }

            // 1. Restore Categories (reusing shared logical duplicate resolution)
            for record in backup.categories {
                if let resolvedExistingID = validated.remappedCategoryIDs[record.id],
                   let resolved = categoryByID[resolvedExistingID] {
                    categoryByID[record.id] = resolved
                    skippedCategories += 1
                    continue
                }

                let cleanedName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let category = Category(
                    id: record.id,
                    name: cleanedName,
                    iconName: record.iconName,
                    colorHex: record.colorHex,
                    kind: CategoryKind(rawValue: record.kind) ?? .expense,
                    isDefault: record.isDefault,
                    sortOrder: record.sortOrder,
                    isArchived: record.isArchived
                )
                context.insert(category)
                newlyInsertedCategories.append(category)
                categoryByID[record.id] = category
                insertedCategories += 1
            }

            // 2. Restore Friends
            for record in backup.friends {
                if let existingFriend = friendByID[record.id] {
                    if existingFriend.profilePhotoFilename == nil, let photo = record.profilePhotoFilename {
                        modifiedExistingFriends.append((existingFriend, existingFriend.profilePhotoFilename))
                        existingFriend.profilePhotoFilename = photo
                    }
                    skippedFriends += 1
                    continue
                }
                let friend = Friend(
                    id: record.id,
                    name: record.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    phoneNumber: record.phoneNumber,
                    note: record.note,
                    createdAt: record.createdAt,
                    profilePhotoFilename: record.profilePhotoFilename
                )
                context.insert(friend)
                newlyInsertedFriends.append(friend)
                friendByID[record.id] = friend
                insertedFriends += 1
            }

            // 3. Restore Transactions
            for record in backup.transactions {
                if let existingTx = transactionByID[record.id] {
                    if existingTx.type == .expense,
                       existingTx.receiptPhotoFilename == nil,
                       let receipt = record.receiptPhotoFilename {
                        modifiedExistingTransactions.append((existingTx, existingTx.receiptPhotoFilename))
                        existingTx.receiptPhotoFilename = receipt
                    }
                    skippedTransactions += 1
                    continue
                }
                guard let amount = parsePositiveDecimal(record.amount),
                      let type = TransactionType(rawValue: record.type),
                      let method = PaymentMethod(rawValue: record.paymentMethod) else {
                    throw BackupError.invalidDecimalAmount("transaction")
                }

                let resolvedCategory = record.categoryID.flatMap { id -> Category? in
                    let mappedID = validated.remappedCategoryIDs[id] ?? id
                    return categoryByID[mappedID]
                }
                let friend = record.friendID.flatMap { friendByID[$0] }

                let transaction = Transaction(
                    id: record.id,
                    amount: amount,
                    type: type,
                    paymentMethod: method,
                    category: resolvedCategory,
                    note: record.note,
                    date: record.date,
                    friend: friend,
                    receiptPhotoFilename: type == .expense ? record.receiptPhotoFilename : nil
                )
                context.insert(transaction)
                newlyInsertedTransactions.append(transaction)
                transactionByID[record.id] = transaction
                insertedTransactions += 1
            }

            // 4. Restore Friend Ledger Entries
            for record in backup.friendLedgerEntries {
                if existingEntryIDs.contains(record.id) {
                    skippedLedgerEntries += 1
                    continue
                }
                guard let amount = parsePositiveDecimal(record.amount),
                      let kind = FriendLedgerEntryKind(rawValue: record.kind),
                      let method = PaymentMethod(rawValue: record.paymentMethod),
                      let friendID = record.friendID,
                      let friend = friendByID[friendID] else {
                    throw BackupError.missingRelationshipTarget("friend for ledger entry")
                }

                let linkedTransaction = record.linkedTransactionID.flatMap { transactionByID[$0] }
                let entry = FriendLedgerEntry(
                    id: record.id,
                    amount: amount,
                    kind: kind,
                    paymentMethod: method,
                    note: record.note,
                    date: record.date,
                    friend: friend,
                    linkedTransaction: linkedTransaction
                )
                if let linkedTransaction {
                    linkedTransaction.ledgerEntry = entry
                }
                context.insert(entry)
                newlyInsertedEntries.append(entry)
                insertedLedgerEntries += 1
            }

            // 5. Restore Budgets (using shared duplicate planner)
            for record in backup.budgets {
                if validated.skippedDuplicateBudgetIDs.contains(record.id) {
                    skippedBudgets += 1
                    continue
                }
                guard let amount = parsePositiveDecimal(record.amount),
                      let kind = BudgetKind(rawValue: record.kind) else {
                    throw BackupError.invalidDecimalAmount("budget")
                }

                let category = record.categoryID.flatMap { id -> Category? in
                    let mappedID = validated.remappedCategoryIDs[id] ?? id
                    return categoryByID[mappedID]
                }

                let budget = Budget(
                    id: record.id,
                    amount: amount,
                    kind: kind,
                    category: category,
                    startDate: record.startDate,
                    endDate: record.endDate,
                    createdAt: record.createdAt,
                    notified80At: record.notified80At,
                    notified100At: record.notified100At
                )
                context.insert(budget)
                newlyInsertedBudgets.append(budget)
                insertedBudgets += 1
            }

            try context.save()
            onPostCommit(context)
        } catch {
            // Safe operation-scoped rollback preserving unrelated edits when context already had changes.
            for (friend, originalPhoto) in modifiedExistingFriends {
                friend.profilePhotoFilename = originalPhoto
            }
            for (tx, originalReceipt) in modifiedExistingTransactions {
                tx.receiptPhotoFilename = originalReceipt
            }
            for entry in newlyInsertedEntries {
                entry.linkedTransaction = nil
                entry.friend = nil
                context.delete(entry)
            }
            for tx in newlyInsertedTransactions {
                PersistenceRecovery.discardPendingInsert(tx, from: context)
            }
            for budget in newlyInsertedBudgets {
                budget.category = nil
                context.delete(budget)
            }
            for friend in newlyInsertedFriends {
                context.delete(friend)
            }
            for category in newlyInsertedCategories {
                context.delete(category)
            }

            for filename in newlyWrittenFiles {
                attachmentStorage.removeFile(filename: filename)
            }
            throw error
        }

        return BackupRestoreSummary(
            insertedCategories: insertedCategories,
            skippedCategories: skippedCategories,
            insertedFriends: insertedFriends,
            skippedFriends: skippedFriends,
            insertedTransactions: insertedTransactions,
            skippedTransactions: skippedTransactions,
            insertedLedgerEntries: insertedLedgerEntries,
            skippedLedgerEntries: skippedLedgerEntries,
            insertedBudgets: insertedBudgets,
            skippedBudgets: skippedBudgets,
            restoredAttachments: restoredAttachments
        )
    }

    // MARK: - Helpers

    private static func matchingCategoryCandidate(
        name: String,
        kind: CategoryKind,
        isDefault: Bool,
        isArchived: Bool,
        in candidates: [PlannedCategoryCandidate]
    ) -> PlannedCategoryCandidate? {
        candidates.first { candidate in
            guard candidate.name.localizedCaseInsensitiveCompare(name) == .orderedSame else {
                return false
            }
            if candidate.isDefault && isDefault && candidate.kind == kind {
                return true
            }
            if !candidate.isArchived && !isArchived && CategoryService.kindsOverlap(candidate.kind, kind) {
                return true
            }
            return false
        }
    }

    private static func expectedLinkedTransactionType(for kind: FriendLedgerEntryKind) -> TransactionType {
        switch kind {
        case .receivable, .repaymentToFriend:
            return .friendPayment
        case .payable, .repaymentFromFriend:
            return .friendRepayment
        }
    }

    nonisolated static func canonicalDecimalString(_ decimal: Decimal) -> String {
        var value = decimal
        return NSDecimalString(&value, posixLocale)
    }

    nonisolated static func parsePositiveDecimal(_ raw: String) -> Decimal? {
        if case .success(let decimal) = DecimalAmountParser.parse(raw) {
            return decimal
        }
        return nil
    }
}
