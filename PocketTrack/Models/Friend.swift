//
//  Friend.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Persisted friend contact whose receivable/payable balance is derived from ledger entries.
@Model
final class Friend {
    @Attribute(.unique) var id: UUID
    var name: String
    var phoneNumber: String?
    var note: String
    var createdAt: Date
    var profilePhotoFilename: String? = nil

    @Relationship(deleteRule: .cascade, inverse: \FriendLedgerEntry.friend)
    var ledgerEntries: [FriendLedgerEntry] = []

    @Relationship(deleteRule: .nullify, inverse: \Transaction.friend)
    var transactions: [Transaction] = []

    init(
        id: UUID = UUID(),
        name: String,
        phoneNumber: String? = nil,
        note: String = "",
        createdAt: Date = .now,
        profilePhotoFilename: String? = nil
    ) {
        self.id = id
        self.name = name
        self.phoneNumber = phoneNumber
        self.note = note
        self.createdAt = createdAt
        self.profilePhotoFilename = profilePhotoFilename
    }

    /// Net balance derived exclusively from ledger entries.
    /// Positive means the friend owes the user; negative means the user owes the friend.
    var balance: Decimal {
        ledgerEntries.reduce(Decimal.zero) { partialResult, entry in
            partialResult + entry.signedAmount
        }
    }

    var balanceStatus: FriendBalanceStatus {
        FriendBalanceStatus(balance: balance)
    }

    var sortedLedgerEntries: [FriendLedgerEntry] {
        ledgerEntries.sorted { $0.date > $1.date }
    }

    /// Total amount paid by the user on behalf of this friend (`.receivable` entries).
    var totalPaidForFriend: Decimal {
        ledgerEntries
            .filter { $0.kind == .receivable }
            .reduce(Decimal.zero) { $0 + $1.amount }
    }

    /// Total amount the friend has returned to the user (`.repaymentFromFriend` entries).
    var totalReturnedByFriend: Decimal {
        ledgerEntries
            .filter { $0.kind == .repaymentFromFriend }
            .reduce(Decimal.zero) { $0 + $1.amount }
    }

    /// Total amount borrowed from / paid by this friend (`.payable` entries).
    var totalBorrowedFromFriend: Decimal {
        ledgerEntries
            .filter { $0.kind == .payable }
            .reduce(Decimal.zero) { $0 + $1.amount }
    }

    /// Total amount repaid by the user to this friend (`.repaymentToFriend` entries).
    var totalRepaidToFriend: Decimal {
        ledgerEntries
            .filter { $0.kind == .repaymentToFriend }
            .reduce(Decimal.zero) { $0 + $1.amount }
    }

    /// Current net amount the user owes this friend (`0` when settled or friend owes user).
    var amountIOweFriend: Decimal {
        balance < .zero ? -balance : .zero
    }
}
