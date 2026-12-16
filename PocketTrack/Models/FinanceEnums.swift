//
//  FinanceEnums.swift
//  PocketTrack
//

import Foundation

/// Defines the four core transaction types supported by PocketTrack.
enum TransactionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case expense = "expense"
    case income = "income"
    case friendPayment = "friend_payment"
    case friendRepayment = "friend_repayment"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .expense:
            return "Expense"
        case .income:
            return "Income"
        case .friendPayment:
            return "Friend Payment"
        case .friendRepayment:
            return "Friend Repayment"
        }
    }

    nonisolated var systemImage: String {
        switch self {
        case .expense:
            return "arrow.up.right.circle.fill"
        case .income:
            return "arrow.down.left.circle.fill"
        case .friendPayment:
            return "person.crop.circle.badge.minus"
        case .friendRepayment:
            return "person.crop.circle.badge.checkmark"
        }
    }

    /// Personal expenses and income affect personal spending/earning totals.
    /// Friend payments and repayments are kept separate to prevent double counting.
    nonisolated var isPersonalTransaction: Bool {
        switch self {
        case .expense, .income:
            return true
        case .friendPayment, .friendRepayment:
            return false
        }
    }

    /// Indicates whether the transaction involves a friend ledger relationship.
    nonisolated var isFriendTransaction: Bool {
        !isPersonalTransaction
    }
}

/// Supported payment rails for offline-first Indian personal finance tracking.
enum PaymentMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case upi = "upi"
    case cash = "cash"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .upi:
            return "UPI"
        case .cash:
            return "Cash"
        }
    }

    nonisolated var systemImage: String {
        switch self {
        case .upi:
            return "qrcode"
        case .cash:
            return "banknote"
        }
    }
}

/// Distinguishes whether a category applies to expenses, income, or both.
enum CategoryKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case expense = "expense"
    case income = "income"
    case both = "both"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .expense:
            return "Expense"
        case .income:
            return "Income"
        case .both:
            return "Both"
        }
    }
}

/// Direction of a friend ledger entry relative to the user's net receivable.
/// Positive entries increase what the friend owes the user; negative entries decrease it.
enum FriendLedgerEntryKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// User paid for or lent money to the friend (+balance: friend owes me).
    case receivable = "receivable"
    /// Friend paid for or lent money to the user (-balance: I owe friend).
    case payable = "payable"
    /// Friend repaid the user (-balance: reduces what friend owes me).
    case repaymentFromFriend = "repayment_from_friend"
    /// User repaid the friend (+balance: reduces what I owe friend).
    case repaymentToFriend = "repayment_to_friend"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .receivable:
            return "Friend Owes Me"
        case .payable:
            return "I Owe Friend"
        case .repaymentFromFriend:
            return "Friend Repaid Me"
        case .repaymentToFriend:
            return "I Repaid Friend"
        }
    }

    /// Multiplier applied to the positive entry amount when summing ledger balance.
    var balanceSign: Decimal {
        switch self {
        case .receivable, .repaymentToFriend:
            return 1
        case .payable, .repaymentFromFriend:
            return -1
        }
    }
}

/// Semantic summary state for a friend's net balance.
enum FriendBalanceStatus: Sendable {
    case friendOwesMe
    case iOweFriend
    case settled

    init(balance: Decimal) {
        if balance > 0 {
            self = .friendOwesMe
        } else if balance < 0 {
            self = .iOweFriend
        } else {
            self = .settled
        }
    }
}
