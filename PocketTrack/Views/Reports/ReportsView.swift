//
//  ReportsView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct ReportsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]
    @Query(sort: \Friend.name) private var friends: [Friend]
    @Query(sort: \Budget.createdAt) private var budgets: [Budget]

    @State private var viewModel = ReportsViewModel()
    @State private var budgetViewModel = BudgetViewModel()
    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @State private var isShowingBudgetsFromDeepLink = false
    @ScaledMetric(relativeTo: .largeTitle) private var netSavingsSize: CGFloat = 30

    var body: some View {
        let range = viewModel.currentRange()
        let summary = viewModel.reportSummary(from: transactions)
        let categories = viewModel.categoryBreakdown(from: transactions)
        let comparisonBuckets = viewModel.comparisonBuckets(from: transactions)
        let friendSummary = viewModel.friendSummary(from: friends)
        let currentOverallBudget = budgetViewModel.overallEvaluation(from: budgets, transactions: transactions)
        let activeBudgetAlerts = budgetViewModel.activeAlerts(from: budgets, transactions: transactions)

        NavigationStack {
            ScrollView {
                VStack(spacing: AppTheme.sectionSpacing) {
                    periodSelectorCard(range: range)
                    budgetShortcutCard(overall: currentOverallBudget, alerts: activeBudgetAlerts)

                    if summary.transactionCount == 0 && friends.isEmpty {
                        ContentUnavailableView(
                            "No Personal Transactions in Period",
                            systemImage: "chart.pie",
                            description: Text("No personal income or expenses recorded for \(range.title).")
                        )
                        .padding(.vertical, 24)
                    } else {
                        dashboardMetricsCard(summary: summary, range: range)
                        CategoryChartCard(
                            items: categories,
                            totalExpenses: summary.totalExpenses,
                            range: range
                        )
                        IncomeExpenseChartCard(
                            granularity: $viewModel.comparisonGranularity,
                            buckets: comparisonBuckets,
                            summary: summary
                        )
                        PaymentMethodChartCard(summary: summary)
                        friendLedgerCard(friendSummary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedPeriod)
                .animation(AppMotion.smooth(reduceMotion, duration: 0.24), value: summary.transactionCount)
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("Reports")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        BudgetView()
                    } label: {
                        Label("Budgets", systemImage: "wallet.bifold")
                    }
                }
            }
            .navigationDestination(isPresented: $isShowingBudgetsFromDeepLink) {
                BudgetView()
            }
            .onAppear {
                if deepLinkRouter.shouldOpenBudgetsFromReports {
                    deepLinkRouter.shouldOpenBudgetsFromReports = false
                    isShowingBudgetsFromDeepLink = true
                }
            }
            .onChange(of: deepLinkRouter.shouldOpenBudgetsFromReports) { _, shouldOpen in
                if shouldOpen {
                    deepLinkRouter.shouldOpenBudgetsFromReports = false
                    isShowingBudgetsFromDeepLink = true
                }
            }
            .task {
                await BudgetService.evaluateAndNotifyIfNeeded(
                    budgets: budgets,
                    transactions: transactions,
                    in: modelContext
                )
            }
            .onChange(of: transactions.count) { _, _ in
                Task {
                    await BudgetService.evaluateAndNotifyIfNeeded(
                        budgets: budgets,
                        transactions: transactions,
                        in: modelContext
                    )
                }
            }
        }
    }

    private func periodSelectorCard(range: DateRangeWindow) -> some View {
        SummaryCardView {
            VStack(spacing: 12) {
                Picker("Period", selection: $viewModel.selectedPeriod) {
                    ForEach(ReportPeriodKind.allCases) { period in
                        Text(period.displayName).tag(period)
                    }
                }
                .pickerStyle(.segmented)

                if viewModel.selectedPeriod == .custom {
                    VStack(spacing: 8) {
                        DatePicker("From", selection: $viewModel.customStartDate, displayedComponents: .date)
                            .font(.subheadline)
                        DatePicker("To", selection: $viewModel.customEndDate, displayedComponents: .date)
                            .font(.subheadline)
                    }
                } else {
                    HStack {
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.movePeriod(by: -1)
                            }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Previous period")

                        Spacer()

                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.resetToCurrentPeriod()
                            }
                        } label: {
                            Text(range.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Period: \(range.title)")
                        .accessibilityHint("Double-tap to jump back to current period")

                        Spacer()

                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.movePeriod(by: 1)
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Next period")
                    }
                }
            }
        }
    }

    private func budgetShortcutCard(overall: BudgetEvaluation?, alerts: [BudgetEvaluation]) -> some View {
        NavigationLink {
            BudgetView()
        } label: {
            SummaryCardView {
                HStack(spacing: 12) {
                    Image(systemName: alerts.isEmpty ? "wallet.bifold.fill" : "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(alerts.isEmpty ? AppTheme.brandEmerald : (alerts.contains { $0.alertState == .exceeded100 } ? AppTheme.negative : AppTheme.warning))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Monthly Budgets")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)

                        if let topAlert = alerts.first {
                            Text("\(topAlert.title): \(LedgerCalculator.formattedPercentage(topAlert.usagePercentage)) used")
                                .font(.caption)
                                .foregroundStyle(topAlert.alertState == .exceeded100 ? AppTheme.negative : AppTheme.warning)
                        } else if let overall {
                            Text("\(INRFormatter.string(from: overall.spent)) of \(INRFormatter.string(from: overall.limit)) spent (\(LedgerCalculator.formattedPercentage(overall.usagePercentage)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Set overall and category spending limits")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
    }

    private func dashboardMetricsCard(summary: PeriodReportSummary, range: DateRangeWindow) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Financial Summary")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(summary.transactionCount) \(summary.transactionCount == 1 ? "tx" : "txs")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Net Savings")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    AmountText(
                        amount: summary.netSavings,
                        signed: summary.netSavings != .zero,
                        font: .system(size: netSavingsSize, weight: .bold, design: .rounded)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                }

                Divider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Total Income")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: summary.totalIncome,
                            colorOverride: summary.totalIncome > .zero ? AppTheme.positive : AppTheme.neutral,
                            font: .subheadline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Personal Expenses")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AmountText(
                            amount: summary.totalExpenses > .zero ? -summary.totalExpenses : .zero,
                            colorOverride: summary.totalExpenses > .zero ? AppTheme.negative : AppTheme.neutral,
                            font: .subheadline.weight(.semibold)
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()

                HStack {
                    Text("Average Daily Spending (\(range.dayCount) \(range.dayCount == 1 ? "day" : "days"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    AmountText(
                        amount: summary.averageDailySpending,
                        colorOverride: .primary,
                        font: .subheadline.weight(.semibold)
                    )
                }
            }
        }
    }

    private func friendLedgerCard(_ friendSummary: FriendLedgerSummary) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Friends Ledger (Excluded from Personal Reports)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                HStack {
                    Text("Net Friend Balance")
                        .font(.subheadline)
                    Spacer()
                    AmountText(
                        amount: friendSummary.netBalance,
                        signed: friendSummary.netBalance != .zero,
                        font: .subheadline.weight(.semibold)
                    )
                }
            }
        }
    }
}

#Preview {
    ReportsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
