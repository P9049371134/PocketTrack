//
//  FriendDetailView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct FriendDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Bindable var friend: Friend

    @State private var entrySheetConfig: EntrySheetConfig?
    @State private var isPresentingEditFriend = false
    @State private var entryPendingDelete: FriendLedgerEntry?
    @State private var showDeleteFriendConfirmation = false
    @State private var deleteBlockedMessage: String?
    @State private var deleteAlertTitle = "Cannot Delete Friend"
    @State private var failedEntryDelete: FriendLedgerEntry?
    @ScaledMetric(relativeTo: .largeTitle) private var heroBalanceSize: CGFloat = 30

    private struct EntrySheetConfig: Identifiable {
        let id = UUID()
        let defaultKind: FriendLedgerEntryKind
        let editingEntry: FriendLedgerEntry?
    }

    private var balanceStatusLabel: String {
        switch friend.balanceStatus {
        case .friendOwesMe:
            return "\(friend.name) owes you"
        case .iOweFriend:
            return "You owe \(friend.name)"
        case .settled:
            return "All settled"
        }
    }

    var body: some View {
        let entries = friend.sortedLedgerEntries

        ScrollView {
            VStack(spacing: 16) {
                balanceHeroCard
                actionButtonsRow
                breakdownCard
                ledgerHistoryCard(entries)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .animation(AppMotion.snappy(reduceMotion), value: entries.count)
            .animation(AppMotion.smooth(reduceMotion, duration: 0.24), value: friend.balance)
        }
        .background(AppTheme.screenBackground)
        .navigationTitle(friend.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        isPresentingEditFriend = true
                    } label: {
                        Label("Edit Friend", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        requestFriendDeletion()
                    } label: {
                        Label("Delete Friend", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $entrySheetConfig) { config in
            FriendLedgerEntryFormView(
                preselectedFriend: friend,
                defaultKind: config.defaultKind,
                editingEntry: config.editingEntry,
                lockFriendSelection: true
            )
        }
        .sheet(isPresented: $isPresentingEditFriend) {
            FriendFormView(friend: friend)
        }
        .confirmationDialog(
            "Delete this ledger entry?",
            isPresented: Binding(
                get: { entryPendingDelete != nil },
                set: { if !$0 { entryPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = entryPendingDelete {
                Button("Delete Entry", role: .destructive) {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        deleteEntry(target)
                        entryPendingDelete = nil
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                entryPendingDelete = nil
            }
        } message: {
            Text("This removes the ledger entry and its linked transaction, and updates \(friend.name)'s balance.")
        }
        .confirmationDialog(
            "Delete \(friend.name)?",
            isPresented: $showDeleteFriendConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Friend", role: .destructive) {
                do {
                    try FriendLedgerService.deleteFriend(friend, in: modelContext)
                    dismiss()
                } catch let error as FriendLedgerService.LedgerError {
                    deleteAlertTitle = "Cannot Delete Friend"
                    failedEntryDelete = nil
                    deleteBlockedMessage = error.localizedDescription
                } catch {
                    deleteAlertTitle = "Cannot Delete Friend"
                    failedEntryDelete = nil
                    deleteBlockedMessage = "Unable to delete friend."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = friend.ledgerEntries.count
            if count == 0 {
                Text("This friend has no ledger history and a ₹0 balance.")
            } else {
                Text("Balance is settled (₹0). Deleting will also remove \(count) settled ledger \(count == 1 ? "entry" : "entries") and linked transactions.")
            }
        }
        .alert(
            deleteAlertTitle,
            isPresented: Binding(
                get: { deleteBlockedMessage != nil },
                set: {
                    if !$0 {
                        deleteBlockedMessage = nil
                        failedEntryDelete = nil
                    }
                }
            )
        ) {
            if let retryTarget = failedEntryDelete {
                Button("Retry") {
                    failedEntryDelete = nil
                    deleteBlockedMessage = nil
                    deleteEntry(retryTarget)
                }
                Button("Cancel", role: .cancel) {
                    failedEntryDelete = nil
                    deleteBlockedMessage = nil
                }
            } else {
                Button("OK", role: .cancel) {
                    deleteBlockedMessage = nil
                }
            }
        } message: {
            Text(deleteBlockedMessage ?? "")
        }
    }

    private var balanceHeroCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    FriendAvatarView(
                        name: friend.name,
                        photoFilename: friend.profilePhotoFilename,
                        accentColor: AppTheme.balanceColor(for: friend.balance),
                        size: 68
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Outstanding Balance")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        AmountText(
                            amount: friend.balance,
                            signed: friend.balance != .zero,
                            font: .system(size: heroBalanceSize, weight: .bold, design: .rounded)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                        Text(balanceStatusLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.balanceColor(for: friend.balance))
                    }
                }

                if let phone = friend.phoneNumber, !phone.isEmpty {
                    Label(phone, systemImage: "phone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !friend.note.isEmpty {
                    Text(friend.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 12) {
            Button {
                entrySheetConfig = EntrySheetConfig(defaultKind: .receivable, editingEntry: nil)
            } label: {
                Label("Add Payment", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.positive)

            Button {
                let defaultRepaymentKind: FriendLedgerEntryKind = friend.balance < .zero ? .repaymentToFriend : .repaymentFromFriend
                entrySheetConfig = EntrySheetConfig(defaultKind: defaultRepaymentKind, editingEntry: nil)
            } label: {
                Label("Record Repayment", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accentColor)
        }
    }

    private var breakdownCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Ledger Summary")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                summaryMetricRow(
                    title: "Total I Paid for \(friend.name)",
                    amount: friend.totalPaidForFriend,
                    color: friend.totalPaidForFriend > .zero ? AppTheme.positive : AppTheme.neutral
                )
                Divider()
                summaryMetricRow(
                    title: "Total They Returned",
                    amount: friend.totalReturnedByFriend,
                    color: .primary
                )
                Divider()
                summaryMetricRow(
                    title: "Total I Owe \(friend.name)",
                    amount: friend.amountIOweFriend > .zero ? -friend.amountIOweFriend : .zero,
                    color: friend.amountIOweFriend > .zero ? AppTheme.negative : AppTheme.neutral
                )
            }
        }
    }

    private func summaryMetricRow(title: String, amount: Decimal, color: Color) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            AmountText(
                amount: amount,
                colorOverride: color,
                font: .subheadline.weight(.semibold)
            )
        }
    }

    private func ledgerHistoryCard(_ entries: [FriendLedgerEntry]) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Ledger History")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(entries.count) \(entries.count == 1 ? "entry" : "entries")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if entries.isEmpty {
                    ContentUnavailableView(
                        "No Ledger Entries",
                        systemImage: "doc.text",
                        description: Text("Use Add Payment or Record Repayment above to start tracking.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            entrySheetConfig = EntrySheetConfig(defaultKind: entry.kind, editingEntry: entry)
                        } label: {
                            ledgerEntryRow(entry)
                        }
                        .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
                        .accessibilityHint("Tap to edit or hold for delete options")
                        .contextMenu {
                            Button {
                                entrySheetConfig = EntrySheetConfig(defaultKind: entry.kind, editingEntry: entry)
                            } label: {
                                Label("Edit Entry", systemImage: "pencil")
                            }

                            Button(role: .destructive) {
                                entryPendingDelete = entry
                            } label: {
                                Label("Delete Entry", systemImage: "trash")
                            }
                        }

                        if entry.id != entries.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func ledgerEntryRow(_ entry: FriendLedgerEntry) -> some View {
        let signed = entry.signedAmount
        let semanticColor = signed >= .zero ? AppTheme.positive : AppTheme.negative
        let title = entry.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? entry.kind.displayName
            : entry.note

        return HStack(spacing: 12) {
            Text(signed >= .zero ? "+" : "−")
                .font(.headline.weight(.bold))
                .foregroundStyle(semanticColor)
                .frame(width: 34, height: 34)
                .background(Circle().fill(semanticColor.opacity(0.14)))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 5) {
                    Text(entry.kind.displayName)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("•")
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    PaymentMethodBadge(paymentMethod: entry.paymentMethod)
                        .layoutPriority(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                AmountText(
                    amount: signed,
                    signed: true,
                    colorOverride: semanticColor,
                    font: .subheadline.weight(.semibold)
                )
                .lineLimit(1)

                Text(entry.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.vertical, 4)
    }

    private func deleteEntry(_ entry: FriendLedgerEntry) {
        do {
            try FriendLedgerService.deleteEntry(entry, in: modelContext)
        } catch {
            deleteAlertTitle = "Delete Failed"
            failedEntryDelete = entry
            deleteBlockedMessage = "The transaction could not be deleted."
        }
    }

    private func requestFriendDeletion() {
        deleteAlertTitle = "Cannot Delete Friend"
        failedEntryDelete = nil
        if friend.balance != .zero {
            deleteBlockedMessage = FriendLedgerService.LedgerError
                .cannotDeleteFriendWithBalance(balance: friend.balance)
                .localizedDescription
        } else {
            showDeleteFriendConfirmation = true
        }
    }
}

#Preview {
    NavigationStack {
        FriendDetailView(friend: Friend(name: "Rahul"))
    }
    .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
