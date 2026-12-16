//
//  Category.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Persisted transaction category supporting both personal expenses and income.
@Model
final class Category {
    @Attribute(.unique) var id: UUID
    var name: String
    var iconName: String
    var colorHex: String
    var kindRawValue: String
    var isDefault: Bool
    var sortOrder: Int
    var isArchived: Bool = false

    @Relationship(deleteRule: .nullify, inverse: \Transaction.category)
    var transactions: [Transaction] = []

    @Relationship(deleteRule: .cascade, inverse: \Budget.category)
    var budgets: [Budget] = []

    var kind: CategoryKind {
        get { CategoryKind(rawValue: kindRawValue) ?? .expense }
        set { kindRawValue = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        name: String,
        iconName: String,
        colorHex: String,
        kind: CategoryKind = .expense,
        isDefault: Bool = false,
        sortOrder: Int = 0,
        isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.colorHex = colorHex
        self.kindRawValue = kind.rawValue
        self.isDefault = isDefault
        self.sortOrder = sortOrder
        self.isArchived = isArchived
    }
}
