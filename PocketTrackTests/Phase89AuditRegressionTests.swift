//
//  Phase89AuditRegressionTests.swift
//  PocketTrackTests
//
//  Targeted regression coverage for Phase 8.9 final audit fixes:
//  - Cross-friend baseline balance isolation when editing ledger entries
//  - Shortcuts FriendAppEntityQuery App Lock privacy gating
//  - CSV personal/friend separation & leading-whitespace/newline formula neutralization
//  - Full-graph isolated encrypted backup round-trip reconciling counts, totals, balances & receipts
//  - AI privacy narrowing authorization revision invalidation
//

import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import PocketTrack

typealias P89Category = PocketTrack.Category
typealias P89Transaction = PocketTrack.Transaction
typealias P89Budget = PocketTrack.Budget
typealias P89Friend = PocketTrack.Friend
typealias P89FriendLedgerEntry = PocketTrack.FriendLedgerEntry

@MainActor
struct Phase89AuditRegressionTests {
    private func makeIsolatedEnvironment() throws -> (
        container: ModelContainer,
        context: ModelContext,
        attachments: AttachmentStorageService,
        tempDir: URL
    ) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketTrackPhase89-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storeURL = tempDir.appendingPathComponent("Phase89TestStore.sqlite")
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

    private func makeSyntheticImageData() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cgContext = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let image = cgContext.makeImage() else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        return mutableData as Data
    }

    @Test func friendLedgerCrossFriendBaselineIsolation() throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            try? FileManager.default.removeItem(at: tempDir)
        }

        let friendA = P89Friend(name: "Aarav")
        let friendB = P89Friend(name: "Bhavna")
        context.insert(friendA)
        context.insert(friendB)
        try context.save()

        try FriendLedgerService.addEntry(
            for: friendA,
            amount: Decimal(600),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Dinner split",
            date: .now,
            allowExcessAsAdvance: false,
            in: context
        )
        try FriendLedgerService.addEntry(
            for: friendB,
            amount: Decimal(250),
            kind: .payable,
            paymentMethod: .cash,
            note: "Auto fare",
            date: .now,
            allowExcessAsAdvance: false,
            in: context
        )

        let entryA = try #require(friendA.ledgerEntries.first)
        // Excluding Friend A's entry while computing Friend B's baseline must NOT subtract from Friend B.
        #expect(FriendLedgerService.baselineBalance(for: friendB, excluding: entryA) == Decimal(-250))
        // Excluding Friend A's entry for Friend A subtracts only Friend A's entry.
        #expect(FriendLedgerService.baselineBalance(for: friendA, excluding: entryA) == .zero)
    }

    @Test func shortcutsFriendEntityQueryEnforcesAppLock() throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            try? FileManager.default.removeItem(at: tempDir)
        }

        let rahul = P89Friend(name: "Rahul")
        let meera = P89Friend(name: "Meera")
        context.insert(rahul)
        context.insert(meera)
        try context.save()

        let lockedAll = FriendAppEntityQuery.resolveEntities(container: container, isAppLockEnabled: true)
        let lockedByID = FriendAppEntityQuery.resolveEntities(for: [rahul.id], container: container, isAppLockEnabled: true)
        #expect(lockedAll.isEmpty)
        #expect(lockedByID.isEmpty)

        let unlockedAll = FriendAppEntityQuery.resolveEntities(container: container, isAppLockEnabled: false)
        let unlockedByID = FriendAppEntityQuery.resolveEntities(for: [rahul.id], container: container, isAppLockEnabled: false)
        #expect(unlockedAll.map(\.name) == ["Meera", "Rahul"])
        #expect(unlockedByID.map(\.id) == [rahul.id])
    }

    @Test func csvExportSeparatesPersonalAndFriendLedgerAndHardensFormulaInjection() throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            try? FileManager.default.removeItem(at: tempDir)
        }

        let categories = try context.fetch(FetchDescriptor<P89Category>())
        let expenseCat = categories.first { $0.kind == .expense || $0.kind == .both }
        let incomeCat = categories.first { $0.kind == .income || $0.kind == .both }
        let friend = P89Friend(name: " =SUM(A1:A5)")
        context.insert(friend)
        try context.save()

        try QuickAddService.savePersonalTransaction(
            amount: Decimal(1250),
            type: .expense,
            paymentMethod: .upi,
            category: expenseCat,
            note: "=HYPERLINK(\"http://bad\")",
            date: .now,
            in: context,
            onPostCommit: { _ in }
        )
        try QuickAddService.savePersonalTransaction(
            amount: Decimal(5000),
            type: .income,
            paymentMethod: .upi,
            category: incomeCat,
            note: " +cmd|' /C calc'!A0",
            date: .now,
            in: context,
            onPostCommit: { _ in }
        )
        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(400),
            kind: .receivable,
            paymentMethod: .cash,
            note: "\n=1+1",
            date: .now,
            allowExcessAsAdvance: false,
            in: context
        )

        let personalCSV = try CSVExportService.exportPersonalTransactionsCSV(from: context)
        let friendCSV = try CSVExportService.exportFriendsLedgerCSV(from: context)

        #expect(personalCSV.contains("1250"))
        #expect(personalCSV.contains("5000"))
        #expect(!personalCSV.contains("400")) // Friend transaction excluded from Personal CSV
        #expect(personalCSV.contains("'=HYPERLINK"))
        // Persisted service trims leading spaces before formula characters, still neutralized:
        #expect(personalCSV.contains("'+cmd"))

        #expect(friendCSV.contains("400"))
        #expect(friendCSV.contains("' =SUM(A1:A5)"))
        #expect(friendCSV.contains("'=1+1"))

        // Direct model inputs bypassing input-trimming (e.g., imported/legacy records) must also be neutralized:
        let untrimmedSpaceTx = P89Transaction(
            amount: Decimal(99),
            type: .expense,
            paymentMethod: .upi,
            category: expenseCat,
            note: " +cmd|' /C calc'!A0",
            date: .now
        )
        let untrimmedNewlineTx = P89Transaction(
            amount: Decimal(88),
            type: .expense,
            paymentMethod: .cash,
            category: expenseCat,
            note: "\n=1+1",
            date: .now
        )
        let directCSV = CSVExportService.buildPersonalTransactionsCSV(from: [untrimmedSpaceTx, untrimmedNewlineTx])
        #expect(directCSV.contains("' +cmd"))
        #expect(directCSV.contains("'\n=1+1"))
    }

    @Test func aiPrivacyNarrowingBumpsRevisionAndPreservesAuthorizationBoundaries() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketTrackPhase89AI-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = AIChatStorageService(rootDirectoryURL: root)
        let rev0 = storage.authorizationRevision

        var narrowed = storage.privacySettings
        narrowed.allowFinancialDataAccess = false
        storage.updatePrivacySettings(narrowed)
        #expect(storage.authorizationRevision > rev0)
        #expect(!storage.privacySettings.allowFinancialDataAccess)
    }

    @Test func syntheticFullGraphEncryptedBackupRoundTripReconcilesCountsTotalsAndBalances() async throws {
        let (sourceContainer, sourceContext, sourceAttachments, sourceDir) = try makeIsolatedEnvironment()
        defer {
            _ = sourceContainer
            try? FileManager.default.removeItem(at: sourceDir)
        }
        let (targetContainer, targetContext, targetAttachments, targetDir) = try makeIsolatedEnvironment()
        defer {
            _ = targetContainer
            try? FileManager.default.removeItem(at: targetDir)
        }

        let categories = try sourceContext.fetch(FetchDescriptor<P89Category>())
        let foodCat = categories.first { $0.name == "Food & Dining" }
        let salaryCat = categories.first { $0.name == "Salary" }

        let archivedCustomCat = P89Category(
            name: "Legacy Hobbies",
            iconName: "star.fill",
            colorHex: "#64748B",
            kind: .expense,
            isDefault: false,
            sortOrder: 99,
            isArchived: true
        )
        sourceContext.insert(archivedCustomCat)
        try sourceContext.save()

        let receiptBytes = try makeSyntheticImageData()
        let receiptFilename = try sourceAttachments.saveImageData(receiptBytes, kind: .expenseReceipt)

        let dec10 = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12)) ?? .now
        let incomeTx = try QuickAddService.savePersonalTransaction(
            amount: Decimal(45000),
            type: .income,
            paymentMethod: .upi,
            category: salaryCat,
            note: "Monthly salary",
            date: dec10,
            in: sourceContext,
            onPostCommit: { _ in }
        )
        _ = incomeTx

        let expenseTx = try QuickAddService.savePersonalTransaction(
            amount: Decimal(1245),
            type: .expense,
            paymentMethod: .cash,
            category: foodCat,
            note: "Groceries & lunch",
            date: dec10,
            in: sourceContext,
            onPostCommit: { _ in }
        )
        expenseTx.receiptPhotoFilename = receiptFilename

        let historicalArchivedTx = P89Transaction(
            amount: Decimal(300),
            type: .expense,
            paymentMethod: .upi,
            category: archivedCustomCat,
            note: "Old hobby item",
            date: dec10,
            friend: nil
        )
        sourceContext.insert(historicalArchivedTx)

        let friend = P89Friend(name: "Neha")
        sourceContext.insert(friend)
        try sourceContext.save()

        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(1000),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Concert ticket",
            date: dec10,
            allowExcessAsAdvance: false,
            in: sourceContext
        )
        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(350),
            kind: .repaymentFromFriend,
            paymentMethod: .cash,
            note: "Partial settle",
            date: dec10,
            allowExcessAsAdvance: false,
            in: sourceContext
        )

        _ = try BudgetService.upsertOverallBudget(
            amount: Decimal(15000),
            monthDate: dec10,
            in: sourceContext,
            postCommit: { _ in }
        )

        let sourceTxs = try sourceContext.fetch(FetchDescriptor<P89Transaction>())
        let sourceFriends = try sourceContext.fetch(FetchDescriptor<P89Friend>())
        let sourceEntries = try sourceContext.fetch(FetchDescriptor<P89FriendLedgerEntry>())
        let sourceBudgets = try sourceContext.fetch(FetchDescriptor<P89Budget>())

        let sourcePersonal = LedgerCalculator.personalSummary(from: sourceTxs, referenceDate: dec10)
        let sourceFriendSummary = LedgerCalculator.friendSummary(from: sourceFriends)

        let (encryptedData, incomplete) = try await BackupService.exportBackupDataAsync(
            from: sourceContext,
            attachmentStorage: sourceAttachments,
            password: "AuditRoundTripPassword#89"
        )
        #expect(incomplete == false)
        #expect(EncryptedBackupService.isEncryptedEnvelope(encryptedData))

        let decryptedData = try EncryptedBackupService.decrypt(
            encryptedData: encryptedData,
            password: "AuditRoundTripPassword#89"
        )
        _ = try await BackupService.restoreAsync(
            from: decryptedData,
            into: targetContext,
            attachmentStorage: targetAttachments
        )

        let targetTxs = try targetContext.fetch(FetchDescriptor<P89Transaction>())
        let targetFriends = try targetContext.fetch(FetchDescriptor<P89Friend>())
        let targetEntries = try targetContext.fetch(FetchDescriptor<P89FriendLedgerEntry>())
        let targetBudgets = try targetContext.fetch(FetchDescriptor<P89Budget>())

        #expect(targetTxs.count == sourceTxs.count)
        #expect(targetFriends.count == sourceFriends.count)
        #expect(targetEntries.count == sourceEntries.count)
        #expect(targetBudgets.count == sourceBudgets.count)

        let targetPersonal = LedgerCalculator.personalSummary(from: targetTxs, referenceDate: dec10)
        let targetFriendSummary = LedgerCalculator.friendSummary(from: targetFriends)

        #expect(targetPersonal.totalIncome == Decimal(45000))
        #expect(targetPersonal.totalExpenses == Decimal(1545))
        #expect(targetPersonal.netCashflow == Decimal(43455))
        #expect(targetPersonal == sourcePersonal)
        #expect(targetFriendSummary == sourceFriendSummary)
        #expect(targetFriends.first?.balance == Decimal(650))
        #expect(targetBudgets.first?.amount == Decimal(15000))

        let restoredReceiptData = targetAttachments.loadImageData(filename: receiptFilename)
        let sourceStoredReceiptData = sourceAttachments.loadImageData(filename: receiptFilename)
        #expect(restoredReceiptData != nil)
        #expect(restoredReceiptData == sourceStoredReceiptData)
    }
}
