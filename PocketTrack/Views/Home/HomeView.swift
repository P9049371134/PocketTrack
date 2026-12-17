//
//  HomeView.swift
//  PocketTrack
//
//  Emerald Intelligence Open Dashboard (Stage A complete composition):
//  - Compact PocketTrack header with Privacy mask, Search & Settings
//  - Upper-viewport Emerald Silk + Midnight Aurora fading cleanly into matte canvas
//  - Month selector + cardless total personal spending & secondary Income / Net cashflow
//  - Compact interactive Swift Charts Spending Activity (Daily / Cumulative)
//  - Cardless "Where it went" ranked categories
//  - Open Budgets, Payment Habits, Friend Balances, and Recent Activity below
//

import Charts
import SwiftData
import SwiftUI

struct HomeView: View {
    fileprivate enum ChartDisplayMode: String, CaseIterable, Identifiable {
        case daily = "Daily"
        case cumulative = "Cumulative"
        var id: String { rawValue }
    }

    fileprivate struct DailySpendPoint: Identifiable {
        let dayNumber: Int
        let date: Date
        let amount: Decimal
        var id: Int { dayNumber }
        var numericAmount: Double {
            NSDecimalNumber(decimal: amount).doubleValue
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]
    @Query(sort: \Friend.name) private var friends: [Friend]
    @Query(sort: \Budget.createdAt) private var budgets: [Budget]

    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @State private var viewModel = HomeViewModel()
    @State private var selectedMonthAnchor: Date = .now
    @State private var isRootVisible = true
    @State private var isShowingSettings = false
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false

    @State private var isPresentingAddSheet = false
    @State private var isPresentingReceiptScanner = false
    @State private var isPresentingSmartAdd = false
    @State private var stagedReceiptDraft: ReceiptExpenseDraft?
    @State private var activeReceiptDraft: ReceiptExpenseDraft?
    @State private var stagedSmartDraft: SmartAddConfirmedDraft?
    @State private var activeSmartPersonalDraft: SmartPersonalTransactionDraft?
    @State private var activeSmartFriendDraft: SmartFriendLedgerDraft?
    @State private var showScannedSaveBanner = false
    @State private var bannerSuccessMessage = "Expense saved with scanned receipt."
    @State private var isPresentingSearch = false
    @State private var editingLedgerEntry: FriendLedgerEntry?

    @ScaledMetric(relativeTo: .largeTitle) private var heroAmountSize: CGFloat = 44

    var body: some View {
        let now = Date.now
        let monthRange = LedgerCalculator.dateRange(for: .monthly, anchorDate: selectedMonthAnchor)
        let monthTransactions = transactions.filter { $0.isPersonalCashflow && monthRange.contains($0.date) }
        let monthSummary = LedgerCalculator.reportSummary(from: monthTransactions, within: monthRange)
        let categoryBreakdown = LedgerCalculator.categoryBreakdown(from: monthTransactions, within: monthRange)
        let dailyPoints = buildDailySeries(from: monthTransactions, within: monthRange, referenceNow: now)
        let budgetEvals = BudgetService.budgets(in: selectedMonthAnchor, from: budgets)
            .map { BudgetService.evaluate($0, transactions: monthTransactions) }
        let friendSummary = viewModel.friendSummary(for: friends)
        let recent = viewModel.recentTransactions(from: transactions)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    if showScannedSaveBanner {
                        InlineNoticeView(
                            message: bannerSuccessMessage,
                            tone: .info,
                            systemImage: "checkmark.circle.fill"
                        )
                    }

                    openHeroSection(
                        periodTitle: monthRange.title,
                        monthSummary: monthSummary
                    )

                    HomeSpendingActivitySection(
                        dailyPoints: dailyPoints,
                        monthTitle: monthRange.title,
                        isPrivacyMasked: isPrivacyMasked
                    )

                    if !categoryBreakdown.isEmpty {
                        whereItWentSection(
                            totalExpenses: monthSummary.totalExpenses,
                            categories: categoryBreakdown
                        )
                    }

                    if !budgetEvals.isEmpty {
                        budgetOverviewSection(evaluations: budgetEvals)
                    }

                    paymentHabitsSection(monthSummary: monthSummary)

                    friendBalancesSection(friendSummary: friendSummary)

                    recentActivitySection(recent)
                }
                .padding(.horizontal, AppTheme.Spacing.gutter)
                .padding(.top, 2)
                .padding(.bottom, AppTheme.Spacing.md)
                .animation(AppMotion.snappy(reduceMotion), value: selectedMonthAnchor)
                .animation(AppMotion.snappy(reduceMotion), value: isPrivacyMasked)
            }
            .tracksOrbScrollMotion()
            .emeraldOrbScrollClearance(dynamicTypeSize.isAccessibilitySize ? 104 : 88)
            .onAppear {
                isRootVisible = true
            }
            .onDisappear {
                if !isShowingSettings {
                    isRootVisible = false
                }
            }
            .onChange(of: deepLinkRouter.requestedTab) { _, newTab in
                if newTab == .home && !isShowingSettings {
                    isRootVisible = true
                }
            }
            .background(
                EmeraldSilkView(
                    isVisible: deepLinkRouter.requestedTab == .home && isRootVisible && !isShowingSettings
                )
            )
            .navigationTitle("PocketTrack")
            .toolbarTitleDisplayMode(.inlineLarge)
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

