//
//  SmartTransactionDraft.swift
//  PocketTrack
//
//  Immutable non-persistent value types for Smart Add natural-language parsing,
//  field-level confidence/status indicators, friend resolution, and validated form handoffs.
//

import Foundation

/// Heuristic field status shown in Smart Add Review (distinct from ML probabilities).
nonisolated enum SmartFieldStatus: String, Sendable, Equatable {
    case detected
    case suggested
    case defaulted
    case missing
    case ambiguous
    case unsupported

    var badgeTitle: String {
        switch self {
        case .detected: return "Detected"
        case .suggested: return "Suggested"
        case .defaulted: return "Default"
        case .missing: return "Missing"
        case .ambiguous: return "Ambiguous"
        case .unsupported: return "Unsupported"
        }
    }
}

/// Generic extracted field container with heuristic status and optional reason/source snippet.
nonisolated struct SmartField<Value: Sendable & Equatable>: Sendable, Equatable {
    let value: Value?
    let status: SmartFieldStatus
    let sourceText: String?
    let reason: String?

    init(
        value: Value?,
        status: SmartFieldStatus,
        sourceText: String? = nil,
        reason: String? = nil
    ) {
        self.value = value
        self.status = status
        self.sourceText = sourceText
        self.reason = reason
    }
}

/// Supported transaction operations recognized by Smart Add across personal and friend-ledger flows.
nonisolated enum SmartTransactionOperation: String, CaseIterable, Identifiable, Sendable, Equatable {
    case expense
    case income
    case friendReceivable
    case friendPayable
    case friendRepaymentFromFriend
    case friendRepaymentToFriend

    var id: String { rawValue }

    var isPersonalTransaction: Bool {
        switch self {
        case .expense, .income:
            return true
        case .friendReceivable, .friendPayable, .friendRepaymentFromFriend, .friendRepaymentToFriend:
            return false
        }
    }

    var personalTransactionType: TransactionType? {
        switch self {
        case .expense: return .expense
        case .income: return .income
        case .friendReceivable, .friendPayable, .friendRepaymentFromFriend, .friendRepaymentToFriend:
            return nil
        }
    }

    var friendLedgerKind: FriendLedgerEntryKind? {
        switch self {
        case .friendReceivable: return .receivable
        case .friendPayable: return .payable
        case .friendRepaymentFromFriend: return .repaymentFromFriend
        case .friendRepaymentToFriend: return .repaymentToFriend
        case .expense, .income:
            return nil
        }
    }

    var quickAddType: TransactionType {
        switch self {
        case .expense: return .expense
        case .income: return .income
        case .friendReceivable, .friendPayable: return .friendPayment
        case .friendRepaymentFromFriend, .friendRepaymentToFriend: return .friendRepayment
        }
    }

    var displayName: String {
        switch self {
        case .expense: return "Expense"
        case .income: return "Income"
        case .friendReceivable: return "Lent / Paid for Friend"
        case .friendPayable: return "Borrowed from Friend"
        case .friendRepaymentFromFriend: return "Friend Repaid Me"
        case .friendRepaymentToFriend: return "I Repaid Friend"
        }
    }

    var systemImage: String {
        switch self {
        case .expense: return TransactionType.expense.systemImage
        case .income: return TransactionType.income.systemImage
        case .friendReceivable, .friendPayable: return TransactionType.friendPayment.systemImage
        case .friendRepaymentFromFriend, .friendRepaymentToFriend: return TransactionType.friendRepayment.systemImage
        }
    }
}

/// Lightweight Sendable projection of a persisted `Friend` for off-actor parsing and matching.
nonisolated struct SmartFriendCandidateInput: Identifiable, Sendable, Equatable {
    let id: UUID
    let name: String
    let balance: Decimal
}

/// Candidate monetary amount detected from natural-language text.
nonisolated struct SmartAmountCandidate: Identifiable, Sendable, Equatable {
    let id: UUID
    let amount: Decimal
    let rawText: String
    let score: Int

    init(
        id: UUID = UUID(),
        amount: Decimal,
        rawText: String,
        score: Int
    ) {
        self.id = id
        self.amount = amount
        self.rawText = rawText
        self.score = score
    }
}

/// Candidate date resolved from natural-language expressions (e.g., ambiguous `kal`).
nonisolated struct SmartDateCandidate: Identifiable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let label: String

    init(
        id: UUID = UUID(),
        date: Date,
        label: String
    ) {
        self.id = id
        self.date = date
        self.label = label
    }
}

/// Payment rail resolution separating supported UPI/Cash, unspecified, and unsupported rails.
nonisolated struct SmartPaymentResolution: Sendable, Equatable {
    let method: PaymentMethod?
    let status: SmartFieldStatus
    let detectedLabel: String?
    let unsupportedMethodName: String?
}

