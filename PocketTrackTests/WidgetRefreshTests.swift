//
//  WidgetRefreshTests.swift
//  PocketTrackTests
//
//  Tests post-commit snapshot publishing across all financial entry, edit, delete,
//  budget, backup restore paths, failed persistence safety, and reload coalescing.
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct WidgetRefreshTests {
    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    private func makeTempStore() throws -> (store: WidgetSnapshotStore, tempDir: URL, suiteName: String) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetRefreshTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.example.PocketTrack.refresh.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let fallback = try #require(UserDefaults(suiteName: "\(suiteName).fallback"))
        let store = WidgetSnapshotStore(
            customDirectoryURL: tempDir,
            userDefaults: defaults,
            fallbackUserDefaults: fallback,
            appGroupAvailabilityOverride: true
        )
        return (store, tempDir, suiteName)
    }

    private func cleanup(tempDir: URL, suiteName: String) {
        try? FileManager.default.removeItem(at: tempDir)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        UserDefaults.standard.removePersistentDomain(forName: "\(suiteName).fallback")
    }

    @Test func transactionEditsDeletionsIntentsBudgetsAndBackupRestoreUpdateSnapshot() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let setup = try makeTempStore()
        defer { cleanup(tempDir: setup.tempDir, suiteName: setup.suiteName) }

        let categories = try context.fetch(FetchDescriptor<Category>())
        let food = try #require(categories.first { $0.name == "Food & Dining" })

        // 1. Receipt-draft expense save
        let receiptDraft = ReceiptExpenseDraft(
            amount: Decimal(350),
            note: "Test Cafe",
            date: .now,
            paymentMethod: .upi,
            categoryID: food.id,
            receiptImageData: nil
        )
        let receiptVM = TransactionFormViewModel(receiptDraft: receiptDraft)
        receiptVM.syncDefaultCategoryIfNeeded(from: categories)
        #expect(receiptVM.save(in: context) == true)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: context, store: setup.store) == true)

        if case .loaded(let snap1) = setup.store.loadSnapshot() {
            #expect(snap1.dailyExpenses.value == Decimal(350))
            #expect(snap1.dailyExpenseTransactionCount == 1)
        } else {
            Issue.record("Expected loaded snapshot after receipt expense save")
        }

        // 2. Edit existing transaction amount (same record count!)
        let savedTx = try #require(try context.fetch(FetchDescriptor<Transaction>()).first)
        let editVM = TransactionFormViewModel(transaction: savedTx)
        editVM.amountText = "500"
        #expect(editVM.save(in: context) == true)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: context, store: setup.store) == true)

        if case .loaded(let snap2) = setup.store.loadSnapshot() {
            #expect(snap2.dailyExpenses.value == Decimal(500))
            #expect(snap2.dailyExpenseTransactionCount == 1)
        } else {
            Issue.record("Expected loaded snapshot after in-place amount edit")
        }

        // 3. Edit date outside current month -> monthly & daily totals drop to 0 cleanly
        let twoMonthsAgo = Calendar.current.date(byAdding: .month, value: -2, to: .now)!
        let dateEditVM = TransactionFormViewModel(transaction: savedTx)
        dateEditVM.date = twoMonthsAgo
        #expect(dateEditVM.save(in: context) == true)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: context, store: setup.store) == true)

        if case .loaded(let snap3) = setup.store.loadSnapshot() {
            #expect(snap3.dailyExpenses.value == .zero)
            #expect(snap3.monthlyExpenses.value == .zero)
        } else {
            Issue.record("Expected loaded snapshot after date change")
        }

        // 4. Quick Add + Smart Add + App Intent persistence helper (`QuickAddService.savePersonalTransaction`)
        let smartDraft = SmartPersonalTransactionDraft(
            type: .expense,
            amount: Decimal(250),
            paymentMethod: .cash,
            categoryID: food.id,
            note: "Lunch",
            date: .now
        )
        let smartVM = TransactionFormViewModel(smartDraft: smartDraft)
        smartVM.syncDefaultCategoryIfNeeded(from: categories)
        #expect(smartVM.save(in: context) == true)

        try QuickAddService.savePersonalTransaction(
            amount: Decimal(150),
            type: .expense,
            paymentMethod: .upi,
            category: food,
            note: "Quick Coffee",
            date: .now,
            in: context
        )

        // Failed validation must NOT insert or corrupt financial totals
        let invalidVM = TransactionFormViewModel()
        invalidVM.amountText = "0"
        #expect(invalidVM.save(in: context) == false)

        // Overall monthly budget creation & update
        _ = try BudgetService.upsertOverallBudget(amount: Decimal(1000), monthDate: .now, in: context)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: context, store: setup.store) == true)

        if case .loaded(let snap4) = setup.store.loadSnapshot() {
            #expect(snap4.dailyExpenses.value == Decimal(400))
            #expect(snap4.dailyExpenseTransactionCount == 2)
            #expect(snap4.budgetState == .configured)
            #expect(snap4.budgetLimit?.value == Decimal(1000))
            #expect(snap4.budgetRemaining?.value == Decimal(600))
        } else {
            Issue.record("Expected updated budget & multi-source totals")
        }

        // 5. Transaction deletion refreshes cleanly
        let listVM = TransactionsViewModel()
        let toDelete = try #require(try context.fetch(FetchDescriptor<Transaction>()).first(where: { $0.note == "Quick Coffee" }))
        listVM.delete(toDelete, in: context)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: context, store: setup.store) == true)

        if case .loaded(let snap5) = setup.store.loadSnapshot() {
            #expect(snap5.dailyExpenses.value == Decimal(250))
            #expect(snap5.dailyExpenseTransactionCount == 1)
        } else {
            Issue.record("Expected updated totals after delete")
        }

        // 6. Backup restore into fresh container -> snapshot matches restored data
        let jsonData = try BackupService.exportJSONData(from: context)
        let restoredContainer = try makeInMemoryContainer()
        let restoredContext = restoredContainer.mainContext
        _ = try BackupService.restore(from: jsonData, into: restoredContext)
        #expect(WidgetSnapshotService.publishSnapshotNow(in: restoredContext, store: setup.store) == true)

        if case .loaded(let snap6) = setup.store.loadSnapshot() {
            #expect(snap6.dailyExpenses.value == Decimal(250))
            #expect(snap6.budgetLimit?.value == Decimal(1000))
        } else {
            Issue.record("Expected snapshot matching restored backup")
        }
    }

    @Test func coalescesRapidRefreshRequestsAndSkipsRedundantReloads() async throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let setup = try makeTempStore()
        defer { cleanup(tempDir: setup.tempDir, suiteName: setup.suiteName) }

        WidgetSnapshotService.resetCoalescingStateForTesting()

        var reloadCalls = 0
        for _ in 0..<5 {
            WidgetSnapshotService.scheduleRefresh(
                in: context,
                store: setup.store,
                delayMilliseconds: 40,
                reloadHandler: { reloadCalls += 1 }
            )
        }

        try await Task.sleep(for: .milliseconds(160))
        #expect(reloadCalls == 1)

        // Identical follow-up publish with forceReload == false skips duplicate WidgetCenter reload
        _ = WidgetSnapshotService.publishSnapshotNow(
            in: context,
            store: setup.store,
            forceReload: false,
            reloadHandler: { reloadCalls += 1 }
        )
        #expect(reloadCalls == 1)
    }
}
