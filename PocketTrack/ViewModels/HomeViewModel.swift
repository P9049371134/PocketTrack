//
//  HomeViewModel.swift
//  PocketTrack
//

import Foundation
import Observation

@Observable
final class HomeViewModel {
    func personalSummary(for transactions: [Transaction], referenceDate: Date = .now) -> PersonalFinancialSummary {
        LedgerCalculator.personalSummary(from: transactions, referenceDate: referenceDate)
    }

    func friendSummary(for friends: [Friend]) -> FriendLedgerSummary {
        LedgerCalculator.friendSummary(from: friends)
    }

    func recentTransactions(from transactions: [Transaction], limit: Int = 5) -> [Transaction] {
        guard limit > 0, !transactions.isEmpty else { return [] }
        // Fast path: `@Query(sort: \Transaction.date, order: .reverse)` is already descending.
        var isAlreadyDescending = true
        for index in 1..<transactions.count {
            if transactions[index - 1].date < transactions[index].date {
                isAlreadyDescending = false
                break
            }
        }
        if isAlreadyDescending {
            return Array(transactions.prefix(limit))
        }
        return Array(transactions.sorted { $0.date > $1.date }.prefix(limit))
    }
}
