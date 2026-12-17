//
//  QuickAddViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class QuickAddViewModel {
    var selectedType: TransactionType
    var amountText: String = "" {
        didSet {
            let sanitized = DecimalAmountParser.sanitizeInput(amountText)
            if sanitized != amountText {
                amountText = sanitized
            }
            if hasAttemptedSave {
                validateInputs()
            } else {
                validationMessage = nil
            }
        }
    }
    var selectedPaymentMethod: PaymentMethod
    var selectedCategory: Category?
    var selectedFriend: Friend? {
        didSet {
            syncDefaultLedgerKindForFriend()
            if hasAttemptedSave {
                validateInputs()
            }
        }
    }
    var selectedLedgerKind: FriendLedgerEntryKind
    var allowExcessAsAdvance: Bool = false
    var note: String
    var date: Date
    let incomingWarnings: [String]

    var validationMessage: String?
    var saveErrorMessage: String?
    private(set) var isSaving = false
    private(set) var hasSaved = false
    private var hasAttemptedSave = false

    private let initialCategoryID: UUID?
    private let initialFriendID: UUID?
    private let hasCategoryWarning: Bool
    private var suppressNextTypeChangeSync = false

    var parsedAmount: Decimal? {
        if case .success(let decimal) = DecimalAmountParser.parse(amountText) {
            return decimal
        }
        return nil
    }

    var isAmountValid: Bool {
        parsedAmount != nil
    }

    var isPersonalTransaction: Bool {
        selectedType.isPersonalTransaction
    }

    var availableLedgerKinds: [FriendLedgerEntryKind] {
        switch selectedType {
        case .friendPayment:
            return [.receivable, .payable]
        case .friendRepayment:
            return [.repaymentFromFriend, .repaymentToFriend]
        case .expense, .income:
            return []
        }
    }

    var applicableOutstandingDebt: Decimal? {
        guard !isPersonalTransaction, let friend = selectedFriend else { return nil }
        switch selectedLedgerKind {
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

    var confirmationSummary: String {
        let amountDisplay = parsedAmount.map { INRFormatter.string(from: $0) } ?? "₹0"
        if isPersonalTransaction {
            let catName = selectedCategory?.name ?? selectedType.displayName
            return "\(amountDisplay) • \(selectedType.displayName) • \(selectedPaymentMethod.displayName) • \(catName)"
        } else {
            let friendName = selectedFriend?.name ?? "Select Friend"
            return "\(amountDisplay) • \(selectedLedgerKind.displayName) • \(friendName) • \(selectedPaymentMethod.displayName)"
        }
    }

    var confirmButtonTitle: String {
        switch selectedType {
        case .expense:
            return "Confirm & Save Expense"
        case .income:
            return "Confirm & Save Income"
        case .friendPayment:
            return "Confirm & Save Friend Payment"
        case .friendRepayment:
            return "Confirm & Save Repayment"
        }
    }

    var hasUserEnteredValues: Bool {
        !amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func applySmartDraft(
        _ confirmed: SmartAddConfirmedDraft,
        categories: [Category],
        friends: [Friend]
    ) {
        let newType = confirmed.quickAddOperation.quickAddType
        if selectedType != newType {
            suppressNextTypeChangeSync = true
        }
        hasAttemptedSave = false
        hasSaved = false
        validationMessage = nil
        saveErrorMessage = nil

        switch confirmed {
        case .personal(let draft):
            selectedType = draft.type
            amountText = DecimalAmountParser.editableString(from: draft.amount)
            selectedPaymentMethod = draft.paymentMethod
            selectedFriend = nil
            allowExcessAsAdvance = false
            date = draft.date
            if !draft.note.isEmpty {
                note = draft.note
            }
            if let catID = draft.categoryID,
               let matchedCategory = availableCategories(from: categories).first(where: { $0.id == catID }) {
                selectedCategory = matchedCategory
            } else {
                syncDefaultCategoryIfNeeded(from: categories)
            }
        case .friendLedger(let draft):
            selectedType = confirmed.quickAddOperation.quickAddType
            selectedCategory = nil
            if let matchedFriend = friends.first(where: { $0.id == draft.friendID }) {
                selectedFriend = matchedFriend
            }
            selectedLedgerKind = draft.ledgerKind
            amountText = DecimalAmountParser.editableString(from: draft.amount)
            selectedPaymentMethod = draft.paymentMethod
            allowExcessAsAdvance = draft.allowExcessAsAdvance
            date = draft.date
            if !draft.note.isEmpty {
                note = draft.note
            }
        }
    }

    func handleSelectedTypeDidChange(categories: [Category], friends: [Friend]) {
        if suppressNextTypeChangeSync {
            suppressNextTypeChangeSync = false
            return
        }
        syncDefaultCategoryIfNeeded(from: categories)
        if !isPersonalTransaction && selectedFriend == nil {
            selectedFriend = friends.first
        }
        syncDefaultLedgerKindForFriend()
    }

    init(draft: QuickAddDraft = QuickAddDraft()) {
        self.selectedType = draft.type
        self.selectedPaymentMethod = draft.paymentMethod
        self.note = draft.note
        self.date = draft.date
        self.incomingWarnings = draft.warnings
        self.initialCategoryID = draft.categoryID
        self.initialFriendID = draft.friendID
        self.hasCategoryWarning = draft.hasCategoryWarning
        self.selectedLedgerKind = draft.type == .friendRepayment ? .repaymentFromFriend : .receivable
        self.amountText = draft.amountText
    }

    func applyDraftLookups(categories: [Category], friends: [Friend]) {
        if let initialFriendID,
           let matchedFriend = friends.first(where: { $0.id == initialFriendID }) {
            selectedFriend = matchedFriend
        } else if !isPersonalTransaction && selectedFriend == nil {
            selectedFriend = friends.first
        }

        if let initialCategoryID,
           let matchedCategory = availableCategories(from: categories).first(where: { $0.id == initialCategoryID }) {
            selectedCategory = matchedCategory
        } else if hasCategoryWarning {
            selectedCategory = nil
        } else {
            syncDefaultCategoryIfNeeded(from: categories)
        }
    }

    func availableCategories(from allCategories: [Category]) -> [Category] {
        guard isPersonalTransaction else { return [] }
        let targetKind: CategoryKind = selectedType == .income ? .income : .expense
        return allCategories
            .filter { !$0.isArchived && ($0.kind == targetKind || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    func syncDefaultCategoryIfNeeded(from allCategories: [Category]) {
        guard isPersonalTransaction else {
            selectedCategory = nil
            return
        }
        let matching = availableCategories(from: allCategories)
        guard !matching.isEmpty else {
            selectedCategory = nil
            return
        }
        if let current = selectedCategory, matching.contains(where: { $0.id == current.id }) {
            return
        }
        selectedCategory = matching.first
    }

    func syncDefaultLedgerKindForFriend() {
        allowExcessAsAdvance = false
        switch selectedType {
        case .friendPayment:
            if !availableLedgerKinds.contains(selectedLedgerKind) {
                selectedLedgerKind = .receivable
            }
        case .friendRepayment:
            if let friend = selectedFriend, friend.balance < .zero {
                selectedLedgerKind = .repaymentToFriend
            } else {
                selectedLedgerKind = .repaymentFromFriend
            }
        case .expense, .income:
            break
        }
    }

    func fillOutstandingDebt() {
        guard let outstanding = applicableOutstandingDebt, outstanding > .zero else { return }
        amountText = DecimalAmountParser.editableString(from: outstanding)
    }

    @discardableResult
    private func validateInputs() -> Decimal? {
        switch DecimalAmountParser.parse(amountText) {
        case .failure(let error):
            validationMessage = error.localizedDescription
            return nil
        case .success(let amount):
            if !isPersonalTransaction {
                guard let friend = selectedFriend else {
                    validationMessage = FriendLedgerService.LedgerError.missingFriend.localizedDescription
                    return nil
                }
                if let ledgerError = FriendLedgerService.validateRepayment(
                    amount: amount,
                    kind: selectedLedgerKind,
                    baselineBalance: friend.balance,
                    allowExcessAsAdvance: allowExcessAsAdvance
                ) {
                    validationMessage = ledgerError.localizedDescription
                    return nil
                }
            }
            validationMessage = nil
            return amount
        }
    }

    func confirmAndSave(
        in modelContext: ModelContext,
        operations: PersistenceContextOperations = .live,
        onPostCommit: @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) -> Bool {
        guard !isSaving, !hasSaved else { return false }

        hasAttemptedSave = true
        saveErrorMessage = nil

        guard let validAmount = validateInputs() else {
            return false
        }

        isSaving = true
        defer { isSaving = false }

        do {
            if isPersonalTransaction {
                try QuickAddService.savePersonalTransaction(
                    amount: validAmount,
                    type: selectedType,
                    paymentMethod: selectedPaymentMethod,
                    category: selectedCategory,
                    note: note,
                    date: date,
                    in: modelContext,
                    operations: operations,
                    onPostCommit: onPostCommit
                )
            } else {
                try QuickAddService.saveFriendTransaction(
                    friend: selectedFriend,
                    amount: validAmount,
                    ledgerKind: selectedLedgerKind,
                    paymentMethod: selectedPaymentMethod,
                    note: note,
                    date: date,
                    allowExcessAsAdvance: allowExcessAsAdvance,
                    in: modelContext,
                    operations: operations
                )
            }
            hasSaved = true
            return true
        } catch let ledgerError as FriendLedgerService.LedgerError {
            validationMessage = ledgerError.localizedDescription
            return false
        } catch let quickAddError as QuickAddService.SaveError {
            validationMessage = quickAddError.localizedDescription
            return false
        } catch {
            saveErrorMessage = "Your transaction could not be saved. Your existing records have not been changed."
            return false
        }
    }
}
