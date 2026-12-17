//
//  FriendsView.swift
//  PocketTrack
//
//  Open Emerald Intelligence Friends balance ledger with clear receivable/payable
//  summary, refined avatars, quick filtering, search, and restrained settlement feedback.
//

import SwiftData
import SwiftUI

struct FriendsView: View {
    private enum FriendFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case owesYou = "Owes You"
        case youOwe = "You Owe"
        case settled = "Settled"

        var id: String { rawValue }
    }

    private struct LedgerKindWrapper: Identifiable {
        let kind: FriendLedgerEntryKind
        var id: String { kind.rawValue }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    @Query(sort: \Friend.name) private var friends: [Friend]

    @State private var searchText = ""
    @State private var selectedFilter: FriendFilter = .all
    @State private var isPresentingAddFriend = false
    @State private var editingFriend: Friend?
    @State private var ledgerFormKind: FriendLedgerEntryKind?
    @State private var friendPendingDelete: Friend?
    @State private var deleteBlockedMessage: String?
    @State private var settledFriendName: String?
    @State private var settlementHapticTrigger = 0
    @State private var celebrationDismissTask: Task<Void, Never>?

    private var displayedFriends: [Friend] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return friends.filter { friend in
            let matchesQuery: Bool
            if query.isEmpty {
                matchesQuery = true
            } else {
                matchesQuery = friend.name.localizedCaseInsensitiveContains(query)
                    || friend.note.localizedCaseInsensitiveContains(query)
                    || (friend.phoneNumber?.localizedCaseInsensitiveContains(query) ?? false)
            }

            let matchesFilter: Bool
            switch selectedFilter {
            case .all:
                matchesFilter = true
            case .owesYou:
                matchesFilter = friend.balanceStatus == .friendOwesMe
            case .youOwe:
                matchesFilter = friend.balanceStatus == .iOweFriend
            case .settled:
                matchesFilter = friend.balanceStatus == .settled
            }

            return matchesQuery && matchesFilter
        }
    }

    var body: some View {
        let summary = LedgerCalculator.friendSummary(from: friends)

        NavigationStack {
            VStack(spacing: 0) {
                if let settledName = settledFriendName {
                    EmeraldSettlementCelebrationBanner(
                        friendName: settledName,
                        isPrivacyMasked: isPrivacyMasked
                    ) {
                        dismissCelebrationBanner()
                    }
                    .padding(.horizontal, AppTheme.Spacing.gutter)
                    .padding(.top, AppTheme.Spacing.xs)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                if friends.isEmpty {
                    emptyFriendsView
                } else {
                    List {
                        globalSummarySection(summary)

                        if friends.count > 1 {
                            filterBarSection
                        }

                        if displayedFriends.isEmpty {
                            Section {
                                ContentUnavailableView(
                                    "No Matching Friends",
                                    systemImage: "person.crop.circle.badge.questionmark",
                                    description: Text("No friends match the active search or balance filter.")
                                )
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 24, leading: AppTheme.Spacing.gutter, bottom: 24, trailing: AppTheme.Spacing.gutter))
                            }
                        } else {
                            Section {
                                ForEach(displayedFriends) { friend in
                                    NavigationLink {
                                        FriendDetailView(friend: friend)
                                    } label: {
                                        friendRow(friend)
                                    }
                                    .listRowBackground(Color.clear)
                                    .listRowSeparatorTint(AppTheme.separator.opacity(0.6))
                                    .listRowInsets(EdgeInsets(top: 8, leading: AppTheme.Spacing.gutter, bottom: 8, trailing: AppTheme.Spacing.gutter))
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            attemptDeleteFriend(friend)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }

                                        Button {
                                            editingFriend = friend
                                        } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        .tint(AppTheme.brandEmerald)
                                    }
                                }
                            } header: {
                                Text("Friends (\(displayedFriends.count))")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .textCase(nil)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .tracksOrbScrollMotion()
                    .emeraldOrbScrollClearance(dynamicTypeSize.isAccessibilitySize ? 104 : 88)
                    .animation(AppMotion.spring(reduceMotion), value: displayedFriends.map(\.id))
                }
            }
            .background(EmeraldFlowBackdrop())
            .navigationTitle("Friends")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search friend name, phone, notes…"
            )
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
                    .accessibilityLabel(isPrivacyMasked ? "Show friend balances" : "Hide friend balances")

                    if !friends.isEmpty {
                        Menu {
                            Button {
                                ledgerFormKind = .receivable
                            } label: {
                                Label("Paid for Friend", systemImage: "arrow.up.right.circle")
                            }

                            Button {
                                ledgerFormKind = .payable
                            } label: {
                                Label("Borrowed from Friend", systemImage: "arrow.down.left.circle")
                            }

                            Button {
                                ledgerFormKind = .repaymentFromFriend
                            } label: {
                                Label("Friend Repaid Me", systemImage: "checkmark.circle")
                            }

                            Button {
                                ledgerFormKind = .repaymentToFriend
                            } label: {
                                Label("I Repaid Friend", systemImage: "arrow.uturn.backward.circle")
                            }
                        } label: {
                            Image(systemName: "arrow.left.arrow.right.circle")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("Record friend ledger entry")
                    }

                    Button {
                        isPresentingAddFriend = true
                    } label: {
                        Image(systemName: "person.badge.plus")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Add friend")
                }
            }
            .sheet(isPresented: $isPresentingAddFriend) {
                FriendFormView()
            }
            .sheet(item: $editingFriend) { friend in
                FriendFormView(friend: friend)
            }
            .sheet(
                item: Binding(
                    get: { ledgerFormKind.map { LedgerKindWrapper(kind: $0) } },
                    set: { ledgerFormKind = $0?.kind }
                )
            ) { wrapper in
                FriendLedgerEntryFormView(defaultKind: wrapper.kind) { outcome in
                    if outcome.didSettleBalance {
                        showCelebrationBanner(for: outcome.friendName)
                    }
                }
            }
            .confirmationDialog(
                "Delete \(friendPendingDelete?.name ?? "Friend")?",
                isPresented: Binding(
                    get: { friendPendingDelete != nil },
                    set: { if !$0 { friendPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Friend", role: .destructive) {
                    if let target = friendPendingDelete {
                        friendPendingDelete = nil
                        do {
                            try FriendLedgerService.deleteFriend(target, in: modelContext)
                        } catch let error as FriendLedgerService.LedgerError {
                            deleteBlockedMessage = error.localizedDescription
                        } catch {
                            deleteBlockedMessage = "Could not delete friend."
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    friendPendingDelete = nil
                }
            } message: {
                if let target = friendPendingDelete {
                    let entryCount = target.ledgerEntries.count
                    if entryCount > 0 {
                        Text("\(target.name) is settled and has \(entryCount) closed ledger \(entryCount == 1 ? "entry" : "entries"). Deleting will permanently remove \(target.name) and history.")
                    } else {
                        Text("This permanently deletes \(target.name) from your friends list.")
                    }
                }
            }
            .alert(
                "Cannot Delete Friend",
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
            .sensoryFeedback(.success, trigger: settlementHapticTrigger) { _, _ in
                AppAppearanceSettings.shared.hapticsEnabled
            }
        }
    }

    // MARK: - Editorial Summary & Filters

    private func globalSummarySection(_ summary: FriendLedgerSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(netSubtitle(for: summary))
                        .font(AppTheme.Typography.caption.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)

                    PrivacyMaskedAmountText(
                        amount: summary.netBalance,
                        signed: true,
                        colorOverride: summary.netBalance > .zero ? AppTheme.positive : (summary.netBalance < .zero ? AppTheme.negative : AppTheme.brandEmerald),
                        font: AppTheme.Typography.heroAmount,
                        isPrivacyMasked: isPrivacyMasked
                    )
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)
                }

                HStack(spacing: AppTheme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Owed to You")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        PrivacyMaskedAmountText(
                            amount: summary.totalOwedToMe,
                            colorOverride: summary.totalOwedToMe > .zero ? AppTheme.positive : AppTheme.textPrimary,
                            font: .title3.weight(.bold),
                            isPrivacyMasked: isPrivacyMasked
                        )
                    }

                    Rectangle()
                        .fill(AppTheme.separator.opacity(0.6))
                        .frame(width: 0.75, height: 32)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("You Owe")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        PrivacyMaskedAmountText(
                            amount: summary.totalIOwe,
                            colorOverride: summary.totalIOwe > .zero ? AppTheme.negative : AppTheme.textPrimary,
                            font: .title3.weight(.bold),
                            isPrivacyMasked: isPrivacyMasked
                        )
                    }

                    Spacer(minLength: 0)
                }

                HStack(spacing: AppTheme.Spacing.sm) {
                    quickActionChip(title: "Paid Split", icon: "arrow.up.right") {
                        ledgerFormKind = .receivable
                    }
                    quickActionChip(title: "Receive", icon: "checkmark.circle") {
                        ledgerFormKind = .repaymentFromFriend
                    }
                    quickActionChip(title: "Repay", icon: "arrow.uturn.backward") {
                        ledgerFormKind = .repaymentToFriend
                    }
                }

                EmeraldSectionDivider()
            }
            .padding(.top, AppTheme.Spacing.sm)
            .padding(.bottom, AppTheme.Spacing.xs)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: AppTheme.Spacing.gutter, bottom: 0, trailing: AppTheme.Spacing.gutter))
        }
    }

    private func quickActionChip(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.brandEmerald)
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .background(
                    Capsule()
                        .fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.14 : 0.09))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(AppTheme.brandEmerald.opacity(0.35), lineWidth: 0.75)
                )
        }
        .buttonStyle(TactileButtonStyle())
    }

    private var filterBarSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(FriendFilter.allCases) { filter in
                        let isSelected = selectedFilter == filter
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                selectedFilter = filter
                            }
                        } label: {
                            Text(filter.rawValue)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? AppTheme.onBrandEmerald : AppTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? AppTheme.brandEmerald : AppTheme.surface)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(isSelected ? Color.clear : AppTheme.separator.opacity(0.65), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: AppTheme.Spacing.gutter, bottom: AppTheme.Spacing.xs, trailing: AppTheme.Spacing.gutter))
        }
    }

    // MARK: - Editorial Friend Row

    private func friendRow(_ friend: Friend) -> some View {
        let accent = balanceAccent(for: friend)
        return HStack(spacing: AppTheme.Spacing.md) {
            FriendAvatarView(
                name: friend.name,
                photoFilename: friend.profilePhotoFilename,
                accentColor: accent,
                size: 44
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(friend.name)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)

                Text(friendRowSubtitle(for: friend))
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            VStack(alignment: .trailing, spacing: 2) {
                switch friend.balanceStatus {
                case .friendOwesMe:
                    PrivacyMaskedAmountText(
                        amount: friend.balance,
                        colorOverride: AppTheme.positive,
                        font: AppTheme.Typography.rowAmount,
                        isPrivacyMasked: isPrivacyMasked
                    )
                    Text("owes you")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.positive)
                case .iOweFriend:
                    PrivacyMaskedAmountText(
                        amount: friend.amountIOweFriend,
                        colorOverride: AppTheme.negative,
                        font: AppTheme.Typography.rowAmount,
                        isPrivacyMasked: isPrivacyMasked
                    )
                    Text("you owe")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.negative)
                case .settled:
                    Text(isPrivacyMasked ? "••••" : "Settled")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.15 : 0.10))
                        )
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Empty & Helpers

    private var emptyFriendsView: some View {
        ScrollView {
            ContentUnavailableView {
                Label("No Friends Added", systemImage: "person.2")
                    .foregroundStyle(AppTheme.brandEmerald)
            } description: {
                Text("Track shared bills, money lent, and repayments privately in their own dedicated ledger.")
                    .foregroundStyle(AppTheme.textSecondary)
            } actions: {
                Button {
                    isPresentingAddFriend = true
                } label: {
                    Text("Add Friend")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.brandEmerald)
            }
            .padding(.top, 56)
            .padding(.horizontal, AppTheme.Spacing.gutter)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func netSubtitle(for summary: FriendLedgerSummary) -> String {
        if summary.unsettledFriendsCount == 0 {
            return "All friends settled"
        }
        let friendsWord = summary.unsettledFriendsCount == 1 ? "friend" : "friends"
        if summary.netBalance > .zero {
            return "Net receivable across \(summary.unsettledFriendsCount) unsettled \(friendsWord)"
        } else if summary.netBalance < .zero {
            return "Net payable across \(summary.unsettledFriendsCount) unsettled \(friendsWord)"
        } else {
            return "\(summary.unsettledFriendsCount) unsettled \(friendsWord) offset evenly"
        }
    }

    private func balanceAccent(for friend: Friend) -> Color {
        switch friend.balanceStatus {
        case .friendOwesMe: return AppTheme.positive
        case .iOweFriend: return AppTheme.negative
        case .settled: return AppTheme.brandEmerald
        }
    }

    private func friendRowSubtitle(for friend: Friend) -> String {
        let entryCount = friend.ledgerEntries.count
        let entryLabel = "\(entryCount) \(entryCount == 1 ? "entry" : "entries")"
        if let latest = friend.sortedLedgerEntries.first {
            return "\(entryLabel) · \(latest.date.formatted(.dateTime.day().month(.abbreviated)))"
        }
        if !friend.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return friend.note
        }
        return "No ledger entries yet"
    }

    private func attemptDeleteFriend(_ friend: Friend) {
        let rounded = LedgerCalculator.roundDecimal(friend.balance)
        if rounded != .zero {
            deleteBlockedMessage = FriendLedgerService.LedgerError
                .cannotDeleteFriendWithBalance(balance: rounded)
                .localizedDescription
        } else {
            friendPendingDelete = friend
        }
    }

    private func showCelebrationBanner(for friendName: String) {
        celebrationDismissTask?.cancel()
        performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
            settledFriendName = friendName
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
            settledFriendName = nil
        }
    }
}

#Preview {
    FriendsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
