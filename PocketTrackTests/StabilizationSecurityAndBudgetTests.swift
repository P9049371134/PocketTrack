//
//  StabilizationSecurityAndBudgetTests.swift
//  PocketTrackTests
//
//  Automated tests covering Phase 5.2-5.7 stabilization, backup graph/duplicate/incomplete
//  safety (F04, F05, F06), startup database recovery, unified financial validation,
//  budget notifications & over-budget sign (F07, F08, F11), widget failure & digest
//  reliability (F09, F10), monthly deep-link filtering, App Lock + deep-link deferral,
//  OCR cancellation, form unsaved-change protection, and AES-256-GCM encrypted backups.
//

import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import PocketTrack

private typealias Transaction = PocketTrack.Transaction

@MainActor
struct StabilizationSecurityAndBudgetTests {
    private enum TestInjectedError: Error {
        case injectedSaveFailure
        case injectedFetchFailure
        case injectedStartupFailure
    }

    private final class MockBudgetScheduler: BudgetNotificationScheduling, @unchecked Sendable {
        var authorized = true
        var nextResult: BudgetNotificationScheduleResult = .scheduled
        var scheduledIdentifiers: [String] = []
        var scheduledBodies: [String] = []

        func isAuthorized() async -> Bool {
            authorized
        }

        func requestAuthorization() async -> Bool {
            authorized
        }

        func scheduleBudgetAlert(
            identifier: String,
            title: String,
            body: String
        ) async -> BudgetNotificationScheduleResult {
            guard authorized else { return .deniedOrNotAuthorized }
            if nextResult == .scheduled {
                scheduledIdentifiers.append(identifier)
                scheduledBodies.append("\(title): \(body)")
            }
            return nextResult
        }
    }

    @MainActor
    private final class MockBiometricAuthenticator: BiometricAuthenticating {
        var currentAvailability: AppLockAvailability = .faceID
        var nextOutcome: BiometricAuthOutcome = .succeeded
        var promptCount = 0

        func availability() -> AppLockAvailability {
            currentAvailability
        }

        func authenticate(reason: String) async -> BiometricAuthOutcome {
            promptCount += 1
            return nextOutcome
        }
    }

    // MARK: - Helpers

    private func makeIsolatedEnvironment() throws -> (
        container: ModelContainer,
        context: ModelContext,
        attachments: AttachmentStorageService,
        tempDir: URL
    ) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketTrackStabTests-\(UUID().uuidString)", isDirectory: true)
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

