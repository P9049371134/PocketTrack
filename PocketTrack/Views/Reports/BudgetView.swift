//
//  BudgetView.swift
//  PocketTrack
//
//  Emerald Intelligence monthly budget overview featuring spent/remaining/limit
//  hierarchy, mathematically grounded daily allowance, 80%/100% alert states,
//  and preserved threshold notification evaluation.
//

import SwiftData
import SwiftUI
import UserNotifications

struct BudgetView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false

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
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                if let deleteError = viewModel.deleteErrorMessage {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        InlineNoticeView(message: deleteError, tone: .error)
                        if viewModel.failedDeleteBudget != nil {
                            Button("Retry") {
                                _ = viewModel.retryFailedDelete(in: modelContext)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.brandEmerald)
                        }
                    }
                }

                monthHeaderBar

                notificationPermissionBanner

                if !activeAlerts.isEmpty {
                    alertsSection(activeAlerts)
                }

                overallBudgetHero(evaluation: overallEval, model: overallBudgetModel)

                EmeraldSectionDivider()

                categoryBudgetsSection(budgets: categoryBudgets, evaluations: categoryEvals)
            }
            .padding(.horizontal, AppTheme.Spacing.gutter)
            .padding(.top, AppTheme.Spacing.md)
            .padding(.bottom, AppTheme.Spacing.xl)
        }
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Budgets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        isPrivacyMasked.toggle()
                    }
                } label: {
                    Image(systemName: isPrivacyMasked ? "eye.slash" : "eye")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(isPrivacyMasked ? "Show budget amounts" : "Hide budget amounts")

                Button {
                    sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: nil)
                } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Add category budget")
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
            "Delete Budget?",
            isPresented: Binding(
                get: { budgetPendingDelete != nil },
                set: { if !$0 { budgetPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Budget", role: .destructive) {
                if let target = budgetPendingDelete {
                    budgetPendingDelete = nil
                    _ = viewModel.delete(target, in: modelContext)
                }
            }
            Button("Cancel", role: .cancel) {
                budgetPendingDelete = nil
            }
        } message: {
            Text("This removes the budget target for \(viewModel.monthTitle()). Recorded transactions are unchanged.")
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

    // MARK: - Month Header

    private var monthHeaderBar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button {
                performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                    viewModel.moveMonth(by: -1)
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(AppTheme.surface))
            }
            .buttonStyle(TactileButtonStyle())
            .accessibilityLabel("Previous month")

            Spacer()

            VStack(spacing: 2) {
                Text(viewModel.monthTitle())
                    .font(AppTheme.Typography.sectionTitle)
                    .foregroundStyle(AppTheme.textPrimary)
                Text("Personal expenses only")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            Spacer()

            Button {
                performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                    viewModel.moveMonth(by: 1)
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(AppTheme.surface))
            }
            .buttonStyle(TactileButtonStyle())
            .accessibilityLabel("Next month")
        }
    }

    // MARK: - Notification Status

    @ViewBuilder
    private var notificationPermissionBanner: some View {
        if notificationStatus == .notDetermined {
            SummaryCardView(padding: AppTheme.Spacing.md) {
                HStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: "bell.badge")
                        .font(.title3)
                        .foregroundStyle(AppTheme.brandEmerald)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Threshold Alerts")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        Text("Receive private local notifications at 80% and 100% of any budget.")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    Spacer()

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
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                }
            }
        } else if notificationStatus == .denied {
            InlineNoticeView(
                message: "Notifications are turned off in iOS Settings. In-app budget warnings remain active.",
                tone: .warning,
                systemImage: "bell.slash"
            )
        }
    }

    // MARK: - Active Alerts

    private func alertsSection(_ alerts: [BudgetEvaluation]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            EditorialSectionHeader("Attention Required")

            ForEach(alerts) { alert in
                let isExceeded = alert.alertState == .exceeded100
                let tint = isExceeded ? AppTheme.negative : AppTheme.warning
                let detailText: String = {
                    if isPrivacyMasked {
                        return isExceeded ? "Monthly limit exceeded" : "Approaching monthly limit"
                    }
                    let pct = LedgerCalculator.formattedPercentage(alert.usagePercentage)
                    if isExceeded {
                        return "\(pct)% used · over by \(INRFormatter.string(from: max(.zero, alert.spent - alert.limit)))"
                    }
                    return "\(pct)% used · \(INRFormatter.string(from: alert.remaining)) left"
                }()

                HStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: isExceeded ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(tint)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        Text(detailText)
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(tint)
                    }

                    Spacer()
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.sm + 2)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                        .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 0.75)
                )
            }
        }
    }

    // MARK: - Overall Monthly Budget

    private func overallBudgetHero(evaluation: BudgetEvaluation?, model: Budget?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            EditorialSectionHeader("Overall Monthly Budget") {
                if let model {
                    Menu {
                        Button {
                            sheetConfig = BudgetSheetConfig(kind: .overall, editingBudget: model)
                        } label: {
                            Label("Edit Target", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            budgetPendingDelete = model
                        } label: {
                            Label("Delete Budget", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Overall budget actions")
                }
            }

            if let evaluation {
                let tint = alertTint(for: evaluation.alertState)
                let fraction = min(max(NSDecimalNumber(decimal: evaluation.usagePercentage).doubleValue / 100.0, 0), 1)
                let allowance = viewModel.remainingDailyAllowance(for: evaluation)

                HeroSurfaceView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(evaluation.isOverBudget ? "Overspent by" : "Remaining")
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(AppTheme.textSecondary)

                                PrivacyMaskedAmountText(
                                    amount: evaluation.isOverBudget ? (evaluation.spent - evaluation.limit) : evaluation.remaining,
                                    colorOverride: tint,
                                    font: AppTheme.Typography.heroAmount,
                                    isPrivacyMasked: isPrivacyMasked
                                )
                                .minimumScaleFactor(0.75)
                                .lineLimit(1)
                            }

                            Spacer()

                            Text(isPrivacyMasked ? "••%" : "\(LedgerCalculator.formattedPercentage(evaluation.usagePercentage))%")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(tint)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule()
                                        .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.12))
                                )
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(AppTheme.controlBackground)
                                Capsule()
                                    .fill(tint)
                                    .frame(width: max(0, geo.size.width * fraction))
                                    .animation(AppMotion.smooth(reduceMotion, duration: 0.3), value: fraction)
                            }
                        }
                        .frame(height: 8)

                        HStack(spacing: AppTheme.Spacing.lg) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Spent")
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                PrivacyMaskedAmountText(
                                    amount: evaluation.spent,
                                    colorOverride: AppTheme.textPrimary,
                                    font: .subheadline.weight(.semibold),
                                    isPrivacyMasked: isPrivacyMasked
                                )
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Monthly Limit")
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                PrivacyMaskedAmountText(
                                    amount: evaluation.limit,
                                    colorOverride: AppTheme.textPrimary,
                                    font: .subheadline.weight(.semibold),
                                    isPrivacyMasked: isPrivacyMasked
                                )
                            }

                            Spacer(minLength: 0)
                        }

                        if let allowance {
                            HStack(spacing: 6) {
                                Image(systemName: "calendar.badge.clock")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.brandEmerald)

                                Text(
                                    isPrivacyMasked
                                        ? "Daily pace hidden · \(allowance.daysRemaining) \(allowance.daysRemaining == 1 ? "day" : "days") left"
                                        : "\(INRFormatter.string(from: allowance.dailyAmount)) / day pace · \(allowance.daysRemaining) \(allowance.daysRemaining == 1 ? "day" : "days") left"
                                )
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(AppTheme.textPrimary)
                            }
                            .padding(.top, 2)
                        }
                    }
                }
            } else {
                SummaryCardView(padding: AppTheme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        Text("Set a Monthly Spending Cap")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)

                        Text("Track overall personal spending against one calm monthly target with automatic 80% and 100% threshold alerts.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)

                        Button {
                            sheetConfig = BudgetSheetConfig(kind: .overall, editingBudget: nil)
                        } label: {
                            Label("Set Overall Budget", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(minHeight: 40)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.brandEmerald)
                        .padding(.top, 4)
                    }
                }
            }
        }
    }

    // MARK: - Category Budgets

    private func categoryBudgetsSection(budgets: [Budget], evaluations: [BudgetEvaluation]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            EditorialSectionHeader("Category Budgets") {
                Button {
                    sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: nil)
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.brandEmerald)
            }

            if evaluations.isEmpty {
                ContentUnavailableView(
                    "No Category Budgets",
                    systemImage: "square.grid.2x2",
                    description: Text("Add limits for Food, Transport, Shopping, or other personal categories for \(viewModel.monthTitle()).")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppTheme.Spacing.lg)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(evaluations.enumerated()), id: \.element.id) { index, eval in
                        let matchingModel = budgets.first { $0.id == eval.id }
                        categoryBudgetRow(evaluation: eval, model: matchingModel)

                        if index < evaluations.count - 1 {
                            EmeraldSectionDivider(leadingInset: 48)
                        }
                    }
                }
            }
        }
    }

    private func categoryBudgetRow(evaluation: BudgetEvaluation, model: Budget?) -> some View {
        let tint = alertTint(for: evaluation.alertState)
        let catTint = AppTheme.accessibleCategoryTint(hex: evaluation.colorHex, colorScheme: colorScheme)
        let fraction = min(max(NSDecimalNumber(decimal: evaluation.usagePercentage).doubleValue / 100.0, 0), 1)
        let allowance = viewModel.remainingDailyAllowance(for: evaluation)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
                Image(systemName: CategoryCatalog.safeSymbolName(evaluation.iconName))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(catTint)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(catTint.opacity(colorScheme == .dark ? 0.16 : 0.11))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(evaluation.title)
                            .font(AppTheme.Typography.rowTitle)
                            .foregroundStyle(AppTheme.textPrimary)
                            .lineLimit(1)

                        if evaluation.alertState != .normal {
                            Image(systemName: evaluation.alertState == .exceeded100 ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(tint)
                        }
                    }

                    Text(
                        isPrivacyMasked
                            ? "Budget amounts hidden"
                            : "\(INRFormatter.string(from: evaluation.spent)) of \(INRFormatter.string(from: evaluation.limit))"
                    )
                    .font(AppTheme.Typography.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
                }

                Spacer(minLength: AppTheme.Spacing.sm)

                VStack(alignment: .trailing, spacing: 2) {
                    if evaluation.isOverBudget {
                        PrivacyMaskedAmountText(
                            amount: evaluation.spent - evaluation.limit,
                            colorOverride: AppTheme.negative,
                            font: .subheadline.weight(.bold),
                            isPrivacyMasked: isPrivacyMasked
                        )
                        Text("over")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(AppTheme.negative)
                    } else {
                        PrivacyMaskedAmountText(
                            amount: evaluation.remaining,
                            colorOverride: tint,
                            font: .subheadline.weight(.bold),
                            isPrivacyMasked: isPrivacyMasked
                        )
                        Text("left")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AppTheme.controlBackground)
                    Capsule()
                        .fill(tint)
                        .frame(width: max(0, geo.size.width * fraction))
                        .animation(AppMotion.smooth(reduceMotion, duration: 0.28), value: fraction)
                }
            }
            .frame(height: 6)

            if let allowance, !isPrivacyMasked {
                Text("\(INRFormatter.string(from: allowance.dailyAmount)) / day for remaining \(allowance.daysRemaining) \(allowance.daysRemaining == 1 ? "day" : "days")")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
        .padding(.vertical, AppTheme.Spacing.md)
        .contentShape(Rectangle())
        .onTapGesture {
            if let model {
                sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: model)
            }
        }
        .contextMenu {
            if let model {
                Button {
                    sheetConfig = BudgetSheetConfig(kind: .category, editingBudget: model)
                } label: {
                    Label("Edit Budget", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    budgetPendingDelete = model
                } label: {
                    Label("Delete Budget", systemImage: "trash")
                }
            }
        }
    }

    private func alertTint(for state: BudgetAlertState) -> Color {
        switch state {
        case .normal: return AppTheme.brandEmerald
        case .warning80: return AppTheme.warning
        case .exceeded100: return AppTheme.negative
        }
    }
}

#Preview {
    NavigationStack {
        BudgetView()
    }
    .modelContainer(for: [Transaction.self, Category.self, Budget.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
