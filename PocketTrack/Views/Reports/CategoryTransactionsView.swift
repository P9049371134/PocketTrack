//
//  CategoryTransactionsView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

/// Displays personal expense transactions for a specific category within a report date window.
struct CategoryTransactionsView: View {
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
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(range.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(matchingTransactions.count) \(matchingTransactions.count == 1 ? "expense" : "expenses")")
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer()
                    AmountText(
                        amount: totalSpent > .zero ? -totalSpent : .zero,
                        colorOverride: totalSpent > .zero ? AppTheme.negative : AppTheme.neutral,
                        font: .title3.weight(.bold)
                    )
                }
                .padding(.vertical, 4)
            }

            if matchingTransactions.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Expenses",
                        systemImage: "tray",
                        description: Text("No expenses remain in \(categoryName) for this period.")
                    )
                }
            } else {
                Section("Transactions") {
                    ForEach(matchingTransactions) { transaction in
                        NavigationLink {
                            TransactionDetailView(transaction: transaction)
                        } label: {
                            TransactionRowView(transaction: transaction)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .background(AppTheme.screenBackground)
        .navigationTitle(categoryName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