    private func makeSyntheticJPEGData(width: Int = 80, height: Int = 80) throws -> Data {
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
        cgContext.setFillColor(red: 0.1, green: 0.45, blue: 0.3, alpha: 1.0)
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

    private func makeISTCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, calendar: Calendar) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        return calendar.date(from: comps)!
    }

    // MARK: - 1. F04 Backup Graph Validation

    @Test func backupRejectsInconsistentRelationshipGraphs() async throws {
        let (container, context, attachments, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let friendID = UUID()
        let linkedTxID = UUID()
        let entry1ID = UUID()
        let entry2ID = UUID()
        let incomeCategoryID = UUID()

        // Case A: Mismatched linked transaction amount + personal category on friend transaction
        let badIncomeCat = CategoryBackupRecord(
            id: incomeCategoryID,
            name: "BonusOnly",
            iconName: "star.fill",
            colorHex: "#0C8655",
            kind: CategoryKind.income.rawValue,
            isDefault: false,
            sortOrder: 50,
            isArchived: false
        )
        let friendRec = FriendBackupRecord(id: friendID, name: "Aarav", phoneNumber: "", note: "", createdAt: .now, profilePhotoFilename: nil)
        let mismatchTx = TransactionBackupRecord(
            id: linkedTxID,
            amount: "500.00",
            type: TransactionType.friendPayment.rawValue,
            paymentMethod: PaymentMethod.upi.rawValue,
            categoryID: nil,
            friendID: friendID,
            note: "Loan",
            date: .now,
            receiptPhotoFilename: nil
        )
        let entryMismatchedAmount = FriendLedgerEntryBackupRecord(
            id: entry1ID,
            amount: "999.00",
            kind: FriendLedgerEntryKind.receivable.rawValue,
            paymentMethod: PaymentMethod.upi.rawValue,
            friendID: friendID,
            linkedTransactionID: linkedTxID,
            note: "Mismatch",
            date: .now
        )

        let graphMismatchBackup = PocketTrackBackup(
            backupVersion: 2,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [badIncomeCat],
            friends: [friendRec],
            transactions: [mismatchTx],
            friendLedgerEntries: [entryMismatchedAmount],
            budgets: [],
            attachments: []
        )
        let dataA = try encoder.encode(graphMismatchBackup)
        await #expect(throws: BackupService.BackupError.self) {
            try await BackupService.prepareRestorePreviewAsync(from: dataA, against: context, attachmentStorage: attachments)
        }

        // Case B: Two ledger entries claiming the same linked transaction
        let validTx = TransactionBackupRecord(
            id: linkedTxID,
            amount: "500.00",
            type: TransactionType.friendPayment.rawValue,
            paymentMethod: PaymentMethod.upi.rawValue,
            categoryID: nil,
            friendID: friendID,
            note: "Loan",
            date: .now,
            receiptPhotoFilename: nil
        )
        let duplicateClaim1 = FriendLedgerEntryBackupRecord(
            id: entry1ID, amount: "500.00", kind: FriendLedgerEntryKind.receivable.rawValue,
            paymentMethod: PaymentMethod.upi.rawValue, friendID: friendID, linkedTransactionID: linkedTxID, note: "1", date: .now
        )
        let duplicateClaim2 = FriendLedgerEntryBackupRecord(
            id: entry2ID, amount: "500.00", kind: FriendLedgerEntryKind.receivable.rawValue,
            paymentMethod: PaymentMethod.upi.rawValue, friendID: friendID, linkedTransactionID: linkedTxID, note: "2", date: .now
        )
        let duplicateClaimBackup = PocketTrackBackup(
            backupVersion: 2,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [],
            friends: [friendRec],
            transactions: [validTx],
            friendLedgerEntries: [duplicateClaim1, duplicateClaim2],
            budgets: [],
            attachments: []
        )
        let dataB = try encoder.encode(duplicateClaimBackup)
        await #expect(throws: BackupService.BackupError.self) {
            try await BackupService.prepareRestorePreviewAsync(from: dataB, against: context, attachmentStorage: attachments)
        }

        // Case C: Overall budget illegally pointing to a category
        let cal = makeISTCalendar()
        let start = makeDate(2026, 12, 1, hour: 0, calendar: cal)
        let end = makeDate(2026, 12, 31, hour: 23, calendar: cal)
        let invalidOverallBudget = BudgetBackupRecord(
            id: UUID(),
            amount: "10000",
            kind: BudgetKind.overall.rawValue,
            categoryID: incomeCategoryID,
            startDate: start,
            endDate: end,
            createdAt: .now,
            notified80At: nil,
            notified100At: nil
        )
        let badBudgetBackup = PocketTrackBackup(
            backupVersion: 2,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [badIncomeCat],
            friends: [],
            transactions: [],
            friendLedgerEntries: [],
            budgets: [invalidOverallBudget],
            attachments: []
        )
        let dataC = try encoder.encode(badBudgetBackup)
        await #expect(throws: BackupService.BackupError.self) {
            try await BackupService.prepareRestorePreviewAsync(from: dataC, against: context, attachmentStorage: attachments)
        }
    }

    // MARK: - 2. F05 Logical Duplicate Prevention

    @Test func backupDeduplicatesIntraBackupCategoriesAndBudgetsConsistently() async throws {
        let (container, context, attachments, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        let cal = makeISTCalendar()
        let start = makeDate(2026, 12, 1, hour: 0, calendar: cal)
        let end = makeDate(2026, 12, 31, hour: 23, calendar: cal)

        let customCatID1 = UUID()
        let customCatID2 = UUID()
        let budgetID1 = UUID()
        let budgetID2 = UUID()

        let backup = PocketTrackBackup(
            backupVersion: 2,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [
                CategoryBackupRecord(
                    id: customCatID1, name: "Cafe Snacks", iconName: "cup.and.saucer.fill",
                    colorHex: "#0C8655", kind: CategoryKind.expense.rawValue, isDefault: false, sortOrder: 20
                ),
                CategoryBackupRecord(
                    id: customCatID2, name: "  cafe snacks ", iconName: "cup.and.saucer.fill",
                    colorHex: "#0C8655", kind: CategoryKind.both.rawValue, isDefault: false, sortOrder: 21
                )
            ],
            friends: [],
            transactions: [],
            friendLedgerEntries: [],
            budgets: [
                BudgetBackupRecord(
                    id: budgetID1, amount: "12000", kind: BudgetKind.overall.rawValue, categoryID: nil,
                    startDate: start, endDate: end, createdAt: .now, notified80At: nil, notified100At: nil
                ),
                BudgetBackupRecord(
                    id: budgetID2, amount: "15000", kind: BudgetKind.overall.rawValue, categoryID: nil,
                    startDate: start, endDate: end, createdAt: .now, notified80At: nil, notified100At: nil
                )
            ],
            attachments: []
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)

        let (preview, _) = try await BackupService.prepareRestorePreviewAsync(from: data, against: context, attachmentStorage: attachments)
        #expect(preview.newCategories == 1)
        #expect(preview.duplicateCategories == 1)
        #expect(preview.newBudgets == 1)
        #expect(preview.duplicateBudgets == 1)

        let summary = try await BackupService.restoreAsync(from: data, into: context, attachmentStorage: attachments)
        #expect(summary.insertedCategories == 1)
        #expect(summary.skippedCategories == 1)
        #expect(summary.insertedBudgets == 1)
        #expect(summary.skippedBudgets == 1)

        let overallBudgets = try context.fetch(FetchDescriptor<Budget>()).filter { $0.kind == .overall }
        #expect(overallBudgets.count == 1)
    }

    // MARK: - 3. F06 Incomplete Attachment Export + Oversized/Failed Restore Safety

    @Test func backupRequiresConfirmationOnMissingAttachmentsAndCleansUpFailedRestore() async throws {
        let (container, context, attachments, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        let expenseCat = try context.fetch(FetchDescriptor<Category>()).first { $0.kind == .expense || $0.kind == .both }
        let missingFilename = "receipt-missing-\(UUID().uuidString).jpg"
        let tx = Transaction(
            amount: Decimal(450),
            type: .expense,
            paymentMethod: .upi,
            category: expenseCat,
            note: "Dinner",
            receiptPhotoFilename: missingFilename
        )
        context.insert(tx)
        try context.save()

        await #expect(throws: BackupService.BackupError.missingLocalAttachments([
            BackupMissingAttachment(ownerDescription: "Expense receipt (₹450)", filename: missingFilename)
        ])) {
            try await BackupService.exportBackupDataAsync(
                from: context,
                attachmentStorage: attachments,
                allowIncompleteAttachments: false
            )
        }

        let report = try BackupService.buildBackupReport(
            from: context,
            attachmentStorage: attachments,
            allowIncompleteAttachments: true
        )
        #expect(report.isComplete == false)
        #expect(report.missingAttachments.count == 1)
        #expect(report.backup.isIncomplete == true)
        #expect(report.backup.transactions.first?.receiptPhotoFilename == nil)

        let (incompleteData, isIncomplete) = try await BackupService.exportBackupDataAsync(
            from: context,
            attachmentStorage: attachments,
            allowIncompleteAttachments: true
        )
        #expect(isIncomplete == true)

        // Oversized import rejection (> 50 MB)
        let oversized = Data(count: BackupServiceLimits.maxImportFileBytes + 1)
        await #expect(throws: BackupService.BackupError.fileTooLarge(maxMB: BackupServiceLimits.maxImportFileBytes / (1024 * 1024))) {
            try await BackupService.prepareRestorePreviewAsync(from: oversized, against: context, attachmentStorage: attachments)
        }

        // Failed restore leaves no partial records or newly written orphan files
        let friendID = UUID()
        let orphanImageData = try makeSyntheticJPEGData()
        let restoreImgName = "receipt-rollback-\(UUID().uuidString).jpg"
        let invalidLaterBackup = PocketTrackBackup(
            backupVersion: 2,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [],
            friends: [FriendBackupRecord(id: friendID, name: "RestoreFriend", phoneNumber: "", note: "", createdAt: .now, profilePhotoFilename: nil)],
            transactions: [
                TransactionBackupRecord(
                    id: UUID(),
                    amount: "200.00",
                    type: TransactionType.expense.rawValue,
                    paymentMethod: PaymentMethod.upi.rawValue,
                    categoryID: UUID(), // missing category triggers failure before apply!
                    friendID: nil,
                    note: "Broken ref",
                    date: .now,
                    receiptPhotoFilename: restoreImgName
                )
            ],
            friendLedgerEntries: [],
            budgets: [],
            attachments: [AttachmentBackupRecord(filename: restoreImgName, mimeType: "image/jpeg", base64Data: orphanImageData.base64EncodedString())]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let brokenData = try encoder.encode(invalidLaterBackup)
        await #expect(throws: BackupService.BackupError.self) {
            try await BackupService.restoreAsync(from: brokenData, into: context, attachmentStorage: attachments)
        }
        #expect(attachments.fileExists(filename: restoreImgName) == false)
        let allFriends = try context.fetch(FetchDescriptor<Friend>())
        let hasRejectedFriend = allFriends.contains { $0.id == friendID }
        #expect(hasRejectedFriend == false)
        _ = incompleteData
    }

    // MARK: - 4. Shared Financial Validation & Decimal Parser

    @Test func financialValidationRejectsInvalidNumbersAndCategoryInvariants() throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        // DecimalAmountParser strict checks
        #expect(throws: DecimalAmountParser.ValidationError.mustBePositive) {
            try DecimalAmountParser.parse("-150").get()
        }
        #expect(throws: DecimalAmountParser.ValidationError.mustBePositive) {
            try DecimalAmountParser.parse("0").get()
        }
        #expect(throws: DecimalAmountParser.ValidationError.invalidFormat) {
            try DecimalAmountParser.parse("1e5").get()
        }
        #expect(throws: DecimalAmountParser.ValidationError.invalidFormat) {
            try DecimalAmountParser.parse("150.").get()
        }
        #expect(throws: DecimalAmountParser.ValidationError.invalidFormat) {
            try DecimalAmountParser.parse("1.2.3").get()
        }
        #expect(throws: DecimalAmountParser.ValidationError.invalidFormat) {
            try DecimalAmountParser.parse("$150").get()
        }
        #expect(throws: DecimalAmountParser.ValidationError.invalidFormat) {
            try DecimalAmountParser.parse("१५०").get()
        }

        #expect(try DecimalAmountParser.parse("150").get() == Decimal(150))
        #expect(try DecimalAmountParser.parse("150.50").get() == Decimal(string: "150.50"))
        #expect(try DecimalAmountParser.parse("₹1,250.00").get() == Decimal(1250))
        #expect(try DecimalAmountParser.parse("₹1,25,000.00").get() == Decimal(125000))

        let archivedCat = try CategoryService.createCategory(
            name: "Archived Test",
            iconName: "tag.fill",
            colorHex: "#0C8655",
            kind: .expense,
            in: context
        )
        archivedCat.isArchived = true

        let incomeCat = try context.fetch(FetchDescriptor<Category>()).first { $0.kind == .income }

        #expect(FinancialValidationService.validatePersonalTransaction(
            amount: Decimal(200),
            type: .expense,
            category: archivedCat,
            allowArchivedCategory: false
        ) == .archivedCategorySelected)

        #expect(FinancialValidationService.validatePersonalTransaction(
            amount: Decimal(200),
            type: .expense,
            category: archivedCat,
            allowArchivedCategory: true
        ) == nil)

        if let incomeCat {
            #expect(FinancialValidationService.validatePersonalTransaction(
                amount: Decimal(200),
                type: .expense,
                category: incomeCat
            ) == .incompatibleCategoryKind(categoryKind: .income, transactionType: .expense))

            #expect(FinancialValidationService.validateBudget(
                amount: Decimal(1000),
                kind: .category,
                category: incomeCat,
                startDate: .now,
                endDate: .now
            ) == .incompatibleBudgetCategory)
        }
    }

    // MARK: - 5. F07, F08, F11 Budget Notifications & Exceeded Display

    @Test func budgetNotificationsHandleDenialFailureLaterAuthEditsAndPositiveExceedDisplay() async throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        let cal = makeISTCalendar()
        let dec10 = makeDate(2026, 12, 10, hour: 12, calendar: cal)
        let foodCat = try context.fetch(FetchDescriptor<Category>()).first { $0.kind == .expense || $0.kind == .both }
        let budget = try BudgetService.upsertOverallBudget(
            amount: Decimal(5000),
            monthDate: dec10,
            in: context,
            calendar: cal
        )
        let tx = Transaction(amount: Decimal(4200), type: .expense, paymentMethod: .upi, category: foodCat, note: "Groceries", date: dec10)
        context.insert(tx)
        try context.save()

        let scheduler = MockBudgetScheduler()

        // 1. Permission denied: must NOT mark notified
        scheduler.authorized = false
        await BudgetService.evaluateAndNotifyIfNeeded(
            budgets: [budget],
            transactions: [tx],
            referenceDate: dec10,
            in: context,
            scheduler: scheduler,
            calendar: cal
        )
        #expect(budget.notified80At == nil)
        #expect(scheduler.scheduledIdentifiers.isEmpty)

        // 2. Scheduling failure: must NOT mark notified
        scheduler.authorized = true
        scheduler.nextResult = .failed
        await BudgetService.evaluateAndNotifyIfNeeded(
            budgets: [budget],
            transactions: [tx],
            referenceDate: dec10,
            in: context,
            scheduler: scheduler,
            calendar: cal
        )
        #expect(budget.notified80At == nil)

        // 3. Authorization + success later: triggers 80% once and deduplicates repeat evaluations
        scheduler.nextResult = .scheduled
        await BudgetService.evaluateAndNotifyIfNeeded(
            budgets: [budget],
            transactions: [tx],
            referenceDate: dec10,
            in: context,
            scheduler: scheduler,
            calendar: cal
        )
        #expect(budget.notified80At != nil)
        #expect(scheduler.scheduledIdentifiers.count == 1)

        // Repeat call must not re-fire 80%
        await BudgetService.evaluateAndNotifyIfNeeded(
            budgets: [budget],
            transactions: [tx],
            referenceDate: dec10,
            in: context,
            scheduler: scheduler,
            calendar: cal
        )
        #expect(scheduler.scheduledIdentifiers.count == 1)

        // 4. Editing existing expense above 100% triggers 100% alert & positive excess magnitude (F08, F11)
        tx.amount = Decimal(5500)
        try context.save()
        await BudgetService.evaluateAndNotifyIfNeeded(
            budgets: [budget],
            transactions: [tx],
            referenceDate: dec10,
            in: context,
            scheduler: scheduler,
            calendar: cal
        )
        #expect(budget.notified100At != nil)
        #expect(scheduler.scheduledIdentifiers.count == 2)

        let eval = BudgetService.evaluate(budget, transactions: [tx], calendar: cal)
        #expect(eval.isOverBudget == true)
        #expect(eval.remaining == Decimal(-500))
        let formattedExcess = INRFormatter.string(from: -eval.remaining)
        #expect(formattedExcess == "₹500")
    }

    // MARK: - 6. F09, F10 Widget Reliability & Monthly Deep Link

    @Test func widgetSnapshotPreservesPreviousSnapshotOnFailureAndTracksCompleteDigest() throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        WidgetSnapshotService.resetCoalescingStateForTesting()
        let suiteName = "com.example.PocketTrack.widgettests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let fallback = try #require(UserDefaults(suiteName: "\(suiteName).fb"))
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removePersistentDomain(forName: "\(suiteName).fb")
        }
        let store = WidgetSnapshotStore(
            customDirectoryURL: tempDir.appendingPathComponent("WidgetGroup", isDirectory: true),
            userDefaults: defaults,
            fallbackUserDefaults: fallback,
            appGroupAvailabilityOverride: true
        )

        let cal = makeISTCalendar()
        let refDate = makeDate(2026, 12, 10, hour: 12, calendar: cal)
        let foodCat = try context.fetch(FetchDescriptor<Category>()).first { $0.kind == .expense || $0.kind == .both }
        let tx1 = Transaction(amount: Decimal(400), type: .expense, paymentMethod: .upi, category: foodCat, note: "One", date: refDate)
        context.insert(tx1)
        try context.save()

        var reloads = 0
        let firstOK = WidgetSnapshotService.publishSnapshotNow(
            in: context,
            store: store,
            referenceDate: refDate,
            calendar: cal,
            reloadHandler: { reloads += 1 }
        )
        #expect(firstOK == true)
        #expect(reloads == 1)
        if case .loaded(let loaded1) = store.loadSnapshot() {
            #expect(loaded1.dailyExpenses.value == Decimal(400))
        } else {
            Issue.record("Expected loaded widget snapshot.")
        }

        // Timestamp-only change within same day & totals does NOT redundantly reload timelines
        let sameDayLater = makeDate(2026, 12, 10, hour: 14, calendar: cal)
        _ = WidgetSnapshotService.publishSnapshotNow(
            in: context,
            store: store,
            referenceDate: sameDayLater,
            calendar: cal,
            reloadHandler: { reloads += 1 }
        )
        #expect(reloads == 1)

        // Changing daily tx count even with same ₹400 total DOES trigger a reload (F10)
        tx1.amount = Decimal(250)
        let tx2 = Transaction(amount: Decimal(150), type: .expense, paymentMethod: .cash, category: foodCat, note: "Two", date: sameDayLater)
        context.insert(tx2)
        try context.save()
        _ = WidgetSnapshotService.publishSnapshotNow(
            in: context,
            store: store,
            referenceDate: sameDayLater,
            calendar: cal,
            reloadHandler: { reloads += 1 }
        )
        #expect(reloads == 2)
        if case .loaded(let loaded2) = store.loadSnapshot() {
            #expect(loaded2.dailyExpenseTransactionCount == 2)
        } else {
            Issue.record("Expected loaded widget snapshot with 2 transactions.")
        }

        // Fetch failure (F09) returns false and preserves last valid snapshot instead of writing zeros
        let failingOps = PersistenceContextOperations(
            save: { try $0.save() },
            fetchFriends: { try $0.fetch(FetchDescriptor<Friend>()) },
            fetchTransactions: { _ in throw TestInjectedError.injectedFetchFailure }
        )
        let failResult = WidgetSnapshotService.publishSnapshotNow(
            in: context,
            store: store,
            referenceDate: sameDayLater,
            calendar: cal,
            operations: failingOps,
            reloadHandler: { reloads += 1 }
        )
        #expect(failResult == false)
        if case .loaded(let preserved) = store.loadSnapshot() {
            #expect(preserved.dailyExpenses.value == Decimal(400))
            #expect(preserved.dailyExpenseTransactionCount == 2)
        } else {
            Issue.record("Expected last valid widget snapshot to remain preserved after fetch failure.")
        }

        // Deep link `pockettrack://transactions?period=month` routing & monthly filter verification
        let router = DeepLinkRouter.shared
        router.resetDeduplicationForTesting()
        let monthURL = URL(string: "pockettrack://transactions?period=month")!
        router.handleIncomingURL(monthURL, in: context, isAppLocked: false)
        #expect(router.requestedTab == .transactions)
        #expect(router.transactionPeriodFilterRequested == .month)

        let novDate = makeDate(2026, 11, 20, calendar: cal)
        let novTx = Transaction(amount: Decimal(700), type: .expense, paymentMethod: .upi, category: foodCat, note: "Last month", date: novDate)
        context.insert(novTx)
        try context.save()

        let txVM = TransactionsViewModel()
        txVM.selectedPeriodPreset = .month
        let monthFiltered = txVM.filteredTransactions(from: [tx1, tx2, novTx], calendar: cal, referenceDate: sameDayLater)
        #expect(monthFiltered.count == 2)
        let containsNov = monthFiltered.contains { $0.id == novTx.id }
        #expect(containsNov == false)
    }

    // MARK: - 7. Database Startup Recovery

    @Test func startupRecoveryPreservesExistingStoreAndSucceedsOnRetry() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketTrackRecovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { cleanup(tempDir) }

        let storeURL = tempDir.appendingPathComponent("PocketTrack.sqlite")
        // Create an existing persistent store first and write data
        let initialConfig = ModelConfiguration(schema: PersistenceController.schema, url: storeURL, cloudKitDatabase: .none)
        let initialContainer = try ModelContainer(for: PersistenceController.schema, configurations: [initialConfig])
        let friend = Friend(name: "RecoveryFriend")
        initialContainer.mainContext.insert(friend)
        try initialContainer.mainContext.save()
        _ = initialContainer

        final class StartupFlag {
            var shouldFail = true
        }
        let startupFlag = StartupFlag()
        let controller = PersistenceBootstrapController(containerFactory: {
            if startupFlag.shouldFail {
                throw TestInjectedError.injectedStartupFailure
            }
            let cfg = ModelConfiguration(schema: PersistenceController.schema, url: storeURL, cloudKitDatabase: .none)
            return try ModelContainer(for: PersistenceController.schema, configurations: [cfg])
        })

        guard case .failed(let report) = controller.state else {
            Issue.record("Expected initial failed state.")
            return
        }
        #expect(controller.activeContainer == nil)
        #expect(report.formattedTextReport().contains("preserved untouched"))
        #expect(FileManager.default.fileExists(atPath: storeURL.path) == true)

        startupFlag.shouldFail = false
        let recovered = controller.retryInitialization()
        #expect(recovered == true)
        #expect(controller.activeContainer != nil)

        if let recoveredContainer = controller.activeContainer {
            let fetched = try recoveredContainer.mainContext.fetch(FetchDescriptor<Friend>())
            let hasRecoveryFriend = fetched.contains { $0.name == "RecoveryFriend" }
            #expect(hasRecoveryFriend == true)
        }
    }

    // MARK: - 8. OCR Task Cancellation & Edit Unsaved Guard

    @Test func ocrCancellationAndEditUnsavedDraftPreservation() async throws {
        let largeImageData = try makeSyntheticJPEGData(width: 400, height: 400)
        let ocrTask = Task {
            try await ReceiptOCRService.recognizeText(from: largeImageData)
        }
        ocrTask.cancel()
        do {
            _ = try await ocrTask.value
            // If vision completed before cancel ran on fast CI CPU, still accept valid clean exit without crash.
        } catch let ocrError as ReceiptOCRService.OCRError {
            #expect(ocrError == .cancelled || ocrError == .noTextRecognized)
        } catch is CancellationError {
            // Expected cancellation path
        }

        // Form editing unsaved-change detection & failed save property rollback
        let (container, context, attachments, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        let formCategories = try context.fetch(FetchDescriptor<Category>())
        let cat = formCategories.first { $0.kind == .expense || $0.kind == .both }
        let tx = Transaction(amount: Decimal(500), type: .expense, paymentMethod: .upi, category: cat, note: "Initial Note")
        context.insert(tx)
        try context.save()

        let failingOps = PersistenceContextOperations(
            save: { _ in throw TestInjectedError.injectedSaveFailure },
            fetchFriends: { try $0.fetch(FetchDescriptor<Friend>()) },
            fetchTransactions: { try $0.fetch(FetchDescriptor<Transaction>()) }
        )

        let vm = TransactionFormViewModel(
            transaction: tx,
            attachmentStorage: attachments,
            persistenceOperations: failingOps
        )
        #expect(vm.hasUserEnteredValues == false)
        vm.amountText = "950"
        vm.note = "Edited Note"
        #expect(vm.hasUserEnteredValues == true)

        let saved = vm.save(in: context)
        #expect(saved == false)
        #expect(tx.amount == Decimal(500))
        #expect(tx.note == "Initial Note")
        #expect(vm.amountText == "950")
        #expect(vm.note == "Edited Note")
    }

    // MARK: - 9. App Lock State Machine & Deep Link Deferral

    @Test func appLockControlsTransitionsDelayDisableAndDeepLinkDeferral() async throws {
        let (container, context, _, tempDir) = try makeIsolatedEnvironment()
        defer {
            _ = container
            cleanup(tempDir)
        }

        let suiteName = "com.example.PocketTrack.applock.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let mockAuth = MockBiometricAuthenticator()
        let controller = AppLockController(store: defaults, authenticator: mockAuth)

        // Disabled by default
        #expect(controller.isAppLockEnabled == false)
        #expect(controller.isLocked == false)

        // Enabling requires successful authentication
        mockAuth.nextOutcome = .cancelled
        #expect(await controller.setAppLockEnabled(true) == false)
        #expect(controller.isAppLockEnabled == false)

        mockAuth.nextOutcome = .succeeded
        #expect(await controller.setAppLockEnabled(true) == true)
        #expect(controller.isAppLockEnabled == true)
        #expect(controller.isLocked == false)

        // Delay respected across background -> active
        controller.setLockDelay(.thirtySeconds)
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        controller.handleScenePhaseChange(.background, now: t0)
        controller.handleScenePhaseChange(.active, now: t0.addingTimeInterval(10))
        #expect(controller.isLocked == false)

        controller.handleScenePhaseChange(.background, now: t0.addingTimeInterval(20))
        controller.handleScenePhaseChange(.active, now: t0.addingTimeInterval(55))
        #expect(controller.isLocked == true)

        // Deep link arriving while locked must defer until unlock completes
        let router = DeepLinkRouter.shared
        router.resetDeduplicationForTesting()
        let quickAddURL = URL(string: "pockettrack://quickadd?type=expense&amount=350")!
        router.handleIncomingURL(quickAddURL, in: context, isAppLocked: true)
        #expect(router.activeQuickAddDraft == nil)
        #expect(router.pendingPostUnlockRoute != nil)

        // Cancelled unlock keeps lock engaged
        mockAuth.nextOutcome = .cancelled
        #expect(await controller.unlockIfNeeded(now: t0.addingTimeInterval(60)) == false)
        #expect(controller.isLocked == true)
        router.consumePendingPostUnlockRouteIfUnlocked(isAppLocked: controller.isLocked)
        #expect(router.activeQuickAddDraft == nil)

        // Successful unlock opens deferred deep link
        mockAuth.nextOutcome = .succeeded
        #expect(await controller.unlockIfNeeded(now: t0.addingTimeInterval(62)) == true)
        #expect(controller.isLocked == false)
        router.consumePendingPostUnlockRouteIfUnlocked(isAppLocked: controller.isLocked)
        #expect(router.activeQuickAddDraft?.amountText == "350")

        // Disabling App Lock also requires authentication
        mockAuth.nextOutcome = .cancelled
        #expect(await controller.setAppLockEnabled(false) == false)
        #expect(controller.isAppLockEnabled == true)
        mockAuth.nextOutcome = .succeeded
        #expect(await controller.setAppLockEnabled(false) == true)
        #expect(controller.isAppLockEnabled == false)
    }

    // MARK: - 10. AES-256-GCM Encrypted Backup & v1/v2 Compatibility

    @Test func encryptedBackupRoundTripTamperRejectionAndPlaintextCompatibility() async throws {
        let (sourceContainer, sourceContext, sourceAttachments, sourceDir) = try makeIsolatedEnvironment()
        defer {
            _ = sourceContainer
            cleanup(sourceDir)
        }
        let (targetContainer, targetContext, targetAttachments, targetDir) = try makeIsolatedEnvironment()
        defer {
            _ = targetContainer
            cleanup(targetDir)
        }

        let sourceCategories = try sourceContext.fetch(FetchDescriptor<Category>())
        let cat = sourceCategories.first { $0.kind == .expense || $0.kind == .both }
        let tx = Transaction(amount: Decimal(1250), type: .expense, paymentMethod: .upi, category: cat, note: "Flight cab")
        sourceContext.insert(tx)
        try sourceContext.save()

        let (plainJSON, isIncompleteExport) = try await BackupService.exportBackupDataAsync(
            from: sourceContext,
            attachmentStorage: sourceAttachments
        )
        #expect(isIncompleteExport == false)

        let encrypted = try EncryptedBackupService.encrypt(
            plaintextJSON: plainJSON,
            password: "StrongTestPassword!2026"
        )
        #expect(EncryptedBackupService.isEncryptedEnvelope(encrypted) == true)
        #expect(EncryptedBackupService.isEncryptedEnvelope(plainJSON) == false)

        // Decrypt round trip & restore into fresh container
        let decrypted = try EncryptedBackupService.decrypt(
            encryptedData: encrypted,
            password: "StrongTestPassword!2026"
        )
        #expect(decrypted == plainJSON)

        let restored = try await BackupService.restoreAsync(
            from: decrypted,
            into: targetContext,
            attachmentStorage: targetAttachments
        )
        #expect(restored.insertedTransactions == 1)

        // Wrong password rejected
        #expect(throws: EncryptedBackupService.EncryptionError.incorrectPasswordOrTampered) {
            try EncryptedBackupService.decrypt(encryptedData: encrypted, password: "WrongPassword123")
        }

        // Tampered ciphertext rejected
        let envelope = try JSONDecoder().decode(EncryptedPocketTrackBackupEnvelope.self, from: encrypted)
        var cipherBytes = Data(base64Encoded: envelope.ciphertextBase64)!
        cipherBytes[0] ^= 0xFF
        let tamperedCipherEnvelope = EncryptedPocketTrackBackupEnvelope(
            format: envelope.format,
            applicationName: envelope.applicationName,
            encryptionVersion: envelope.encryptionVersion,
            kdf: envelope.kdf,
            iterations: envelope.iterations,
            saltBase64: envelope.saltBase64,
            nonceBase64: envelope.nonceBase64,
            ciphertextBase64: cipherBytes.base64EncodedString(),
            tagBase64: envelope.tagBase64
        )
        let tamperedCipherData = try JSONEncoder().encode(tamperedCipherEnvelope)
        #expect(throws: EncryptedBackupService.EncryptionError.incorrectPasswordOrTampered) {
            try EncryptedBackupService.decrypt(encryptedData: tamperedCipherData, password: "StrongTestPassword!2026")
        }

        // Tampered AAD / iterations rejected
        let tamperedIterationsEnvelope = EncryptedPocketTrackBackupEnvelope(
            format: envelope.format,
            applicationName: envelope.applicationName,
            encryptionVersion: envelope.encryptionVersion,
            kdf: envelope.kdf,
            iterations: envelope.iterations + 1,
            saltBase64: envelope.saltBase64,
            nonceBase64: envelope.nonceBase64,
            ciphertextBase64: envelope.ciphertextBase64,
            tagBase64: envelope.tagBase64
        )
        let tamperedIterData = try JSONEncoder().encode(tamperedIterationsEnvelope)
        #expect(throws: EncryptedBackupService.EncryptionError.incorrectPasswordOrTampered) {
            try EncryptedBackupService.decrypt(encryptedData: tamperedIterData, password: "StrongTestPassword!2026")
        }

        // Unsupported encryption version rejected
        let futureEnvelope = EncryptedPocketTrackBackupEnvelope(
            format: envelope.format,
            applicationName: envelope.applicationName,
            encryptionVersion: 99,
            kdf: envelope.kdf,
            iterations: envelope.iterations,
            saltBase64: envelope.saltBase64,
            nonceBase64: envelope.nonceBase64,
            ciphertextBase64: envelope.ciphertextBase64,
            tagBase64: envelope.tagBase64
        )
        let futureData = try JSONEncoder().encode(futureEnvelope)
        #expect(throws: EncryptedBackupService.EncryptionError.unsupportedVersion(99)) {
            try EncryptedBackupService.decrypt(encryptedData: futureData, password: "StrongTestPassword!2026")
        }

        // Plaintext v1 backup compatibility preserved
        let v1Backup = PocketTrackBackup(
            backupVersion: 1,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [],
            friends: [],
            transactions: [
                TransactionBackupRecord(
                    id: UUID(),
                    amount: "225.00",
                    type: TransactionType.expense.rawValue,
                    paymentMethod: PaymentMethod.cash.rawValue,
                    categoryID: nil,
                    friendID: nil,
                    note: "Legacy v1 snack",
                    date: .now,
                    receiptPhotoFilename: nil
                )
            ],
            friendLedgerEntries: [],
            budgets: [],
            attachments: nil
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let v1Data = try enc.encode(v1Backup)
        let (v1Preview, _) = try await BackupService.prepareRestorePreviewAsync(from: v1Data, against: targetContext, attachmentStorage: targetAttachments)
        #expect(v1Preview.newTransactions == 1)
    }
}
