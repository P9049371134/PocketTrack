//
//  FriendsView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct FriendsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Friend.name) private var friends: [Friend]

    @State private var viewModel = FriendsViewModel()
    @State private var isPresentingAddFriend = false
    @State private var editingFriend: Friend?
    @State private var ledgerFormKind: FriendLedgerEntryKind?
    @State private var friendPendingDelete: Friend?
    @State private var deleteBlockedMessage: String?

    var body: some View {
        let summary = viewModel.summary(for: friends)
        let displayedFriends = viewModel.filteredAndSortedFriends(friends)

        NavigationStack {
            Group {
                if friends.isEmpty {
                    ContentUnavailableView {
                        Label("No Friends Added", systemImage: "person.2")
                    } description: {
                        Text("Add a friend to track shared payments, loans, and repayments without mixing them into personal expenses.")
                    } actions: {
                        Button("Add Friend") {
                            isPresentingAddFriend = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        globalSummarySection(summary)

                        if displayedFriends.isEmpty {
                            Section {
                                ContentUnavailableView.search(text: viewModel.searchText)
                            }
                        } else {
                            Section("Friends (\(displayedFriends.count))") {
                                ForEach(displayedFriends) { friend in
                                    NavigationLink {
                                        FriendDetailView(friend: friend)
                                    } label: {
                                        friendRow(friend)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            handleDeleteRequest(for: friend)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }

                                        Button {
                                            editingFriend = friend
                                        } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        .tint(.blue)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .animation(AppMotion.snappy(reduceMotion), value: displayedFriends.count)
                    .searchable(text: $viewModel.searchText, prompt: "Search friends by name")
                }
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("Friends")
            .toolbar {
                if !friends.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Button {
                                ledgerFormKind = .receivable
                            } label: {
                                Label("I Paid for Friend", systemImage: "plus.circle")
                            }
                            Button {
                                ledgerFormKind = .repaymentFromFriend
                            } label: {
                                Label("Friend Returned Money", systemImage: "arrow.uturn.backward.circle")
                            }
                            Button {
                                ledgerFormKind = .payable
                            } label: {
                                Label("I Borrowed / Owe Friend", systemImage: "minus.circle")
                            }
                            Button {
                                ledgerFormKind = .repaymentToFriend
                            } label: {
                                Label("I Returned Money", systemImage: "arrow.uturn.forward.circle")
                            }
                        } label: {
                            Label("Record Entry", systemImage: "indianrupeesign.arrow.circlepath")
                        }
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isPresentingAddFriend = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Friend")
                }
            }
            .sheet(isPresented: $isPresentingAddFriend) {
                FriendFormView()
            }
            .sheet(item: $editingFriend) { friend in
                FriendFormView(friend: friend)
            }
            .sheet(item: Binding(
                get: { ledgerFormKind.map { LedgerKindWrapper(kind: $0) } },
                set: { ledgerFormKind = $0?.kind }
            )) { wrapper in
                FriendLedgerEntryFormView(defaultKind: wrapper.kind)
            }
            .confirmationDialog(
                "Delete \(friendPendingDelete?.name ?? "Friend")?",
                isPresented: Binding(
                    get: { friendPendingDelete != nil },
                    set: { if !$0 { friendPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = friendPendingDelete {
                    Button("Delete Friend", role: .destructive) {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            if let error = viewModel.deleteFriend(target, in: modelContext) {
                                deleteBlockedMessage = error
                            }
                            friendPendingDelete = nil
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    friendPendingDelete = nil
                }
            } message: {
                if let target = friendPendingDelete {
                    let entryCount = target.ledgerEntries.count
                    if entryCount == 0 {
                        Text("This friend has no ledger history and a ₹0 balance.")
                    } else {
                        Text("Balance is settled (₹0). Deleting will also remove \(entryCount) settled ledger \(entryCount == 1 ? "entry" : "entries") and linked transactions.")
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
        }
    }

    private struct LedgerKindWrapper: Identifiable {
        let kind: FriendLedgerEntryKind
        var id: String { kind.rawValue }
    }

    private func globalSummarySection(_ summary: FriendLedgerSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Net Outstanding")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    AmountText(
                        amount: summary.netBalance,
                        signed: summary.netBalance != .zero,
                        font: .title3.weight(.bold)
                    )
                }

                Divider()

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Friends Owe Me")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: summary.totalOwedToMe,
                            colorOverride: summary.totalOwedToMe > .zero ? AppTheme.positive : AppTheme.neutral,
                            font: .headline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("I Owe Friends")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: summary.totalIOwe > .zero ? -summary.totalIOwe : .zero,
                            colorOverride: summary.totalIOwe > .zero ? AppTheme.negative : AppTheme.neutral,
                            font: .headline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Global Summary")
        }
    }

    private func friendRow(_ friend: Friend) -> some View {
        let balance = friend.balance
        let statusText: String = switch friend.balanceStatus {
        case .friendOwesMe:
            "Owes you"
        case .iOweFriend:
            "You owe"
        case .settled:
            "Settled"
        }

        return HStack(spacing: 12) {
            FriendAvatarView(
                name: friend.name,
                photoFilename: friend.profilePhotoFilename,
                accentColor: AppTheme.balanceColor(for: balance),
                size: 40
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(friend.name)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("\(friend.ledgerEntries.count) \(friend.ledgerEntries.count == 1 ? "entry" : "entries")")
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                AmountText(
                    amount: balance,
                    signed: balance != .zero,
                    font: .subheadline.weight(.semibold)
                )
                .lineLimit(1)
                Text(statusText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.balanceColor(for: balance))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.vertical, 4)
    }

    private func handleDeleteRequest(for friend: Friend) {
        if friend.balance != .zero {
            deleteBlockedMessage = FriendLedgerService.LedgerError
                .cannotDeleteFriendWithBalance(balance: friend.balance)
                .localizedDescription
        } else {
            friendPendingDelete = friend
        }
    }
}

#Preview {
    FriendsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
