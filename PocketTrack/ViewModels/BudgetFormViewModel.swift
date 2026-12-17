//
//  BudgetFormViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class BudgetFormViewModel {
    let editingBudget: Budget?
    let monthDate: Date

    var kind: BudgetKind
    var selectedCategory: Category?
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

    var validationMessage: String?
    var saveErrorMessage: String?
    private(set) var isSaving = false
    private(set) var hasSaved = false
    private var hasAttemptedSave = false

    var isEditing: Bool {
        editingBudget != nil
    }

    var navigationTitle: String {
        if isEditing {
            return kind == .overall ? "Edit Monthly Budget" : "Edit Category Budget"
        }
        return kind == .overall ? "Set Monthly Budget" : "Add Category Budget"
    }

    var saveButtonTitle: String {
        isEditing ? "Save Changes" : "Save Budget"
    }

    init(
        kind: BudgetKind = .overall,
        monthDate: Date = .now,
        editingBudget: Budget? = nil
    ) {
        self.editingBudget = editingBudget
        self.monthDate = monthDate
        if let editingBudget {
            self.kind = editingBudget.kind
            self.selectedCategory = editingBudget.category
            self.amountText = DecimalAmountParser.editableString(from: editingBudget.amount)
        } else {
            self.kind = kind
        }
    }

    func expenseCategories(from allCategories: [Category]) -> [Category] {
        allCategories
            .filter { !$0.isArchived && ($0.kind == .expense || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    func syncDefaultCategoryIfNeeded(from allCategories: [Category]) {
        guard kind == .category else { return }
        let eligible = expenseCategories(from: allCategories)
        if let current = selectedCategory, eligible.contains(where: { $0.id == current.id }) {
            return
        }
        selectedCategory = eligible.first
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

    func save(transactions: [Transaction], in context: ModelContext) -> Bool {
        guard !isSaving, !hasSaved else { return false }
        hasAttemptedSave = true
        saveErrorMessage = nil

        guard let validAmount = validateAmount() else {
            return false
        }

        if kind == .category && selectedCategory == nil {
            validationMessage = BudgetService.BudgetError.missingCategory.localizedDescription
            return false
        }

        isSaving = true
        defer { isSaving = false }

        do {
            if let existing = editingBudget {
                try BudgetService.updateBudget(existing, amount: validAmount, transactions: transactions, in: context)
            } else if kind == .overall {
                try BudgetService.upsertOverallBudget(amount: validAmount, monthDate: monthDate, in: context)
            } else if let category = selectedCategory {
                try BudgetService.upsertCategoryBudget(category: category, amount: validAmount, monthDate: monthDate, in: context)
            }
            hasSaved = true
            return true
        } catch let error as BudgetService.BudgetError {
            validationMessage = error.localizedDescription
            return false
        } catch let financialError as FinancialValidationError {
            validationMessage = financialError.localizedDescription
            return false
        } catch {
            saveErrorMessage = "Unable to save budget. Please try again."
            return false
        }
    }

    func delete(in context: ModelContext) -> Bool {
        guard let existing = editingBudget, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        saveErrorMessage = nil

        do {
            try BudgetService.deleteBudget(existing, in: context)
            return true
        } catch {
            saveErrorMessage = "The budget could not be deleted. Please try again."
            return false
        }
    }
}