/// Friend lookup resolution against persisted SwiftData `Friend` records.
nonisolated struct SmartFriendResolution: Sendable, Equatable {
    let status: SmartFieldStatus
    let matchedFriend: SmartFriendCandidateInput?
    let candidates: [SmartFriendCandidateInput]
    let rawExtractedName: String?

    var hasAnyResolutionNeed: Bool {
        status == .missing || status == .ambiguous
    }
}

/// Complete deterministic parse output produced by `NaturalLanguageDraftParser`.
nonisolated struct SmartParseResult: Sendable, Equatable {
    let originalInput: String
    let operation: SmartField<SmartTransactionOperation>
    let ambiguousOperationOptions: [SmartTransactionOperation]
    let amount: SmartField<Decimal>
    let amountCandidates: [SmartAmountCandidate]
    let purposeNote: SmartField<String>
    let categorySuggestions: CategorySuggestionResult
    let categoryStatus: SmartFieldStatus
    let payment: SmartPaymentResolution
    let date: SmartField<Date>
    let hasExplicitTime: Bool
    let dateCandidates: [SmartDateCandidate]
    let friendResolution: SmartFriendResolution
    let warnings: [String]
    let missingRequiredFields: [String]
    let hasMultipleTransactionsSignal: Bool
    let isFutureDate: Bool
}

/// Deep link or Siri launch payload for opening `SmartAddView` prefilled without auto-saving.
struct SmartAddLaunchRequest: Identifiable, Sendable, Equatable {
    let id: UUID
    let initialText: String
    let warningMessage: String?

    init(
        id: UUID = UUID(),
        initialText: String = "",
        warningMessage: String? = nil
    ) {
        self.id = id
        self.initialText = initialText
        self.warningMessage = warningMessage
    }
}

/// Confirmed personal expense/income draft handed off to `TransactionFormView`.
nonisolated struct SmartPersonalTransactionDraft: Identifiable, Sendable, Equatable {
    let id: UUID
    let type: TransactionType
    let amount: Decimal
    let paymentMethod: PaymentMethod
    let categoryID: UUID?
    let note: String
    let date: Date
    let warnings: [String]

    init(
        id: UUID = UUID(),
        type: TransactionType,
        amount: Decimal,
        paymentMethod: PaymentMethod,
        categoryID: UUID?,
        note: String,
        date: Date,
        warnings: [String] = []
    ) {
        self.id = id
        self.type = type
        self.amount = amount
        self.paymentMethod = paymentMethod
        self.categoryID = categoryID
        self.note = note
        self.date = date
        self.warnings = warnings
    }
}

/// Confirmed friend ledger draft handed off to `FriendLedgerEntryFormView`.
nonisolated struct SmartFriendLedgerDraft: Identifiable, Sendable, Equatable {
    let id: UUID
    let friendID: UUID
    let ledgerKind: FriendLedgerEntryKind
    let amount: Decimal
    let paymentMethod: PaymentMethod
    let note: String
    let date: Date
    let allowExcessAsAdvance: Bool
    let warnings: [String]

    init(
        id: UUID = UUID(),
        friendID: UUID,
        ledgerKind: FriendLedgerEntryKind,
        amount: Decimal,
        paymentMethod: PaymentMethod,
        note: String,
        date: Date,
        allowExcessAsAdvance: Bool = false,
        warnings: [String] = []
    ) {
        self.id = id
        self.friendID = friendID
        self.ledgerKind = ledgerKind
        self.amount = amount
        self.paymentMethod = paymentMethod
        self.note = note
        self.date = date
        self.allowExcessAsAdvance = allowExcessAsAdvance
        self.warnings = warnings
    }
}

/// Unified wrapper identifying which downstream native form should present a reviewed Smart Add draft.
nonisolated enum SmartAddConfirmedDraft: Identifiable, Sendable, Equatable {
    case personal(SmartPersonalTransactionDraft)
    case friendLedger(SmartFriendLedgerDraft)

    var id: UUID {
        switch self {
        case .personal(let draft): return draft.id
        case .friendLedger(let draft): return draft.id
        }
    }

    var quickAddOperation: SmartTransactionOperation {
        switch self {
        case .personal(let draft):
            return draft.type == .income ? .income : .expense
        case .friendLedger(let draft):
            switch draft.ledgerKind {
            case .receivable: return .friendReceivable
            case .payable: return .friendPayable
            case .repaymentFromFriend: return .friendRepaymentFromFriend
            case .repaymentToFriend: return .friendRepaymentToFriend
            }
        }
    }
}
