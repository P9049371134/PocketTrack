//
//  FriendLedgerEntryFormViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class FriendLedgerEntryFormViewModel {
    let editingEntry: FriendLedgerEntry?
    let isFriendLocked: Bool
    private let smartFriendID: UUID?

    var selectedFriend: Friend?
    var selectedKind: FriendLedgerEntryKind
    var selectedPaymentMethod: PaymentMethod
    var amountText: String = "" {
        didSet {
            let sanitized = DecimalAmountParser.sanitizeInput(amountText)
            if sanitized != amountText {
                amountText = sanitized
            }
            if hasAttemptedSave {
                validateInputs()
            } else {
                validationMessage = nil
            }
        }
    }
    var note: String = ""
    var date: Date = .now
    var allowExcessAsAdvance: Bool = false

    struct CommitOutcome: Equatable, Sendable {
        let didSettleBalance: Bool
        let friendID: UUID
        let friendName: String
    }

    var validationMessage: String?
    var saveErrorMessage: String?
    private(set) var isSaving = false
    private(set) var hasSaved = false
    private(set) var lastCommitOutcome: CommitOutcome?
    private var hasAttemptedSave = false

    var isEditing: Bool {
        editingEntry != nil
    }

    var navigationTitle: String {
        if isEditing {
            return "Edit Ledger Entry"
        }
        switch selectedKind {
        case .receivable, .payable:
            return "Add Friend Payment"
        case .repaymentFromFriend, .repaymentToFriend:
            return "Record Repayment"
        }
    }

    var saveButtonTitle: String {
        isEditing ? "Save Changes" : "Save Entry"
    }

    var parsedAmount: Decimal? {
        if case .success(let decimal) = DecimalAmountParser.parse(amountText) {
            return decimal
        }
        return nil
    }

    /// Baseline friend balance before applying this entry (or without the existing entry when editing).
    var baselineBalance: Decimal {
        guard let friend = selectedFriend else { return .zero }
        return FriendLedgerService.baselineBalance(for: friend, excluding: editingEntry)
    }

    /// Outstanding debt relevant when `selectedKind` is a repayment.
    var applicableOutstandingDebt: Decimal? {
        switch selectedKind {
        case .repaymentFromFriend:
            return max(Decimal.zero, baselineBalance)
        case .repaymentToFriend:
            return max(Decimal.zero, -baselineBalance)
        case .receivable, .payable:
            return nil
        }
    }

    var isRepaymentExceedingDebt: Bool {
        guard let amount = parsedAmount, let outstanding = applicableOutstandingDebt else {
            return false
        }
        return amount > outstanding
    }

    init(
        preselectedFriend: Friend? = nil,
        defaultKind: FriendLedgerEntryKind = .receivable,
        editingEntry: FriendLedgerEntry? = nil,
        smartDraft: SmartFriendLedgerDraft? = nil,
        lockFriendSelection: Bool = false
    ) {
        self.editingEntry = editingEntry
        self.isFriendLocked = lockFriendSelection
        self.smartFriendID = smartDraft?.friendID

        if let entry = editingEntry {
            self.selectedFriend = entry.friend ?? preselectedFriend
            self.selectedKind = entry.kind
            self.selectedPaymentMethod = entry.paymentMethod
            self.amountText = DecimalAmountParser.editableString(from: entry.amount)
            self.note = entry.note
            self.date = entry.date
        } else if let smartDraft {
            self.selectedFriend = preselectedFriend
            self.selectedKind = smartDraft.ledgerKind
            self.selectedPaymentMethod = smartDraft.paymentMethod
            self.amountText = DecimalAmountParser.editableString(from: smartDraft.amount)
            self.note = smartDraft.note
            self.date = smartDraft.date
            self.allowExcessAsAdvance = smartDraft.allowExcessAsAdvance
        } else {
            self.selectedFriend = preselectedFriend
            self.selectedKind = defaultKind
            self.selectedPaymentMethod = .upi
        }
    }

    func fillOutstandingDebt() {
        guard let outstanding = applicableOutstandingDebt, outstanding > .zero else { return }
        amountText = DecimalAmountParser.editableString(from: outstanding)
    }

    func syncDefaultFriendIfNeeded(from friends: [Friend]) {
        if let smartFriendID,
           selectedFriend == nil,
           let matched = friends.first(where: { $0.id == smartFriendID }) {
            selectedFriend = matched
            return
        }
        if selectedFriend == nil {
            selectedFriend = friends.first
        }
    }

    @discardableResult
    private func validateInputs() -> (friend: Friend, amount: Decimal)? {
        guard let friend = selectedFriend else {
            validationMessage = FriendLedgerService.LedgerError.missingFriend.localizedDescription
            return nil
        }

        switch DecimalAmountParser.parse(amountText) {
        case .failure(let error):
            validationMessage = error.localizedDescription
            return nil
        case .success(let amount):
            if let ledgerError = FriendLedgerService.validateRepayment(
                amount: amount,
                kind: selectedKind,
                baselineBalance: baselineBalance,
                allowExcessAsAdvance: allowExcessAsAdvance
            ) {
                validationMessage = ledgerError.localizedDescription
                return nil
            }
            validationMessage = nil
            return (friend, amount)
        }
    }

    func save(in modelContext: ModelContext) -> Bool {
        guard !isSaving, !hasSaved else { return false }
        hasAttemptedSave = true
        saveErrorMessage = nil

        guard let (friend, amount) = validateInputs() else {
            return false
        }

        let priorOutstanding = LedgerCalculator.roundDecimal(baselineBalance)
        let isRepayment = selectedKind == .repaymentFromFriend || selectedKind == .repaymentToFriend

        isSaving = true
        defer { isSaving = false }

        do {
            if let existing = editingEntry {
                try FriendLedgerService.updateEntry(
                    existing,
                    friend: friend,
                    amount: amount,
                    kind: selectedKind,
                    paymentMethod: selectedPaymentMethod,
                    note: note,
                    date: date,
                    allowExcessAsAdvance: allowExcessAsAdvance,
                    in: modelContext
                )
            } else {
                try FriendLedgerService.addEntry(
                    for: friend,
                    amount: amount,
                    kind: selectedKind,
                    paymentMethod: selectedPaymentMethod,
                    note: note,
                    date: date,
                    allowExcessAsAdvance: allowExcessAsAdvance,
                    in: modelContext
                )
            }
            let resultingBalance = LedgerCalculator.roundDecimal(friend.balance)
            let didSettle = isRepayment && priorOutstanding != .zero && resultingBalance == .zero
            hasSaved = true
            lastCommitOutcome = CommitOutcome(
                didSettleBalance: didSettle,
                friendID: friend.id,
                friendName: friend.name
            )
            return true
        } catch let ledgerError as FriendLedgerService.LedgerError {
            validationMessage = ledgerError.localizedDescription
            return false
        } catch {
            saveErrorMessage = "Unable to save ledger entry. Please try again."
            return false
        }
    }

    func delete(in modelContext: ModelContext) -> Bool {
        guard let existing = editingEntry, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }

        do {
            try FriendLedgerService.deleteEntry(existing, in: modelContext)
            return true
        } catch {
            saveErrorMessage = "Unable to delete ledger entry. Please try again."
            return false
        }
    }
}
