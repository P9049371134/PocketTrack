//
//  FinancialValidationService.swift
//  PocketTrack
//
//  Unified service-boundary financial validation policy for amounts, currencies,
//  categories, budgets, and friend ledger invariants across UI, Quick Add,
//  Smart Add, Receipt Scanner, App Intents, and Backup restores.
//

import Foundation
import SwiftData

nonisolated enum FinancialValidationError: LocalizedError, Equatable {
    case amountError(DecimalAmountParser.ValidationError)
    case nonPersonalTransactionType
    case archivedCategorySelected
    case incompatibleCategoryKind(categoryKind: CategoryKind, transactionType: TransactionType)
    case incompatibleBudgetCategory
    case missingBudgetCategory
    case invalidBudgetDateRange
    case personalCategoryOnFriendTransaction

    var errorDescription: String? {
        switch self {
        case .amountError(let validationError):
            return validationError.errorDescription
        case .nonPersonalTransactionType:
            return "Only personal expenses and income can be saved through this flow."
        case .archivedCategorySelected:
            return "Selected category is archived. Choose an active category before saving."
        case .incompatibleCategoryKind(_, let type):
            let typeLabel: String
            switch type {
            case .expense: typeLabel = "expense"
            case .income: typeLabel = "income"
            case .friendPayment, .friendRepayment: typeLabel = "transaction"
            }
            return "Selected category does not match \(typeLabel) transactions."
        case .incompatibleBudgetCategory:
            return "Only expense-compatible categories can have a monthly spending budget."
        case .missingBudgetCategory:
            return "Select a category for a category budget."
        case .invalidBudgetDateRange:
            return "Budget end date cannot precede its start date."
        case .personalCategoryOnFriendTransaction:
            return "Friend ledger transactions cannot use personal expense categories."
        }
    }
}

/// Centralized INR `Decimal` and domain-invariant validator.
@MainActor
enum FinancialValidationService {
    nonisolated static let maxAllowedAmount = DecimalAmountParser.maxAllowedAmount

    /// Validates an already-parsed `Decimal` monetary value (must be finite, > 0, <= max, max 2 decimal places).
    nonisolated static func validateAmount(_ amount: Decimal) -> DecimalAmountParser.ValidationError? {
        guard !amount.isNaN, !amount.isInfinite else {
            return .invalidFormat
        }
        guard amount > .zero else {
            return .mustBePositive
        }
        guard amount <= maxAllowedAmount else {
            return .exceedsMaximum
        }

        // Verify at most 2 decimal places using POSIX canonical formatting.
        let formatted = DecimalAmountParser.editableString(from: amount)
        if case .failure(let error) = DecimalAmountParser.parse(formatted) {
            return error
        }
        return nil
    }

    nonisolated static func parseAmount(_ raw: String) -> Result<Decimal, DecimalAmountParser.ValidationError> {
        DecimalAmountParser.parse(raw)
    }

    static func validatePersonalTransaction(
        amount: Decimal,
        type: TransactionType,
        category: Category?,
        allowArchivedCategory: Bool = false
    ) -> FinancialValidationError? {
        guard type.isPersonalTransaction else {
            return .nonPersonalTransactionType
        }
        if let amountError = validateAmount(amount) {
            return .amountError(amountError)
        }
        if let category {
            if !allowArchivedCategory && category.isArchived {
                return .archivedCategorySelected
            }
            let requiredKind: CategoryKind = type == .income ? .income : .expense
            if category.kind != requiredKind && category.kind != .both {
                return .incompatibleCategoryKind(categoryKind: category.kind, transactionType: type)
            }
        }
        return nil
    }

    static func validateBudget(
        amount: Decimal,
        kind: BudgetKind,
        category: Category?,
        startDate: Date,
        endDate: Date,
        allowArchivedCategory: Bool = false
    ) -> FinancialValidationError? {
        if let amountError = validateAmount(amount) {
            return .amountError(amountError)
        }
        guard endDate >= startDate else {
            return .invalidBudgetDateRange
        }
        switch kind {
        case .overall:
            return nil
        case .category:
            guard let category else {
                return .missingBudgetCategory
            }
            if !allowArchivedCategory && category.isArchived {
                return .archivedCategorySelected
            }
            if category.kind == .income {
                return .incompatibleBudgetCategory
            }
            return nil
        }
    }
}
