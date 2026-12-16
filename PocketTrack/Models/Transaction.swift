//
//  Transaction.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Persisted financial transaction supporting personal cashflow and friend-related cash movements.
@Model
final class Transaction {
    @Attribute(.unique) var id: UUID
    var amount: Decimal
    var typeRawValue: String
    var paymentMethodRawValue: String
    var category: Category?
    var note: String
    var date: Date
    var friend: Friend?
    var receiptPhotoFilename: String? = nil

    @Relationship(deleteRule: .cascade, inverse: \FriendLedgerEntry.linkedTransaction)
    var ledgerEntry: FriendLedgerEntry?

    var type: TransactionType {
        get { TransactionType(rawValue: typeRawValue) ?? .expense }
        set { typeRawValue = newValue.rawValue }
    }

    var paymentMethod: PaymentMethod {
        get { PaymentMethod(rawValue: paymentMethodRawValue) ?? .upi }
        set { paymentMethodRawValue = newValue.rawValue }
    }

    /// True only for personal expenses and personal income; excludes friend receivables/repayments.
    var isPersonalCashflow: Bool {
        type.isPersonalTransaction
    }

    init(
        id: UUID = UUID(),
        amount: Decimal,
        type: TransactionType,
        paymentMethod: PaymentMethod,
        category: Category? = nil,
        note: String = "",
        date: Date = .now,
        friend: Friend? = nil,
        receiptPhotoFilename: String? = nil
    ) {
        self.id = id
        self.amount = amount
        self.typeRawValue = type.rawValue
        self.paymentMethodRawValue = paymentMethod.rawValue
        self.category = category
        self.note = note
        self.date = date
        self.friend = friend
        self.receiptPhotoFilename = type == .expense ? receiptPhotoFilename : nil
    }
}
