//
//  SmartAddViewModel.swift
//  PocketTrack
//
//  Coordinates Smart Add natural-language parsing, editable draft fields,
//  category/friend revalidation, repayment checks, and form handoff.
//

import Foundation
import Observation
import SwiftData

@Observable
final class SmartAddViewModel {
    let restrictToPersonalTransactions: Bool

    var inputText: String = "" {
        didSet {
            let filtered = inputText.unicodeScalars.filter { scalar in
                !CharacterSet.controlCharacters.contains(scalar) || scalar == " " || scalar == "\n"
            }
            let cleaned = String(String.UnicodeScalarView(filtered))
            let bounded = String(cleaned.prefix(NaturalLanguageDraftParser.maxInputLength))
            if bounded != inputText {
                inputText = bounded
            }
            if errorMessage != nil { errorMessage = nil }
        }
    }

    var launchWarningMessage: String?
    private(set) var isAnalyzing = false
    private(set) var parseResult: SmartParseResult?
    private var lastAnalyzedKey: String?
    private var analysisGeneration = 0

    // MARK: - Editable Draft State

    var selectedOperation: SmartTransactionOperation? {
        didSet {
            hasConfirmedDraft = false
            validationMessage = nil
        }
    }
    var amountText: String = "" {
        didSet {
            let sanitized = DecimalAmountParser.sanitizeInput(amountText)
            if sanitized != amountText {
                amountText = sanitized
            }
            hasConfirmedDraft = false
            if hasAttemptedContinue { validationMessage = nil }
        }
    }
    var selectedPaymentMethod: PaymentMethod? {
        didSet {
            hasConfirmedDraft = false
            if hasAttemptedContinue { validationMessage = nil }
        }
    }
    var selectedCategory: Category? {
        didSet {
            hasConfirmedDraft = false
        }
    }
    var selectedFriend: Friend? {
        didSet {
            hasConfirmedDraft = false
            allowExcessAsAdvance = false
            if hasAttemptedContinue { validationMessage = nil }
        }
    }
    var allowExcessAsAdvance: Bool = false {
        didSet {
            hasConfirmedDraft = false
            if hasAttemptedContinue { validationMessage = nil }
        }
    }
    var date: Date = .now {
        didSet {
            hasConfirmedDraft = false
        }
    }
    var note: String = "" {
        didSet {
            hasConfirmedDraft = false
        }
    }

    var validationMessage: String?
    var errorMessage: String?
    private(set) var hasAttemptedContinue = false
    private(set) var hasConfirmedDraft = false
    private(set) var potentialDuplicates: [DuplicateExpenseMatch] = []

    init(
        initialText: String = "",
        launchWarningMessage: String? = nil,
        restrictToPersonalTransactions: Bool = false
    ) {
        self.restrictToPersonalTransactions = restrictToPersonalTransactions
        self.launchWarningMessage = launchWarningMessage
        self.inputText = NaturalLanguageDraftParser.sanitizeInputText(initialText)
    }

