//
//  SmartAddIntegrationTests.swift
//  PocketTrackTests
//
//  Integration tests using isolated in-memory SwiftData containers covering
//  custom/renamed/archived category rules, friend repayment validation,
//  ViewModel confirmation/cancellation/double-tap protection, duplicate alerts,
//  DeepLinkRouter parsing, personal vs friend cashflow isolation, and receipt regression.
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct SmartAddIntegrationTests {
    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    // MARK: - Category Suggestion Integration (Tests 26-29)

    @Test func smartAddCategorySuggestionsRespectCustomRenamedArchivedAndCompatibility() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let seeded = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))

        // Custom College expense category + Freelance income-only category + rename Food -> Dining
        let food = try #require(seeded.first { $0.name == "Food & Dining" })
        try CategoryService.updateCategory(food, name: "Dining", iconName: food.iconName, colorHex: food.colorHex, kind: food.kind, in: context)

        let transport = try #require(seeded.first { $0.name == "Transport" })
        try CategoryService.archiveCategory(transport, in: context)

        let college = try CategoryService.createCategory(
            name: "College",
            iconName: "graduationcap.fill",
            colorHex: "#6366F1",
            kind: .expense,
            in: context
        )

        // Archived category must be excluded
        let transportParse = NaturalLanguageDraftParser.parse("Paid 200 for uber cab via UPI", in: context)
        #expect(transportParse.categorySuggestions.primary?.categoryID != transport.id)
        #expect(!transportParse.categorySuggestions.alternatives.contains { $0.categoryID == transport.id })

        // Custom category matched cleanly
        let collegeParse = NaturalLanguageDraftParser.parse("Paid 350 for college notebook via cash", in: context)
        #expect(collegeParse.categorySuggestions.primary?.categoryID == college.id)

        // Renamed default category matched cleanly
        let renamedParse = NaturalLanguageDraftParser.parse("Spent 250 on lunch using UPI", in: context)
        #expect(renamedParse.categorySuggestions.primary?.categoryID == food.id)

        // Income must not suggest expense-only category and must match income category
        let salaryParse = NaturalLanguageDraftParser.parse("Received 15000 salary via UPI", in: context)
        #expect(salaryParse.operation.value == .income)
        #expect(salaryParse.categorySuggestions.primary?.categoryName == "Salary")
        #expect(salaryParse.categorySuggestions.primary?.categoryID != food.id)

        // Archiving category after parse blocks confirmation until re-selected
        let vm = SmartAddViewModel()
        vm.inputText = "Paid 350 for college notebook via cash"
        vm.analyze(in: context)
        #expect(vm.selectedCategory?.id == college.id)

        try CategoryService.archiveCategory(college, in: context)
        let blockedDraft = vm.confirmAndBuildDraft(in: context)
        #expect(blockedDraft == nil)
        #expect(vm.selectedCategory == nil)
        #expect(vm.validationMessage != nil)
    }

    // MARK: - ViewModel Editing, Cancellation, Repayment Validation, Duplicate & Double-Tap Guards (Tests 38-42, 44)

    @Test func smartAddViewModelEditsRepaymentValidationCancellationAndIsolation() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let rahul = Friend(name: "Rahul")
        context.insert(rahul)
        try FriendLedgerService.addEntry(
            for: rahul,
            amount: Decimal(500),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Dinner split",
            date: .now,
            allowExcessAsAdvance: false,
            in: context
        )

        // 1. Excess repayment from friend is blocked unless allowExcessAsAdvance = true
        let vm = SmartAddViewModel()
        vm.inputText = "Rahul returned 700 via UPI"
        vm.analyze(in: context)

        #expect(vm.selectedOperation == .friendRepaymentFromFriend)
        #expect(vm.selectedFriend?.id == rahul.id)
        #expect(vm.isRepaymentExceedingDebt == true)
        #expect(vm.confirmAndBuildDraft(in: context) == nil)
        #expect(vm.validationMessage != nil)

        // Allow excess as advance -> builds draft cleanly, and repeated confirm is blocked
        vm.allowExcessAsAdvance = true
        let confirmed = try #require(vm.confirmAndBuildDraft(in: context))
        #expect(vm.confirmAndBuildDraft(in: context) == nil) // repeated confirmation protection

        // Save through FriendLedgerEntryFormViewModel and confirm isolation
        if case .friendLedger(let friendDraft) = confirmed {
            let friendFormVM = FriendLedgerEntryFormViewModel(preselectedFriend: rahul, smartDraft: friendDraft)
            #expect(friendFormVM.save(in: context) == true)
        } else {
            Issue.record("Expected friendLedger confirmed draft")
        }

        // Balance: Rahul owed 500, returned 700 with advance -> user now owes Rahul 200 (-200)
        #expect(rahul.balance == Decimal(-200))

        // Personal cashflow must remain 0 after friend ledger writes
        let allTx = try context.fetch(FetchDescriptor<Transaction>())
        let personalSummary = LedgerCalculator.personalSummary(from: allTx)
        #expect(personalSummary.totalExpenses == .zero)
        #expect(personalSummary.totalIncome == .zero)

        // 2. Cancellation creates zero new transactions
        let countBeforeCancel = allTx.count
        let cancelVM = SmartAddViewModel()
        cancelVM.inputText = "Spent 120 on coffee via UPI"
        cancelVM.analyze(in: context)
        cancelVM.amountText = "150"
        cancelVM.clearAll()
        let countAfterCancel = (try context.fetch(FetchDescriptor<Transaction>())).count
        #expect(countBeforeCancel == countAfterCancel)

        // 3. Personal expense save + duplicate detection warning
        let expenseVM = SmartAddViewModel()
        expenseVM.inputText = "Spent 250 on lunch using UPI"
        expenseVM.analyze(in: context)
        let personalConfirmed = try #require(expenseVM.confirmAndBuildDraft(in: context))
        guard case .personal(let personalDraft) = personalConfirmed else {
            Issue.record("Expected personal draft")
            return
        }

        let categories = try context.fetch(FetchDescriptor<Category>())
        let formVM = TransactionFormViewModel(smartDraft: personalDraft)
        formVM.syncDefaultCategoryIfNeeded(from: categories)
        #expect(formVM.save(in: context) == true)

        // Second identical Smart Add triggers non-blocking duplicate warning on TransactionFormViewModel
        let dupFormVM = TransactionFormViewModel(smartDraft: personalDraft)
        dupFormVM.syncDefaultCategoryIfNeeded(from: categories)
        #expect(dupFormVM.save(in: context) == false)
        #expect(!dupFormVM.duplicateMatches.isEmpty)
        #expect(dupFormVM.saveIgnoringDuplicates(in: context) == true)
    }

    // MARK: - Deep Link & Receipt Regression Compatibility (Tests 43, 45)

    @Test func smartAddDeepLinkValidationAndQuickAddCoexistence() throws {
        let validURL = try #require(URL(string: "pockettrack://smartadd?text=Spent%20250%20on%20lunch"))
        if case .matched(let req) = SmartAddURLParser.parse(validURL) {
            #expect(req.initialText == "Spent 250 on lunch")
            #expect(req.warningMessage == nil)
        } else {
            Issue.record("Expected matched launch request for valid smartadd URL")
        }

        // Empty query text rejected cleanly
        let emptyTextURL = try #require(URL(string: "pockettrack://smartadd?text=%20%20"))
        if case .malformed = SmartAddURLParser.parse(emptyTextURL) {
            // Expected malformed state
        } else {
            Issue.record("Expected malformed outcome for empty smartadd text parameter")
        }

        // Overlong description truncated cleanly with warning
        let longBody = String(repeating: "a", count: 550)
        let longURL = try #require(URL(string: "pockettrack://smartadd?text=\(longBody)"))
        if case .matched(let req) = SmartAddURLParser.parse(longURL) {
            #expect(req.initialText.count == NaturalLanguageDraftParser.maxInputLength)
            #expect(req.warningMessage != nil)
        } else {
            Issue.record("Expected bounded truncation request")
        }

        // Existing quickadd URL continues to parse without regression
        let container = try makeInMemoryContainer()
        let quickURL = try #require(URL(string: "pockettrack://quickadd?type=expense&amount=250&paymentmethod=upi"))
        let quickDraft = QuickAddURLParser.parse(quickURL, in: container.mainContext)
        #expect(quickDraft?.amountText == "250")
        #expect(quickDraft?.type == .expense)
    }

    @Test func receiptParserContinuesWorkingWithoutRegression() {
        let receipt = """
        Test Cafe
        Date: 09/12/2026
        Food: 350.00
        CGST: 8.75
        SGST: 8.75
        Grand Total: ₹367.50
        Payment: UPI
        """
        let parsed = ReceiptParser.parse(text: receipt)
        #expect(parsed.amount.value == Decimal(string: "367.50"))
    }
}
