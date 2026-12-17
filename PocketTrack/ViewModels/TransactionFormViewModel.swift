//
//  TransactionFormViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class TransactionFormViewModel {
    static let supportedTypes: [TransactionType] = [.expense, .income]

    let editingTransaction: Transaction?
    private let attachmentStorage: AttachmentStorageService
    private let persistenceOperations: PersistenceContextOperations
    private let onPostCommit: @MainActor (ModelContext) -> Void

    var amountText: String = "" {
        didSet {
            let sanitized = DecimalAmountParser.sanitizeInput(amountText)
            if sanitized != amountText {
                amountText = sanitized
            }
            if hasAttemptedSave {
                validateAmount()
            } else {
                validationMessage = nil
            }
        }
    }

    var selectedType: TransactionType = .expense
    var selectedPaymentMethod: PaymentMethod = .upi
    var selectedCategory: Category?
    var date: Date = .now
    var note: String = ""

    private(set) var existingReceiptFilename: String?
    private(set) var pendingReceiptData: Data?
    private(set) var didRemoveReceipt = false

    var validationMessage: String?
    var photoErrorMessage: String?
    var saveErrorMessage: String?
    var duplicateMatches: [DuplicateExpenseMatch] = []
    private(set) var isSaving = false
    private(set) var hasSaved = false
    private var hasAttemptedSave = false
    private(set) var isFromReceiptScan = false
    private(set) var isFromSmartAdd = false
    private var hasAcknowledgedDuplicate = false
    private var pendingDraftCategoryID: UUID?

    private let initialAmountText: String
    private let initialType: TransactionType
    private let initialPaymentMethod: PaymentMethod
    private let initialCategoryID: UUID?
    private let initialDate: Date
    private let initialNote: String
    private let initialReceiptFilename: String?

    var isEditing: Bool {
        editingTransaction != nil
    }

    var navigationTitle: String {
        isEditing ? "Edit Transaction" : "Add Transaction"
    }

    var saveButtonTitle: String {
        if isEditing {
            return "Save Changes"
        }
        return selectedType == .expense ? "Save Expense" : "Save Income"
    }

    var parsedAmount: Decimal? {
        if case .success(let decimal) = DecimalAmountParser.parse(amountText) {
            return decimal
        }
        return nil
    }

    var isAmountValid: Bool {
        parsedAmount != nil
    }

    var displayedReceiptData: Data? {
        guard selectedType == .expense else { return nil }
        if let pendingReceiptData {
            return pendingReceiptData
        }
        guard !didRemoveReceipt else { return nil }
        return attachmentStorage.loadImageData(filename: existingReceiptFilename)
    }

    var hasDisplayedReceipt: Bool {
        displayedReceiptData != nil
    }

    var hasUserEnteredValues: Bool {
        if let _ = editingTransaction {
            return amountText != initialAmountText
                || selectedType != initialType
                || selectedPaymentMethod != initialPaymentMethod
                || selectedCategory?.id != initialCategoryID
                || abs(date.timeIntervalSince(initialDate)) > 0.5
                || note != initialNote
                || pendingReceiptData != nil
                || didRemoveReceipt
        }
        return !amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || pendingReceiptData != nil
    }

    init(
        transaction: Transaction? = nil,
        receiptDraft: ReceiptExpenseDraft? = nil,
        smartDraft: SmartPersonalTransactionDraft? = nil,
        attachmentStorage: AttachmentStorageService = .shared,
        persistenceOperations: PersistenceContextOperations = .live,
        onPostCommit: @escaping @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) {
        self.editingTransaction = transaction
        self.attachmentStorage = attachmentStorage
        self.persistenceOperations = persistenceOperations
        self.onPostCommit = onPostCommit

        if let transaction {
            let editableAmount = DecimalAmountParser.editableString(from: transaction.amount)
            let resolvedType = Self.supportedTypes.contains(transaction.type) ? transaction.type : .expense
            let resolvedReceipt = transaction.type == .expense ? transaction.receiptPhotoFilename : nil

            self.amountText = editableAmount
            self.selectedType = resolvedType
            self.selectedPaymentMethod = transaction.paymentMethod
            self.selectedCategory = transaction.category
            self.date = transaction.date
            self.note = transaction.note
            self.existingReceiptFilename = resolvedReceipt

            self.initialAmountText = editableAmount
            self.initialType = resolvedType
            self.initialPaymentMethod = transaction.paymentMethod
            self.initialCategoryID = transaction.category?.id
            self.initialDate = transaction.date
            self.initialNote = transaction.note
            self.initialReceiptFilename = resolvedReceipt
        } else {
            self.initialAmountText = ""
            self.initialType = .expense
            self.initialPaymentMethod = .upi
            self.initialCategoryID = nil
            self.initialDate = .now
            self.initialNote = ""
            self.initialReceiptFilename = nil

            if let receiptDraft {
                applyDraftFields(receiptDraft)
            } else if let smartDraft {
                applySmartDraftFields(smartDraft)
            }
        }
    }

    func applyReceiptDraft(_ draft: ReceiptExpenseDraft, categories: [Category]) {
        applyDraftFields(draft)
        syncDefaultCategoryIfNeeded(from: categories)
    }

    func applySmartDraft(_ draft: SmartPersonalTransactionDraft, categories: [Category]) {
        applySmartDraftFields(draft)
        syncDefaultCategoryIfNeeded(from: categories)
    }

    private func applyDraftFields(_ draft: ReceiptExpenseDraft) {
        self.isFromReceiptScan = true
        self.hasAcknowledgedDuplicate = false
        self.duplicateMatches = []
        self.selectedType = .expense
        self.amountText = draft.amount.map { DecimalAmountParser.editableString(from: $0) } ?? ""
        self.selectedPaymentMethod = draft.paymentMethod ?? .upi
        self.date = draft.date
        self.note = draft.note
        self.pendingDraftCategoryID = draft.categoryID
        self.selectedCategory = nil
        if let imageData = draft.receiptImageData, AttachmentStorageService.isValidImageData(imageData) {
            self.pendingReceiptData = imageData
            self.didRemoveReceipt = false
        }
    }

    private func applySmartDraftFields(_ draft: SmartPersonalTransactionDraft) {
        self.isFromSmartAdd = true
        self.hasAcknowledgedDuplicate = false
        self.duplicateMatches = []
        self.selectedType = Self.supportedTypes.contains(draft.type) ? draft.type : .expense
        self.amountText = DecimalAmountParser.editableString(from: draft.amount)
        self.selectedPaymentMethod = draft.paymentMethod
        self.date = draft.date
        self.note = draft.note
        self.pendingDraftCategoryID = draft.categoryID
        self.selectedCategory = nil
    }

    func setReceiptPhotoData(_ rawData: Data) {
        photoErrorMessage = nil
        guard selectedType == .expense else { return }
        guard AttachmentStorageService.isValidImageData(rawData) else {
            photoErrorMessage = AttachmentStorageService.StorageError.invalidImageData.localizedDescription
            return
        }
        pendingReceiptData = rawData
        didRemoveReceipt = false
    }

    func removeReceiptPhoto() {
        photoErrorMessage = nil
        pendingReceiptData = nil
        didRemoveReceipt = true
    }

    func availableCategories(from allCategories: [Category]) -> [Category] {
        let targetKind: CategoryKind = selectedType == .income ? .income : .expense
        var active = allCategories
            .filter { !$0.isArchived && ($0.kind == targetKind || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }

        if let existingCategory = editingTransaction?.category,
           existingCategory.isArchived,
           (existingCategory.kind == targetKind || existingCategory.kind == .both),
           !active.contains(where: { $0.id == existingCategory.id }) {
            active.append(existingCategory)
        }

        return active
    }

    func syncDefaultCategoryIfNeeded(from allCategories: [Category]) {
        let matching = availableCategories(from: allCategories)
        guard !matching.isEmpty else {
            selectedCategory = nil
            return
        }

        if let draftID = pendingDraftCategoryID {
            pendingDraftCategoryID = nil
            if let matchedDraft = matching.first(where: { $0.id == draftID }) {
                selectedCategory = matchedDraft
                return
            }
        }

        if let current = selectedCategory, matching.contains(where: { $0.id == current.id }) {
            return
        }

        selectedCategory = matching.first
    }

    @discardableResult
    private func validateAmount() -> Decimal? {
        switch DecimalAmountParser.parse(amountText) {
        case .success(let decimal):
            validationMessage = nil
            return decimal
        case .failure(let error):
            validationMessage = error.localizedDescription
            return nil
        }
    }

    func saveIgnoringDuplicates(in modelContext: ModelContext) -> Bool {
        hasAcknowledgedDuplicate = true
        duplicateMatches = []
        return save(in: modelContext)
    }

    func save(in modelContext: ModelContext) -> Bool {
        guard !isSaving, !hasSaved else { return false }

        hasAttemptedSave = true
        saveErrorMessage = nil
        photoErrorMessage = nil

        guard let validAmount = validateAmount() else {
            return false
        }

        let allowExistingArchivedCategory = isEditing && selectedCategory?.id == editingTransaction?.category?.id
        if let financialError = FinancialValidationService.validatePersonalTransaction(
            amount: validAmount,
            type: selectedType,
            category: selectedCategory,
            allowArchivedCategory: allowExistingArchivedCategory
        ) {
            validationMessage = financialError.localizedDescription
            return false
        }

        let cleanedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        if editingTransaction == nil,
           (isFromReceiptScan || isFromSmartAdd),
           !hasAcknowledgedDuplicate {
            let matches = ReceiptCategorySuggestionService.findPotentialDuplicates(
                amount: validAmount,
                type: selectedType,
                note: cleanedNote,
                date: date,
                in: modelContext
            )
            if !matches.isEmpty {
                duplicateMatches = matches
                return false
            }
        }

        isSaving = true
        defer { isSaving = false }
        let oldFilename = editingTransaction?.receiptPhotoFilename
        var newlyWrittenFilename: String?
        var targetReceiptFilename: String?

        if selectedType == .expense {
            if let pendingReceiptData {
                do {
                    let saved = try attachmentStorage.saveImageData(pendingReceiptData, kind: .expenseReceipt)
                    newlyWrittenFilename = saved
                    targetReceiptFilename = saved
                } catch {
                    photoErrorMessage = error.localizedDescription
                    return false
                }
            } else if !didRemoveReceipt {
                targetReceiptFilename = existingReceiptFilename
            }
        } else {
            targetReceiptFilename = nil
        }

        if let existing = editingTransaction {
            let snapshot = TransactionMutationSnapshot(transaction: existing)
            existing.amount = validAmount
            existing.type = selectedType
            existing.paymentMethod = selectedPaymentMethod
            existing.category = selectedCategory
            existing.date = date
            existing.note = cleanedNote
            existing.receiptPhotoFilename = targetReceiptFilename

            do {
                try persistenceOperations.save(modelContext)
                if let oldFilename, oldFilename != targetReceiptFilename {
                    attachmentStorage.deleteFileIfUnreferenced(
                        oldFilename,
                        in: modelContext,
                        operations: persistenceOperations
                    )
                }
                hasSaved = true
                onPostCommit(modelContext)
                return true
            } catch {
                snapshot.restore(onto: existing)
                if let newlyWrittenFilename {
                    attachmentStorage.deleteFileIfUnreferenced(
                        newlyWrittenFilename,
                        in: modelContext,
                        operations: persistenceOperations
                    )
                }
                saveErrorMessage = "Your transaction could not be saved. Your existing records have not been changed."
                return false
            }
        } else {
            let newTransaction = Transaction(
                amount: validAmount,
                type: selectedType,
                paymentMethod: selectedPaymentMethod,
                category: selectedCategory,
                note: cleanedNote,
                date: date,
                friend: nil,
                receiptPhotoFilename: targetReceiptFilename
            )
            modelContext.insert(newTransaction)

            do {
                try persistenceOperations.save(modelContext)
                hasSaved = true
                onPostCommit(modelContext)
                return true
            } catch {
                PersistenceRecovery.discardPendingInsert(newTransaction, from: modelContext)
                if let newlyWrittenFilename {
                    attachmentStorage.deleteFileIfUnreferenced(
                        newlyWrittenFilename,
                        in: modelContext,
                        operations: persistenceOperations
                    )
                }
                saveErrorMessage = "Your transaction could not be saved. Your existing records have not been changed."
                return false
            }
        }
    }

    func delete(in modelContext: ModelContext) -> Bool {
        guard let existing = editingTransaction, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        saveErrorMessage = nil

        let receiptFilename = existing.receiptPhotoFilename
        do {
            try PersistenceRecovery.deleteTransaction(
                existing,
                in: modelContext,
                operations: persistenceOperations
            )
            attachmentStorage.deleteFileIfUnreferenced(
                receiptFilename,
                in: modelContext,
                operations: persistenceOperations
            )
            onPostCommit(modelContext)
            return true
        } catch {
            saveErrorMessage = "The transaction could not be deleted."
            return false
        }
    }
}
