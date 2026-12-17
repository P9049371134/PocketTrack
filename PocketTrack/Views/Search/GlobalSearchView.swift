//
//  GlobalSearchView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

/// Dedicated Global Search screen indexing Friends, Transactions, Friends Ledger, Categories, and Budgets.
struct GlobalSearchView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    @Query(sort: \Friend.name) private var friends: [Friend]
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]
    @Query(sort: \FriendLedgerEntry.date, order: .reverse) private var ledgerEntries: [FriendLedgerEntry]
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @Query(sort: \Budget.startDate, order: .reverse) private var budgets: [Budget]

    @State private var viewModel = GlobalSearchViewModel()
    @Environment(\.dismiss) private var dismiss

    private var allTimeRange: DateRangeWindow {
        DateRangeWindow(
            start: .distantPast,
            endExclusive: .distantFuture,
            displayEnd: .now,
            dayCount: 1,
            title: "All Dates"
        )
    }

    var body: some View {
        let results = viewModel.search(
            friends: friends,
            transactions: transactions,
            ledgerEntries: ledgerEntries,
            categories: categories,
            budgets: budgets
        )

        NavigationStack {
            Group {
                if viewModel.isQueryEmpty {
                    ContentUnavailableView(
                        "Search PocketTrack",
                        systemImage: "magnifyingglass",
                        description: Text("Find friends, categories, expenses, income, amounts, notes, ledger entries, and budgets.")
                    )
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: viewModel.trimmedQuery)
                } else {
                    List {
                        if !results.friends.isEmpty {
                            Section("Friends (\(results.friends.count))") {
                                ForEach(results.friends) { friend in
                                    NavigationLink {
                                        FriendDetailView(friend: friend)
                                    } label: {
                                        friendResultRow(friend)
                                    }
                                }
                            }
                        }

                        if !results.transactions.isEmpty {
                            Section("Transactions (\(results.transactions.count))") {
                                ForEach(results.transactions) { transaction in
                                    NavigationLink {
                                        TransactionDetailView(transaction: transaction)
                                    } label: {
                                        TransactionRowView(
                                            transaction: transaction,
                                            isPrivacyMasked: isPrivacyMasked
                                        )
                                    }
                                }
                            }
                        }

                        if !results.ledgerEntries.isEmpty {
                            Section("Friends Ledger (\(results.ledgerEntries.count))") {
                                ForEach(results.ledgerEntries) { entry in
                                    if let friend = entry.friend {
                                        NavigationLink {
                                            FriendDetailView(friend: friend)
                                        } label: {
                                            ledgerEntryResultRow(entry)
                                        }
                                    } else {
                                        ledgerEntryResultRow(entry)
                                    }
                                }
                            }
                        }

                        if !results.categories.isEmpty {
                            Section("Categories (\(results.categories.count))") {
                                ForEach(results.categories) { category in
                                    NavigationLink {
                                        CategoryTransactionsView(
                                            categoryID: category.id,
                                            categoryName: category.name,
                                            range: allTimeRange
                                        )
                                    } label: {
                                        categoryResultRow(category)
                                    }
                                }
                            }
                        }

                        if !results.budgets.isEmpty {
                            Section("Budgets (\(results.budgets.count))") {
                                ForEach(results.budgets) { budget in
                                    NavigationLink {
                                        BudgetView(initialMonth: budget.startDate)
                                    } label: {
                                        budgetResultRow(budget)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(EmeraldFlowBackdrop())
            .animation(
                AppMotion.snappy(reduceMotion, duration: 0.18),
                value: "\(viewModel.isQueryEmpty)-\(results.friends.count)-\(results.transactions.count)-\(results.ledgerEntries.count)-\(results.categories.count)-\(results.budgets.count)"
            )
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $viewModel.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Friends, amounts, notes, categories, budgets"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
                if !viewModel.isQueryEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Clear") {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                viewModel.clearSearch()
                            }
                        }
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func friendResultRow(_ friend: Friend) -> some View {
        let balance = friend.balance
        return HStack(spacing: 12) {
            FriendAvatarView(
                name: friend.name,
                photoFilename: friend.profilePhotoFilename,
                accentColor: AppTheme.balanceColor(for: balance),
                size: 38
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name)
                    .font(AppTheme.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\(friend.ledgerEntries.count) \(friend.ledgerEntries.count == 1 ? "entry" : "entries")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            PrivacyMaskedAmountText(
                amount: balance,
                signed: balance != .zero,
                font: .subheadline.weight(.semibold),
                isPrivacyMasked: isPrivacyMasked
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
    }

    private func ledgerEntryResultRow(_ entry: FriendLedgerEntry) -> some View {
        let signed = entry.signedAmount
        let semanticColor = signed >= .zero ? AppTheme.positive : AppTheme.negative
        let title = entry.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? entry.kind.displayName
            : entry.note

        return HStack(spacing: 12) {
            if let friend = entry.friend,
               AttachmentStorageService.shared.fileExists(filename: friend.profilePhotoFilename) {
                FriendAvatarView(
                    name: friend.name,
                    photoFilename: friend.profilePhotoFilename,
                    accentColor: semanticColor,
                    size: 32
                )
            } else {
                Text(signed >= .zero ? "+" : "−")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(semanticColor)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(semanticColor.opacity(0.14)))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(AppTheme.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 5) {
                    Text(entry.friend?.name ?? "Friend")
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

            VStack(alignment: .trailing, spacing: 2) {
                PrivacyMaskedAmountText(
                    amount: signed,
                    signed: true,
                    colorOverride: semanticColor,
                    font: .subheadline.weight(.semibold),
                    isPrivacyMasked: isPrivacyMasked
                )
                .lineLimit(1)
                Text(entry.date, format: .dateTime.day().month(.abbreviated))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
    }

    private func categoryResultRow(_ category: Category) -> some View {
        let tint = AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme)
        let symbol = CategoryCatalog.safeSymbolName(category.iconName)
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(category.name)
                        .font(AppTheme.Typography.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if category.isArchived {
                        Text("Archived")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.warning.opacity(0.14)))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Text(category.kind.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            Text("\(category.transactions.count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func budgetResultRow(_ budget: Budget) -> some View {
        let title = budget.kind == .overall
            ? "Overall Monthly Budget"
            : (budget.category?.name ?? "Category Budget")
        let tint = budget.kind == .overall
            ? Color.accentColor
            : AppTheme.accessibleCategoryTint(hex: budget.category?.colorHex ?? "#64748B", colorScheme: colorScheme)
        let symbol = budget.kind == .overall
            ? "wallet.bifold.fill"
            : CategoryCatalog.safeSymbolName(budget.category?.iconName ?? CategoryCatalog.fallbackSymbolName)

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppTheme.Typography.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(budget.startDate, format: .dateTime.month(.wide).year())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            PrivacyMaskedAmountText(
                amount: budget.amount,
                colorOverride: .primary,
                font: .subheadline.weight(.semibold),
                isPrivacyMasked: isPrivacyMasked
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

#Preview {
    GlobalSearchView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
