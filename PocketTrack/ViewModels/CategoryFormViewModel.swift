//
//  CategoryFormViewModel.swift
//  PocketTrack
//
//  Manages live preview, validation, SF Symbol search, color selection,
//  type-change protection, and save/archive/delete coordination for categories.
//

import Foundation
import Observation
import SwiftData
import SwiftUI

@Observable
final class CategoryFormViewModel {
    let editingCategory: Category?

    private let initialName: String
    private let initialIconName: String
    private let initialColorHex: String
    private let initialKind: CategoryKind

    var name: String {
        didSet {
            if name.count > CategoryService.maxNameLength + 15 {
                name = String(name.prefix(CategoryService.maxNameLength + 15))
            }
            if hasEditedName || hasAttemptedSave {
                updateLocalNameValidation()
            }
        }
    }

    var selectedKind: CategoryKind {
        didSet {
            if hasEditedName || hasAttemptedSave {
                updateLocalNameValidation()
            }
        }
    }

    var selectedIconName: String
    var selectedColorHex: String
    var iconSearchText: String = ""

    var validationMessage: String?
    var saveErrorMessage: String?
    private(set) var isSaving = false
    private var hasAttemptedSave = false
    private var hasEditedName = false

    var isEditing: Bool {
        editingCategory != nil
    }

    var navigationTitle: String {
        isEditing ? "Edit Category" : "New Category"
    }

