//
//  GlobalSearchViewModel.swift
//  PocketTrack
//

import Foundation
import Observation

@Observable
final class GlobalSearchViewModel {
    struct SearchResults {
        let friends: [Friend]
        let transactions: [Transaction]
        let ledgerEntries: [FriendLedgerEntry]
        let categories: [Category]
        let budgets: [Budget]

        static let empty = SearchResults(
            friends: [],
            transactions: [],
            ledgerEntries: [],
            categories: [],
            budgets: []
        )

        var isEmpty: Bool {
            friends.isEmpty && transactions.isEmpty && ledgerEntries.isEmpty && categories.isEmpty && budgets.isEmpty
        }

        var totalCount: Int {
            friends.count + transactions.count + ledgerEntries.count + categories.count + budgets.count
        }
    }

    var query: String = ""

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isQueryEmpty: Bool {
        trimmedQuery.isEmpty
    }

    func clearSearch() {
        query = ""
    }

    func search(
        friends: [Friend],
        transactions: [Transaction],
        ledgerEntries: [FriendLedgerEntry],
        categories: [Category],
        budgets: [Budget]
    ) -> SearchResults {
        let term = trimmedQuery
        guard !term.isEmpty else { return .empty }

        let shouldMatchNumeric = term.rangeOfCharacter(from: .decimalDigits) != nil || term.contains("₹")
        let queryHasCurrencyFormatting = term.contains(",")
            || term.contains("₹")
            || term.contains("+")
            || term.contains("-")
            || term.contains("−")

        let matchingFriends = friends
            .filter { friend in
                if matchesText(friend.name, query: term) ||
                    matchesText(friend.phoneNumber, query: term) ||
                    matchesText(friend.note, query: term) {
                    return true
                }
                if shouldMatchNumeric {
                    return matchesAmount(
                        friend.balance,
                        query: term,
                        signed: friend.balance != .zero,
                        allowFormattedCheck: queryHasCurrencyFormatting
                    )
                }
                return false
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let matchingTransactions = transactions
            .filter { tx in
                guard tx.isPersonalCashflow else { return false }
                if matchesText(tx.note, query: term) ||
                    matchesText(tx.category?.name, query: term) ||
                    matchesText(tx.type.displayName, query: term) ||
                    matchesText(tx.paymentMethod.displayName, query: term) {
                    return true
                }
                if shouldMatchNumeric {
                    return matchesAmount(
                        tx.amount,
                        query: term,
                        allowFormattedCheck: queryHasCurrencyFormatting
                    )
                }
                return false
            }
            .sorted { $0.date > $1.date }

        let matchingLedgerEntries = ledgerEntries
            .filter { entry in
                if matchesText(entry.note, query: term) ||
                    matchesText(entry.friend?.name, query: term) ||
                    matchesText(entry.kind.displayName, query: term) ||
                    matchesText(entry.paymentMethod.displayName, query: term) {
                    return true
                }
                if shouldMatchNumeric {
                    return matchesAmount(
                        entry.amount,
                        query: term,
                        allowFormattedCheck: queryHasCurrencyFormatting
                    )
                }
                return false
            }
            .sorted { $0.date > $1.date }

        let matchingCategories = categories
            .filter { category in
                matchesText(category.name, query: term) ||
                matchesText(category.kind.displayName, query: term)
            }
            .sorted { $0.sortOrder < $1.sortOrder }

        let matchingBudgets = budgets
            .filter { budget in
                let title = budget.kind == .overall ? "Overall Monthly Budget" : (budget.category?.name ?? "Category Budget")
                if matchesText(title, query: term) ||
                    matchesText(budget.kind.displayName, query: term) ||
                    matchesText(budget.startDate.formatted(.dateTime.month(.wide).year()), query: term) {
                    return true
                }
                if shouldMatchNumeric {
                    return matchesAmount(
                        budget.amount,
                        query: term,
                        allowFormattedCheck: queryHasCurrencyFormatting
                    )
                }
                return false
            }
            .sorted { $0.startDate > $1.startDate }

        return SearchResults(
            friends: matchingFriends,
            transactions: matchingTransactions,
            ledgerEntries: matchingLedgerEntries,
            categories: matchingCategories,
            budgets: matchingBudgets
        )
    }

    private func matchesText(_ candidate: String?, query: String) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        return candidate.localizedCaseInsensitiveContains(query)
    }

    private func matchesAmount(
        _ amount: Decimal,
        query: String,
        signed: Bool = false,
        allowFormattedCheck: Bool
    ) -> Bool {
        let plain = DecimalAmountParser.editableString(from: amount)
        if plain.localizedCaseInsensitiveContains(query) {
            return true
        }
        guard allowFormattedCheck else { return false }
        let formatted = INRFormatter.string(from: amount, signed: signed)
        return formatted.localizedCaseInsensitiveContains(query)
    }
}
