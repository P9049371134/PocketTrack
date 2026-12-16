//
//  BudgetView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI
import UserNotifications

struct BudgetView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Budget.createdAt) private var allBudgets: [Budget]
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]

    @State private var viewModel: BudgetViewModel
    @State private var sheetConfig: BudgetSheetConfig?
    @State private var budgetPendingDelete: Budget?
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    init(initialMonth: Date = .now) {
        _viewModel = State(initialValue: BudgetViewModel(initialMonth: initialMonth))
    }

    private struct BudgetSheetConfig: Identifiable {
        let id = UUID()
        let kind: BudgetKind
        let editingBudget: Budget?
    }

    var body: some View {
        let overallEval = viewModel.overallEvaluation(from: allBudgets, transactions: transactions)
        let overallBudgetModel = viewModel.overallBudget(from: allBudgets)
        let categoryBudgets = viewModel.categoryBudgets(from: allBudgets)
        let categoryEvals = viewModel.categoryEvaluations(from: allBudgets, transactions: transactions)
        let activeAlerts = ([overallEval].compactMap { $0 } + categoryEvals).filter { $0.alertState != .normal }

        ScrollView {
            VStack(spacing: 16) {
                monthSwitcherCard
                notificationStatusCard

                if !activeAlerts.isEmpty {
                    alertsCard(activeAlerts)
                }

                overallBudgetCard(evaluation: overallEval, model: overallBudgetModel)
                categoryBudgetsSection(budgets: categoryBudgets, evaluations: categoryEvals)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .animation(AppMotion.snappy(reduceMotion), value: activeAlerts.count)
            .animation(AppMotion.snappy(reduceMotion), value: categoryEvals.count)
        }
        .background(AppTheme.screenBackground)
        .navigationTitle("Budgets")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        sheetConfig = BudgetSheetConfig(kind: .overall, editingBudget: overallBudgetModel)
                    } label: {
                        Label(
                            overallBudgetModel == nil ? "Set Monthly Budget" : "Edit Monthly Budget",
                            systemImage: "wallet.bifold"
                        )
                    }
                    Button {
                        sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: nil)
                    } label: {
                        Label("Add Category Budget", systemImage: "plus.circle")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Budget")
            }
        }
        .sheet(item: $sheetConfig) { config in
            BudgetFormView(
                kind: config.kind,
                monthDate: viewModel.selectedMonth,
                editingBudget: config.editingBudget
            )
        }
        .confirmationDialog(
            "Delete this budget?",
            isPresented: Binding(
                get: { budgetPendingDelete != nil },
                set: { if !$0 { budgetPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = budgetPendingDelete {
                Button("Delete Budget", role: .destructive) {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        _ = viewModel.delete(target, in: modelContext)
                        budgetPendingDelete = nil
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                budgetPendingDelete = nil
            }
        } message: {
            Text("Deleting a budget does not erase or modify any saved transactions.")
        }
        .alert(
            "Delete Failed",
            isPresented: Binding(
                get: { viewModel.deleteErrorMessage != nil },
                set: { if !$0 { viewModel.clearDeleteError() } }
            )
        ) {
            if viewModel.failedDeleteBudget != nil {
                Button("Retry") {
                    _ = viewModel.retryFailedDelete(in: modelContext)
                }
            }
            Button("Cancel", role: .cancel) {
                viewModel.clearDeleteError()
            }
        } message: {
            Text(viewModel.deleteErrorMessage ?? "")
        }
        .task {
            notificationStatus = await LocalBudgetNotificationScheduler.shared.authorizationStatus()
            await BudgetService.evaluateAndNotifyIfNeeded(
                budgets: allBudgets,
                transactions: transactions,
                in: modelContext
            )
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task {
                notificationStatus = await LocalBudgetNotificationScheduler.shared.authorizationStatus()
                await BudgetService.evaluateAndNotifyIfNeeded(
                    budgets: allBudgets,
                    transactions: transactions,
                    in: modelContext
                )
            }
        }
        .onChange(of: transactions.count) { _, _ in
            Task {
                await BudgetService.evaluateAndNotifyIfNeeded(
                    budgets: allBudgets,
                    transactions: transactions,
                    in: modelContext
                )
            }
        }
        .onChange(of: allBudgets.count) { _, _ in
            Task {
                await BudgetService.evaluateAndNotifyIfNeeded(
                    budgets: allBudgets,
                    transactions: transactions,
                    in: modelContext
                )
            }
        }
    }

    private var monthSwitcherCard: some View {
        SummaryCardView {
            HStack {
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        viewModel.moveMonth(by: -1)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Previous month")

                Spacer()

                VStack(spacing: 2) {
                    Text(viewModel.monthTitle())
                        .font(.headline.weight(.semibold))
                    Text("Historical monthly budgets stay preserved")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Spacer()

                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        viewModel.moveMonth(by: 1)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Next month")
            }
        }
    }

    private var notificationStatusCard: some View {
        SummaryCardView {
            HStack(spacing: 12) {
                Image(systemName: notificationStatus == .authorized ? "bell.badge.fill" : "bell.slash")
                    .font(.title3)
                    .foregroundStyle(notificationStatus == .authorized ? AppTheme.positive : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Budget Alerts (80% & 100%)")
                        .font(.subheadline.weight(.medium))
                    Text(notificationStatusDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if notificationStatus == .notDetermined {
                    Button("Enable") {
                        Task {
                            _ = await LocalBudgetNotificationScheduler.shared.requestAuthorization()
                            notificationStatus = await LocalBudgetNotificationScheduler.shared.authorizationStatus()
                            await BudgetService.evaluateAndNotifyIfNeeded(
                                budgets: allBudgets,
                                transactions: transactions,
                                in: modelContext
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private var notificationStatusDescription: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral:
            return "Local alerts and in-app warnings are active."
        case .denied:
            return "Notifications denied in iOS Settings. In-app warnings remain active."
        case .notDetermined:
            return "In-app warnings active. Enable local notifications?"
        @unknown default:
            return "In-app warnings remain active."
        }
    }

    private func alertsCard(_ alerts: [BudgetEvaluation]) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Label("Active Budget Warnings", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)

                ForEach(alerts) { alert in
                    let isExceeded = alert.alertState == .exceeded100
                    HStack(spacing: 10) {
                        Image(systemName: isExceeded ? "xmark.octagon.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(isExceeded ? AppTheme.negative : AppTheme.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(alert.title) • \(LedgerCalculator.formattedPercentage(alert.usagePercentage)) used")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(
                                isExceeded
                                    ? "Budget exceeded by \(INRFormatter.string(from: -alert.remaining))"
                                    : "Approaching limit: \(INRFormatter.string(from: alert.remaining)) remaining"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    if alert.id != alerts.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private func overallBudgetCard(evaluation: BudgetEvaluation?, model: Budget?) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Overall Monthly Budget")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let model {
                        Button("Edit") {
                            sheetConfig = BudgetSheetConfig(kind: .overall, editingBudget: model)
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                if let evaluation {
                    budgetProgressDetails(evaluation)
                } else {
                    ContentUnavailableView {
                        Label("No Monthly Limit Set", systemImage: "wallet.bifold")
                    } description: {
                        Text("Set an overall spending cap for \(viewModel.monthTitle()).")
                    } actions: {
                        Button("Set Monthly Budget") {
                            sheetConfig = BudgetSheetConfig(kind: .overall, editingBudget: nil)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func categoryBudgetsSection(budgets: [Budget], evaluations: [BudgetEvaluation]) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Category Budgets")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: nil)
                    } label: {
                        Label("Add", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                    }
                }

                if evaluations.isEmpty {
                    ContentUnavailableView(
                        "No Category Budgets",
                        systemImage: "square.grid.2x2",
                        description: Text("Track limits for categories like Food, Transport, or Shopping.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                } else {
                    ForEach(evaluations) { evaluation in
                        let matchingModel = budgets.first { $0.id == evaluation.id }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(
                                    evaluation.title,
                                    systemImage: CategoryCatalog.safeSymbolName(evaluation.iconName)
                                )
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(
                                    AppTheme.accessibleCategoryTint(hex: evaluation.colorHex, colorScheme: colorScheme)
                                )
                                Spacer()
                                if let matchingModel {
                                    Menu {
                                        Button {
                                            sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: matchingModel)
                                        } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        Button(role: .destructive) {
                                            budgetPendingDelete = matchingModel
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .foregroundStyle(.secondary)
                                            .frame(minWidth: 36, minHeight: 36)
                                            .contentShape(Rectangle())
                                    }
                                    .accessibilityLabel("\(evaluation.title) budget options")
                                }
                            }

                            budgetProgressDetails(evaluation)
                        }

                        if evaluation.id != evaluations.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func budgetProgressDetails(_ evaluation: BudgetEvaluation) -> some View {
        let barColor: Color = switch evaluation.alertState {
        case .normal: AppTheme.positive
        case .warning80: AppTheme.warning
        case .exceeded100: AppTheme.negative
        }

        let clampedPercentage = min(max(evaluation.usagePercentage, .zero), Decimal(100))
        let progressFraction = NSDecimalNumber(decimal: clampedPercentage).doubleValue / 100.0

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Spent \(INRFormatter.string(from: evaluation.spent)) of \(INRFormatter.string(from: evaluation.limit))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Spacer()
                Text(LedgerCalculator.formattedPercentage(evaluation.usagePercentage))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(barColor)
                    .fixedSize(horizontal: true, vertical: false)
            }

            ProgressView(value: progressFraction)
                .tint(barColor)
                .animation(AppMotion.smooth(reduceMotion, duration: 0.3), value: progressFraction)

            HStack {
                Text(evaluation.isOverBudget ? "Exceeded by" : "Remaining")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                AmountText(
                    amount: evaluation.isOverBudget ? -evaluation.remaining : evaluation.remaining,
                    colorOverride: evaluation.isOverBudget ? AppTheme.negative : AppTheme.positive,
                    font: .caption.weight(.semibold)
                )
            }
        }
    }
}

#Preview {
    NavigationStack {
        BudgetView()
    }
    .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
