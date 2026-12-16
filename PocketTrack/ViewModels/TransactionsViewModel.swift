//
//  TransactionsViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class TransactionsViewModel {
    enum TypeFilter: String, CaseIterable, Identifiable, Sendable {
        case all
        case expense
        case income

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .all: return "All"
            case .expense: return "Expense"
            case .income: return "Income"
            }
        }
    }

    var selectedTypeFilter: TypeFilter = .all
    var selectedPaymentFilter: PaymentMethod?
    var selectedPeriodPreset: TransactionPeriodFilterPreset = .all
    var searchText: String = ""

    var showTodayOnly: Bool {
        get { selectedPeriodPreset == .today }
        set { selectedPeriodPreset = newValue ? .today : .all }
    }

    var deleteErrorMessage: String?
    private(set) var failedDeleteTransaction: Transaction?
    private(set) var isDeleting = false

    private let persistenceOperations: PersistenceContextOperations
    private let onPostCommit: @MainActor (ModelContext) -> Void

    init(
        persistenceOperations: PersistenceContextOperations = .live,
        onPostCommit: @escaping @MainActor (ModelContext) -> Void = { ctx in
            WidgetSnapshotService.scheduleRefresh(in: ctx)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: ctx)
        }
    ) {
        self.persistenceOperations = persistenceOperations
        self.onPostCommit = onPostCommit
    }

    var hasActiveFilters: Bool {
        selectedTypeFilter != .all || selectedPaymentFilter != nil || selectedPeriodPreset != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func resetFilters() {
        selectedTypeFilter = .all
        selectedPaymentFilter = nil
        selectedPeriodPreset = .all
        searchText = ""
    }

    func filteredTransactions(from transactions: [Transaction], calendar: Calendar = .current, referenceDate: Date = .now) -> [Transaction] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldCheckNumeric = !query.isEmpty && (query.contains("₹") || query.contains { $0.isASCII && $0.isNumber })

        return transactions
            .filter { transaction in
                switch selectedPeriodPreset {
                case .all:
                    break
                case .today:
                    guard calendar.isDate(transaction.date, inSameDayAs: referenceDate) else { return false }
                case .month:
                    guard calendar.isDate(transaction.date, equalTo: referenceDate, toGranularity: .month) else { return false }
                }
                switch selectedTypeFilter {
                case .all:
                    break
                case .expense:
                    guard transaction.type == .expense else { return false }
                case .income:
                    guard transaction.type == .income else { return false }
                }

                if let selectedPaymentFilter, transaction.paymentMethod != selectedPaymentFilter {
                    return false
                }

                if !query.isEmpty {
                    return matchesSearch(transaction, query: query, includeNumeric: shouldCheckNumeric)
                }

                return true
            }
            .sorted { $0.date > $1.date }
    }

    @discardableResult
    func delete(
        _ transaction: Transaction,
        in modelContext: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared,
        operations: PersistenceContextOperations? = nil,
        postCommit: (@MainActor (ModelContext) -> Void)? = nil
    ) -> Bool {
        guard !isDeleting else { return false }
        isDeleting = true
        defer { isDeleting = false }

        deleteErrorMessage = nil
        failedDeleteTransaction = nil

        let effectiveOperations = operations ?? persistenceOperations
        let effectivePostCommit = postCommit ?? onPostCommit

        if let linkedLedgerEntry = transaction.ledgerEntry {
            do {
                try FriendLedgerService.deleteEntry(
                    linkedLedgerEntry,
                    in: modelContext,
                    attachmentStorage: attachmentStorage,
                    operations: effectiveOperations
                )
                return true
            } catch {
                deleteErrorMessage = "The transaction could not be deleted."
                failedDeleteTransaction = transaction
                return false
            }
        }

        let receiptFilename = transaction.receiptPhotoFilename
        do {
            try PersistenceRecovery.deleteTransaction(
                transaction,
                in: modelContext,
                operations: effectiveOperations
            )
            attachmentStorage.deleteFileIfUnreferenced(
                receiptFilename,
                in: modelContext,
                operations: effectiveOperations
            )
            effectivePostCommit(modelContext)
            return true
        } catch {
            deleteErrorMessage = "The transaction could not be deleted."
            failedDeleteTransaction = transaction
            return false
        }
    }

    @discardableResult
    func retryFailedDelete(
        in modelContext: ModelContext,
        attachmentStorage: AttachmentStorageService = .shared
    ) -> Bool {
        guard let target = failedDeleteTransaction else { return false }
        return delete(target, in: modelContext, attachmentStorage: attachmentStorage)
    }

    func clearDeleteError() {
        deleteErrorMessage = nil
        failedDeleteTransaction = nil
    }

    private func matchesSearch(_ transaction: Transaction, query: String, includeNumeric: Bool) -> Bool {
        if transaction.note.localizedCaseInsensitiveContains(query)
            || (transaction.category?.name.localizedCaseInsensitiveContains(query) ?? false)
            || transaction.type.displayName.localizedCaseInsensitiveContains(query)
            || transaction.paymentMethod.displayName.localizedCaseInsensitiveContains(query)
            || (transaction.friend?.name.localizedCaseInsensitiveContains(query) ?? false) {
            return true
        }

        guard includeNumeric else { return false }
        let formattedAmount = INRFormatter.string(from: transaction.amount)
        let plainAmount = DecimalAmountParser.editableString(from: transaction.amount)
        return formattedAmount.localizedCaseInsensitiveContains(query)
            || plainAmount.localizedCaseInsensitiveContains(query)
    }
}