    var saveButtonTitle: String {
        isEditing ? "Update Category" : "Save Category"
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var previewName: String {
        trimmedName.isEmpty ? "Category Name" : trimmedName
    }

    var previewIconName: String {
        CategoryCatalog.safeSymbolName(selectedIconName)
    }

    var previewColorHex: String {
        CategoryCatalog.normalizedHex(selectedColorHex) ?? CategoryCatalog.defaultColorHex
    }

    var selectedColor: Color {
        get { Color(hex: previewColorHex) }
        set {
            if let hex = newValue.toHexString(),
               let normalized = CategoryCatalog.normalizedHex(hex) {
                selectedColorHex = normalized
            }
        }
    }

    var filteredIcons: [CategoryIconOption] {
        CategoryCatalog.curatedIcons.filter { $0.matches(query: iconSearchText) }
    }

    var hasUnsavedChanges: Bool {
        guard isEditing else {
            return !trimmedName.isEmpty
                || selectedIconName != initialIconName
                || previewColorHex != initialColorHex
                || selectedKind != initialKind
        }
        return trimmedName != initialName
            || selectedIconName != initialIconName
            || previewColorHex != initialColorHex
            || selectedKind != initialKind
    }

    var nameCharacterCountLabel: String {
        "\(trimmedName.count)/\(CategoryService.maxNameLength)"
    }

    init(category: Category? = nil, defaultKind: CategoryKind = .expense) {
        self.editingCategory = category
        if let category {
            let safeIcon = CategoryCatalog.safeSymbolName(category.iconName)
            let safeHex = CategoryCatalog.normalizedHex(category.colorHex) ?? CategoryCatalog.defaultColorHex
            self.initialName = category.name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.initialIconName = safeIcon
            self.initialColorHex = safeHex
            self.initialKind = category.kind

            self.name = category.name
            self.selectedIconName = safeIcon
            self.selectedColorHex = safeHex
            self.selectedKind = category.kind
        } else {
            let defaultIcon = CategoryCatalog.curatedIcons.first?.symbolName ?? CategoryCatalog.fallbackSymbolName
            let defaultHex = CategoryCatalog.defaultColorHex
            self.initialName = ""
            self.initialIconName = defaultIcon
            self.initialColorHex = defaultHex
            self.initialKind = defaultKind

            self.name = ""
            self.selectedIconName = defaultIcon
            self.selectedColorHex = defaultHex
            self.selectedKind = defaultKind
        }
    }

    func markNameEdited() {
        hasEditedName = true
        updateLocalNameValidation()
    }

    func typeChangeCheck(for targetKind: CategoryKind) -> CategoryService.TypeChangeCheck {
        guard let editingCategory else {
            return CategoryService.TypeChangeCheck(isAllowed: true, reason: nil)
        }
        return CategoryService.canChangeCategoryKind(for: editingCategory, to: targetKind)
    }

    func duplicateErrorMessage(in allCategories: [Category]) -> String? {
        guard let editingCategory, editingCategory.isArchived else {
            let cleaned = trimmedName
            guard !cleaned.isEmpty else { return nil }
            if let conflict = allCategories.first(where: { candidate in
                guard candidate.id != editingCategory?.id,
                      !candidate.isArchived,
                      CategoryService.kindsOverlap(candidate.kind, selectedKind) else {
                    return false
                }
                return candidate.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame
            }) {
                return CategoryService.CategoryError.duplicateName(existingName: conflict.name).localizedDescription
            }
            return nil
        }
        return nil
    }

    func liveValidationError(in allCategories: [Category]) -> String? {
        if trimmedName.isEmpty {
            return CategoryService.CategoryError.emptyName.localizedDescription
        }
        if trimmedName.count > CategoryService.maxNameLength {
            return CategoryService.CategoryError.nameTooLong(max: CategoryService.maxNameLength).localizedDescription
        }
        if let duplicate = duplicateErrorMessage(in: allCategories) {
            return duplicate
        }
        let typeCheck = typeChangeCheck(for: selectedKind)
        if !typeCheck.isAllowed {
            return typeCheck.reason
        }
        return nil
    }

    func canSubmit(in allCategories: [Category]) -> Bool {
        !isSaving && liveValidationError(in: allCategories) == nil
    }

    private func updateLocalNameValidation() {
        if trimmedName.isEmpty {
            validationMessage = CategoryService.CategoryError.emptyName.localizedDescription
        } else if trimmedName.count > CategoryService.maxNameLength {
            validationMessage = CategoryService.CategoryError.nameTooLong(max: CategoryService.maxNameLength).localizedDescription
        } else {
            validationMessage = nil
        }
    }

    func save(in context: ModelContext) -> Bool {
        guard !isSaving else { return false }
        hasAttemptedSave = true
        hasEditedName = true
        saveErrorMessage = nil
        validationMessage = nil

        isSaving = true
        defer { isSaving = false }

        do {
            if let editingCategory {
                try CategoryService.updateCategory(
                    editingCategory,
                    name: name,
                    iconName: selectedIconName,
                    colorHex: selectedColorHex,
                    kind: selectedKind,
                    in: context
                )
            } else {
                try CategoryService.createCategory(
                    name: name,
                    iconName: selectedIconName,
                    colorHex: selectedColorHex,
                    kind: selectedKind,
                    in: context
                )
            }
            return true
        } catch let error as CategoryService.CategoryError {
            switch error {
            case .emptyName, .nameTooLong, .duplicateName, .incompatibleTypeChange:
                validationMessage = error.localizedDescription
            default:
                saveErrorMessage = error.localizedDescription
            }
            return false
        } catch {
            saveErrorMessage = "Unable to save category. Please try again."
            return false
        }
    }

    func toggleArchive(in context: ModelContext) -> Bool {
        guard let editingCategory, !isSaving else { return false }
        saveErrorMessage = nil
        isSaving = true
        defer { isSaving = false }

        do {
            if editingCategory.isArchived {
                try CategoryService.restoreCategory(editingCategory, in: context)
            } else {
                try CategoryService.archiveCategory(editingCategory, in: context)
            }
            return true
        } catch {
            saveErrorMessage = error.localizedDescription
            return false
        }
    }

    func delete(in context: ModelContext) -> Bool {
        guard let editingCategory, !isSaving else { return false }
        saveErrorMessage = nil
        isSaving = true
        defer { isSaving = false }

        do {
            try CategoryService.deleteCategory(editingCategory, in: context)
            return true
        } catch {
            saveErrorMessage = error.localizedDescription
            return false
        }
    }
}
