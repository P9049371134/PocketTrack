//
//  CategoryTransactionsView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

/// Displays personal expense transactions for a specific category within a report date window.
struct CategoryTransactionsView: View {
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    @Query(sort: \Transaction.date, order: .reverse) private var allTransactions: [Transaction]

    let categoryID: UUID?
    let categoryName: String
    let range: DateRangeWindow

    private var matchingTransactions: [Transaction] {
        LedgerCalculator
            .personalTransactions(in: allTransactions, within: range)
            .filter { $0.type == .expense && $0.category?.id == categoryID }
    }

    private var totalSpent: Decimal {
        matchingTransactions.reduce(Decimal.zero) { $0 + $1.amount }
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(range.title)
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Text("\(matchingTransactions.count) \(matchingTransactions.count == 1 ? "expense" : "expenses")")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.textPrimary)
                    }
                    Spacer()
                    PrivacyMaskedAmountText(
                        amount: totalSpent > .zero ? -totalSpent : .zero,
                        colorOverride: totalSpent > .zero ? AppTheme.negative : AppTheme.neutral,
                        font: .title3.weight(.bold),
                        isPrivacyMasked: isPrivacyMasked
                    )
                }
                .padding(.vertical, AppTheme.Spacing.xs)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if matchingTransactions.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Expenses",
                        systemImage: "tray",
                        description: Text("No expenses remain in \(categoryName) for this period.")
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(matchingTransactions) { transaction in
                        NavigationLink {
                            TransactionDetailView(transaction: transaction)
                        } label: {
                            TransactionRowView(
                                transaction: transaction,
                                isPrivacyMasked: isPrivacyMasked
                            )
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(AppTheme.separator.opacity(0.6))
                    }
                } header: {
                    Text("Transactions")
                        .font(AppTheme.Typography.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle(categoryName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