    var trimmedInput: String {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var characterCount: Int {
        inputText.count
    }

    var canAnalyze: Bool {
        !trimmedInput.isEmpty && !isAnalyzing
    }

    var needsReanalysis: Bool {
        guard let lastAnalyzedKey else { return true }
        return trimmedInput != lastAnalyzedKey
    }

    var parsedAmount: Decimal? {
        if case .success(let decimal) = DecimalAmountParser.parse(amountText) {
            return decimal
        }
        return nil
    }

    var availableOperations: [SmartTransactionOperation] {
        restrictToPersonalTransactions ? [.expense, .income] : SmartTransactionOperation.allCases
    }

    var applicableOutstandingDebt: Decimal? {
        guard let op = selectedOperation,
              let ledgerKind = op.friendLedgerKind,
              let friend = selectedFriend else {
            return nil
        }
        switch ledgerKind {
        case .repaymentFromFriend:
            return max(Decimal.zero, friend.balance)
        case .repaymentToFriend:
            return max(Decimal.zero, -friend.balance)
        case .receivable, .payable:
            return nil
        }
    }

    var isRepaymentExceedingDebt: Bool {
        guard let amount = parsedAmount, let outstanding = applicableOutstandingDebt else {
            return false
        }
        return amount > outstanding
    }

    func activeCompatibleCategories(from allCategories: [Category]) -> [Category] {
        guard let op = selectedOperation, let personalType = op.personalTransactionType else {
            return []
        }
        let targetKind: CategoryKind = personalType == .income ? .income : .expense
        return allCategories
            .filter { !$0.isArchived && ($0.kind == targetKind || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    func suggestedAlternativeCategories(from allCategories: [Category]) -> [Category] {
        guard let result = parseResult else { return [] }
        let active = activeCompatibleCategories(from: allCategories)
        let activeByID = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })

        var ordered: [Category] = []
        if let primary = result.categorySuggestions.primary,
           let matched = activeByID[primary.categoryID] {
            ordered.append(matched)
        }
        for alt in result.categorySuggestions.alternatives {
            if let matched = activeByID[alt.categoryID],
               !ordered.contains(where: { $0.id == matched.id }) {
                ordered.append(matched)
            }
        }
        return ordered
    }

    // MARK: - Parsing Lifecycle

    func clearAll() {
        analysisGeneration += 1
        inputText = ""
        lastAnalyzedKey = nil
        parseResult = nil
        selectedOperation = nil
        amountText = ""
        selectedPaymentMethod = nil
        selectedCategory = nil
        selectedFriend = nil
        allowExcessAsAdvance = false
        date = .now
        note = ""
        validationMessage = nil
        errorMessage = nil
        potentialDuplicates = []
        hasAttemptedContinue = false
        hasConfirmedDraft = false
    }

    func selectExample(_ prompt: String) {
        inputText = NaturalLanguageDraftParser.sanitizeInputText(prompt)
    }

    func analyze(
        in context: ModelContext,
        referenceDate: Date = .now,
        calendar: Calendar = .current,
        force: Bool = false
    ) {
        let query = trimmedInput
        guard !query.isEmpty else {
            errorMessage = "Describe a transaction first."
            return
        }
        if !force, let lastAnalyzedKey, lastAnalyzedKey == query, parseResult != nil {
            return
        }

        analysisGeneration += 1
        let currentGeneration = analysisGeneration
        isAnalyzing = true
        defer { isAnalyzing = false }

        let result = NaturalLanguageDraftParser.parse(
            query,
            in: context,
            referenceDate: referenceDate,
            calendar: calendar
        )

        guard currentGeneration == analysisGeneration else { return }

        lastAnalyzedKey = query
        parseResult = result
        applyParseResult(result, in: context)
    }

    private func applyParseResult(_ result: SmartParseResult, in context: ModelContext) {
        hasAttemptedContinue = false
        hasConfirmedDraft = false
        validationMessage = nil
        errorMessage = nil

        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let friends = (try? context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))) ?? []

        // 1. Operation
        if restrictToPersonalTransactions {
            if let op = result.operation.value, op.isPersonalTransaction {
                selectedOperation = op
            } else if result.operation.value == nil {
                selectedOperation = nil
            } else {
                selectedOperation = nil
                validationMessage = "This entry looks like a friend ledger transaction. Personal Transaction Form only saves Expenses or Income; use Home → Smart Add to log friend loans/repayments."
            }
        } else {
            selectedOperation = result.operation.value
        }

        // 2. Amount
        if let parsed = result.amount.value {
            amountText = DecimalAmountParser.editableString(from: parsed)
        } else {
            amountText = ""
        }

        // 3. Payment Method (never auto-guess if missing/unsupported)
        selectedPaymentMethod = result.payment.method

        // 4. Date
        date = result.date.value ?? .now

        // 5. Note
        note = result.purposeNote.value ?? ""

        // 6. Friend & Category matching
        syncCategoryAndFriendAfterOperationChange(
            categories: categories,
            friends: friends,
            parseResult: result
        )

        // 7. Duplicate Preview (non-blocking)
        refreshPotentialDuplicates(in: context)
    }

