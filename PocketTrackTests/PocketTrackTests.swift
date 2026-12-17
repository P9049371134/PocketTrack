//
//  PocketTrackTests.swift
//  PocketTrackTests
//
//  Automated unit tests covering Phase 1 Custom Category Management,
//  backup/restore compatibility, SwiftData persistence/migration, and
//  core existing PocketTrack financial invariants using fictional data only.
//

import CoreData
import Foundation
import SwiftData
import Testing
import UIKit
@testable import PocketTrack

typealias Category = PocketTrack.Category

@MainActor
struct PocketTrackTests {
    // MARK: - Helpers

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    private func makeDiskContainer(at url: URL) throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    // MARK: - 1-3: Category Creation (Expense, Income, Both)

    @Test func createExpenseIncomeAndBothCategories() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let expense = try CategoryService.createCategory(
            name: "Coffee & Chai",
            iconName: "cup.and.saucer.fill",
            colorHex: "#ea580c",
            kind: .expense,
            in: context
        )
        let income = try CategoryService.createCategory(
            name: "Dividends",
            iconName: "percent",
            colorHex: "#0c8655",
            kind: .income,
            in: context
        )
        let both = try CategoryService.createCategory(
            name: "Reimbursements",
            iconName: "repeat.circle.fill",
            colorHex: "#2563eb",
            kind: .both,
            in: context
        )

        #expect(expense.kind == .expense)
        #expect(expense.colorHex == "#EA580C")
        #expect(expense.isDefault == false)
        #expect(expense.isArchived == false)
        #expect(expense.sortOrder == 1)

        #expect(income.kind == .income)
        #expect(income.sortOrder == 2)

