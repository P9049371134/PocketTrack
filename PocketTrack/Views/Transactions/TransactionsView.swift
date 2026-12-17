//
//  TransactionsView.swift
//  PocketTrack
//
//  Open, cardless Emerald Intelligence ledger of recorded transactions
//  with native search, compact filters, daily personal cashflow headers,
//  and consistent swipe actions.
//

import SwiftData
import SwiftUI

struct TransactionsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]

    @State private var viewModel = TransactionsViewModel()
    @Bindable private var deepLinkRouter = DeepLinkRouter.shared

    @State private var isPresentingAddSheet = false
    @State private var isPresentingGlobalSearch = false
    @State private var editingPersonalTransaction: Transaction?
    @State private var editingLedgerEntry: FriendLedgerEntry?
    @State private var transactionPendingDelete: Transaction?
    @State private var deleteHapticTrigger = 0

    typealias DayGroup = TransactionDateGroup

    var body: some View {
        let filtered = viewModel.filteredTransactions(from: transactions)
        let groups = TransactionDateGroupBuilder.build(from: filtered)
        let personalSummary = LedgerCalculator.personalSummary(from: filtered)

        NavigationStack {
            VStack(spacing: 0) {
                if let deleteError = viewModel.deleteErrorMessage {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        InlineNoticeView(message: deleteError, tone: .error)
                        if viewModel.failedDeleteTransaction != nil {
                            Button("Retry") {
                                if viewModel.retryFailedDelete(in: modelContext) {
                                    deleteHapticTrigger += 1
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.brandEmerald)
                        }
                        Button {
                            viewModel.clearDeleteError()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textSecondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss delete error")
                    }
                    .padding(.horizontal, AppTheme.Spacing.gutter)
                    .padding(.vertical, AppTheme.Spacing.xs)
                }

                if transactions.isEmpty {
                    emptyLedgerView
                } else {
                    List {
                        ledgerOverviewSection(
                            filteredCount: filtered.count,
                            personalSummary: personalSummary
                        )

                        filterStripSection

                        if filtered.isEmpty {
                            Section {
                                noMatchesEmptyState
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 24, leading: AppTheme.Spacing.gutter, bottom: 24, trailing: AppTheme.Spacing.gutter))
                            }
                        } else {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                                Section {
                                    ForEach(Array(group.items.enumerated()), id: \.element.id) { rowIndex, transaction in
                                        transactionRowLink(
                                            transaction,
                                            isLastInGroup: rowIndex == group.items.count - 1
                                        )
                                    }
                                } header: {
                                    dayGroupHeader(group, showsTopSeparator: groupIndex > 0)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .tracksOrbScrollMotion()
                    .emeraldOrbScrollClearance(dynamicTypeSize.isAccessibilitySize ? 104 : 88)
                    .animation(AppMotion.spring(reduceMotion), value: filtered.map(\.id))
                }
            }
            .background(EmeraldFlowBackdrop())
            .navigationTitle("Transactions")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $viewModel.searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Notes, friends, categories, ₹…"
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isPresentingGlobalSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Global search across all records")
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            isPrivacyMasked.toggle()
                        }
                    } label: {
                        Image(systemName: isPrivacyMasked ? "eye.slash" : "eye")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(isPrivacyMasked ? "Show financial amounts" : "Hide financial amounts")

                    Button {
                        isPresentingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Add personal transaction")
                }
            }
            .sheet(isPresented: $isPresentingAddSheet) {
                TransactionFormView()
            }
            .sheet(isPresented: $isPresentingGlobalSearch) {
                GlobalSearchView()
            }
            .sheet(item: $editingPersonalTransaction) { tx in
                TransactionFormView(transaction: tx)
            }
            .sheet(item: $editingLedgerEntry) { ledgerEntry in
                FriendLedgerEntryFormView(
                    preselectedFriend: ledgerEntry.friend,
                    defaultKind: ledgerEntry.kind,
                    editingEntry: ledgerEntry
                )
            }
            .confirmationDialog(
                "Delete Transaction?",
                isPresented: Binding(
                    get: { transactionPendingDelete != nil },
                    set: { if !$0 { transactionPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Transaction", role: .destructive) {
                    if let target = transactionPendingDelete {
                        transactionPendingDelete = nil
                        if viewModel.delete(target, in: modelContext) {
                            deleteHapticTrigger += 1
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    transactionPendingDelete = nil
                }
            } message: {
                if let target = transactionPendingDelete, (target.ledgerEntry != nil || target.friend != nil) {
                    Text("This transaction is linked to \(target.friend?.name ?? "a friend")'s ledger. Deleting it also removes the friend ledger entry and recalculates the balance.")
                } else {
                    Text("This permanently deletes the transaction and any unreferenced receipt photo.")
                }
            }
            .sensoryFeedback(.success, trigger: deleteHapticTrigger) { _, _ in
                AppAppearanceSettings.shared.hapticsEnabled
            }
            .alert(
                "Could Not Delete Transaction",
                isPresented: Binding(
                    get: { viewModel.deleteErrorMessage != nil },
                    set: { if !$0 { viewModel.clearDeleteError() } }
                )
            ) {
                if viewModel.failedDeleteTransaction != nil {
                    Button("Retry") {
                        if viewModel.retryFailedDelete(in: modelContext) {
                            deleteHapticTrigger += 1
                        }
                    }
                }
                Button("OK", role: .cancel) {
                    viewModel.clearDeleteError()
                }
            } message: {
                Text(viewModel.deleteErrorMessage ?? "The transaction could not be deleted.")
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
                    performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                        viewModel.selectedPeriodPreset = preset
                    }
                }
            }
        }
    }

    // MARK: - Editorial Header & Filters

    private func ledgerOverviewSection(filteredCount: Int, personalSummary: PersonalFinancialSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.selectedPeriodPreset.displayTitle)
                            .font(AppTheme.Typography.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)

                        Text("\(filteredCount) \(filteredCount == 1 ? "entry" : "entries")")
                            .font(AppTheme.Typography.sectionTitle)
                            .foregroundStyle(AppTheme.textPrimary)
                    }

                    Spacer()

                    if viewModel.hasActiveFilters {
                        Button("Reset Filters") {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.resetFilters()
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .frame(minHeight: 36)
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: AppTheme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Personal Outflow")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        PrivacyMaskedAmountText(
                            amount: personalSummary.totalExpenses,
                            colorOverride: personalSummary.totalExpenses > .zero ? AppTheme.negative : AppTheme.textPrimary,
                            font: .title3.weight(.bold),
                            isPrivacyMasked: isPrivacyMasked
                        )
                    }

                    Rectangle()
                        .fill(AppTheme.separator.opacity(0.6))
                        .frame(width: 0.75, height: 32)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Personal Income")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        PrivacyMaskedAmountText(
                            amount: personalSummary.totalIncome,
                            colorOverride: personalSummary.totalIncome > .zero ? AppTheme.positive : AppTheme.textPrimary,
                            font: .title3.weight(.bold),
                            isPrivacyMasked: isPrivacyMasked
                        )
                    }

                    Spacer(minLength: 0)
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

    private var filterStripSection: some View {
        Section {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Picker("Type", selection: $viewModel.selectedTypeFilter) {
                    ForEach(TransactionsViewModel.TypeFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ForEach(TransactionPeriodFilterPreset.allCases) { preset in
                            periodChip(preset)
                        }

                        Divider()
                            .frame(height: 18)

                        paymentFilterChip(title: "All Methods", method: nil)
                        ForEach(PaymentMethod.allCases) { method in
                            paymentFilterChip(title: method.displayName, method: method)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.vertical, AppTheme.Spacing.xs)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: AppTheme.Spacing.gutter, bottom: AppTheme.Spacing.xs, trailing: AppTheme.Spacing.gutter))
        }
    }

    private func periodChip(_ preset: TransactionPeriodFilterPreset) -> some View {
        let isSelected = viewModel.selectedPeriodPreset == preset
        return Button {
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                viewModel.selectedPeriodPreset = preset
            }
        } label: {
            Text(preset.chipTitle)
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

    private func paymentFilterChip(title: String, method: PaymentMethod?) -> some View {
        let isSelected = viewModel.selectedPaymentFilter == method
        return Button {
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                viewModel.selectedPaymentFilter = method
            }
        } label: {
            Text(title)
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

    // MARK: - Editorial Rows & Groups

    private func dayGroupHeader(_ group: DayGroup, showsTopSeparator: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if showsTopSeparator {
                Rectangle()
                    .fill(AppTheme.separator.opacity(colorScheme == .dark ? 0.95 : 1.0))
                    .frame(height: 1)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(group.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)

                Spacer()

                if let net = group.netPersonalDelta {
                    PrivacyMaskedAmountText(
                        amount: net,
                        signed: true,
                        colorOverride: net > .zero ? AppTheme.positive : (net < .zero ? AppTheme.negative : AppTheme.textSecondary),
                        font: .subheadline.weight(.semibold),
                        isPrivacyMasked: isPrivacyMasked
                    )
                }
            }
        }
        .padding(.top, showsTopSeparator ? AppTheme.Spacing.xs : AppTheme.Spacing.sm)
        .padding(.bottom, AppTheme.Spacing.xs)
        .listRowInsets(EdgeInsets(top: 0, leading: AppTheme.Spacing.gutter, bottom: 0, trailing: AppTheme.Spacing.gutter))
        .textCase(nil)
    }

    private func transactionRowLink(_ transaction: Transaction, isLastInGroup: Bool) -> some View {
        NavigationLink {
            TransactionDetailView(transaction: transaction)
        } label: {
            TransactionRowView(
                transaction: transaction,
                isPrivacyMasked: isPrivacyMasked
            )
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(isLastInGroup ? .hidden : .visible, edges: .bottom)
        .listRowSeparatorTint(AppTheme.separator.opacity(colorScheme == .dark ? 0.55 : 0.72))
        .listRowInsets(EdgeInsets(top: 7, leading: AppTheme.Spacing.gutter, bottom: 7, trailing: AppTheme.Spacing.gutter))
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + 50
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                transactionPendingDelete = transaction
            } label: {
                Label("Delete", systemImage: "trash")
            }

            Button {
                if let entry = transaction.ledgerEntry {
                    editingLedgerEntry = entry
                } else {
                    editingPersonalTransaction = transaction
                }
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(AppTheme.brandEmerald)
        }
    }

    // MARK: - Empty States

    private var emptyLedgerView: some View {
        ScrollView {
            ContentUnavailableView {
                Label("No Transactions Yet", systemImage: "list.bullet.rectangle.portrait")
                    .foregroundStyle(AppTheme.brandEmerald)
            } description: {
                Text("Record an expense or income with the Emerald Orb or tap Add to begin your ledger.")
                    .foregroundStyle(AppTheme.textSecondary)
            } actions: {
                Button {
                    isPresentingAddSheet = true
                } label: {
                    Text("Add Transaction")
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

    private var noMatchesEmptyState: some View {
        ContentUnavailableView {
            Label("No Matching Transactions", systemImage: "line.3.horizontal.decrease.circle")
                .foregroundStyle(AppTheme.brandEmerald)
        } description: {
            Text("Adjust your search query or filters to view matching activity.")
                .foregroundStyle(AppTheme.textSecondary)
        } actions: {
            Button("Clear Filters") {
                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                    viewModel.resetFilters()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.brandEmerald)
        }
    }

    // MARK: - End TransactionsView Helpers
}

/// Deterministic calendar-day group model for the cardless Transactions ledger.
struct TransactionDateGroup: Identifiable {
    let dayStart: Date
    let title: String
    let items: [Transaction]
    let netPersonalDelta: Decimal?

    var id: Date { dayStart }
}

enum TransactionDateGroupBuilder {
    private static let calendarDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMMM yyyy"
        return formatter
    }()

    static func formattedDayTitle(
        for dayStart: Date,
        referenceNow: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        if calendar.isDate(dayStart, inSameDayAs: referenceNow) {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceNow),
           calendar.isDate(dayStart, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        calendarDateFormatter.calendar = calendar
        calendarDateFormatter.timeZone = calendar.timeZone
        return calendarDateFormatter.string(from: dayStart)
    }

    static func build(
        from items: [Transaction],
        referenceNow: Date = .now,
        calendar: Calendar = .current
    ) -> [TransactionDateGroup] {
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: $0.date) }
        let sortedDays = grouped.keys.sorted(by: >)

        return sortedDays.map { dayStart in
            let dayItems = (grouped[dayStart] ?? []).sorted { $0.date > $1.date }
            let title = formattedDayTitle(for: dayStart, referenceNow: referenceNow, calendar: calendar)

            let personalItems = dayItems.filter { $0.isPersonalCashflow }
            let personalNet: Decimal? = personalItems.isEmpty
                ? nil
                : personalItems.reduce(Decimal.zero) { running, tx in
                    running + (tx.type == .income ? tx.amount : -tx.amount)
                }

            return TransactionDateGroup(
                dayStart: dayStart,
                title: title,
                items: dayItems,
                netPersonalDelta: personalNet
            )
        }
    }
}

private extension TransactionPeriodFilterPreset {
    var chipTitle: String {
        switch self {
        case .all: return "All Dates"
        case .today: return "Today"
        case .month: return "This Month"
        }
    }

    var displayTitle: String {
        switch self {
        case .all: return "All Recorded Activity"
        case .today: return "Today's Activity"
        case .month: return "This Month"
        }
    }
}

#Preview {
    TransactionsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