                    Button {
                        isPresentingSearch = true
                    } label: {
                        Label("Search", systemImage: "magnifyingglass")
                    }

                    Button {
                        isShowingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .navigationDestination(isPresented: $isShowingSettings) {
                SettingsView()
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
            .sheet(item: $editingLedgerEntry) { ledgerEntry in
                FriendLedgerEntryFormView(
                    preselectedFriend: ledgerEntry.friend,
                    editingEntry: ledgerEntry,
                    lockFriendSelection: true
                )
            }
        }
    }

    // MARK: - 1. Open Hero Composition

    private func openHeroSection(
        periodTitle: String,
        monthSummary: PeriodReportSummary
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            monthSelectorMenu(currentTitle: periodTitle)

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Total spending")
                    .font(AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.textSecondary)

                if isPrivacyMasked {
                    Text("••••••")
                        .font(.system(size: heroAmountSize, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.textPrimary)
                        .accessibilityLabel("Total spending hidden")
                } else {
                    AmountText(
                        amount: monthSummary.totalExpenses,
                        colorOverride: AppTheme.textPrimary,
                        font: .system(size: heroAmountSize, weight: .bold, design: .rounded)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                }

                Text("Recorded personal expenses")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            Divider()
                .overlay(AppTheme.separator)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    secondaryMetricBlock(
                        label: "Income",
                        amount: monthSummary.totalIncome,
                        signed: false,
                        color: monthSummary.totalIncome > .zero ? AppTheme.positive : AppTheme.textSecondary
                    )
                    secondaryMetricBlock(
                        label: "Net cashflow",
                        amount: monthSummary.netSavings,
                        signed: monthSummary.netSavings != .zero,
                        color: AppTheme.balanceColor(for: monthSummary.netSavings)
                    )
                }
            } else {
                HStack(alignment: .top, spacing: AppTheme.Spacing.lg) {
                    secondaryMetricBlock(
                        label: "Income",
                        amount: monthSummary.totalIncome,
                        signed: false,
                        color: monthSummary.totalIncome > .zero ? AppTheme.positive : AppTheme.textSecondary
                    )

                    Rectangle()
                        .fill(AppTheme.separator)
                        .frame(width: 0.75, height: 38)

                    secondaryMetricBlock(
                        label: "Net cashflow",
                        amount: monthSummary.netSavings,
                        signed: monthSummary.netSavings != .zero,
                        color: AppTheme.balanceColor(for: monthSummary.netSavings)
                    )
                }
            }
        }
        .padding(.top, 0)
    }

    private func monthSelectorMenu(currentTitle: String) -> some View {
        Menu {
            ForEach(recentMonthAnchors(), id: \.self) { anchor in
                let window = LedgerCalculator.dateRange(for: .monthly, anchorDate: anchor)
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        selectedMonthAnchor = anchor
                    }
                } label: {
                    if window.title == currentTitle {
                        Label(window.title, systemImage: "checkmark")
                    } else {
                        Text(window.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(currentTitle)
                    .font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(AppTheme.textSecondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Select month, currently \(currentTitle)")
    }

    private func secondaryMetricBlock(
        label: String,
        amount: Decimal,
        signed: Bool,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)

            if isPrivacyMasked {
                Text("••••")
                    .font(AppTheme.Typography.primaryMetric)
                    .foregroundStyle(AppTheme.textSecondary)
                    .accessibilityLabel("Amount hidden")
            } else {
                AmountText(
                    amount: amount,
                    signed: signed,
                    colorOverride: color,
                    font: AppTheme.Typography.primaryMetric
                )
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 2. Compact Interactive Spending Activity Chart (Isolated Subview)

    private func buildDailySeries(
        from monthTransactions: [Transaction],
        within range: DateRangeWindow,
        referenceNow: Date
    ) -> [DailySpendPoint] {
        let cal = Calendar.current
        let monthStart = range.start
        guard let dayRange = cal.range(of: .day, in: .month, for: monthStart) else { return [] }

        let isCurrentMonth = cal.isDate(monthStart, equalTo: referenceNow, toGranularity: .month)
        let maxVisibleDay = isCurrentMonth ? cal.component(.day, from: referenceNow) : dayRange.count

        var totalsByDay: [Int: Decimal] = [:]
        for tx in monthTransactions where tx.type == .expense {
            let day = cal.component(.day, from: tx.date)
            totalsByDay[day, default: .zero] += tx.amount
        }

        return (1...max(1, maxVisibleDay)).compactMap { day in
            guard let date = cal.date(byAdding: .day, value: day - 1, to: monthStart) else { return nil }
            return DailySpendPoint(
                dayNumber: day,
                date: date,
                amount: totalsByDay[day] ?? .zero
            )
        }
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

    // MARK: - 3. Ranked "Where it went" (Cardless Muted Progress Rows)

    private func whereItWentSection(
        totalExpenses: Decimal,
        categories: [CategoryBreakdownItem]
    ) -> some View {
        let topCategories = Array(categories.prefix(4))
        let totalDouble = max(NSDecimalNumber(decimal: totalExpenses).doubleValue, 1.0)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            sectionHeaderRow(title: "Where it went", actionTitle: "Explore") {
                DeepLinkRouter.shared.requestedTab = .reports
            }

            VStack(spacing: AppTheme.Spacing.md) {
                ForEach(topCategories) { item in
                    let tint = AppTheme.accessibleCategoryTint(hex: item.colorHex, colorScheme: colorScheme)
                    let fraction = min(max(NSDecimalNumber(decimal: item.totalSpent).doubleValue / totalDouble, 0.02), 1.0)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Circle()
                                .fill(tint)
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)

                            Text(item.name)
                                .font(AppTheme.Typography.rowTitle)
                                .foregroundStyle(AppTheme.textPrimary)
                                .lineLimit(1)

                            Spacer()

                            if isPrivacyMasked {
                                Text("••••")
                                    .font(AppTheme.Typography.rowTitle.monospacedDigit())
                                    .foregroundStyle(AppTheme.textSecondary)
                                    .accessibilityLabel("Amount hidden")
                            } else {
                                AmountText(
                                    amount: item.totalSpent,
                                    colorOverride: AppTheme.textPrimary,
                                    font: .subheadline.weight(.semibold)
                                )
                            }
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(AppTheme.secondarySurface.opacity(0.75))
                                Capsule()
                                    .fill(tint.opacity(colorScheme == .dark ? 0.78 : 0.85))
                                    .frame(width: isPrivacyMasked ? 0 : max(6, geo.size.width * fraction))
                                    .animation(AppMotion.smooth(reduceMotion), value: fraction)
                            }
                        }
                        .frame(height: 4)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - 4. Budgets (Open Editorial Rows)

    private func budgetOverviewSection(evaluations: [BudgetEvaluation]) -> some View {
        let prioritized = Array(evaluations.prefix(3))
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            sectionHeaderRow(title: "Budgets", actionTitle: "Manage") {
                DeepLinkRouter.shared.requestedTab = .reports
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(prioritized) { evaluation in
                    QuietBudgetProgressRow(evaluation: evaluation, isPrivacyMasked: isPrivacyMasked)
                    if evaluation.id != prioritized.last?.id {
                        Divider()
                            .overlay(AppTheme.separator)
                    }
                }
            }
        }
    }

    // MARK: - 5. Payment Habits (Cardless Proportion Bar + Open Columns)

    private func paymentHabitsSection(monthSummary: PeriodReportSummary) -> some View {
        let total = NSDecimalNumber(decimal: monthSummary.upiExpenses + monthSummary.cashExpenses).doubleValue
        let upiDouble = NSDecimalNumber(decimal: monthSummary.upiExpenses).doubleValue
        let cashDouble = NSDecimalNumber(decimal: monthSummary.cashExpenses).doubleValue
        let upiFraction = total > 0 ? upiDouble / total : 0
        let upiPercent = Int((upiFraction * 100).rounded())
        let cashPercent = total > 0 ? max(0, 100 - upiPercent) : 0
        let cashBarColor = colorScheme == .dark ? Color(hex: "#64748B") : Color(hex: "#94A3B8")

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Payment habits")
                .font(AppTheme.Typography.editorialDisplay)
                .foregroundStyle(AppTheme.textPrimary)

            if total > 0 && !isPrivacyMasked {
                GeometryReader { geo in
                    HStack(spacing: 3) {
                        if upiDouble > 0 {
                            Capsule()
                                .fill(AppTheme.brandEmerald)
                                .frame(width: max(6, geo.size.width * upiFraction))
                        }
                        if cashDouble > 0 {
                            Capsule()
                                .fill(cashBarColor)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(height: 6)
            } else {
                Capsule()
                    .fill(AppTheme.secondarySurface)
                    .frame(height: 6)
            }

            HStack(alignment: .top, spacing: AppTheme.Spacing.lg) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(AppTheme.brandEmerald).frame(width: 7, height: 7)
                        Text(total > 0 && !isPrivacyMasked ? "UPI · \(upiPercent)%" : "UPI")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    if isPrivacyMasked {
                        Text("••••")
                            .font(AppTheme.Typography.primaryMetric)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        AmountText(
                            amount: monthSummary.upiExpenses,
                            colorOverride: monthSummary.upiExpenses > .zero ? AppTheme.textPrimary : AppTheme.textSecondary,
                            font: .subheadline.weight(.semibold)
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(AppTheme.separator)
                    .frame(width: 0.75, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(cashBarColor).frame(width: 7, height: 7)
                        Text(total > 0 && !isPrivacyMasked ? "Cash · \(cashPercent)%" : "Cash")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    if isPrivacyMasked {
                        Text("••••")
                            .font(AppTheme.Typography.primaryMetric)
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        AmountText(
                            amount: monthSummary.cashExpenses,
                            colorOverride: monthSummary.cashExpenses > .zero ? AppTheme.textPrimary : AppTheme.textSecondary,
                            font: .subheadline.weight(.semibold)
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - 6. Friend Balances (Visually Distinct Open Section)

    private func friendBalancesSection(friendSummary: FriendLedgerSummary) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            sectionHeaderRow(title: "Friend balances", actionTitle: "Friends") {
                DeepLinkRouter.shared.requestedTab = .friends
            }

            HStack(alignment: .top, spacing: AppTheme.Spacing.lg) {
                secondaryMetricBlock(
                    label: "Owed to you",
                    amount: friendSummary.totalOwedToMe,
                    signed: false,
                    color: friendSummary.totalOwedToMe > .zero ? AppTheme.positive : AppTheme.textSecondary
                )

                Rectangle()
                    .fill(AppTheme.separator)
                    .frame(width: 0.75, height: 36)

                secondaryMetricBlock(
                    label: "You owe",
                    amount: friendSummary.totalIOwe,
                    signed: false,
                    color: friendSummary.totalIOwe > .zero ? AppTheme.negative : AppTheme.textSecondary
                )
            }

            Divider()
                .overlay(AppTheme.separator)

            Button {
                DeepLinkRouter.shared.requestedTab = .friends
            } label: {
                HStack {
                    Text("Net friend position")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    if isPrivacyMasked {
                        Text("••••")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                            .accessibilityLabel("Amount hidden")
                    } else {
                        AmountText(
                            amount: friendSummary.netBalance,
                            signed: friendSummary.netBalance != .zero,
                            font: .subheadline.weight(.semibold)
                        )
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.textTertiary)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 7. Recent Activity (Cardless Open Rows)

    private func recentActivitySection(_ recent: [Transaction]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            sectionHeaderRow(
                title: "Recent activity",
                actionTitle: recent.isEmpty ? nil : "See all"
            ) {
                DeepLinkRouter.shared.requestedTab = .transactions
            }

            if recent.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text("No transactions yet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Tap the Emerald Orb to capture an expense, scan a receipt, or speak a transaction.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                    Button("Add Transaction") {
                        isPresentingAddSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                    .padding(.top, 4)
                }
                .padding(.vertical, AppTheme.Spacing.sm)
            } else {
                VStack(spacing: 0) {
                    ForEach(recent) { transaction in
                        Group {
                            if let ledgerEntry = transaction.ledgerEntry {
                                Button {
                                    editingLedgerEntry = ledgerEntry
                                } label: {
                                    TransactionRowView(
                                        transaction: transaction,
                                        isPrivacyMasked: isPrivacyMasked
                                    )
                                }
                                .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
                            } else {
                                NavigationLink {
                                    TransactionDetailView(transaction: transaction)
                                } label: {
                                    TransactionRowView(
                                        transaction: transaction,
                                        isPrivacyMasked: isPrivacyMasked
                                    )
                                }
                                .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
                            }
                        }

                        if transaction.id != recent.last?.id {
                            Divider()
                                .overlay(AppTheme.separator)
                                .padding(.leading, 52)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Shared Header & Helpers

    private func sectionHeaderRow(
        title: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(AppTheme.Typography.editorialDisplay)
                .foregroundStyle(AppTheme.textPrimary)

            Spacer()

            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Text(actionTitle)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private func recentMonthAnchors(count: Int = 6) -> [Date] {
        let cal = Calendar.current
        let base = cal.date(from: cal.dateComponents([.year, .month], from: .now)) ?? .now
        return (0..<count).compactMap { offset in
            cal.date(byAdding: .month, value: -offset, to: base)
        }
    }
}

private struct HomeSpendingActivitySection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let dailyPoints: [HomeView.DailySpendPoint]
    let monthTitle: String
    let isPrivacyMasked: Bool

    @State private var chartMode: HomeView.ChartDisplayMode = .daily
    @State private var selectedChartDate: Date?

    private var displayedPoints: [HomeView.DailySpendPoint] {
        guard chartMode == .cumulative else { return dailyPoints }
        var runningTotal: Decimal = .zero
        return dailyPoints.map { point in
            runningTotal += point.amount
            return HomeView.DailySpendPoint(
                dayNumber: point.dayNumber,
                date: point.date,
                amount: runningTotal
            )
        }
    }

    var body: some View {
        let points = displayedPoints
        let hasSpend = dailyPoints.contains { $0.amount > .zero }
        let cal = Calendar.current
        let selectedPoint = selectedChartDate.flatMap { picked in
            points.first { cal.isDate($0.date, inSameDayAs: picked) }
        }

        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spending activity")
                        .font(AppTheme.Typography.editorialDisplay)
                        .foregroundStyle(AppTheme.textPrimary)

                    if let selectedPoint, !isPrivacyMasked {
                        Text("\(selectedPoint.date.formatted(.dateTime.month(.abbreviated).day())) · \(INRFormatter.string(from: selectedPoint.amount))")
                            .font(AppTheme.Typography.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.brandEmerald)
                    }
                }

                Spacer()

                Menu {
                    ForEach(HomeView.ChartDisplayMode.allCases) { mode in
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                chartMode = mode
                            }
                        } label: {
                            if chartMode == mode {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(chartMode.rawValue)
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(Capsule().fill(AppTheme.secondarySurface))
                }
                .frame(minHeight: 44)
                .accessibilityLabel("Chart mode, \(chartMode.rawValue)")
            }

            if isPrivacyMasked {
                RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                    .fill(AppTheme.surface.opacity(0.65))
                    .frame(height: 132)
                    .overlay {
                        Label("Spending chart hidden in Privacy Mode", systemImage: "eye.slash")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    .accessibilityLabel("Spending chart hidden in Privacy Mode")
            } else if !hasSpend {
                Text("No personal expenses recorded in \(monthTitle).")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, AppTheme.Spacing.lg)
            } else {
                let tickDates = axisTickDates(for: points)

                Chart(points) { point in
                    if chartMode == .daily {
                        BarMark(
                            x: .value("Date", point.date, unit: .day),
                            y: .value("Spent", point.numericAmount),
                            width: .ratio(0.62)
                        )
                        .cornerRadius(4)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    AppTheme.brandEmerald,
                                    AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.58 : 0.75)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .opacity(selectedPoint == nil || selectedPoint?.id == point.id ? 1.0 : 0.35)
                    } else {
                        AreaMark(
                            x: .value("Date", point.date, unit: .day),
                            y: .value("Cumulative", point.numericAmount)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    AppTheme.brandEmerald.opacity(0.28),
                                    AppTheme.brandEmerald.opacity(0.02)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Date", point.date, unit: .day),
                            y: .value("Cumulative", point.numericAmount)
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .foregroundStyle(AppTheme.brandEmerald)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: tickDates) { value in
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(date.formatted(.dateTime.month(.abbreviated).day()))
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                            .foregroundStyle(AppTheme.ChartTokens.gridLineColor)
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(compactAxisLabel(amount))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                        }
                    }
                }
                .chartXSelection(value: $selectedChartDate)
                .frame(height: 124)
                .accessibilityLabel("Spending activity chart for \(monthTitle)")
            }
        }
        .animation(AppMotion.snappy(reduceMotion), value: chartMode)
        .onChange(of: monthTitle) { _, _ in
            selectedChartDate = nil
        }
    }

    private func axisTickDates(for points: [HomeView.DailySpendPoint]) -> [Date] {
        guard let first = points.first?.date, let last = points.last?.date else { return [] }
        if points.count <= 3 { return points.map(\.date) }
        let mid = points[points.count / 2].date
        return [first, mid, last]
    }

    private func compactAxisLabel(_ value: Double) -> String {
        if value == 0 { return "0" }
        if value >= 100000 {
            return String(format: "%.1fL", value / 100000.0)
        }
        if value >= 1000 {
            return String(format: "%.0fk", value / 1000.0)
        }
        return String(format: "%.0f", value)
    }
}

#Preview {
    HomeView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
