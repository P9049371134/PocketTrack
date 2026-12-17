//
//  FriendDetailView.swift
//  PocketTrack
//
//  Open Emerald Intelligence individual friend ledger view with clear balance status,
//  repayment and settlement controls, clean entry history, and restrained one-shot
//  emerald celebration only after a committed repayment settles an outstanding balance.
//

import SwiftData
import SwiftUI

struct FriendDetailView: View {
    private struct EntryFormConfig: Identifiable {
        let id = UUID()
        let defaultKind: FriendLedgerEntryKind
        let editingEntry: FriendLedgerEntry?
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false

    let friend: Friend

    @State private var entryFormConfig: EntryFormConfig?
    @State private var isPresentingEditFriend = false
    @State private var entryPendingDelete: FriendLedgerEntry?
    @State private var showDeleteFriendConfirmation = false
    @State private var deleteBlockedMessage: String?
    @State private var settledBannerFriendName: String?
    @State private var settlementHapticTrigger = 0
    @State private var celebrationDismissTask: Task<Void, Never>?

    private var balanceAccent: Color {
        switch friend.balanceStatus {
        case .friendOwesMe: return AppTheme.positive
        case .iOweFriend: return AppTheme.negative
        case .settled: return AppTheme.brandEmerald
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                if let settledName = settledBannerFriendName {
                    EmeraldSettlementCelebrationBanner(
                        friendName: settledName,
                        isPrivacyMasked: isPrivacyMasked
                    ) {
                        dismissCelebrationBanner()
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                profileAndBalanceHero

                actionControlsSection

                EmeraldSectionDivider()

                breakdownStripSection

                EmeraldSectionDivider()

                ledgerHistorySection
            }
            .padding(.horizontal, AppTheme.Spacing.gutter)
            .padding(.top, AppTheme.Spacing.md)
            .padding(.bottom, AppTheme.Spacing.xl)
        }
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle(friend.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        isPrivacyMasked.toggle()
                    }
                } label: {
                    Image(systemName: isPrivacyMasked ? "eye.slash" : "eye")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(isPrivacyMasked ? "Show friend amounts" : "Hide friend amounts")

                Menu {
                    Button {
                        isPresentingEditFriend = true
                    } label: {
                        Label("Edit Friend", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        let rounded = LedgerCalculator.roundDecimal(friend.balance)
                        if rounded != .zero {
                            deleteBlockedMessage = FriendLedgerService.LedgerError
                                .cannotDeleteFriendWithBalance(balance: rounded)
                                .localizedDescription
                        } else {
                            showDeleteFriendConfirmation = true
                        }
                    } label: {
                        Label("Delete Friend", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Friend actions")
            }
        }
        .sheet(item: $entryFormConfig) { config in
            FriendLedgerEntryFormView(
                preselectedFriend: friend,
                defaultKind: config.defaultKind,
                editingEntry: config.editingEntry,
                lockFriendSelection: true
            ) { outcome in
                if outcome.didSettleBalance {
                    triggerSettlementCelebration(friendName: outcome.friendName)
                } else if settledBannerFriendName != nil {
                    dismissCelebrationBanner()
                }
            }
        }
        .sheet(isPresented: $isPresentingEditFriend) {
            FriendFormView(friend: friend)
        }
        .confirmationDialog(
            "Delete Ledger Entry?",
            isPresented: Binding(
                get: { entryPendingDelete != nil },
                set: { if !$0 { entryPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Entry", role: .destructive) {
                if let target = entryPendingDelete {
                    entryPendingDelete = nil
                    deleteEntry(target)
                }
            }
            Button("Cancel", role: .cancel) {
                entryPendingDelete = nil
            }
        } message: {
            Text("Removing this entry deletes its linked transaction and updates \(friend.name)'s balance.")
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
                    deleteBlockedMessage = error.localizedDescription
                } catch {
                    deleteBlockedMessage = "Could not delete friend."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = friend.ledgerEntries.count
            if count > 0 {
                Text("\(friend.name) is settled and has \(count) closed ledger \(count == 1 ? "entry" : "entries"). Deleting permanently removes this history.")
            } else {
                Text("This permanently deletes \(friend.name) from your friends list.")
            }
        }
        .alert(
            "Action Blocked",
            isPresented: Binding(
                get: { deleteBlockedMessage != nil },
                set: { if !$0 { deleteBlockedMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                deleteBlockedMessage = nil
            }
        } message: {
            Text(deleteBlockedMessage ?? "")
        }
        .onChange(of: friend.balance) { _, newBalance in
            if LedgerCalculator.roundDecimal(newBalance) != .zero, settledBannerFriendName != nil {
                dismissCelebrationBanner()
            }
        }
        .sensoryFeedback(.success, trigger: settlementHapticTrigger) { _, _ in
            AppAppearanceSettings.shared.hapticsEnabled
        }
    }

    // MARK: - Profile & Balance Hero

    private var profileAndBalanceHero: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.md) {
                FriendAvatarView(
                    name: friend.name,
                    photoFilename: friend.profilePhotoFilename,
                    accentColor: balanceAccent,
                    size: 64
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(friend.name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)

                    HStack(spacing: 8) {
                        statusBadge
                        Text("\(friend.ledgerEntries.count) \(friend.ledgerEntries.count == 1 ? "entry" : "entries")")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    if let phone = friend.phoneNumber, !phone.isEmpty {
                        Text(phone)
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(balanceHeadline)
                    .font(AppTheme.Typography.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)

                PrivacyMaskedAmountText(
                    amount: friend.balanceStatus == .iOweFriend ? friend.amountIOweFriend : friend.balance,
                    colorOverride: balanceAccent,
                    font: AppTheme.Typography.heroAmount,
                    isPrivacyMasked: isPrivacyMasked
                )
                .minimumScaleFactor(0.75)
                .lineLimit(1)
            }

            if !friend.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(friend.note)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    private var statusBadge: some View {
        let label: String
        switch friend.balanceStatus {
        case .friendOwesMe: label = "Owes you"
        case .iOweFriend: label = "You owe"
        case .settled: label = "Settled"
        }

        return Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(balanceAccent)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(balanceAccent.opacity(colorScheme == .dark ? 0.18 : 0.11))
            )
    }

    private var balanceHeadline: String {
        switch friend.balanceStatus {
        case .friendOwesMe: return "\(friend.name) owes you"
        case .iOweFriend: return "You owe \(friend.name)"
        case .settled: return "Balances settled"
        }
    }

    // MARK: - Primary Settlement & Quick Actions

    private var actionControlsSection: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            if friend.balanceStatus == .friendOwesMe {
                Button {
                    entryFormConfig = EntryFormConfig(
                        defaultKind: .repaymentFromFriend,
                        editingEntry: nil
                    )
                } label: {
                    Label(
                        isPrivacyMasked
                            ? "Record Repayment"
                            : "Settle · Receive \(INRFormatter.string(from: friend.balance))",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.onBrandEmerald)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                            .fill(AppTheme.brandEmerald)
                    )
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
            } else if friend.balanceStatus == .iOweFriend {
                Button {
                    entryFormConfig = EntryFormConfig(
                        defaultKind: .repaymentToFriend,
                        editingEntry: nil
                    )
                } label: {
                    Label(
                        isPrivacyMasked
                            ? "Record Repayment"
                            : "Settle · Repay \(INRFormatter.string(from: friend.amountIOweFriend))",
                        systemImage: "arrow.uturn.backward.circle.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.onBrandEmerald)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                            .fill(AppTheme.brandEmerald)
                    )
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                Button {
                    entryFormConfig = EntryFormConfig(
                        defaultKind: .receivable,
                        editingEntry: nil
                    )
                } label: {
                    Label("Paid for Friend", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.brandEmerald)

                Button {
                    entryFormConfig = EntryFormConfig(
                        defaultKind: .payable,
                        editingEntry: nil
                    )
                } label: {
                    Label("I Borrowed", systemImage: "arrow.down.left")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.textSecondary)
            }
        }
    }

    // MARK: - Totals Breakdown

    private var breakdownStripSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            EditorialSectionHeader("Ledger Breakdown")

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: AppTheme.Spacing.md),
                    GridItem(.flexible(), spacing: AppTheme.Spacing.md)
                ],
                spacing: AppTheme.Spacing.md
            ) {
                metricCell(title: "Paid for Friend", amount: friend.totalPaidForFriend, tint: AppTheme.positive)
                metricCell(title: "Returned to You", amount: friend.totalReturnedByFriend, tint: AppTheme.textPrimary)
                metricCell(title: "Borrowed", amount: friend.totalBorrowedFromFriend, tint: AppTheme.negative)
                metricCell(title: "You Repaid", amount: friend.totalRepaidToFriend, tint: AppTheme.textPrimary)
            }
        }
    }

    private func metricCell(title: String, amount: Decimal, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)

            PrivacyMaskedAmountText(
                amount: amount,
                colorOverride: amount > .zero ? tint : AppTheme.textSecondary,
                font: .subheadline.weight(.bold),
                isPrivacyMasked: isPrivacyMasked
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, AppTheme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }

    // MARK: - History List

    private var ledgerHistorySection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            EditorialSectionHeader("Payment & Repayment History")

            let entries = friend.sortedLedgerEntries
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Ledger Entries Yet",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("Add a split, loan, or repayment with \(friend.name) above.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppTheme.Spacing.lg)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        ledgerEntryRow(entry)

                        if index < entries.count - 1 {
                            EmeraldSectionDivider(leadingInset: 52)
                        }
                    }
                }
            }
        }
    }

    private func ledgerEntryRow(_ entry: FriendLedgerEntry) -> some View {
        let isPositiveDirection = entry.kind == .receivable || entry.kind == .repaymentToFriend
        let rowTint: Color = switch entry.kind {
        case .receivable: AppTheme.positive
        case .payable: AppTheme.negative
        case .repaymentFromFriend, .repaymentToFriend: AppTheme.brandEmerald
        }

        let iconName: String = switch entry.kind {
        case .receivable: "arrow.up.right"
        case .payable: "arrow.down.left"
        case .repaymentFromFriend: "checkmark.circle"
        case .repaymentToFriend: "arrow.uturn.backward.circle"
        }

        return HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            Image(systemName: iconName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(rowTint)
                .frame(width: 36, height: 36)
                .background(
                    Circle()
                        .fill(rowTint.opacity(colorScheme == .dark ? 0.16 : 0.11))
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.kind.displayName)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(AppTheme.textPrimary)

                let noteText = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(
                    noteText.isEmpty
                        ? "\(entry.paymentMethod.displayName) · \(entry.date.formatted(date: .abbreviated, time: .shortened))"
                        : "\(noteText) · \(entry.paymentMethod.displayName) · \(entry.date.formatted(date: .abbreviated, time: .omitted))"
                )
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(2)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            PrivacyMaskedAmountText(
                amount: isPositiveDirection ? entry.amount : -entry.amount,
                signed: true,
                colorOverride: rowTint,
                font: AppTheme.Typography.rowAmount,
                isPrivacyMasked: isPrivacyMasked
            )
        }
        .padding(.vertical, AppTheme.Spacing.sm + 2)
        .contentShape(Rectangle())
        .onTapGesture {
            entryFormConfig = EntryFormConfig(
                defaultKind: entry.kind,
                editingEntry: entry
            )
        }
        .contextMenu {
            Button {
                entryFormConfig = EntryFormConfig(
                    defaultKind: entry.kind,
                    editingEntry: entry
                )
            } label: {
                Label("Edit Entry", systemImage: "pencil")
            }

            Button(role: .destructive) {
                entryPendingDelete = entry
            } label: {
                Label("Delete Entry", systemImage: "trash")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Edit entry") {
            entryFormConfig = EntryFormConfig(
                defaultKind: entry.kind,
                editingEntry: entry
            )
        }
        .accessibilityAction(named: "Delete entry") {
            entryPendingDelete = entry
        }
    }

    // MARK: - Deletion & Celebration Helpers

    private func deleteEntry(_ entry: FriendLedgerEntry) {
        do {
            try FriendLedgerService.deleteEntry(entry, in: modelContext)
        } catch let ledgerError as FriendLedgerService.LedgerError {
            deleteBlockedMessage = ledgerError.localizedDescription
        } catch {
            deleteBlockedMessage = "Could not delete ledger entry."
        }
    }

    private func triggerSettlementCelebration(friendName: String) {
        celebrationDismissTask?.cancel()
        performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
            settledBannerFriendName = friendName
        }
        settlementHapticTrigger += 1
        celebrationDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                dismissCelebrationBanner()
            }
        }
    }

    private func dismissCelebrationBanner() {
        celebrationDismissTask?.cancel()
        celebrationDismissTask = nil
        performMotion(reduceMotion, animation: AppMotion.smooth(reduceMotion)) {
            settledBannerFriendName = nil
        }
    }
}
