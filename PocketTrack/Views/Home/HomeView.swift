//
//  HomeView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct HomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]
    @Query(sort: \Friend.name) private var friends: [Friend]

    @State private var viewModel = HomeViewModel()
    @State private var isPresentingAddSheet = false
    @State private var isPresentingReceiptScanner = false
    @State private var isPresentingSmartAdd = false
    @State private var isPresentingAIAssistant = false
    @State private var stagedReceiptDraft: ReceiptExpenseDraft?
    @State private var activeReceiptDraft: ReceiptExpenseDraft?
    @State private var stagedSmartDraft: SmartAddConfirmedDraft?
    @State private var activeSmartPersonalDraft: SmartPersonalTransactionDraft?
    @State private var activeSmartFriendDraft: SmartFriendLedgerDraft?
    @State private var showScannedSaveBanner = false
    @State private var bannerSuccessMessage = "Expense saved with scanned receipt."
    @State private var isPresentingSearch = false
    @State private var editingLedgerEntry: FriendLedgerEntry?
    @ScaledMetric(relativeTo: .largeTitle) private var heroAmountSize: CGFloat = 32

    var body: some View {
        let personal = viewModel.personalSummary(for: transactions)
        let friendSummary = viewModel.friendSummary(for: friends)
        let recent = viewModel.recentTransactions(from: transactions)

        NavigationStack {
            ScrollView {
                VStack(spacing: AppTheme.sectionSpacing) {
                    if showScannedSaveBanner {
                        InlineNoticeView(
                            message: bannerSuccessMessage,
                            tone: .info,
                            systemImage: "checkmark.circle.fill"
                        )
                    }
                    personalOverviewCard(personal)
                    quickActionsStrip
                    aiAssistantLauncherCard
                    expenseMetricsGrid(personal)
                    paymentSplitCard(personal)
                    friendLedgerOverviewCard(friendSummary)
                    recentActivitySection(recent)
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.md)
                .animation(AppMotion.snappy(reduceMotion, duration: 0.22), value: recent.count)
                .animation(
                    AppMotion.smooth(reduceMotion, duration: 0.24),
                    value: personal.totalIncome + personal.totalExpenses + friendSummary.totalOwedToMe + friendSummary.totalIOwe
                )
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("PocketTrack")
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        DeepLinkRouter.shared.presentQuickAdd(QuickAddDraft())
                    } label: {
                        Label("Quick Add", systemImage: "bolt.circle")
                    }
                    .accessibilityLabel("Quick Add")

                    Button {
                        isPresentingReceiptScanner = true
                    } label: {
                        Label("Scan Receipt", systemImage: "doc.viewfinder")
                    }
                    .accessibilityLabel("Scan Receipt")
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        isPresentingSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Global Search")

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
            .sheet(
                isPresented: $isPresentingReceiptScanner,
                onDismiss: {
                    if let draft = stagedReceiptDraft {
                        activeReceiptDraft = draft
                        stagedReceiptDraft = nil
                    }
                }
            ) {
                ReceiptScannerView { draft in
                    stagedReceiptDraft = draft
                }
            }
            .sheet(item: $activeReceiptDraft) { draft in
                TransactionFormView(receiptDraft: draft) {
                    showSuccessBanner("Expense saved with scanned receipt.")
                }
            }
            .sheet(
                isPresented: $isPresentingSmartAdd,
                onDismiss: {
                    if let confirmed = stagedSmartDraft {
                        stagedSmartDraft = nil
                        switch confirmed {
                        case .personal(let draft):
                            activeSmartPersonalDraft = draft
                        case .friendLedger(let draft):
                            activeSmartFriendDraft = draft
                        }
                    }
                }
            ) {
                SmartAddView { confirmed in
                    stagedSmartDraft = confirmed
                }
            }
            .sheet(item: $activeSmartPersonalDraft) { draft in
                TransactionFormView(smartDraft: draft) {
                    showSuccessBanner("Transaction saved from Smart Add.")
                }
            }
            .sheet(item: $activeSmartFriendDraft) { draft in
                FriendLedgerEntryFormView(
                    defaultKind: draft.ledgerKind,
                    smartDraft: draft
                )
            }
            .sheet(isPresented: $isPresentingSearch) {
                GlobalSearchView()
            }
            .sheet(isPresented: $isPresentingAIAssistant) {
                AIChatView()
            }
            .sheet(item: $editingLedgerEntry) { ledgerEntry in
                FriendLedgerEntryFormView(
                    preselectedFriend: ledgerEntry.friend,
                    editingEntry: ledgerEntry,
                    lockFriendSelection: true
                )
            }
        }
    }

    private var quickActionsStrip: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            quickActionButton(title: "Quick Add", systemImage: "bolt.circle.fill", tint: .accentColor) {
                DeepLinkRouter.shared.presentQuickAdd(QuickAddDraft())
            }
            quickActionButton(title: "Smart Add", systemImage: "sparkles", tint: AppTheme.brandEmerald) {
                isPresentingSmartAdd = true
            }
            quickActionButton(title: "Scan Receipt", systemImage: "doc.viewfinder", tint: .accentColor) {
                isPresentingReceiptScanner = true
            }
        }
    }

    private func quickActionButton(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                    .fill(AppTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                    .strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
            )
        }
        .buttonStyle(TactileButtonStyle())
    }

    private var aiAssistantLauncherCard: some View {
        Button {
            isPresentingAIAssistant = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [AppTheme.brandNavy, AppTheme.brandEmerald], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 42, height: 42)
                    Image(systemName: "brain.head.profile")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("PocketTrack AI")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Offline")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.12)))
                    }
                    Text("Ask about spending, charts, forecasts & financial plans")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                    .fill(AppTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                    .strokeBorder(AppTheme.brandEmerald.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
        .accessibilityLabel("Open PocketTrack Offline AI Assistant")
    }

    private func showSuccessBanner(_ message: String) {
        bannerSuccessMessage = message
        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
            showScannedSaveBanner = true
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                showScannedSaveBanner = false
            }
        }
    }

    private func personalOverviewCard(_ personal: PersonalFinancialSummary) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Net Personal Cashflow")
                        .font(AppTheme.Typography.cardTitle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Excludes friend ledger")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(AppTheme.brandNavy.opacity(0.10))
                        )
                }

                AmountText(
                    amount: personal.netCashflow,
                    signed: personal.netCashflow != .zero,
                    font: .system(size: heroAmountSize, weight: .bold, design: .rounded)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                Divider()

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Total Income", systemImage: "arrow.down.left")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: personal.totalIncome,
                            colorOverride: personal.totalIncome > 0 ? AppTheme.positive : AppTheme.neutral,
                            font: .subheadline.weight(.semibold)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Label("Total Expenses", systemImage: "arrow.up.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: personal.totalExpenses > 0 ? -personal.totalExpenses : .zero,
                            colorOverride: personal.totalExpenses > 0 ? AppTheme.negative : AppTheme.neutral,
                            font: .subheadline.weight(.semibold)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func expenseMetricsGrid(_ personal: PersonalFinancialSummary) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            SummaryCardView {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Today's Expenses", systemImage: "calendar")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    AmountText(
                        amount: personal.todayExpenses,
                        colorOverride: personal.todayExpenses > 0 ? AppTheme.negative : AppTheme.neutral,
                        font: .title3.weight(.bold)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SummaryCardView {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Monthly Expenses", systemImage: "calendar.badge.clock")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    AmountText(
                        amount: personal.monthlyExpenses,
                        colorOverride: personal.monthlyExpenses > 0 ? AppTheme.negative : AppTheme.neutral,
                        font: .title3.weight(.bold)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func paymentSplitCard(_ personal: PersonalFinancialSummary) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Expenses by Payment Method")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(PaymentMethod.upi.displayName, systemImage: PaymentMethod.upi.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: personal.upiExpenseTotal,
                            colorOverride: personal.upiExpenseTotal > 0 ? .primary : AppTheme.neutral,
                            font: .headline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Label(PaymentMethod.cash.displayName, systemImage: PaymentMethod.cash.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: personal.cashExpenseTotal,
                            colorOverride: personal.cashExpenseTotal > 0 ? .primary : AppTheme.neutral,
                            font: .headline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func friendLedgerOverviewCard(_ summary: FriendLedgerSummary) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Friend Ledger")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    AmountText(
                        amount: summary.netBalance,
                        signed: summary.netBalance != .zero,
                        font: .subheadline.weight(.semibold)
                    )
                }

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Owed to You")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: summary.totalOwedToMe,
                            colorOverride: summary.totalOwedToMe > 0 ? AppTheme.positive : AppTheme.neutral,
                            font: .headline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("You Owe")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: summary.totalIOwe > 0 ? -summary.totalIOwe : .zero,
                            colorOverride: summary.totalIOwe > 0 ? AppTheme.negative : AppTheme.neutral,
                            font: .headline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func recentActivitySection(_ recent: [Transaction]) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Recent Transactions")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !recent.isEmpty {
                        Button("Add") {
                            isPresentingAddSheet = true
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                if recent.isEmpty {
                    ContentUnavailableView {
                        Label("No Transactions Yet", systemImage: "indianrupeesign.circle")
                    } description: {
                        Text("Record your first UPI or Cash expense or income to start tracking.")
                    } actions: {
                        Button("Add Transaction") {
                            isPresentingAddSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } else {
                    ForEach(recent) { transaction in
                        if let ledgerEntry = transaction.ledgerEntry {
                            Button {
                                editingLedgerEntry = ledgerEntry
                            } label: {
                                TransactionRowView(transaction: transaction)
                            }
                            .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
                        } else {
                            NavigationLink {
                                TransactionDetailView(transaction: transaction)
                            } label: {
                                TransactionRowView(transaction: transaction)
                            }
                            .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
                        }

                        if transaction.id != recent.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }
}

#Preview {
    HomeView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