    func updateOperation(
        _ newOperation: SmartTransactionOperation,
        in context: ModelContext
    ) {
        selectedOperation = newOperation
        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let friends = (try? context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))) ?? []

        if let personalType = newOperation.personalTransactionType {
            selectedFriend = nil
            let suggestions = ReceiptCategorySuggestionService.suggestCategories(
                for: personalType,
                purposeOrMerchant: note.isEmpty ? parseResult?.purposeNote.value : note,
                corpusText: inputText,
                categories: categories,
                recentTransactions: ReceiptCategorySuggestionService.fetchRecentPersonalTransactions(type: personalType, in: context, limit: 150)
            )
            let active = activeCompatibleCategories(from: categories)
            if let primary = suggestions.primary,
               let match = active.first(where: { $0.id == primary.categoryID }) {
                selectedCategory = match
            } else if let current = selectedCategory, active.contains(where: { $0.id == current.id }) {
                // Keep compatible category
            } else {
                selectedCategory = nil
            }
        } else {
            selectedCategory = nil
            if selectedFriend == nil,
               let matchedID = parseResult?.friendResolution.matchedFriend?.id,
               let friend = friends.first(where: { $0.id == matchedID }) {
                selectedFriend = friend
            }
        }
        refreshPotentialDuplicates(in: context)
    }

    private func syncCategoryAndFriendAfterOperationChange(
        categories: [Category],
        friends: [Friend],
        parseResult: SmartParseResult
    ) {
        if let op = selectedOperation, op.isPersonalTransaction {
            selectedFriend = nil
            let active = activeCompatibleCategories(from: categories)
            if let primaryID = parseResult.categorySuggestions.primary?.categoryID,
               let matched = active.first(where: { $0.id == primaryID }) {
                selectedCategory = matched
            } else {
                selectedCategory = nil
            }
        } else {
            selectedCategory = nil
            if let matchedID = parseResult.friendResolution.matchedFriend?.id,
               let matchedFriend = friends.first(where: { $0.id == matchedID }) {
                selectedFriend = matchedFriend
            } else {
                selectedFriend = nil
            }
        }
    }

    func refreshPotentialDuplicates(in context: ModelContext) {
        guard let op = selectedOperation,
              let personalType = op.personalTransactionType,
              let validAmount = parsedAmount else {
            potentialDuplicates = []
            return
        }
        potentialDuplicates = ReceiptCategorySuggestionService.findPotentialDuplicates(
            amount: validAmount,
            type: personalType,
            note: note,
            date: date,
            in: context
        )
    }

    // MARK: - Confirmation & Handoff

    func resetConfirmationLock() {
        hasConfirmedDraft = false
    }

    func confirmAndBuildDraft(in context: ModelContext) -> SmartAddConfirmedDraft? {
        guard !hasConfirmedDraft else { return nil }
        hasAttemptedContinue = true
        validationMessage = nil

        guard let operation = selectedOperation else {
            validationMessage = "Select a transaction type before continuing."
            return nil
        }

        if restrictToPersonalTransactions && !operation.isPersonalTransaction {
            validationMessage = "Friend ledger entries cannot be saved inside the Personal Transaction form. Switch to Expense or Income, or open Smart Add from Home."
            return nil
        }

        let validAmount: Decimal
        switch DecimalAmountParser.parse(amountText) {
        case .success(let decimal):
            validAmount = decimal
        case .failure(let error):
            validationMessage = error.localizedDescription
            return nil
        }

        guard let paymentMethod = selectedPaymentMethod else {
            validationMessage = "Select UPI or Cash before continuing."
            return nil
        }

        let cleanNote = QuickAddURLParser.sanitizeNote(note)
        let warnings = parseResult?.warnings ?? []

        if let personalType = operation.personalTransactionType {
            // Revalidate category right before confirmation in case it was archived or modified
            var validatedCategoryID: UUID?
            if let category = selectedCategory {
                let freshCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
                guard let liveCategory = freshCategories.first(where: { $0.id == category.id }) else {
                    selectedCategory = nil
                    validationMessage = "Selected category no longer exists. Pick an active category or leave uncategorized."
                    return nil
                }
                guard !liveCategory.isArchived else {
                    selectedCategory = nil
                    validationMessage = "Category \"\(liveCategory.name)\" was archived. Choose an active category before continuing."
                    return nil
                }
                let expectedKind: CategoryKind = personalType == .income ? .income : .expense
                guard liveCategory.kind == expectedKind || liveCategory.kind == .both else {
                    selectedCategory = nil
                    validationMessage = "Category \"\(liveCategory.name)\" does not match \(personalType.displayName)."
                    return nil
                }
                validatedCategoryID = liveCategory.id
            }

            hasConfirmedDraft = true
            return .personal(
                SmartPersonalTransactionDraft(
                    type: personalType,
                    amount: validAmount,
                    paymentMethod: paymentMethod,
                    categoryID: validatedCategoryID,
                    note: cleanNote,
                    date: date,
                    warnings: warnings
                )
            )
        } else if let ledgerKind = operation.friendLedgerKind {
            guard let friend = selectedFriend else {
                validationMessage = FriendLedgerService.LedgerError.missingFriend.localizedDescription
                return nil
            }

            if let ledgerError = FriendLedgerService.validateRepayment(
                amount: validAmount,
                kind: ledgerKind,
                baselineBalance: friend.balance,
                allowExcessAsAdvance: allowExcessAsAdvance
            ) {
                validationMessage = ledgerError.localizedDescription
                return nil
            }

            hasConfirmedDraft = true
            return .friendLedger(
                SmartFriendLedgerDraft(
                    friendID: friend.id,
                    ledgerKind: ledgerKind,
                    amount: validAmount,
                    paymentMethod: paymentMethod,
                    note: cleanNote,
                    date: date,
                    allowExcessAsAdvance: allowExcessAsAdvance,
                    warnings: warnings
                )
            )
        }

        return nil
    }
}
