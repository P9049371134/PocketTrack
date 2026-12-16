//
//  QuickAddURLParser.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Prepopulated draft passed to `QuickAddView` from a URL scheme or Shortcut intent.
/// Never auto-saves; always requires explicit user confirmation.
struct QuickAddDraft: Identifiable, Sendable, Equatable {
    let id: UUID
    let type: TransactionType
    let amountText: String
    let paymentMethod: PaymentMethod
    let categoryID: UUID?
    let hasCategoryWarning: Bool
    let friendID: UUID?
    let note: String
    let date: Date
    let warnings: [String]

    init(
        id: UUID = UUID(),
        type: TransactionType = .expense,
        amountText: String = "",
        paymentMethod: PaymentMethod = .upi,
        categoryID: UUID? = nil,
        hasCategoryWarning: Bool = false,
        friendID: UUID? = nil,
        note: String = "",
        date: Date = .now,
        warnings: [String] = []
    ) {
        self.id = id
        self.type = type
        self.amountText = amountText
        self.paymentMethod = paymentMethod
        self.categoryID = categoryID
        self.hasCategoryWarning = hasCategoryWarning
        self.friendID = friendID
        self.note = note
        self.date = date
        self.warnings = warnings
    }
}

/// Validates and parses `pockettrack://quickadd` URLs and Shortcut parameters against persisted SwiftData records.
@MainActor
enum QuickAddURLParser {
    static var scheme: String { AppRuntimeIdentity.urlScheme }
    static let quickAddHost = "quickadd"

    static func parse(_ url: URL, in context: ModelContext) -> QuickAddDraft? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let urlScheme = components.scheme?.lowercased(),
              urlScheme == scheme else {
            return nil
        }

        let host = components.host?.lowercased() ?? ""
        let normalizedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard host == quickAddHost || (host.isEmpty && normalizedPath == quickAddHost) else {
            return nil
        }

        var params: [String: String] = [:]
        for item in components.queryItems ?? [] {
            let key = item.name.lowercased()
            if let value = item.value {
                params[key] = value
            }
        }

