//
//  CategoryService.swift
//  PocketTrack
//
//  Centralizes category validation, creation, editing, archiving, restoration,
//  reordering, and relationship-safe deletion in SwiftData.
//

import Foundation
import SwiftData

/// Coordinates validated SwiftData operations on `Category` while preserving
/// existing transaction and budget relationships.
@MainActor
enum CategoryService {
    static let maxNameLength = 40

    enum CategoryError: LocalizedError, Equatable {
        case emptyName
        case nameTooLong(max: Int)
        case duplicateName(existingName: String)
        case invalidIcon
        case invalidColorHex
        case incompatibleTypeChange(reason: String)
        case cannotDeleteDefaultCategory
        case cannotDeleteCategoryInUse(transactionCount: Int, budgetCount: Int)
        case alreadyArchived
        case alreadyActive
        case persistenceFailed(String)

        var errorDescription: String? {
            switch self {
            case .emptyName:
                return "Enter a category name."
            case .nameTooLong(let max):
                return "Category name must be \(max) characters or fewer."
            case .duplicateName(let existingName):
                return "An active category named \"\(existingName)\" already exists for this transaction type."
            case .invalidIcon:
                return "Select a valid category icon."
            case .invalidColorHex:
                return "Choose a valid 6-digit hex color."
            case .incompatibleTypeChange(let reason):
                return reason
            case .cannotDeleteDefaultCategory:
                return "Default categories cannot be permanently deleted. Archive this category instead to hide it from new entries."
            case .cannotDeleteCategoryInUse(let transactionCount, let budgetCount):
                var parts: [String] = []
                if transactionCount > 0 {
                    parts.append("\(transactionCount) \(transactionCount == 1 ? "transaction" : "transactions")")
                }
                if budgetCount > 0 {
                    parts.append("\(budgetCount) \(budgetCount == 1 ? "budget" : "budgets")")
                }
                let detail = parts.joined(separator: " and ")
                return "Cannot permanently delete because it is used by \(detail). Archive it instead to preserve your financial history."
            case .alreadyArchived:
                return "This category is already archived."
            case .alreadyActive:
                return "This category is already active."
            case .persistenceFailed(let action):
                return "Unable to \(action). Please try again."
            }
        }
    }

    struct TypeChangeCheck: Equatable, Sendable {
        let isAllowed: Bool
        let reason: String?
    }

    // MARK: - Validation

    /// Returns whether two category kinds apply to at least one common transaction type.
    nonisolated static func kindsOverlap(_ lhs: CategoryKind, _ rhs: CategoryKind) -> Bool {
        if lhs == .both || rhs == .both {
            return true
        }
        return lhs == rhs
    }

    /// Trims, bounds, and validates a category name against active categories with overlapping kinds.
    static func validateCategoryName(
        _ rawName: String,
        kind: CategoryKind,
        excluding categoryID: UUID? = nil,
        in context: ModelContext
    ) throws -> String {
        let cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw CategoryError.emptyName
        }
        guard cleaned.count <= maxNameLength else {
            throw CategoryError.nameTooLong(max: maxNameLength)
        }

        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        if let conflict = existing.first(where: { candidate in
            guard candidate.id != categoryID,
                  !candidate.isArchived,
                  kindsOverlap(candidate.kind, kind) else {
                return false
            }
            return candidate.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame
        }) {
            throw CategoryError.duplicateName(existingName: conflict.name)
        }

