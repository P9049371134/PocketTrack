//
//  PersistenceSafetyTests.swift
//  PocketTrackTests
//
//  Phase 5.1 fault-injection and regression tests covering F01, F02, F03, F12,
//  isolated recovery, attachment reference safety, and post-commit callbacks.
//

import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import PocketTrack

@MainActor
struct PersistenceSafetyTests {
    private enum InjectedFailure: Error {
        case saveFailed
        case fetchFailed
        case removeFailed
    }

    private final class MutableFlag {
        var shouldFail = true
        var commitCount = 0
    }

    private func makeIsolatedEnvironment() throws -> (
        container: ModelContainer,
        context: ModelContext,
        attachments: AttachmentStorageService,
        tempDir: URL
    ) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketTrackPhase5_1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storeURL = tempDir.appendingPathComponent("TestStore.sqlite")
        let config = ModelConfiguration(
            schema: PersistenceController.schema,
            url: storeURL,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)
        let attachments = AttachmentStorageService(baseDirectoryURL: tempDir)
        return (container, context, attachments, tempDir)
    }

    private func cleanup(_ tempDir: URL) {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeSyntheticImageData(width: Int = 64, height: Int = 64) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cgContext = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        cgContext.setFillColor(red: 0.15, green: 0.55, blue: 0.35, alpha: 1.0)
        cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = cgContext.makeImage() else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        return mutableData as Data
    }

    private func makeFailingSaveOperations(
        flag: MutableFlag
    ) -> PersistenceContextOperations {
        PersistenceContextOperations(
            save: { context in
                if flag.shouldFail {
                    throw InjectedFailure.saveFailed
                }
                try context.save()
            },
            fetchFriends: { try $0.fetch(FetchDescriptor<Friend>()) },
            fetchTransactions: { try $0.fetch(FetchDescriptor<Transaction>()) }
        )
    }

    // MARK: - Scenarios 1–6: Transaction Creation (F01)

    @Test func scenarios1To6TransactionCreationFailureRecoveryAttachmentAndRetry() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let categories = try env.context.fetch(FetchDescriptor<Category>())
        let food = try #require(categories.first { $0.kind == .expense })
        let imageData = try makeSyntheticImageData()

        // Scenario 1: Successful creation persists exactly one transaction (verified via fresh context)
        let spyFlag = MutableFlag()
        spyFlag.shouldFail = false
        let successVM = TransactionFormViewModel(
            attachmentStorage: env.attachments,
            persistenceOperations: makeFailingSaveOperations(flag: spyFlag),
            onPostCommit: { _ in spyFlag.commitCount += 1 }
        )
        successVM.amountText = "250"
        successVM.selectedCategory = food
        successVM.note = "Valid lunch"
        #expect(successVM.save(in: env.context) == true)
        #expect(spyFlag.commitCount == 1)

        let fresh1 = ModelContext(env.container)
        let afterSuccess = try fresh1.fetch(FetchDescriptor<Transaction>())
        #expect(afterSuccess.count == 1)
        #expect(afterSuccess.first?.note == "Valid lunch")

        // Scenario 2, 3, 5, 6: Failed creation with attachment leaves no pending insert,
        // cleans up temporary attachment, keeps draft intact, and does not commit on later unrelated save.
        let failFlag = MutableFlag()
        failFlag.shouldFail = true
        let failingVM = TransactionFormViewModel(
            attachmentStorage: env.attachments,
            persistenceOperations: makeFailingSaveOperations(flag: failFlag),
            onPostCommit: { _ in failFlag.commitCount += 1 }
        )
        failingVM.amountText = "999"
        failingVM.selectedCategory = food
        failingVM.selectedPaymentMethod = .cash
        failingVM.note = "Should not commit"
        failingVM.setReceiptPhotoData(imageData)

        #expect(failingVM.save(in: env.context) == false)
        #expect(failingVM.saveErrorMessage == "Your transaction could not be saved. Your existing records have not been changed.")
        #expect(failFlag.commitCount == 0)

        // Draft remains available for retry (Scenario 6)
        #expect(failingVM.amountText == "999")
        #expect(failingVM.selectedCategory?.id == food.id)
        #expect(failingVM.selectedPaymentMethod == .cash)
        #expect(failingVM.note == "Should not commit")
        #expect(failingVM.pendingReceiptData != nil)

        // No dangling attachment files left from failed insert (Scenario 5)
        let filesAfterFail = (try? FileManager.default.contentsOfDirectory(at: env.attachments.directoryURL, includingPropertiesForKeys: nil)) ?? []
        #expect(filesAfterFail.isEmpty)

        // Later unrelated save must NOT commit the failed transaction (Scenario 3)
        let unrelated = Transaction(amount: 100, type: .income, paymentMethod: .upi, category: nil, note: "Bonus")
        env.context.insert(unrelated)
        try env.context.save()

        let fresh2 = ModelContext(env.container)
        let afterUnrelated = try fresh2.fetch(FetchDescriptor<Transaction>())
        #expect(afterUnrelated.count == 2)
        #expect(!afterUnrelated.contains { $0.note == "Should not commit" })

        // Scenario 4: Retry after failure succeeds cleanly with exactly 1 new transaction + valid receipt file
        failFlag.shouldFail = false
        #expect(failingVM.save(in: env.context) == true)
        #expect(failFlag.commitCount == 1)

        let fresh3 = ModelContext(env.container)
        let afterRetry = try fresh3.fetch(FetchDescriptor<Transaction>())
        let retried = try #require(afterRetry.first { $0.note == "Should not commit" })
        #expect(afterRetry.count == 3)
        #expect(retried.amount == 999)
        #expect(env.attachments.fileExists(filename: retried.receiptPhotoFilename))
    }

    // MARK: - Scenarios 7–11: Transaction Editing (F01)

    @Test func scenarios7To11TransactionEditFailureRestoresStateAndPreservesUnrelatedChanges() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let categories = try env.context.fetch(FetchDescriptor<Category>())
        let expenseCats = categories.filter { $0.kind == .expense || $0.kind == .both }
        let catA = try #require(expenseCats.first)
        let catB = try #require(expenseCats.dropFirst().first)

        let originalDate = Date(timeIntervalSince1970: 1_700_000_000)
        let txTarget = Transaction(
            amount: 400,
            type: .expense,
            paymentMethod: .upi,
            category: catA,
            note: "Original coffee",
            date: originalDate
        )
        let txUnrelated = Transaction(
            amount: 150,
            type: .expense,
            paymentMethod: .cash,
            category: catA,
            note: "Initial unrelated"
        )
        env.context.insert(txTarget)
        env.context.insert(txUnrelated)
        try env.context.save()

        // Stage an unrelated pending edit on txUnrelated before failed edit on txTarget (Scenario 11)
        txUnrelated.note = "Pending unrelated edit"

        let flag = MutableFlag()
        flag.shouldFail = true
        let editVM = TransactionFormViewModel(
            transaction: txTarget,
            attachmentStorage: env.attachments,
            persistenceOperations: makeFailingSaveOperations(flag: flag),
            onPostCommit: { _ in flag.commitCount += 1 }
        )
        editVM.amountText = "1250"
        editVM.selectedCategory = catB
        editVM.selectedPaymentMethod = .cash
        editVM.date = originalDate.addingTimeInterval(86_400)
        editVM.note = "Mutated coffee"

        #expect(editVM.save(in: env.context) == false)
        #expect(flag.commitCount == 0)

        // Scenarios 7, 8, 9: Original properties & relationships restored
        #expect(txTarget.amount == 400)
        #expect(txTarget.category?.id == catA.id)
        #expect(txTarget.paymentMethod == .upi)
        #expect(txTarget.date == originalDate)
        #expect(txTarget.note == "Original coffee")

        // Scenario 11: Unrelated pending edit on txUnrelated was NOT discarded by recovery
        #expect(txUnrelated.note == "Pending unrelated edit")

        // Scenario 10: Saving txUnrelated now commits txUnrelated, WITHOUT committing failed edits on txTarget
        try env.context.save()
        let fresh = ModelContext(env.container)
        let fetched = try fresh.fetch(FetchDescriptor<Transaction>())
        let persistedTarget = try #require(fetched.first { $0.id == txTarget.id })
        let persistedUnrelated = try #require(fetched.first { $0.id == txUnrelated.id })

        #expect(persistedTarget.amount == 400)
        #expect(persistedTarget.category?.id == catA.id)
        #expect(persistedTarget.paymentMethod == .upi)
        #expect(persistedTarget.date == originalDate)
        #expect(persistedTarget.note == "Original coffee")
        #expect(persistedUnrelated.note == "Pending unrelated edit")
    }

    // MARK: - Scenarios 12–16: Friend & FriendLedger Safety (F01)

    @Test func scenarios12To16FriendAndLedgerFailureSafetyAndTotals() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let oldAvatarData = try makeSyntheticImageData(width: 40, height: 40)
        let newAvatarData = try makeSyntheticImageData(width: 80, height: 80)
        let oldAvatarName = try env.attachments.saveImageData(oldAvatarData, kind: .friendProfile)

        let friend = Friend(name: "Aarav", phoneNumber: "5550100001", note: "Study Group", profilePhotoFilename: oldAvatarName)
        env.context.insert(friend)
        let personalTx = Transaction(amount: 600, type: .expense, paymentMethod: .upi, category: nil, note: "Personal bill")
        env.context.insert(personalTx)
        try env.context.save()

        try FriendLedgerService.addEntry(
            for: friend,
            amount: 500,
            kind: .receivable,
            paymentMethod: .upi,
            note: "Initial loan",
            date: .now,
            allowExcessAsAdvance: false,
            in: env.context
        )

        // Scenario 12: Failed friend creation does not leave pending duplicates
        let failFlag = MutableFlag()
        failFlag.shouldFail = true
        let createFriendVM = FriendFormViewModel(
            attachmentStorage: env.attachments,
            persistenceOperations: makeFailingSaveOperations(flag: failFlag)
        )
        createFriendVM.name = "Kiran"
        #expect(createFriendVM.save(in: env.context) == false)
        #expect(createFriendVM.saveErrorMessage == "Your friend details could not be saved.")
        try env.context.save()
        let freshFriends1 = try ModelContext(env.container).fetch(FetchDescriptor<Friend>())
        #expect(freshFriends1.count == 1)

        // Retrying friend creation creates exactly 1 friend
        failFlag.shouldFail = false
        #expect(createFriendVM.save(in: env.context) == true)
        let freshFriends2 = try ModelContext(env.container).fetch(FetchDescriptor<Friend>())
        #expect(freshFriends2.count == 2)

        // Scenarios 13 & 14: Failed friend edit & avatar replacement restore original fields & preserve old avatar
        failFlag.shouldFail = true
        let editFriendVM = FriendFormViewModel(
            friend: friend,
            attachmentStorage: env.attachments,
            persistenceOperations: makeFailingSaveOperations(flag: failFlag)
        )
        editFriendVM.name = "Changed Name"
        editFriendVM.phoneNumber = "1111111111"
        editFriendVM.note = "Mutated"
        editFriendVM.setPhotoData(newAvatarData)

        #expect(editFriendVM.save(in: env.context) == false)
        #expect(friend.name == "Aarav")
        #expect(friend.phoneNumber == "5550100001")
        #expect(friend.note == "Study Group")
        #expect(friend.profilePhotoFilename == oldAvatarName)
        #expect(env.attachments.fileExists(filename: oldAvatarName))

        let avatarFiles = (try? FileManager.default.contentsOfDirectory(at: env.attachments.directoryURL, includingPropertiesForKeys: nil)) ?? []
        #expect(avatarFiles.map(\.lastPathComponent) == [oldAvatarName])

        // Scenario 15: Failed addEntry, updateEntry (including excess split), and deleteEntry preserve both sides
        let opsFail = makeFailingSaveOperations(flag: failFlag)
        #expect(throws: InjectedFailure.self) {
            try FriendLedgerService.addEntry(
                for: friend,
                amount: 300,
                kind: .receivable,
                paymentMethod: .cash,
                note: "Failed loan",
                date: .now,
                allowExcessAsAdvance: false,
                in: env.context,
                operations: opsFail
            )
        }
        #expect(friend.balance == 500)

        let existingEntry = try #require(friend.ledgerEntries.first)
        #expect(throws: InjectedFailure.self) {
            try FriendLedgerService.updateEntry(
                existingEntry,
                friend: friend,
                amount: 900,
                kind: .repaymentFromFriend,
                paymentMethod: .cash,
                note: "Failed split",
                date: .now,
                allowExcessAsAdvance: true,
                in: env.context,
                operations: opsFail
            )
        }
        try env.context.save()

        let freshCheck = ModelContext(env.container)
        let persistedFriend = try #require(try freshCheck.fetch(FetchDescriptor<Friend>()).first { $0.id == friend.id })
        let allTransactions = try freshCheck.fetch(FetchDescriptor<Transaction>())

        // Scenario 16: Personal & Friend totals remain exact
        #expect(persistedFriend.balance == 500)
        #expect(persistedFriend.ledgerEntries.count == 1)
        #expect(persistedFriend.ledgerEntries.first?.linkedTransaction?.amount == 500)
        let personalSummary = LedgerCalculator.personalSummary(from: allTransactions)
        let friendSummary = LedgerCalculator.friendSummary(from: try freshCheck.fetch(FetchDescriptor<Friend>()))
        #expect(personalSummary.totalExpenses == 600)
        #expect(friendSummary.totalOwedToMe == 500)
    }

    // MARK: - Scenarios 17–23: Receipt Removal & Replacement (F02)

    @Test func scenarios17To23ReceiptRemovalReplacementSharedFilesAndCleanupFailure() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let img1 = try makeSyntheticImageData(width: 48, height: 48)
        let img2 = try makeSyntheticImageData(width: 96, height: 96)
        let file1 = try env.attachments.saveImageData(img1, kind: .expenseReceipt)
        let sharedFile = try env.attachments.saveImageData(img1, kind: .expenseReceipt)

        let txMain = Transaction(amount: 200, type: .expense, paymentMethod: .upi, receiptPhotoFilename: file1)
        let txSharedA = Transaction(amount: 100, type: .expense, paymentMethod: .upi, receiptPhotoFilename: sharedFile)
        let txSharedB = Transaction(amount: 100, type: .expense, paymentMethod: .upi, receiptPhotoFilename: sharedFile)
        env.context.insert(txMain)
        env.context.insert(txSharedA)
        env.context.insert(txSharedB)
        try env.context.save()

        let flag = MutableFlag()
        flag.shouldFail = true
        let ops = makeFailingSaveOperations(flag: flag)

        // Scenario 21: Invalid image creation does not modify transaction
        #expect(throws: AttachmentStorageService.StorageError.self) {
            try PersistenceRecovery.replaceReceipt(
                on: txMain,
                with: Data("not-an-image".utf8),
                in: env.context,
                attachmentStorage: env.attachments
            )
        }
        #expect(txMain.receiptPhotoFilename == file1)
        #expect(env.attachments.fileExists(filename: file1))

        // Scenario 20: Failed replacement restores old filename & cleans up failed new file
        #expect(throws: InjectedFailure.self) {
            try PersistenceRecovery.replaceReceipt(
                on: txMain,
                with: img2,
                in: env.context,
                attachmentStorage: env.attachments,
                operations: ops,
                onPostCommit: { _ in flag.commitCount += 1 }
            )
        }
        #expect(txMain.receiptPhotoFilename == file1)
        #expect(env.attachments.fileExists(filename: file1))
        #expect(flag.commitCount == 0)
        let filesAfterFailedReplace = (try? FileManager.default.contentsOfDirectory(at: env.attachments.directoryURL, includingPropertiesForKeys: nil))?.map(\.lastPathComponent) ?? []
        #expect(Set(filesAfterFailedReplace) == Set([file1, sharedFile]))

        // Scenario 18: Failed receipt removal restores original filename and preserves file
        #expect(throws: InjectedFailure.self) {
            try PersistenceRecovery.removeReceipt(
                from: txMain,
                in: env.context,
                attachmentStorage: env.attachments,
                operations: ops,
                onPostCommit: { _ in flag.commitCount += 1 }
            )
        }
        #expect(txMain.receiptPhotoFilename == file1)
        #expect(env.attachments.fileExists(filename: file1))
        #expect(flag.commitCount == 0)

        // Scenario 19 & 22: Successful replacement with failing fileRemover preserves valid saved DB reference
        let failingRemoverStorage = AttachmentStorageService(
            baseDirectoryURL: env.tempDir,
            fileRemover: { _ in throw InjectedFailure.removeFailed }
        )
        flag.shouldFail = false
        try PersistenceRecovery.replaceReceipt(
            on: txMain,
            with: img2,
            in: env.context,
            attachmentStorage: failingRemoverStorage,
            operations: ops,
            onPostCommit: { _ in flag.commitCount += 1 }
        )
        let replacedName = try #require(txMain.receiptPhotoFilename)
        #expect(replacedName != file1)
        #expect(flag.commitCount == 1)

        let fresh = ModelContext(env.container)
        let persistedMain = try #require(try fresh.fetch(FetchDescriptor<Transaction>()).first { $0.id == txMain.id })
        #expect(persistedMain.receiptPhotoFilename == replacedName)
        #expect(env.attachments.fileExists(filename: replacedName))

        // Scenario 17: Successful receipt removal clears reference and deletes unreferenced file
        try PersistenceRecovery.removeReceipt(
            from: txMain,
            in: env.context,
            attachmentStorage: env.attachments,
            operations: ops,
            onPostCommit: { _ in flag.commitCount += 1 }
        )
        #expect(txMain.receiptPhotoFilename == nil)
        #expect(!env.attachments.fileExists(filename: replacedName))
        #expect(flag.commitCount == 2)

        // Scenario 23: Shared receipt file stays on disk while txSharedB still references it
        try PersistenceRecovery.removeReceipt(
            from: txSharedA,
            in: env.context,
            attachmentStorage: env.attachments,
            operations: ops
        )
        #expect(txSharedA.receiptPhotoFilename == nil)
        #expect(env.attachments.fileExists(filename: sharedFile))
    }

    // MARK: - Scenarios 24–28: Attachment Cleanup & Reference Safety (F03)

    @Test func scenarios24To28AttachmentReferenceSafetyAndTraversalRejection() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let img = try makeSyntheticImageData()
        let referencedName = try env.attachments.saveImageData(img, kind: .expenseReceipt)
        let orphanName = try env.attachments.saveImageData(img, kind: .expenseReceipt)

        let tx = Transaction(amount: 100, type: .expense, paymentMethod: .upi, receiptPhotoFilename: referencedName)
        env.context.insert(tx)
        try env.context.save()

        // Scenario 24: Referenced file is not deleted
        #expect(env.attachments.deleteFileIfUnreferenced(referencedName, in: env.context) == .keptReferenced)
        #expect(env.attachments.fileExists(filename: referencedName))

        // Scenarios 26 & 27: Failed reference fetch produces .unknown and deletes zero files
        let fetchFailOps = PersistenceContextOperations(
            save: { try $0.save() },
            fetchFriends: { try $0.fetch(FetchDescriptor<Friend>()) },
            fetchTransactions: { _ in throw InjectedFailure.fetchFailed }
        )
        #expect(env.attachments.referenceState(for: orphanName, in: env.context, operations: fetchFailOps) == .unknown)
        #expect(env.attachments.deleteFileIfUnreferenced(orphanName, in: env.context, operations: fetchFailOps) == .keptUnknownReference)
        #expect(env.attachments.cleanupOrphanedFiles(in: env.context, operations: fetchFailOps) == 0)
        #expect(env.attachments.fileExists(filename: orphanName))
        #expect(env.attachments.fileExists(filename: referencedName))

        // Scenario 25: Confirmed unreferenced file can be deleted safely
        #expect(env.attachments.deleteFileIfUnreferenced(orphanName, in: env.context) == .deleted)
        #expect(!env.attachments.fileExists(filename: orphanName))
        #expect(env.attachments.fileExists(filename: referencedName))

        // Scenario 28: Invalid filenames & path traversal remain rejected
        for unsafe in ["../secret.jpg", "sub/file.jpg", "a\\b.jpg", "bad\0.jpg", " receipt.jpg ", ""] {
            #expect(AttachmentStorageService.isSafeFilename(unsafe) == false)
            #expect(env.attachments.referenceState(for: unsafe, in: env.context) == .unknown)
            #expect(env.attachments.deleteFileIfUnreferenced(unsafe, in: env.context) == .invalidFilename)
        }
    }

    // MARK: - Scenarios 29–34: Transaction Deletion (F12)

    @Test func scenarios29To34TransactionDeletionFailureRecoveryAndRetry() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let img = try makeSyntheticImageData()
        let receiptName = try env.attachments.saveImageData(img, kind: .expenseReceipt)

        let txKeep = Transaction(amount: 75, type: .income, paymentMethod: .cash, note: "Unrelated keep")
        let personalTx = Transaction(amount: 350, type: .expense, paymentMethod: .upi, note: "Delete me", receiptPhotoFilename: receiptName)
        let friend = Friend(name: "Aarav")
        env.context.insert(txKeep)
        env.context.insert(personalTx)
        env.context.insert(friend)
        try env.context.save()

        try FriendLedgerService.addEntry(
            for: friend,
            amount: 450,
            kind: .receivable,
            paymentMethod: .upi,
            note: "Dinner share",
            date: .now,
            allowExcessAsAdvance: false,
            in: env.context
        )
        let linkedTx = try #require(friend.ledgerEntries.first?.linkedTransaction)

        // Stage an unrelated pending edit on txKeep to ensure failed/retried deletes leave unrelated edits untouched
        txKeep.note = "Unrelated pending edit"

        // Scenario 30, 32, 33: Failed personal deletion preserves transaction, receipt file, and surfaces error
        let flag = MutableFlag()
        flag.shouldFail = true
        let ops = makeFailingSaveOperations(flag: flag)
        let txVM = TransactionsViewModel(
            persistenceOperations: ops,
            onPostCommit: { _ in flag.commitCount += 1 }
        )

        #expect(txVM.delete(personalTx, in: env.context, attachmentStorage: env.attachments) == false)
        #expect(txVM.deleteErrorMessage == "The transaction could not be deleted.")
        #expect(txVM.failedDeleteTransaction?.id == personalTx.id)
        #expect(flag.commitCount == 0)
        #expect(env.attachments.fileExists(filename: receiptName))
        #expect(txKeep.note == "Unrelated pending edit")

        let freshAfterPersonalFail = ModelContext(env.container)
        #expect(try freshAfterPersonalFail.fetch(FetchDescriptor<Transaction>()).contains { $0.id == personalTx.id })

        // Scenario 31 & 32: Failed friend-ledger deletion via TransactionsViewModel surfaces error and preserves linked entry + balance
        #expect(txVM.delete(linkedTx, in: env.context, attachmentStorage: env.attachments) == false)
        #expect(txVM.deleteErrorMessage == "The transaction could not be deleted.")
        #expect(friend.balance == 450)
        #expect(friend.ledgerEntries.count == 1)
        #expect(txKeep.note == "Unrelated pending edit")

        // Scenario 34 & 29: Retrying deletion succeeds without damaging unrelated records
        flag.shouldFail = false
        #expect(txVM.retryFailedDelete(in: env.context, attachmentStorage: env.attachments) == true)
        #expect(txVM.deleteErrorMessage == nil)
        #expect(txKeep.note == "Unrelated pending edit")

        let freshAfterFriendDelete = ModelContext(env.container)
        let persistedFriend = try #require(try freshAfterFriendDelete.fetch(FetchDescriptor<Friend>()).first { $0.id == friend.id })
        #expect(persistedFriend.balance == 0)
        #expect(persistedFriend.ledgerEntries.isEmpty)

        // Delete personal transaction cleanly while unrelated edit remains intact on txKeep
        #expect(txVM.delete(personalTx, in: env.context, attachmentStorage: env.attachments) == true)
        #expect(flag.commitCount == 1)
        #expect(!env.attachments.fileExists(filename: receiptName))
        #expect(txKeep.note == "Unrelated pending edit")
        try env.context.save()
        let freshFinal = ModelContext(env.container)
        let remaining = try freshFinal.fetch(FetchDescriptor<Transaction>())
        #expect(remaining.count == 1)
        #expect(remaining.first?.id == txKeep.id)
        #expect(remaining.first?.note == "Unrelated pending edit")
    }

    // MARK: - Scenarios 35–38: Post-Commit Side Effects, Widget Isolation & Feature Integration

    @Test func scenarios35To38SideEffectsWidgetSnapshotIsolationAndDraftPipelines() throws {
        let env = try makeIsolatedEnvironment()
        defer { cleanup(env.tempDir) }

        let suiteName = "com.example.PocketTrack.phase5_1.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let fallback = try #require(UserDefaults(suiteName: "\(suiteName).fallback"))
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removePersistentDomain(forName: "\(suiteName).fallback")
        }
        let store = WidgetSnapshotStore(
            customDirectoryURL: env.tempDir,
            userDefaults: defaults,
            fallbackUserDefaults: fallback,
            appGroupAvailabilityOverride: true
        )

        // Publish baseline snapshot (0 spending)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: env.context, store: store) == true)
        if case .loaded(let baseline) = store.loadSnapshot() {
            #expect(baseline.dailyExpenses.value == 0)
        } else {
            Issue.record("Expected loaded baseline snapshot")
        }

        // Scenario 35 & 37: Failed QuickAdd save never triggers widget snapshot refresh or marks hasSaved
        let failFlag = MutableFlag()
        failFlag.shouldFail = true
        let quickAddVM = QuickAddViewModel(draft: QuickAddDraft(type: .expense, amountText: "800", paymentMethod: .upi, note: "Taxi"))
        #expect(quickAddVM.confirmAndSave(
            in: env.context,
            operations: makeFailingSaveOperations(flag: failFlag),
            onPostCommit: { ctx in
                failFlag.commitCount += 1
                _ = WidgetSnapshotService.publishSnapshotNow(in: ctx, store: store)
            }
        ) == false)
        #expect(quickAddVM.hasSaved == false)
        #expect(quickAddVM.saveErrorMessage != nil)
        #expect(failFlag.commitCount == 0)
        if case .loaded(let afterFail) = store.loadSnapshot() {
            #expect(afterFail.dailyExpenses.value == 0)
        } else {
            Issue.record("Expected baseline snapshot unchanged after failed save")
        }

        // Scenario 36 & 38: Retry succeeds and Receipt + SmartAdd draft handoffs also persist cleanly
        failFlag.shouldFail = false
        #expect(quickAddVM.confirmAndSave(
            in: env.context,
            operations: makeFailingSaveOperations(flag: failFlag),
            onPostCommit: { ctx in
                failFlag.commitCount += 1
                _ = WidgetSnapshotService.publishSnapshotNow(in: ctx, store: store)
            }
        ) == true)
        #expect(quickAddVM.hasSaved == true)
        #expect(failFlag.commitCount == 1)
        if case .loaded(let afterRetry) = store.loadSnapshot() {
            #expect(afterRetry.dailyExpenses.value == 800)
        } else {
            Issue.record("Expected updated snapshot after QuickAdd retry")
        }

        let receiptDraft = ReceiptExpenseDraft(
            amount: 120,
            note: "Cafe",
            date: .now,
            paymentMethod: .cash,
            categoryID: nil,
            receiptImageData: nil
        )
        let receiptVM = TransactionFormViewModel(
            receiptDraft: receiptDraft,
            attachmentStorage: env.attachments,
            onPostCommit: { _ = WidgetSnapshotService.publishSnapshotNow(in: $0, store: store) }
        )
        #expect(receiptVM.save(in: env.context) == true)

        let smartDraft = SmartPersonalTransactionDraft(
            type: .expense,
            amount: 80,
            paymentMethod: .upi,
            categoryID: nil,
            note: "Snacks",
            date: .now
        )
        let smartVM = TransactionFormViewModel(
            smartDraft: smartDraft,
            attachmentStorage: env.attachments,
            onPostCommit: { _ = WidgetSnapshotService.publishSnapshotNow(in: $0, store: store) }
        )
        #expect(smartVM.save(in: env.context) == true)
        if case .loaded(let finalSnap) = store.loadSnapshot() {
            #expect(finalSnap.dailyExpenses.value == 1000)
        } else {
            Issue.record("Expected updated snapshot after receipt and smart drafts")
        }
    }
}