        return buildDraft(
            rawType: params["type"],
            rawAmount: params["amount"],
            rawPaymentMethod: params["paymentmethod"],
            rawCategory: params["category"],
            rawFriendID: params["friendid"],
            rawNote: params["note"],
            in: context
        )
    }

    /// Validates raw parameters (from URL query items or App Intent parameters) against SwiftData.
    static func buildDraft(
        rawType: String? = nil,
        rawAmount: String? = nil,
        rawPaymentMethod: String? = nil,
        rawCategory: String? = nil,
        rawFriendID: String? = nil,
        rawNote: String? = nil,
        in context: ModelContext
    ) -> QuickAddDraft {
        var warnings: [String] = []

        // 1. Transaction Type
        let resolvedType: TransactionType
        if let rawType = rawType?.trimmingCharacters(in: .whitespacesAndNewlines), !rawType.isEmpty {
            if let parsedType = parseTransactionType(rawType) {
                resolvedType = parsedType
            } else {
                resolvedType = .expense
                warnings.append("Unrecognized type parameter; defaulted to Expense.")
            }
        } else {
            resolvedType = .expense
        }

        // 2. Amount (Decimal > 0)
        let resolvedAmountText: String
        if let rawAmount = rawAmount?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAmount.isEmpty {
            if case .success(let validDecimal) = DecimalAmountParser.parse(rawAmount) {
                resolvedAmountText = DecimalAmountParser.editableString(from: validDecimal)
            } else {
                resolvedAmountText = ""
                warnings.append("Invalid amount parameter was ignored. Enter an amount greater than ₹0.")
            }
        } else {
            resolvedAmountText = ""
        }

        // 3. Payment Method
        let resolvedPaymentMethod: PaymentMethod
        if let rawMethod = rawPaymentMethod?.trimmingCharacters(in: .whitespacesAndNewlines), !rawMethod.isEmpty {
            if let parsedMethod = parsePaymentMethod(rawMethod) {
                resolvedPaymentMethod = parsedMethod
            } else {
                resolvedPaymentMethod = .upi
                warnings.append("Unrecognized payment method; defaulted to UPI.")
            }
        } else {
            resolvedPaymentMethod = .upi
        }

        // 4. Category (personal transactions only, active categories only)
        var resolvedCategoryID: UUID?
        var hasCategoryWarning = false
        if resolvedType.isPersonalTransaction,
           let rawCategory = rawCategory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCategory.isEmpty {
            switch resolveCategory(matching: rawCategory, for: resolvedType, in: context) {
            case .matched(let category):
                resolvedCategoryID = category.id
            case .archived(let archived):
                hasCategoryWarning = true
                warnings.append("Category \"\(archived.name)\" is archived and cannot be assigned to new transactions. Choose an active category.")
            case .incompatible(let other):
                hasCategoryWarning = true
                warnings.append("Category \"\(other.name)\" does not apply to \(resolvedType.displayName) transactions. Choose a compatible category.")
            case .notFound:
                hasCategoryWarning = true
                warnings.append("Category \"\(rawCategory)\" was not found. Select a category before saving.")
            }
        }

        // 5. Friend ID (validated against existing SwiftData Friend records)
        var resolvedFriendID: UUID?
        if let rawFriendID = rawFriendID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawFriendID.isEmpty {
            if let uuid = UUID(uuidString: rawFriendID),
               let matchedFriend = findFriend(id: uuid, in: context) {
                resolvedFriendID = matchedFriend.id
            } else {
                warnings.append("Friend ID was not found in your contacts. Select a friend before saving.")
            }
        }

        // 6. Note (strip control characters and bound length)
        let resolvedNote = sanitizeNote(rawNote)

        return QuickAddDraft(
            type: resolvedType,
            amountText: resolvedAmountText,
            paymentMethod: resolvedPaymentMethod,
            categoryID: resolvedCategoryID,
            hasCategoryWarning: hasCategoryWarning,
            friendID: resolvedFriendID,
            note: resolvedNote,
            date: .now,
            warnings: warnings
        )
    }

    static func parseTransactionType(_ raw: String) -> TransactionType? {
        switch raw.lowercased() {
        case "expense":
            return .expense
        case "income":
            return .income
        case "friendpayment", "friend_payment", "friend-payment":
            return .friendPayment
        case "friendrepayment", "friend_repayment", "friend-repayment":
            return .friendRepayment
        default:
            return nil
        }
    }

    static func parsePaymentMethod(_ raw: String) -> PaymentMethod? {
        switch raw.lowercased() {
        case "upi":
            return .upi
        case "cash":
            return .cash
        default:
            return nil
        }
    }

    enum CategoryLookupResult {
        case matched(Category)
        case archived(Category)
        case incompatible(Category)
        case notFound
    }

    static func resolveCategory(
        matching query: String,
        for type: TransactionType,
        in context: ModelContext
    ) -> CategoryLookupResult {
        guard type.isPersonalTransaction else { return .notFound }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notFound }

        let targetKind: CategoryKind = type == .income ? .income : .expense
        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []

        func matchesQuery(_ category: Category) -> Bool {
            if let uuid = UUID(uuidString: trimmed), category.id == uuid {
                return true
            }
            return category.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }

        let activeCompatible = categories.filter {
            !$0.isArchived && ($0.kind == targetKind || $0.kind == .both)
        }
        if let activeMatch = activeCompatible.first(where: matchesQuery) {
            return .matched(activeMatch)
        }

        if let archivedMatch = categories.first(where: { $0.isArchived && matchesQuery($0) }) {
            return .archived(archivedMatch)
        }

        if let incompatibleMatch = categories.first(where: { !$0.isArchived && matchesQuery($0) }) {
            return .incompatible(incompatibleMatch)
        }

        return .notFound
    }

    static func findCategory(matching query: String, for type: TransactionType, in context: ModelContext) -> Category? {
        if case .matched(let category) = resolveCategory(matching: query, for: type, in: context) {
            return category
        }
        return nil
    }

    static func findFriend(id: UUID, in context: ModelContext) -> Friend? {
        let descriptor = FetchDescriptor<Friend>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(descriptor))?.first
    }

    nonisolated static func sanitizeNote(_ raw: String?) -> String {
        guard let raw else { return "" }
        let filteredScalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == " " }
        let cleaned = String(String.UnicodeScalarView(filteredScalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(200))
    }
}
