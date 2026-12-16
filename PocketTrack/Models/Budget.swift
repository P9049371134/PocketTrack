//
//  Budget.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Distinguishes between an overall monthly spending cap and a category-specific budget.
enum BudgetKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case overall = "overall"
    case category = "category"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .overall: return "Overall Monthly"
        case .category: return "Category"
        }
    }
}

/// Persisted monthly spending budget supporting both overall and per-category limits.
@Model
final class Budget {
    @Attribute(.unique) var id: UUID
    var amount: Decimal
    var kindRawValue: String
    var category: Category?
    var startDate: Date
    var endDate: Date
    var createdAt: Date

    /// Tracks whether an alert notification has already been sent for this budget period.
    var notified80At: Date?
    var notified100At: Date?

    var kind: BudgetKind {
        get { BudgetKind(rawValue: kindRawValue) ?? .overall }
        set { kindRawValue = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        amount: Decimal,
        kind: BudgetKind,
        category: Category? = nil,
        startDate: Date,
        endDate: Date,
        createdAt: Date = .now,
        notified80At: Date? = nil,
        notified100At: Date? = nil
    ) {
        self.id = id
        self.amount = amount
        self.kindRawValue = kind.rawValue
        self.category = category
        self.startDate = startDate
        self.endDate = endDate
        self.createdAt = createdAt
        self.notified80At = notified80At
        self.notified100At = notified100At
    }
}
