//
//  FriendLedgerEntry.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Persisted ledger record tracking money owed to or by a friend.
/// Kept distinct from personal expenses to prevent double counting.
@Model
final class FriendLedgerEntry {
    @Attribute(.unique) var id: UUID
    var amount: Decimal
    var kindRawValue: String
    var paymentMethodRawValue: String = PaymentMethod.upi.rawValue
    var note: String
    var date: Date

    var friend: Friend?
    var linkedTransaction: Transaction?

    var kind: FriendLedgerEntryKind {
        get { FriendLedgerEntryKind(rawValue: kindRawValue) ?? .receivable }
        set { kindRawValue = newValue.rawValue }
    }

    var paymentMethod: PaymentMethod {
        get { PaymentMethod(rawValue: paymentMethodRawValue) ?? .upi }
        set { paymentMethodRawValue = newValue.rawValue }
    }

    /// Signed contribution to the friend's net balance.
    /// Positive increases what the friend owes; negative increases what the user owes.
    var signedAmount: Decimal {
        let magnitude = amount < 0 ? -amount : amount
        return magnitude * kind.balanceSign
    }

    /// Corresponding `TransactionType` used for the linked cashflow movement record.
    var linkedTransactionType: TransactionType {
        switch kind {
        case .receivable, .repaymentToFriend:
            return .friendPayment
        case .payable, .repaymentFromFriend:
            return .friendRepayment
        }
    }

    init(
        id: UUID = UUID(),
        amount: Decimal,
        kind: FriendLedgerEntryKind,
        paymentMethod: PaymentMethod = .upi,
        note: String = "",
        date: Date = .now,
        friend: Friend? = nil,
        linkedTransaction: Transaction? = nil
    ) {
        self.id = id
        self.amount = amount
        self.kindRawValue = kind.rawValue
        self.paymentMethodRawValue = paymentMethod.rawValue
        self.note = note
        self.date = date
        self.friend = friend
        self.linkedTransaction = linkedTransaction
    }
}
