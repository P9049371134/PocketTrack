//
//  TransactionsView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct TransactionsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]

    @State private var viewModel = TransactionsViewModel()
    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @State private var isPresentingAddSheet = false
    @State private var editingLedgerEntry: FriendLedgerEntry?
    @State private var transactionPendingDelete: Transaction?

    var body: some View {
        let filtered = viewModel.filteredTransactions(from: transactions)

        NavigationStack {
            Group {
                if transactions.isEmpty {
                    ContentUnavailableView {
                        Label("No Transactions", systemImage: "list.bullet.rectangle")
                    } description: {
                        Text("Recorded UPI and Cash transactions will appear here.")
                    } actions: {
                        Button("Add Transaction") {
                            isPresentingAddSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        filterSection

                        if filtered.isEmpty {
                            Section {
                                ContentUnavailableView {
                                    Label("No Matching Transactions", systemImage: "line.3.horizontal.decrease.circle")
                                } description: {
                                    Text("Try clearing your search or selecting another filter.")
                                } actions: {
                                    if viewModel.hasActiveFilters {
                                        Button("Reset Filters") {
                                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                                viewModel.resetFilters()
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                        } else {
                            Section {
                                ForEach(filtered) { transaction in
                                    Group {
                                        if let ledgerEntry = transaction.ledgerEntry {
                                            Button {
                                                editingLedgerEntry = ledgerEntry
                                            } label: {
                                                TransactionRowView(transaction: transaction)
                                            }
                                            .buttonStyle(.plain)
                                        } else {
                                            NavigationLink {
                                                TransactionDetailView(transaction: transaction)
                                            } label: {
                                                TransactionRowView(transaction: transaction)
                                            }
                                        }
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            transactionPendingDelete = transaction
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                Text("\(filtered.count) \(filtered.count == 1 ? "Transaction" : "Transactions")")
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .animation(AppMotion.snappy(reduceMotion), value: filtered.count)
                    .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedTypeFilter)
                    .searchable(text: $viewModel.searchText, prompt: "Search note, category, or amount")
                }
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("Transactions")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isPresentingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Transaction")
                }
            }
            .sheet(isPresented: $isPresentingAddSheet) {
                TransactionFormView()
            }
            .sheet(item: $editingLedgerEntry) { ledgerEntry in
                FriendLedgerEntryFormView(
                    preselectedFriend: ledgerEntry.friend,
                    editingEntry: ledgerEntry,
                    lockFriendSelection: true
                )
            }
            .confirmationDialog(
                "Delete this transaction?",
                isPresented: Binding(
                    get: { transactionPendingDelete != nil },
                    set: { if !$0 { transactionPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = transactionPendingDelete {
                    Button("Delete Transaction", role: .destructive) {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            _ = viewModel.delete(target, in: modelContext)
                            transactionPendingDelete = nil
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    transactionPendingDelete = nil
                }
            } message: {
                if let target = transactionPendingDelete, target.ledgerEntry != nil {
                    Text("This transaction is linked to \(target.friend?.name ?? "a friend")'s ledger. Deleting it will also remove the ledger entry and recalculate their balance.")
                } else {
                    Text("This action permanently removes the transaction from local storage.")
                }
            }
            .alert(
                "Delete Failed",
                isPresented: Binding(
                    get: { viewModel.deleteErrorMessage != nil },
                    set: { if !$0 { viewModel.clearDeleteError() } }
                )
            ) {
                if viewModel.failedDeleteTransaction != nil {
                    Button("Retry") {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            _ = viewModel.retryFailedDelete(in: modelContext)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    viewModel.clearDeleteError()
                }
            } message: {
                Text(viewModel.deleteErrorMessage ?? "")
            }
            .onAppear {
                if let preset = deepLinkRouter.transactionPeriodFilterRequested {
                    deepLinkRouter.transactionPeriodFilterRequested = nil
                    viewModel.selectedPeriodPreset = preset
                }
            }
            .onChange(of: deepLinkRouter.transactionPeriodFilterRequested) { _, preset in
                if let preset {
                    deepLinkRouter.transactionPeriodFilterRequested = nil
                    viewModel.selectedPeriodPreset = preset
                }
            }
        }
    }

    private var filterSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Type", selection: $viewModel.selectedTypeFilter) {
                    ForEach(TransactionsViewModel.TypeFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                viewModel.selectedPeriodPreset = viewModel.selectedPeriodPreset == .today ? .all : .today
                            }
                        } label: {
                            Label("Today", systemImage: "calendar")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(
                                    Capsule()
                                        .fill(viewModel.selectedPeriodPreset == .today ? AppTheme.brandEmerald : AppTheme.controlBackground)
                                )
                                .foregroundStyle(viewModel.selectedPeriodPreset == .today ? .white : .primary)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(TactileButtonStyle())

                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                viewModel.selectedPeriodPreset = viewModel.selectedPeriodPreset == .month ? .all : .month
                            }
                        } label: {
                            Label("This Month", systemImage: "calendar.badge.clock")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(
                                    Capsule()
                                        .fill(viewModel.selectedPeriodPreset == .month ? AppTheme.brandEmerald : AppTheme.controlBackground)
                                )
                                .foregroundStyle(viewModel.selectedPeriodPreset == .month ? .white : .primary)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(TactileButtonStyle())

                        paymentFilterChip(title: "All Methods", method: nil)
                        ForEach(PaymentMethod.allCases) { method in
                            paymentFilterChip(title: method.displayName, method: method)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func paymentFilterChip(title: String, method: PaymentMethod?) -> some View {
        let isSelected = viewModel.selectedPaymentFilter == method

        return Button {
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                viewModel.selectedPaymentFilter = method
            }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(
                    Capsule()
                        .fill(isSelected ? AppTheme.brandEmerald : AppTheme.controlBackground)
                )
                .foregroundStyle(isSelected ? .white : .primary)
                .contentShape(Capsule())
        }
        .buttonStyle(TactileButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("Filter by \(title)")
    }
}

#Preview {
    TransactionsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
