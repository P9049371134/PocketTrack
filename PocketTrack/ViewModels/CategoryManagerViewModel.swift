//
//  CategoryManagerViewModel.swift
//  PocketTrack
//
//  Coordinates category filtering, search, drag-and-drop reordering,
//  archiving, restoration, and safe deletion.
//

import Foundation
import Observation
import SwiftData
import SwiftUI

@Observable
final class CategoryManagerViewModel {
    enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all
        case expense
        case income
        case archived

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .all: return "All"
            case .expense: return "Expense"
            case .income: return "Income"
            case .archived: return "Archived"
            }
        }
    }

    var selectedFilter: Filter = .all
    var searchText: String = ""
    var errorMessage: String?

    var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasActiveSearch: Bool {
        !trimmedSearch.isEmpty
    }

    func canReorder(in allCategories: [Category]) -> Bool {
        selectedFilter == .all && !hasActiveSearch && activeCount(in: allCategories) > 1
    }

    func activeCount(in allCategories: [Category]) -> Int {
        allCategories.filter { !$0.isArchived }.count
    }

    func archivedCount(in allCategories: [Category]) -> Int {
        allCategories.filter(\.isArchived).count
    }

    func filteredCategories(from allCategories: [Category]) -> [Category] {
        let sorted = allCategories.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder {
                return lhs.sortOrder < rhs.sortOrder
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let byFilter = sorted.filter { category in
            switch selectedFilter {
            case .all:
                return !category.isArchived
            case .expense:
                return !category.isArchived && (category.kind == .expense || category.kind == .both)
            case .income:
                return !category.isArchived && (category.kind == .income || category.kind == .both)
            case .archived:
                return category.isArchived
            }
        }

        let query = trimmedSearch
        guard !query.isEmpty else { return byFilter }
        return byFilter.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    func canPermanentlyDelete(_ category: Category) -> Bool {
        CategoryService.canDeleteCategory(category) == nil
    }

    func deleteRestrictionMessage(for category: Category) -> String? {
        CategoryService.canDeleteCategory(category)?.localizedDescription
    }

    func archive(_ category: Category, in context: ModelContext) -> Bool {
        errorMessage = nil
        do {
            try CategoryService.archiveCategory(category, in: context)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func restore(_ category: Category, in context: ModelContext) -> Bool {
        errorMessage = nil
        do {
            try CategoryService.restoreCategory(category, in: context)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func delete(_ category: Category, in context: ModelContext) -> Bool {
        errorMessage = nil
        do {
            try CategoryService.deleteCategory(category, in: context)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func moveActiveCategories(
        from source: IndexSet,
        to destination: Int,
        allCategories: [Category],
        in context: ModelContext
    ) {
        guard canReorder(in: allCategories) else { return }
        errorMessage = nil

        var active = filteredCategories(from: allCategories)
        active.move(fromOffsets: source, toOffset: destination)

        do {
            try CategoryService.reorderCategories(active, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