        #expect(both.kind == .both)
        #expect(both.sortOrder == 3)
    }

    // MARK: - 4-5: Name & Duplicate Validation

    @Test func rejectsEmptyAndOverlongNames() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        #expect(throws: CategoryService.CategoryError.emptyName) {
            try CategoryService.createCategory(
                name: "   \n  ",
                iconName: "tag.fill",
                colorHex: "#0C8655",
                kind: .expense,
                in: context
            )
        }

        let longName = String(repeating: "A", count: CategoryService.maxNameLength + 1)
        #expect(throws: CategoryService.CategoryError.nameTooLong(max: CategoryService.maxNameLength)) {
            try CategoryService.createCategory(
                name: longName,
                iconName: "tag.fill",
                colorHex: "#0C8655",
                kind: .expense,
                in: context
            )
        }
    }

    @Test func rejectsOverlappingDuplicateNamesAllowsDisjointTypesAndArchivedNames() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let bonusExpense = try CategoryService.createCategory(
            name: "Bonus",
            iconName: "gift.fill",
            colorHex: "#0C8655",
            kind: .expense,
            in: context
        )

        // Same kind (case-insensitive) -> rejected
        #expect(throws: CategoryService.CategoryError.duplicateName(existingName: "Bonus")) {
            try CategoryService.createCategory(
                name: "  bonus ",
                iconName: "gift.fill",
                colorHex: "#2563EB",
                kind: .expense,
                in: context
            )
        }

        // Overlapping .both -> rejected
        #expect(throws: CategoryService.CategoryError.duplicateName(existingName: "Bonus")) {
            try CategoryService.createCategory(
                name: "BONUS",
                iconName: "gift.fill",
                colorHex: "#2563EB",
                kind: .both,
                in: context
            )
        }

        // Disjoint .income -> allowed
        let bonusIncome = try CategoryService.createCategory(
            name: "Bonus",
            iconName: "banknote.fill",
            colorHex: "#16A34A",
            kind: .income,
            in: context
        )
        #expect(bonusIncome.kind == .income)

        // Archiving expense "Bonus" allows creating a new active expense "Bonus"
        try CategoryService.archiveCategory(bonusExpense, in: context)
        let recreated = try CategoryService.createCategory(
            name: "Bonus",
            iconName: "gift.fill",
            colorHex: "#EA580C",
            kind: .expense,
            in: context
        )
        #expect(recreated.id != bonusExpense.id)
    }

    // MARK: - 6-8: Editing Name, Icon, Color, and Reordering

    @Test func editCategoryAndReorderActiveCategories() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let c1 = try CategoryService.createCategory(name: "Fuel", iconName: "fuelpump.fill", colorHex: "#EA580C", kind: .expense, in: context)
        let c2 = try CategoryService.createCategory(name: "Books", iconName: "book.fill", colorHex: "#2563EB", kind: .expense, in: context)
        let c3 = try CategoryService.createCategory(name: "Pets", iconName: "pawprint.fill", colorHex: "#9333EA", kind: .expense, in: context)

        try CategoryService.updateCategory(
            c2,
            name: "College Books",
            iconName: "graduationcap.fill",
            colorHex: "#0b172c",
            kind: .both,
            in: context
        )
        #expect(c2.name == "College Books")
        #expect(c2.iconName == "graduationcap.fill")
        #expect(c2.colorHex == "#0B172C")
        #expect(c2.kind == .both)

        // Reorder [c3, c1, c2]
        try CategoryService.reorderCategories([c3, c1, c2], in: context)
        #expect(c3.sortOrder == 1)
        #expect(c1.sortOrder == 2)
        #expect(c2.sortOrder == 3)
    }

    // MARK: - 9-14: Archive, Restore, Safe Delete & Blocking Rules

    @Test func archiveRestoreAndSafeDeletionRules() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let seeded = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))
        let defaultFood = try #require(seeded.first { $0.isDefault })

        // Default category cannot be permanently deleted
        #expect(throws: CategoryService.CategoryError.cannotDeleteDefaultCategory) {
            try CategoryService.deleteCategory(defaultFood, in: context)
        }

        // Default category CAN be archived and restored
        try CategoryService.archiveCategory(defaultFood, in: context)
        #expect(defaultFood.isArchived == true)
        try CategoryService.restoreCategory(defaultFood, in: context)
        #expect(defaultFood.isArchived == false)

        // Custom unused category can be deleted
        let unused = try CategoryService.createCategory(name: "Temp Custom", iconName: "tag.fill", colorHex: "#64748B", kind: .expense, in: context)
        try CategoryService.deleteCategory(unused, in: context)
        let afterDelete = try context.fetch(FetchDescriptor<Category>())
        #expect(!afterDelete.contains { $0.id == unused.id })

        // Custom category with transaction cannot be deleted
        let withTx = try CategoryService.createCategory(name: "Gym", iconName: "dumbbell.fill", colorHex: "#DC2626", kind: .expense, in: context)
        let tx = Transaction(amount: Decimal(1500), type: .expense, paymentMethod: .upi, category: withTx, note: "Monthly pass")
        context.insert(tx)
        try context.save()

        #expect(throws: CategoryService.CategoryError.cannotDeleteCategoryInUse(transactionCount: 1, budgetCount: 0)) {
            try CategoryService.deleteCategory(withTx, in: context)
        }

        // Custom category with budget cannot be deleted
        let withBudget = try CategoryService.createCategory(name: "Travel", iconName: "airplane", colorHex: "#0891B2", kind: .expense, in: context)
        let window = BudgetService.monthWindow(for: .now)
        let budget = Budget(amount: Decimal(8000), kind: .category, category: withBudget, startDate: window.start, endDate: window.displayEnd)
        context.insert(budget)
        try context.save()

        #expect(throws: CategoryService.CategoryError.cannotDeleteCategoryInUse(transactionCount: 0, budgetCount: 1)) {
            try CategoryService.deleteCategory(withBudget, in: context)
        }
    }

    // MARK: - 15: Preventing Incompatible Category Type Changes

    @Test func preventsIncompatibleCategoryTypeChanges() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let flexible = try CategoryService.createCategory(name: "Side Work", iconName: "laptopcomputer", colorHex: "#0284C7", kind: .both, in: context)
        let tx = Transaction(amount: Decimal(5000), type: .income, paymentMethod: .upi, category: flexible)
        context.insert(tx)
        try context.save()

        let checkExpense = CategoryService.canChangeCategoryKind(for: flexible, to: .expense)
        #expect(checkExpense.isAllowed == false)
        #expect(checkExpense.reason != nil)

        // Switching to .income is allowed since all transactions are income and no budgets exist
        #expect(CategoryService.canChangeCategoryKind(for: flexible, to: .income).isAllowed == true)

        // Category with budget cannot switch to .income
        let budgetedCat = try CategoryService.createCategory(name: "Dining Out", iconName: "fork.knife", colorHex: "#EA580C", kind: .expense, in: context)
        let window = BudgetService.monthWindow(for: .now)
        try BudgetService.upsertCategoryBudget(category: budgetedCat, amount: Decimal(3000), monthDate: window.start, in: context)

        let checkIncome = CategoryService.canChangeCategoryKind(for: budgetedCat, to: .income)
        #expect(checkIncome.isAllowed == false)
    }

    // MARK: - 16-17: Historical Preservation & Budget Calculations After Archiving

    @Test func archivingPreservesTransactionsReportsBudgetsAndBlocksNewAssignments() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let dining = try CategoryService.createCategory(name: "Dining", iconName: "fork.knife", colorHex: "#EA580C", kind: .expense, in: context)
        let activeAlt = try CategoryService.createCategory(name: "Transport", iconName: "tram.fill", colorHex: "#2563EB", kind: .expense, in: context)

        let now = Date.now
        let tx = Transaction(amount: Decimal(1250), type: .expense, paymentMethod: .upi, category: dining, note: "Lunch", date: now)
        context.insert(tx)
        try BudgetService.upsertCategoryBudget(category: dining, amount: Decimal(2000), monthDate: now, in: context)
        try context.save()

        try CategoryService.archiveCategory(dining, in: context)

        // Historical transaction retains archived category
        #expect(tx.category?.id == dining.id)
        #expect(tx.category?.name == "Dining")

        // Reports still break down historical spending under Dining
        let monthRange = LedgerCalculator.dateRange(for: .monthly, anchorDate: now)
        let breakdown = LedgerCalculator.categoryBreakdown(from: [tx], within: monthRange)
        #expect(breakdown.count == 1)
        #expect(breakdown.first?.categoryID == dining.id)
        #expect(breakdown.first?.totalSpent == Decimal(1250))

        // Budget calculation still counts Dining expenses
        let budgets = try context.fetch(FetchDescriptor<Budget>())
        let diningBudget = try #require(budgets.first)
        let eval = BudgetService.evaluate(diningBudget, transactions: [tx])
        #expect(eval.spent == Decimal(1250))
        #expect(eval.remaining == Decimal(750))

        // New transaction form & QuickAdd exclude archived category, while editing keeps current archived category available
        let newTxFormVM = TransactionFormViewModel()
        #expect(!newTxFormVM.availableCategories(from: [dining, activeAlt]).contains { $0.id == dining.id })

        let editTxFormVM = TransactionFormViewModel(transaction: tx)
        #expect(editTxFormVM.availableCategories(from: [dining, activeAlt]).contains { $0.id == dining.id })

        let quickAddVM = QuickAddViewModel()
        #expect(!quickAddVM.availableCategories(from: [dining, activeAlt]).contains { $0.id == dining.id })

        #expect(throws: QuickAddService.SaveError.archivedCategory) {
            try QuickAddService.savePersonalTransaction(
                amount: Decimal(100),
                type: .expense,
                paymentMethod: .upi,
                category: dining,
                note: "Blocked",
                date: now,
                in: context
            )
        }

        // Deep link / URL parser rejects archived category cleanly without silent reassignment
        let url = try #require(URL(string: "pockettrack://quickadd?type=expense&amount=250&category=Dining"))
        let draft = QuickAddURLParser.parse(url, in: context)
        #expect(draft?.categoryID == nil)
        #expect(draft?.hasCategoryWarning == true)
        #expect(draft?.warnings.isEmpty == false)
    }

    // MARK: - 18-19: Backup & Restore Round-Trip and Older Backup Compatibility

    @Test func backupAndRestoreRoundTripPreservesCustomAndArchivedCategories() throws {
        let sourceContainer = try makeInMemoryContainer()
        let sourceContext = sourceContainer.mainContext

        let customActive = try CategoryService.createCategory(name: "Subscriptions", iconName: "play.tv.fill", colorHex: "#9333EA", kind: .expense, in: sourceContext)
        let customArchived = try CategoryService.createCategory(name: "Old Hobby", iconName: "paintbrush.fill", colorHex: "#64748B", kind: .expense, in: sourceContext)
        let tx = Transaction(amount: Decimal(499), type: .expense, paymentMethod: .upi, category: customArchived, note: "Past sub")
        sourceContext.insert(tx)
        try sourceContext.save()
        try CategoryService.archiveCategory(customArchived, in: sourceContext)

        let data = try BackupService.exportJSONData(from: sourceContext)

        let destContainer = try makeInMemoryContainer()
        let destContext = destContainer.mainContext
        let summary = try BackupService.restore(from: data, into: destContext)

        #expect(summary.insertedCategories == 2)
        #expect(summary.insertedTransactions == 1)

        let restoredCategories = try destContext.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))
        let restoredActive = try #require(restoredCategories.first { $0.id == customActive.id })
        let restoredArchived = try #require(restoredCategories.first { $0.id == customArchived.id })
        #expect(restoredActive.isArchived == false)
        #expect(restoredArchived.isArchived == true)

        let restoredTxs = try destContext.fetch(FetchDescriptor<Transaction>())
        #expect(restoredTxs.first?.category?.id == customArchived.id)
    }

    @Test func olderBackupWithoutIsArchivedDefaultsCategoriesToActive() throws {
        let legacyCategoryID = UUID()
        let legacyTxID = UUID()
        let legacyJSON = """
        {
          "applicationName": "PocketTrack",
          "attachments": [],
          "backupVersion": 1,
          "budgets": [],
          "categories": [
            {
              "colorHex": "#0C8655",
              "iconName": "fork.knife",
              "id": "\(legacyCategoryID.uuidString)",
              "isDefault": false,
              "kind": "expense",
              "name": "Legacy Dining",
              "sortOrder": 1
            }
          ],
          "exportedAt": "2026-01-15T10:00:00Z",
          "friendLedgerEntries": [],
          "friends": [],
          "transactions": [
            {
              "amount": "350",
              "categoryID": "\(legacyCategoryID.uuidString)",
              "date": "2026-01-14T12:00:00Z",
              "id": "\(legacyTxID.uuidString)",
              "note": "Thali",
              "paymentMethod": "upi",
              "type": "expense"
            }
          ]
        }
        """

        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let data = Data(legacyJSON.utf8)

        let summary = try BackupService.restore(from: data, into: context)
        #expect(summary.insertedCategories == 1)
        #expect(summary.insertedTransactions == 1)

        let categories = try context.fetch(FetchDescriptor<Category>())
        let restored = try #require(categories.first { $0.id == legacyCategoryID })
        #expect(restored.isArchived == false)
        #expect(restored.name == "Legacy Dining")
    }

    // MARK: - 20-22: Database Migration, Seeding Idempotency & Relaunch Persistence

    @Test func lightweightMigrationFromPreArchivedSQLiteSchemaPreservesData() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketTrackMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("PocketTrackV1.sqlite")
        let catID = UUID()
        let txID = UUID()

        // Build an isolated pre-Phase-1 CoreData/SwiftData-compatible V1 model (Category without isArchived)
        let mom = NSManagedObjectModel()

        let categoryEntity = NSEntityDescription()
        categoryEntity.name = "Category"
        categoryEntity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

        func makeAttr(_ name: String, _ type: NSAttributeType, optional: Bool = false) -> NSAttributeDescription {
            let attr = NSAttributeDescription()
            attr.name = name
            attr.attributeType = type
            attr.isOptional = optional
            return attr
        }

        let txEntity = NSEntityDescription()
        txEntity.name = "Transaction"
        txEntity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

        let budgetEntity = NSEntityDescription()
        budgetEntity.name = "Budget"
        budgetEntity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

        let friendEntity = NSEntityDescription()
        friendEntity.name = "Friend"
        friendEntity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

        let ledgerEntity = NSEntityDescription()
        ledgerEntity.name = "FriendLedgerEntry"
        ledgerEntity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

        // Category attributes (V1: no isArchived)
        let catTransactionsRel = NSRelationshipDescription()
        let txCategoryRel = NSRelationshipDescription()
        catTransactionsRel.name = "transactions"
        catTransactionsRel.destinationEntity = txEntity
        catTransactionsRel.minCount = 0
        catTransactionsRel.maxCount = 0
        catTransactionsRel.deleteRule = .nullifyDeleteRule
        catTransactionsRel.inverseRelationship = txCategoryRel

        txCategoryRel.name = "category"
        txCategoryRel.destinationEntity = categoryEntity
        txCategoryRel.minCount = 0
        txCategoryRel.maxCount = 1
        txCategoryRel.deleteRule = .nullifyDeleteRule
        txCategoryRel.inverseRelationship = catTransactionsRel

        let catBudgetsRel = NSRelationshipDescription()
        let budgetCategoryRel = NSRelationshipDescription()
        catBudgetsRel.name = "budgets"
        catBudgetsRel.destinationEntity = budgetEntity
        catBudgetsRel.minCount = 0
        catBudgetsRel.maxCount = 0
        catBudgetsRel.deleteRule = .cascadeDeleteRule
        catBudgetsRel.inverseRelationship = budgetCategoryRel

        budgetCategoryRel.name = "category"
        budgetCategoryRel.destinationEntity = categoryEntity
        budgetCategoryRel.minCount = 0
        budgetCategoryRel.maxCount = 1
        budgetCategoryRel.deleteRule = .nullifyDeleteRule
        budgetCategoryRel.inverseRelationship = catBudgetsRel

        categoryEntity.properties = [
            makeAttr("id", .UUIDAttributeType),
            makeAttr("name", .stringAttributeType),
            makeAttr("iconName", .stringAttributeType),
            makeAttr("colorHex", .stringAttributeType),
            makeAttr("kindRawValue", .stringAttributeType),
            makeAttr("isDefault", .booleanAttributeType),
            makeAttr("sortOrder", .integer64AttributeType),
            catTransactionsRel,
            catBudgetsRel
        ]

        let txFriendRel = NSRelationshipDescription()
        let friendTxsRel = NSRelationshipDescription()
        txFriendRel.name = "friend"
        txFriendRel.destinationEntity = friendEntity
        txFriendRel.minCount = 0
        txFriendRel.maxCount = 1
        txFriendRel.deleteRule = .nullifyDeleteRule
        txFriendRel.inverseRelationship = friendTxsRel

        friendTxsRel.name = "transactions"
        friendTxsRel.destinationEntity = txEntity
        friendTxsRel.minCount = 0
        friendTxsRel.maxCount = 0
        friendTxsRel.deleteRule = .nullifyDeleteRule
        friendTxsRel.inverseRelationship = txFriendRel

        let txLedgerRel = NSRelationshipDescription()
        let ledgerTxRel = NSRelationshipDescription()
        txLedgerRel.name = "ledgerEntry"
        txLedgerRel.destinationEntity = ledgerEntity
        txLedgerRel.minCount = 0
        txLedgerRel.maxCount = 1
        txLedgerRel.deleteRule = .cascadeDeleteRule
        txLedgerRel.inverseRelationship = ledgerTxRel

        ledgerTxRel.name = "linkedTransaction"
        ledgerTxRel.destinationEntity = txEntity
        ledgerTxRel.minCount = 0
        ledgerTxRel.maxCount = 1
        ledgerTxRel.deleteRule = .nullifyDeleteRule
        ledgerTxRel.inverseRelationship = txLedgerRel

        txEntity.properties = [
            makeAttr("id", .UUIDAttributeType),
            makeAttr("amount", .decimalAttributeType),
            makeAttr("typeRawValue", .stringAttributeType),
            makeAttr("paymentMethodRawValue", .stringAttributeType),
            makeAttr("note", .stringAttributeType),
            makeAttr("date", .dateAttributeType),
            makeAttr("receiptPhotoFilename", .stringAttributeType, optional: true),
            txCategoryRel,
            txFriendRel,
            txLedgerRel
        ]

        budgetEntity.properties = [
            makeAttr("id", .UUIDAttributeType),
            makeAttr("amount", .decimalAttributeType),
            makeAttr("kindRawValue", .stringAttributeType),
            makeAttr("startDate", .dateAttributeType),
            makeAttr("endDate", .dateAttributeType),
            makeAttr("createdAt", .dateAttributeType),
            makeAttr("notified80At", .dateAttributeType, optional: true),
            makeAttr("notified100At", .dateAttributeType, optional: true),
            budgetCategoryRel
        ]

        let friendLedgerRel = NSRelationshipDescription()
        let ledgerFriendRel = NSRelationshipDescription()
        friendLedgerRel.name = "ledgerEntries"
        friendLedgerRel.destinationEntity = ledgerEntity
        friendLedgerRel.minCount = 0
        friendLedgerRel.maxCount = 0
        friendLedgerRel.deleteRule = .cascadeDeleteRule
        friendLedgerRel.inverseRelationship = ledgerFriendRel

        ledgerFriendRel.name = "friend"
        ledgerFriendRel.destinationEntity = friendEntity
        ledgerFriendRel.minCount = 0
        ledgerFriendRel.maxCount = 1
        ledgerFriendRel.deleteRule = .nullifyDeleteRule
        ledgerFriendRel.inverseRelationship = friendLedgerRel

        friendEntity.properties = [
            makeAttr("id", .UUIDAttributeType),
            makeAttr("name", .stringAttributeType),
            makeAttr("phoneNumber", .stringAttributeType, optional: true),
            makeAttr("note", .stringAttributeType),
            makeAttr("createdAt", .dateAttributeType),
            makeAttr("profilePhotoFilename", .stringAttributeType, optional: true),
            friendLedgerRel,
            friendTxsRel
        ]

        ledgerEntity.properties = [
            makeAttr("id", .UUIDAttributeType),
            makeAttr("amount", .decimalAttributeType),
            makeAttr("kindRawValue", .stringAttributeType),
            makeAttr("paymentMethodRawValue", .stringAttributeType),
            makeAttr("note", .stringAttributeType),
            makeAttr("date", .dateAttributeType),
            ledgerFriendRel,
            ledgerTxRel
        ]

        mom.entities = [txEntity, categoryEntity, friendEntity, ledgerEntity, budgetEntity]

        do {
            let coordinator = NSPersistentStoreCoordinator(managedObjectModel: mom)
            try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil)
            let moc = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            moc.persistentStoreCoordinator = coordinator

            let v1Cat = NSEntityDescription.insertNewObject(forEntityName: "Category", into: moc)
            v1Cat.setValue(catID, forKey: "id")
            v1Cat.setValue("Legacy Food", forKey: "name")
            v1Cat.setValue("fork.knife", forKey: "iconName")
            v1Cat.setValue("#EA580C", forKey: "colorHex")
            v1Cat.setValue("expense", forKey: "kindRawValue")
            v1Cat.setValue(true, forKey: "isDefault")
            v1Cat.setValue(Int64(1), forKey: "sortOrder")

            let v1Tx = NSEntityDescription.insertNewObject(forEntityName: "Transaction", into: moc)
            v1Tx.setValue(txID, forKey: "id")
            v1Tx.setValue(NSDecimalNumber(string: "280"), forKey: "amount")
            v1Tx.setValue("expense", forKey: "typeRawValue")
            v1Tx.setValue("upi", forKey: "paymentMethodRawValue")
            v1Tx.setValue("Idli Dosa", forKey: "note")
            v1Tx.setValue(Date.now, forKey: "date")
            v1Tx.setValue(v1Cat, forKey: "category")

            try moc.save()
            for store in coordinator.persistentStores {
                try coordinator.remove(store)
            }
        }

        // Open the V1 store with SwiftData's updated schema (with isArchived: Bool = false)
        let migratedContainer = try makeDiskContainer(at: storeURL)
        let migratedContext = migratedContainer.mainContext

        let cats = try migratedContext.fetch(FetchDescriptor<Category>())
        let migratedCat = try #require(cats.first { $0.id == catID })
        #expect(migratedCat.name == "Legacy Food")
        #expect(migratedCat.isArchived == false)
        #expect(migratedCat.isDefault == true)

        let txs = try migratedContext.fetch(FetchDescriptor<Transaction>())
        let migratedTx = try #require(txs.first { $0.id == txID })
        #expect(migratedTx.category?.id == catID)
        #expect(migratedTx.amount == Decimal(280))
    }

    @Test func seedingIsIdempotentAndPreservesRenamedAndArchivedDefaults() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketTrackPersist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("PocketTrackRelaunch.sqlite")
        let customID: UUID
        let renamedID: UUID
        let archivedID: UUID

        // Launch 1: Seed defaults, customize, rename, archive, and save
        do {
            let container = try makeDiskContainer(at: storeURL)
            let context = container.mainContext
            DefaultDataSeeder.seedCategoriesIfNeeded(in: context)
            DefaultDataSeeder.seedCategoriesIfNeeded(in: context) // Idempotent call

            let seeded = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))
            #expect(seeded.count == 11)

            let firstDefault = try #require(seeded.first)
            renamedID = firstDefault.id
            try CategoryService.updateCategory(firstDefault, name: "Eating Out", iconName: firstDefault.iconName, colorHex: firstDefault.colorHex, kind: firstDefault.kind, in: context)

            let secondDefault = seeded[1]
            archivedID = secondDefault.id
            try CategoryService.archiveCategory(secondDefault, in: context)

            let custom = try CategoryService.createCategory(name: "SIP Mutual Funds", iconName: "chart.line.uptrend.xyaxis", colorHex: "#0C8655", kind: .expense, in: context)
            customID = custom.id
        }

        // Launch 2: Reopen disk store, run seeder again, verify everything persisted cleanly
        do {
            let relaunched = try makeDiskContainer(at: storeURL)
            let context = relaunched.mainContext
            DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

            let all = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))
            #expect(all.count == 12)
            #expect(all.first { $0.id == renamedID }?.name == "Eating Out")
            #expect(all.first { $0.id == archivedID }?.isArchived == true)
            #expect(all.first { $0.id == customID }?.name == "SIP Mutual Funds")
            #expect(!all.contains { $0.name == "Food & Dining" })
        }
    }

    // MARK: - Core Financial Regression Checks & Curated Symbol Verification

    @Test func corePersonalAndFriendLedgerInvariantsRemainIntact() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let groceries = try CategoryService.createCategory(name: "Groceries", iconName: "basket.fill", colorHex: "#16A34A", kind: .expense, in: context)
        let salary = try CategoryService.createCategory(name: "Salary", iconName: "banknote.fill", colorHex: "#15803D", kind: .income, in: context)

        let inc = Transaction(amount: Decimal(50000), type: .income, paymentMethod: .upi, category: salary, note: "Monthly pay")
        let exp = Transaction(amount: Decimal(1200.50), type: .expense, paymentMethod: .cash, category: groceries, note: "Market")
        context.insert(inc)
        context.insert(exp)

        let friend = Friend(name: "Aarav")
        context.insert(friend)
        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(800),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Cab split",
            date: .now,
            allowExcessAsAdvance: false,
            in: context
        )
        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(1000),
            kind: .repaymentFromFriend,
            paymentMethod: .cash,
            note: "Settled + advance",
            date: .now,
            allowExcessAsAdvance: true,
            in: context
        )

        let allTxs = try context.fetch(FetchDescriptor<Transaction>())
        let personalSummary = LedgerCalculator.personalSummary(from: allTxs)
        #expect(personalSummary.totalIncome == Decimal(50000))
        #expect(personalSummary.totalExpenses == Decimal(1200.50))
        #expect(personalSummary.netCashflow == Decimal(48799.50))
        #expect(personalSummary.personalTransactionCount == 2)

        // Friend balance is -200 (Aarav paid 200 advance after settling 800)
        #expect(friend.balance == Decimal(-200))
    }

    @Test func reportsBudgetFormsSearchAndShortcutsRespectCategoryState() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let activeFood = try CategoryService.createCategory(name: "Dining", iconName: "fork.knife", colorHex: "#EA580C", kind: .expense, in: context)
        let archivedCafe = try CategoryService.createCategory(name: "Cafe", iconName: "cup.and.saucer.fill", colorHex: "#D97706", kind: .expense, in: context)
        let salary = try CategoryService.createCategory(name: "Salary", iconName: "banknote.fill", colorHex: "#15803D", kind: .income, in: context)

        let tx1 = Transaction(amount: Decimal(450), type: .expense, paymentMethod: .upi, category: archivedCafe, note: "Espresso", date: .now)
        let tx2 = Transaction(amount: Decimal(1200), type: .expense, paymentMethod: .cash, category: activeFood, note: "Dinner", date: .now)
        context.insert(tx1)
        context.insert(tx2)
        try context.save()
        try CategoryService.archiveCategory(archivedCafe, in: context)

        let allCategories = [activeFood, archivedCafe, salary]
        let allTransactions = [tx1, tx2]

        // BudgetFormViewModel excludes archived and income-only categories
        let budgetFormVM = BudgetFormViewModel()
        let budgetOptions = budgetFormVM.expenseCategories(from: allCategories)
        #expect(budgetOptions.map(\.id) == [activeFood.id])

        // ReportsViewModel still includes archived category in period breakdown and category drill-down
        let reportsVM = ReportsViewModel()
        let summary = reportsVM.reportSummary(from: allTransactions)
        let breakdown = reportsVM.categoryBreakdown(from: allTransactions)
        #expect(summary.totalExpenses == Decimal(1650))
        #expect(breakdown.count == 2)
        #expect(reportsVM.transactionsForCategory(archivedCafe.id, in: allTransactions).count == 1)

        // GlobalSearchViewModel keeps archived categories and their transactions discoverable
        let searchVM = GlobalSearchViewModel()
        searchVM.query = "Cafe"
        let searchResults = searchVM.search(
            friends: [],
            transactions: allTransactions,
            ledgerEntries: [],
            categories: allCategories,
            budgets: []
        )
        #expect(searchResults.categories.map(\.id) == [archivedCafe.id])
        #expect(searchResults.transactions.map(\.id) == [tx1.id])

        // QuickAddURLParser resolves active matching category, rejects archived & incompatible categories
        #expect(QuickAddURLParser.findCategory(matching: "Dining", for: .expense, in: context)?.id == activeFood.id)
        if case .archived(let matched) = QuickAddURLParser.resolveCategory(matching: "Cafe", for: .expense, in: context) {
            #expect(matched.id == archivedCafe.id)
        } else {
            Issue.record("Expected archived lookup result for Cafe")
        }
        if case .incompatible(let matched) = QuickAddURLParser.resolveCategory(matching: "Salary", for: .expense, in: context) {
            #expect(matched.id == salary.id)
        } else {
            Issue.record("Expected incompatible lookup result for Salary on expense")
        }
    }

    @Test func allCuratedIconsResolveValidSystemSymbols() {
        #expect(CategoryCatalog.curatedIcons.count >= 60)
        #expect(CategoryCatalog.curatedColors.count >= 16)
        for icon in CategoryCatalog.curatedIcons {
            #expect(UIImage(systemName: icon.symbolName) != nil, "Missing SF Symbol: \(icon.symbolName)")
        }
    }
}
