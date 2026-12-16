//
//  DefaultDataSeeder.swift
//  PocketTrack
//
//  Seeds baseline offline categories on first launch without creating duplicates
//  or silently leaving uncommitted inserts on persistence failures.
//

import Foundation
import SwiftData

/// Seeds baseline offline categories on first launch without creating duplicates.
@MainActor
enum DefaultDataSeeder {
    private struct CategorySeed {
        let name: String
        let iconName: String
        let colorHex: String
        let kind: CategoryKind
        let sortOrder: Int
    }

    private static let defaultCategories: [CategorySeed] = [
        CategorySeed(name: "Food & Dining", iconName: "fork.knife", colorHex: "#EA580C", kind: .expense, sortOrder: 1),
        CategorySeed(name: "Groceries", iconName: "basket.fill", colorHex: "#16A34A", kind: .expense, sortOrder: 2),
        CategorySeed(name: "Transport", iconName: "tram.fill", colorHex: "#2563EB", kind: .expense, sortOrder: 3),
        CategorySeed(name: "Bills & Utilities", iconName: "bolt.fill", colorHex: "#CA8A04", kind: .expense, sortOrder: 4),
        CategorySeed(name: "Shopping", iconName: "bag.fill", colorHex: "#9333EA", kind: .expense, sortOrder: 5),
        CategorySeed(name: "Health", iconName: "heart.fill", colorHex: "#DC2626", kind: .expense, sortOrder: 6),
        CategorySeed(name: "Entertainment", iconName: "film.fill", colorHex: "#DB2777", kind: .expense, sortOrder: 7),
        CategorySeed(name: "Rent & Housing", iconName: "house.fill", colorHex: "#0D9488", kind: .expense, sortOrder: 8),
        CategorySeed(name: "Salary", iconName: "banknote.fill", colorHex: "#15803D", kind: .income, sortOrder: 9),
        CategorySeed(name: "Freelance", iconName: "laptopcomputer", colorHex: "#0284C7", kind: .income, sortOrder: 10),
        CategorySeed(name: "Other", iconName: "square.grid.2x2.fill", colorHex: "#64748B", kind: .both, sortOrder: 11)
    ]

    @discardableResult
    static func seedCategoriesIfNeeded(
        in context: ModelContext,
        operations: PersistenceContextOperations = .live
    ) -> Bool {
        let existingCount: Int
        do {
            existingCount = try context.fetchCount(FetchDescriptor<Category>())
        } catch {
            return false
        }
        guard existingCount == 0 else { return true }

        var inserted: [Category] = []
        for seed in defaultCategories {
            let category = Category(
                name: seed.name,
                iconName: seed.iconName,
                colorHex: seed.colorHex,
                kind: seed.kind,
                isDefault: true,
                sortOrder: seed.sortOrder
            )
            context.insert(category)
            inserted.append(category)
        }

        do {
            try operations.save(context)
            return true
        } catch {
            for category in inserted {
                context.delete(category)
            }
            return false
        }
    }
}
