//
//  ReportsView.swift
//  PocketTrack
//
//  Emerald Intelligence Stage C Financial Insights experience:
//  1. Financial Insights header (with Privacy Mode & Budgets entry)
//  2. Compact period selector (Day / Week / Month / Custom + steppers)
//  3. Interactive Category Spending Ring (SectorMark)
//  4. Income, Expenses & Net Recorded Cashflow + Equivalent Period Comparison
//  5. Daily & Cumulative Spending interactive charts
//  6. Signature Spending Rhythm monthly calendar heatmap
//  7. Weekly Spending breakdown with explicit partial-period labels
//  8. Payment Habits (UPI & Cash)
//  9. Budget Performance
//  10. Deterministic Spending Behaviour Insights
//  11. Contextual Explore with Intelligence prompts
//

import SwiftData
import SwiftUI

struct ReportsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]
    @Query(sort: \Budget.createdAt) private var budgets: [Budget]

    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false

    @State private var viewModel = ReportsViewModel()
    @State private var isShowingBudgetsFromDeepLink = false
    @State private var hapticPeriodTrigger = 0

    private let periodOptions: [ReportPeriodKind] = [.daily, .weekly, .monthly, .custom]

    var body: some View {
        let now = Date.now
        let calendar = Calendar.current

        // Single-pass derived datasets reused across all Reports visualizations.
        let snapshot = viewModel.analyticsSnapshot(
            from: transactions,
            referenceNow: now,
            calendar: calendar
        )
        let rhythmSnapshot = viewModel.spendingRhythmSnapshot(
            from: transactions,
            referenceNow: now,
            calendar: calendar
        )
        let budgetAnchor = viewModel.selectedPeriod == .monthly ? viewModel.anchorDate : now
        let budgetEvaluations = BudgetService.budgets(in: budgetAnchor, from: budgets, calendar: calendar)
            .map { BudgetService.evaluate($0, transactions: transactions, calendar: calendar) }
        let comparisonBuckets = viewModel.comparisonBuckets(from: transactions, calendar: calendar)

        let selectedCategoryName = snapshot.categories
            .first(where: { $0.id == viewModel.selectedCategoryID })?.name

        let canMoveNextRhythmMonth = !calendar.isDate(viewModel.rhythmMonthAnchor, equalTo: now, toGranularity: .month)
            && viewModel.rhythmMonthAnchor < now

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                    // 1 & 2. Compact editorial period controls
                    periodSelectorSection(range: snapshot.range, referenceNow: now, calendar: calendar)

                    // 3. Signature Interactive Spending Ring
                    ReportsSpendingRingView(
                        categories: snapshot.categories,
                        totalExpenses: snapshot.summary.totalExpenses,
                        range: snapshot.range,
                        isPrivacyMasked: isPrivacyMasked,
                        selectedCategoryID: $viewModel.selectedCategoryID
                    )

                    sectionHairline

                    // 4. Income, Expenses & Net Recorded Cashflow + Equivalent Comparison
                    ReportsCashflowSection(
                        summary: snapshot.summary,
                        comparison: snapshot.periodComparison,
                        comparisonBuckets: comparisonBuckets,
                        comparisonGranularity: viewModel.comparisonGranularity,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    sectionHairline

                    // 5. Daily & Cumulative Spending Interactive Charts
                    ReportsDailyCumulativeSection(
                        dailySeries: snapshot.dailySeries,
                        rangeTitle: snapshot.range.title,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    sectionHairline

                    // 6. Signature Spending Rhythm Monthly Calendar Heatmap
                    SpendingRhythmCalendarView(
                        snapshot: rhythmSnapshot,
                        isPrivacyMasked: isPrivacyMasked,
                        onPreviousMonth: {
                            viewModel.moveRhythmMonth(by: -1, calendar: calendar)
                        },
                        onNextMonth: {
                            viewModel.moveRhythmMonth(by: 1, calendar: calendar)
                        },
                        canMoveNextMonth: canMoveNextRhythmMonth
                    )

                    sectionHairline

                    // 7. Weekly Spending Analysis
                    ReportsWeeklySpendingSection(
                        weeklyBuckets: snapshot.weeklyBuckets,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    sectionHairline

                    // 8. Payment Habits
                    ReportsPaymentHabitsSection(
                        habits: snapshot.paymentHabits,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    sectionHairline

                    // 9. Budget Performance
                    ReportsBudgetPerformanceSection(
                        evaluations: budgetEvaluations,
                        monthAnchor: budgetAnchor,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    sectionHairline

                    // 10. Deterministic Spending Behaviour Insights
                    ReportsInsightsSection(
                        insights: snapshot.insights,
                        budgetEvaluations: budgetEvaluations,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    sectionHairline

                    // 11. Explore with Intelligence
                    ReportsExploreIntelligenceSection(
                        range: snapshot.range,
                        selectedCategoryName: selectedCategoryName,
                        isPrivacyMasked: isPrivacyMasked
                    ) { prompt in
                        deepLinkRouter.openAIWithReportsContext(
                            prompt: prompt,
                            periodTitle: snapshot.range.title,
                            startDate: snapshot.range.start,
                            endDate: snapshot.range.displayEnd,
                            selectedCategoryName: isPrivacyMasked ? nil : selectedCategoryName
                        )
                    }

                    Text("Personal financial insights strictly separate personal cashflow from Friend Ledger receivables and repayments.")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, AppTheme.Spacing.xs)
                }
                .padding(.horizontal, AppTheme.Spacing.gutter)
                .padding(.top, AppTheme.Spacing.xs)
                .padding(.bottom, AppTheme.Spacing.md)
                .animation(AppMotion.smooth(reduceMotion, duration: 0.25), value: viewModel.selectedPeriod)
                .animation(AppMotion.smooth(reduceMotion, duration: 0.25), value: viewModel.anchorDate)
                .animation(AppMotion.snappy(reduceMotion), value: isPrivacyMasked)
            }
            .tracksOrbScrollMotion()
            .emeraldOrbScrollClearance(dynamicTypeSize.isAccessibilitySize ? 104 : 88)
            .background(EmeraldFlowBackdrop())
            .navigationTitle("Financial Insights")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            isPrivacyMasked.toggle()
                        }
                    } label: {
                        Label(
                            isPrivacyMasked ? "Show Amounts" : "Hide Amounts",
                            systemImage: isPrivacyMasked ? "eye.slash" : "eye"
                        )
                    }
                    .accessibilityLabel(isPrivacyMasked ? "Show report amounts" : "Hide report amounts")

                    NavigationLink {
                        BudgetView(initialMonth: budgetAnchor)
                    } label: {
                        Label("Budgets", systemImage: "target")
                    }
                    .accessibilityLabel("Manage monthly budgets")
                }
            }
            .navigationDestination(isPresented: $isShowingBudgetsFromDeepLink) {
                BudgetView(initialMonth: budgetAnchor)
            }
            .onAppear {
                if deepLinkRouter.shouldOpenBudgetsFromReports {
                    deepLinkRouter.shouldOpenBudgetsFromReports = false
                    isShowingBudgetsFromDeepLink = true
                }
            }
            .onChange(of: deepLinkRouter.shouldOpenBudgetsFromReports) { _, newValue in
                if newValue {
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
            .sensoryFeedback(.selection, trigger: hapticPeriodTrigger) { _, _ in
                AppAppearanceSettings.shared.hapticsEnabled
            }
        }
    }

    // MARK: - Period Selector

    private func periodSelectorSection(
        range: DateRangeWindow,
        referenceNow: Date,
        calendar: Calendar
    ) -> some View {
        let isViewingCurrentPeriod = viewModel.selectedPeriod != .custom && range.contains(referenceNow)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Picker("Reporting period", selection: $viewModel.selectedPeriod) {
                ForEach(periodOptions, id: \.self) { period in
                    Text(shortTitle(for: period)).tag(period)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: viewModel.selectedPeriod) { _, _ in
                viewModel.selectedCategoryID = nil
                hapticPeriodTrigger += 1
            }

            if viewModel.selectedPeriod == .custom {
                VStack(spacing: AppTheme.Spacing.sm) {
                    DatePicker(
                        "From",
                        selection: $viewModel.customStartDate,
                        displayedComponents: .date
                    )
                    .font(AppTheme.Typography.rowTitle)

                    Divider()
                        .overlay(AppTheme.separator.opacity(0.6))

                    DatePicker(
                        "To",
                        selection: $viewModel.customEndDate,
                        in: viewModel.customStartDate...,
                        displayedComponents: .date
                    )
                    .font(AppTheme.Typography.rowTitle)
                }
                .padding(AppTheme.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                        .fill(AppTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                        .strokeBorder(AppTheme.separator.opacity(0.65), lineWidth: 0.6)
                )
            } else {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Button {
                        performMotion(reduceMotion, animation: AppMotion.smooth(reduceMotion)) {
                            viewModel.movePeriod(by: -1, calendar: calendar)
                            viewModel.selectedCategoryID = nil
                        }
                        hapticPeriodTrigger += 1
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(AppTheme.secondarySurface.opacity(0.75)))
                    }
                    .buttonStyle(TactileButtonStyle())
                    .accessibilityLabel("Previous \(shortTitle(for: viewModel.selectedPeriod).lowercased())")

                    VStack(spacing: 2) {
                        Text(range.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        if !isViewingCurrentPeriod {
                            Button("Jump to current") {
                                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                    viewModel.resetToCurrentPeriod()
                                    viewModel.selectedCategoryID = nil
                                }
                                hapticPeriodTrigger += 1
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    Button {
                        performMotion(reduceMotion, animation: AppMotion.smooth(reduceMotion)) {
                            viewModel.movePeriod(by: 1, calendar: calendar)
                            viewModel.selectedCategoryID = nil
                        }
                        hapticPeriodTrigger += 1
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(AppTheme.secondarySurface.opacity(0.75)))
                    }
                    .buttonStyle(TactileButtonStyle())
                    .accessibilityLabel("Next \(shortTitle(for: viewModel.selectedPeriod).lowercased())")
                }
            }
        }
    }

    private func shortTitle(for period: ReportPeriodKind) -> String {
        switch period {
        case .daily: return "Day"
        case .weekly: return "Week"
        case .monthly: return "Month"
        case .custom: return "Custom"
        }
    }

    private var sectionHairline: some View {
        Divider()
            .overlay(AppTheme.separator.opacity(0.65))
    }
}

#Preview {
    ReportsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
