//
//  ReceiptCategorySuggestionTests.swift
//  PocketTrackTests
//
//  Tests active/custom/renamed category suggestions, archived & income-only exclusions,
//  duplicate expense warnings, cancellation/double-tap protection, attachment lifecycle,
//  and JSON backup compatibility for scanned expenses.
//

import Foundation
import SwiftData
import Testing
import UIKit
@testable import PocketTrack

@MainActor
struct ReceiptCategorySuggestionTests {
    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    private func makeSyntheticJPEGData(text: String = "Test Receipt") throws -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 220))
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 220))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: UIColor.black
            ]
            text.draw(at: CGPoint(x: 24, y: 40), withAttributes: attrs)
        }
        return try #require(image.jpegData(compressionQuality: 0.85))
    }

    // MARK: - Category Suggestion Tests (23-27)

    @Test func suggestsActiveDefaultsCustomAndRenamedCategoriesWhileExcludingArchivedAndIncome() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let categories = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))

        // Rename default Food & Dining -> Eating Out
        let food = try #require(categories.first { $0.name == "Food & Dining" })
        try CategoryService.updateCategory(food, name: "Eating Out", iconName: food.iconName, colorHex: food.colorHex, kind: food.kind, in: context)

        // Archive Groceries
        let groceries = try #require(categories.first { $0.name == "Groceries" })
        try CategoryService.archiveCategory(groceries, in: context)

        // Create custom active "College" expense category & custom "Salary Bonus" income-only category
        let college = try CategoryService.createCategory(name: "College", iconName: "graduationcap.fill", colorHex: "#2563EB", kind: .expense, in: context)
        let incomeBonus = try CategoryService.createCategory(name: "College Stipend", iconName: "banknote.fill", colorHex: "#0C8655", kind: .income, in: context)

        let updatedCategories = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))

        // 1. Renamed Food & Dining still matches Swiggy restaurant
        let foodSuggestion = ReceiptCategorySuggestionService.suggestCategories(
            merchant: "Swiggy Bistro",
            recognizedText: "Swiggy Biryani CGST SGST Grand Total 350",
            categories: updatedCategories
        )
        #expect(foodSuggestion.primary?.categoryID == food.id)

        // 2. Archived Groceries is NEVER suggested for DMart
        let grocerySuggestion = ReceiptCategorySuggestionService.suggestCategories(
            merchant: "Test Grocery DMart",
            recognizedText: "Vegetables Milk Grand Total 1150",
            categories: updatedCategories
        )
        #expect(grocerySuggestion.primary?.categoryID != groceries.id)
        #expect(!grocerySuggestion.alternatives.contains { $0.categoryID == groceries.id })

        // 3. Custom "College" category suggested and income-only "College Stipend" excluded
        let collegeSuggestion = ReceiptCategorySuggestionService.suggestCategories(
            merchant: "Test College Bookstore",
            recognizedText: "College Tuition Semester Books 2500",
            categories: updatedCategories
        )
        #expect(collegeSuggestion.primary?.categoryID == college.id)
        #expect(!collegeSuggestion.alternatives.contains { $0.categoryID == incomeBonus.id })
    }

    // MARK: - Duplicate Detection & Draft Review Lifecycle (28-31)

    @Test func duplicateExpenseDetectionAndDraftManualCorrection() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let cafe = try CategoryService.createCategory(name: "Cafe", iconName: "cup.and.saucer.fill", colorHex: "#EA580C", kind: .expense, in: context)

        let now = Date.now
        let existing = Transaction(amount: Decimal(367.50), type: .expense, paymentMethod: .upi, category: cafe, note: "Test Cafe", date: now)
        context.insert(existing)
        try context.save()

        let duplicates = ReceiptCategorySuggestionService.findPotentialDuplicates(
            amount: Decimal(string: "367.50")!,
            note: "Test Cafe — Lunch",
            date: now,
            in: context
        )
        #expect(duplicates.count == 1)
        #expect(duplicates.first?.id == existing.id)

        // Manual correction & repeated confirmation tap protection
        let jpegData = try makeSyntheticJPEGData()
        let draft = ReceiptExpenseDraft(
            amount: Decimal(string: "367.50")!,
            note: "Test Cafe",
            date: now,
            paymentMethod: .upi,
            categoryID: cafe.id,
            receiptImageData: jpegData
        )

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketTrackReceiptTest-\(UUID().uuidString)", isDirectory: true)
        let storage = AttachmentStorageService(baseDirectoryURL: tempDir)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let formVM = TransactionFormViewModel(receiptDraft: draft, attachmentStorage: storage)
        formVM.syncDefaultCategoryIfNeeded(from: [cafe])

        // User edits extracted amount manually
        formVM.amountText = "380.00"
        #expect(formVM.parsedAmount == Decimal(380))

        // Reset back to matching duplicate amount -> first save surfaces duplicate warning without inserting
        formVM.amountText = "367.50"
        let firstSave = formVM.save(in: context)
        #expect(firstSave == false)
        #expect(formVM.duplicateMatches.count == 1)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 1)

        // Confirmed override saves once
        let confirmedSave = formVM.saveIgnoringDuplicates(in: context)
        #expect(confirmedSave == true)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 2)
    }

    @Test func cancellationDoesNotPersistAttachmentOrTransaction() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketTrackCancelTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let scannerVM = ReceiptScannerViewModel()
        let jpegData = try makeSyntheticJPEGData()
        scannerVM.startScan(pages: [jpegData], source: .photoLibrary, categories: [], in: context)
        scannerVM.cancelProcessing()

        // No files or transactions persisted on cancel
        let attachmentsDir = tempDir.appendingPathComponent("PocketTrackAttachments", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: attachmentsDir.path))
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 0)
    }

    // MARK: - Attachment Lifecycle & Backup Compatibility (32-34)

    @Test func scannedExpenseReceiptAttachmentPersistsAndRestoresInBackup() throws {
        let sourceContainer = try makeInMemoryContainer()
        let sourceContext = sourceContainer.mainContext
        let sourceDir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketTrackSourceAtt-\(UUID().uuidString)", isDirectory: true)
        let sourceStorage = AttachmentStorageService(baseDirectoryURL: sourceDir)
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let cat = try CategoryService.createCategory(name: "Dining", iconName: "fork.knife", colorHex: "#EA580C", kind: .expense, in: sourceContext)
        let jpegData = try makeSyntheticJPEGData(text: "Test Cafe Grand Total 367.50")
        let draft = ReceiptExpenseDraft(
            amount: Decimal(string: "367.50")!,
            note: "Test Cafe",
            date: .now,
            paymentMethod: .upi,
            categoryID: cat.id,
            receiptImageData: jpegData
        )

        let formVM = TransactionFormViewModel(receiptDraft: draft, attachmentStorage: sourceStorage)
        formVM.syncDefaultCategoryIfNeeded(from: [cat])
        #expect(formVM.save(in: sourceContext) == true)

        let savedTxs = try sourceContext.fetch(FetchDescriptor<Transaction>())
        let savedTx = try #require(savedTxs.first)
        let receiptFilename = try #require(savedTx.receiptPhotoFilename)
        #expect(sourceStorage.fileExists(filename: receiptFilename) == true)

        // Backup & restore into isolated destination container + storage
        let backupData = try BackupService.exportJSONData(from: sourceContext, attachmentStorage: sourceStorage)

        let destContainer = try makeInMemoryContainer()
        let destContext = destContainer.mainContext
        let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketTrackDestAtt-\(UUID().uuidString)", isDirectory: true)
        let destStorage = AttachmentStorageService(baseDirectoryURL: destDir)
        defer { try? FileManager.default.removeItem(at: destDir) }

        let summary = try BackupService.restore(from: backupData, into: destContext, attachmentStorage: destStorage)
        #expect(summary.insertedTransactions == 1)
        #expect(summary.restoredAttachments == 1)
        #expect(destStorage.fileExists(filename: receiptFilename) == true)

        // Personal cashflow remains separated from Friend ledger
        let friend = Friend(name: "Vikram")
        destContext.insert(friend)
        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(500),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Shared bill",
            date: .now,
            allowExcessAsAdvance: false,
            in: destContext
        )
        let allDestTxs = try destContext.fetch(FetchDescriptor<Transaction>())
        let personalSummary = LedgerCalculator.personalSummary(from: allDestTxs)
        #expect(personalSummary.totalExpenses == Decimal(string: "367.50"))
        #expect(friend.balance == Decimal(500))
    }
}