        return cleaned
    }

    /// Checks whether `category` can safely switch to `newKind` without invalidating existing transactions or budgets.
    static func canChangeCategoryKind(for category: Category, to newKind: CategoryKind) -> TypeChangeCheck {
        if newKind == category.kind || newKind == .both {
            return TypeChangeCheck(isAllowed: true, reason: nil)
        }

        switch newKind {
        case .expense:
            let incomeCount = category.transactions.filter { $0.type == .income }.count
            if incomeCount > 0 {
                return TypeChangeCheck(
                    isAllowed: false,
                    reason: "Used by \(incomeCount) income \(incomeCount == 1 ? "transaction" : "transactions"), so it must remain Income or Both."
                )
            }
            return TypeChangeCheck(isAllowed: true, reason: nil)

        case .income:
            let expenseCount = category.transactions.filter { $0.type == .expense }.count
            if expenseCount > 0 {
                return TypeChangeCheck(
                    isAllowed: false,
                    reason: "Used by \(expenseCount) expense \(expenseCount == 1 ? "transaction" : "transactions"), so it must remain Expense or Both."
                )
            }
            let budgetCount = category.budgets.count
            if budgetCount > 0 {
                return TypeChangeCheck(
                    isAllowed: false,
                    reason: "Linked to \(budgetCount) monthly \(budgetCount == 1 ? "budget" : "budgets"), so it cannot be changed to Income only."
                )
            }
            return TypeChangeCheck(isAllowed: true, reason: nil)

        case .both:
            return TypeChangeCheck(isAllowed: true, reason: nil)
        }
    }

    /// Returns `nil` when permanent deletion is safe, or the blocking `CategoryError` otherwise.
    static func canDeleteCategory(_ category: Category) -> CategoryError? {
        if category.isDefault {
            return .cannotDeleteDefaultCategory
        }
        let txCount = category.transactions.count
        let budgetCount = category.budgets.count
        if txCount > 0 || budgetCount > 0 {
            return .cannotDeleteCategoryInUse(transactionCount: txCount, budgetCount: budgetCount)
        }
        return nil
    }

    // MARK: - Mutations

    @discardableResult
    static func createCategory(
        name rawName: String,
        iconName rawIcon: String,
        colorHex rawColorHex: String,
        kind: CategoryKind,
        in context: ModelContext
    ) throws -> Category {
        let validName = try validateCategoryName(rawName, kind: kind, excluding: nil, in: context)

        let trimmedIcon = rawIcon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CategoryCatalog.isValidSymbol(trimmedIcon) else {
            throw CategoryError.invalidIcon
        }
        guard let normalizedHex = CategoryCatalog.normalizedHex(rawColorHex) else {
            throw CategoryError.invalidColorHex
        }

        let existingCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let nextSortOrder = (existingCategories.filter { !$0.isArchived }.map(\.sortOrder).max() ?? 0) + 1

        let category = Category(
            name: validName,
            iconName: trimmedIcon,
            colorHex: normalizedHex,
            kind: kind,
            isDefault: false,
            sortOrder: nextSortOrder,
            isArchived: false
        )
        context.insert(category)

        do {
            try normalizeArchivedSortOrdersAndSave(in: context)
            return category
        } catch {
            context.delete(category)
            throw CategoryError.persistenceFailed("save new category")
        }
    }

    static func updateCategory(
        _ category: Category,
        name rawName: String,
        iconName rawIcon: String,
        colorHex rawColorHex: String,
        kind: CategoryKind,
        in context: ModelContext
    ) throws {
        let typeCheck = canChangeCategoryKind(for: category, to: kind)
        if !typeCheck.isAllowed {
            throw CategoryError.incompatibleTypeChange(reason: typeCheck.reason ?? "Category type cannot be changed.")
        }

        let validName: String
        if category.isArchived {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CategoryError.emptyName }
            guard trimmed.count <= maxNameLength else { throw CategoryError.nameTooLong(max: maxNameLength) }
            validName = trimmed
        } else {
            validName = try validateCategoryName(rawName, kind: kind, excluding: category.id, in: context)
        }

        let trimmedIcon = rawIcon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CategoryCatalog.isValidSymbol(trimmedIcon) else {
            throw CategoryError.invalidIcon
        }
        guard let normalizedHex = CategoryCatalog.normalizedHex(rawColorHex) else {
            throw CategoryError.invalidColorHex
        }

        let snapshot = (
            name: category.name,
            iconName: category.iconName,
            colorHex: category.colorHex,
            kindRawValue: category.kindRawValue
        )

        category.name = validName
        category.iconName = trimmedIcon
        category.colorHex = normalizedHex
        category.kind = kind

        do {
            try context.save()
        } catch {
            category.name = snapshot.name
            category.iconName = snapshot.iconName
            category.colorHex = snapshot.colorHex
            category.kindRawValue = snapshot.kindRawValue
            throw CategoryError.persistenceFailed("update category")
        }
    }

    static func archiveCategory(_ category: Category, in context: ModelContext) throws {
        guard !category.isArchived else {
            throw CategoryError.alreadyArchived
        }

        let previousArchived = category.isArchived
        let previousSortOrder = category.sortOrder
        category.isArchived = true

        do {
            try normalizeActiveAndArchivedSortOrdersAndSave(in: context)
        } catch {
            category.isArchived = previousArchived
            category.sortOrder = previousSortOrder
            throw CategoryError.persistenceFailed("archive category")
        }
    }

    static func restoreCategory(_ category: Category, in context: ModelContext) throws {
        guard category.isArchived else {
            throw CategoryError.alreadyActive
        }

        _ = try validateCategoryName(
            category.name,
            kind: category.kind,
            excluding: category.id,
            in: context
        )

        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let maxActiveSort = existing.filter { !$0.isArchived && $0.id != category.id }.map(\.sortOrder).max() ?? 0

        let previousArchived = category.isArchived
        let previousSortOrder = category.sortOrder

        category.isArchived = false
        category.sortOrder = maxActiveSort + 1

        do {
            try normalizeArchivedSortOrdersAndSave(in: context)
        } catch {
            category.isArchived = previousArchived
            category.sortOrder = previousSortOrder
            throw CategoryError.persistenceFailed("restore category")
        }
    }

    static func deleteCategory(
        _ category: Category,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) throws {
        if let blockingError = canDeleteCategory(category) {
            throw blockingError
        }

        let deletedID = category.id
        let hadPriorChanges = context.hasChanges
        if !hadPriorChanges {
            context.delete(category)
            do {
                try normalizeActiveAndArchivedSortOrdersAndSave(excluding: deletedID, in: context, operations: operations)
            } catch {
                context.rollback()
                throw CategoryError.persistenceFailed("delete category")
            }
            return
        }

        // When unrelated pending edits already exist on `context`, execute deletion inside an isolated
        // ModelContext sharing the same container (or restore snapshot on transient insert) so a failed
        // deletion never stays staged to be committed by a later unrelated save (P6-14).
        let isolatedContext = ModelContext(context.container)
        isolatedContext.autosaveEnabled = false
        let descriptor = FetchDescriptor<Category>(predicate: #Predicate { $0.id == deletedID })
        if let isolatedTarget = try isolatedContext.fetch(descriptor).first {
            isolatedContext.delete(isolatedTarget)
            do {
                try normalizeActiveAndArchivedSortOrdersAndSave(excluding: deletedID, in: isolatedContext, operations: operations)
            } catch {
                isolatedContext.rollback()
                throw CategoryError.persistenceFailed("delete category")
            }
        } else {
            let capturedSnapshot = (
                id: category.id,
                name: category.name,
                iconName: category.iconName,
                colorHex: category.colorHex,
                kindRawValue: category.kindRawValue,
                isDefault: category.isDefault,
                sortOrder: category.sortOrder,
                isArchived: category.isArchived
            )
            context.delete(category)
            do {
                try normalizeActiveAndArchivedSortOrdersAndSave(excluding: deletedID, in: context, operations: operations)
            } catch {
                let restored = Category(
                    id: capturedSnapshot.id,
                    name: capturedSnapshot.name,
                    iconName: capturedSnapshot.iconName,
                    colorHex: capturedSnapshot.colorHex,
                    kind: CategoryKind(rawValue: capturedSnapshot.kindRawValue) ?? .expense,
                    isDefault: capturedSnapshot.isDefault,
                    sortOrder: capturedSnapshot.sortOrder,
                    isArchived: capturedSnapshot.isArchived
                )
                context.insert(restored)
                throw CategoryError.persistenceFailed("delete category")
            }
        }
    }

    /// Persists a user-reordered active category array while preserving archived categories after active ones.
    static func reorderCategories(_ orderedActiveCategories: [Category], in context: ModelContext) throws {
        let allCategories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let snapshots = Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0.sortOrder) })

        for (index, category) in orderedActiveCategories.enumerated() {
            category.sortOrder = index + 1
        }

        let orderedIDs = Set(orderedActiveCategories.map(\.id))
        var nextOrder = orderedActiveCategories.count + 1

        // Preserve any active category not included in the subset, then archived categories
        for remainingActive in allCategories where !remainingActive.isArchived && !orderedIDs.contains(remainingActive.id) {
            remainingActive.sortOrder = nextOrder
            nextOrder += 1
        }
        for archived in allCategories where archived.isArchived {
            archived.sortOrder = nextOrder
            nextOrder += 1
        }

        do {
            try context.save()
        } catch {
            for category in allCategories {
                if let original = snapshots[category.id] {
                    category.sortOrder = original
                }
            }
            throw CategoryError.persistenceFailed("reorder categories")
        }
    }

    // MARK: - Helpers

    private static func normalizeArchivedSortOrdersAndSave(in context: ModelContext) throws {
        let all = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let maxActive = all.filter { !$0.isArchived }.map(\.sortOrder).max() ?? 0
        var nextArchived = maxActive + 1
        for archived in all where archived.isArchived {
            archived.sortOrder = nextArchived
            nextArchived += 1
        }
        try context.save()
    }

    private static func normalizeActiveAndArchivedSortOrdersAndSave(
        excluding excludedID: UUID? = nil,
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) throws {
        let all = ((try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? [])
            .filter { $0.id != excludedID && !$0.isDeleted }
        let active = all.filter { !$0.isArchived }
        let archived = all.filter { $0.isArchived }

        for (index, cat) in active.enumerated() {
            cat.sortOrder = index + 1
        }
        var nextArchived = active.count + 1
        for cat in archived {
            cat.sortOrder = nextArchived
            nextArchived += 1
        }
        try operations.save(context)
    }
}
