//
//  FinancialQueryService.swift
//  PocketTrack
//
//  Deterministic typed financial query engine built on top of LedgerCalculator,
//  BudgetService, and FriendLedgerService. All calculations remain in Decimal;
//  friend ledgers are never mixed into personal spending or income totals.
//

import Foundation
import SwiftData

nonisolated enum AIQueryPeriodPreset: String, Codable, CaseIterable, Sendable {
    case today
    case yesterday
    case thisWeek = "this_week"
    case lastWeek = "last_week"
    case thisMonth = "this_month"
    case lastMonth = "last_month"
    case last30Days = "last_30_days"
    case last3Months = "last_3_months"
    case last6Months = "last_6_months"
    case thisYear = "this_year"
    case allTime = "all_time"
    case custom
}

nonisolated struct AITransactionSnippet: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let dateISO: String
    let type: String
    let amount: Decimal
    let amountFormatted: String
    let categoryName: String
    let paymentMethod: String
    let sanitizedNote: String
    let hasReceipt: Bool
}

nonisolated struct AIFriendBalanceItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let netBalance: Decimal
    let formattedAmount: String
    let statusLabel: String
    let ledgerEntryCount: Int
}

nonisolated struct AIBudgetStatusItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let kind: String
    let limit: Decimal
    let spent: Decimal
    let remaining: Decimal
    let usagePercentage: Decimal
    let alertState: String
}

nonisolated struct AICategoryInventoryItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let kind: String
    let isArchived: Bool
    let isDefault: Bool
    let transactionCount: Int
    let totalSpentAllTime: Decimal
    let totalIncomeAllTime: Decimal
}

nonisolated struct AICategoryInventoryResult: Codable, Equatable, Sendable {
    let resultID: UUID
    let financialDataRevision: String
    let totalCategories: Int
    let activeCategories: Int
    let archivedCategories: Int
    let expenseKindCount: Int
    let incomeKindCount: Int
    let bothKindCount: Int
    let usedCategoriesCount: Int
    let unusedCategoriesCount: Int
    let items: [AICategoryInventoryItem]
}

nonisolated struct AIFinancialOverviewResult: Codable, Equatable, Sendable {
    let resultID: UUID
    let financialDataRevision: String
    let generatedAtISO: String
    let timezoneIdentifier: String
    let dateCoverageStartISO: String?
    let dateCoverageEndISO: String?
    let totalPersonalTransactions: Int
    let expenseTransactionCount: Int
    let incomeTransactionCount: Int
    let totalIncome: Decimal
    let totalExpenses: Decimal
    let netCashflow: Decimal
    let upiExpenses: Decimal
    let cashExpenses: Decimal
    let averageExpense: Decimal
    let largestExpense: Decimal?
    let smallestExpense: Decimal?
    let categoryInventory: AICategoryInventoryResult
    let categoryBreakdown: [AIFinancialSnapshotQueryResult.CategoryBreakdownSummary]
    let budgetCount: Int
    let exceededBudgetCount: Int
    let budgetStatuses: [AIBudgetStatusItem]
    let totalFriendCount: Int
    let friendSummary: AIFinancialSnapshotQueryResult.FriendSummaryPayload
    let unsettledFriends: [AIFriendBalanceItem]
}

nonisolated enum AINaturalDateResolution: Equatable, Sendable {
    case resolved(DateRangeWindow, preset: AIQueryPeriodPreset)
    case ambiguous(String)
    case none
}

nonisolated struct AIFinancialQueryScope: Codable, Equatable, Sendable {
    let startISO: String
    let endISO: String
    let periodLabel: String
    let calendarIdentifier: String
    let timezoneIdentifier: String
    let dataRevision: String
    let transactionTypeFilter: String?
    let categoryFilter: String?
    let paymentMethodFilter: String?
    let searchKeyword: String?
    let isPersonalScope: Bool

    var minAmount: Decimal?
    var maxAmount: Decimal?
    var includeZeroCategories: Bool?
    var categoryID: UUID?

    func matches(_ other: Self) -> Bool {
        startISO == other.startISO && endISO == other.endISO && isPersonalScope == other.isPersonalScope
            && calendarIdentifier == other.calendarIdentifier && timezoneIdentifier == other.timezoneIdentifier
            && transactionTypeFilter == other.transactionTypeFilter && categoryFilter == other.categoryFilter
            && paymentMethodFilter == other.paymentMethodFilter && searchKeyword == other.searchKeyword
            && minAmount == other.minAmount && maxAmount == other.maxAmount
            && (categoryID == nil || categoryID == other.categoryID)
            && (includeZeroCategories ?? false) == (other.includeZeroCategories ?? false)
    }

    var hasNarrowingFilters: Bool {
        minAmount != nil || maxAmount != nil || transactionTypeFilter != nil
            || categoryFilter != nil
            || paymentMethodFilter != nil
            || (searchKeyword?.isEmpty == false)
    }

    var dateIntervalKey: String {
        "\(startISO)..\(endISO)|personal=\(isPersonalScope)"
    }
}

nonisolated struct AIFinancialSnapshotQueryResult: Codable, Equatable, Sendable {
    let resultID: UUID
    let financialScope: String
    let queryScope: AIFinancialQueryScope?
    let dataClassification: AIDataClassification
    let requestedFiltersSummary: String
    let financialDataRevision: String
    let periodLabel: String
    let startISO: String
    let endISO: String
    let totalIncome: Decimal
    let totalExpenses: Decimal
    let netCashflow: Decimal
    let savingsRatePercent: Decimal
    let transactionCount: Int
    let expenseCount: Int
    let incomeCount: Int
    let averageDailySpending: Decimal
    let upiExpenses: Decimal
    let cashExpenses: Decimal
    let categoryBreakdown: [CategoryBreakdownSummary]
    let topTransactions: [AITransactionSnippet]
    let matchingTransactionsCount: Int
    let returnedTransactionsCount: Int
    let offset: Int
    let isComplete: Bool
    let hasMoreTransactions: Bool
    let remainingTransactionsCount: Int
    let budgetStatuses: [AIBudgetStatusItem]
    let budgetPeriodMonthISO: String?
    let budgetScopeNote: String?
    let friendSummary: FriendSummaryPayload
    let unsettledFriends: [AIFriendBalanceItem]

    init(
        resultID: UUID,
        financialScope: String = "personal_cashflow_excluding_friend_ledger",
        queryScope: AIFinancialQueryScope? = nil,
        dataClassification: AIDataClassification = .recordedActual,
        requestedFiltersSummary: String = "",
        financialDataRevision: String = "",
        periodLabel: String,
        startISO: String,
        endISO: String,
        totalIncome: Decimal,
        totalExpenses: Decimal,
        netCashflow: Decimal,
        savingsRatePercent: Decimal,
        transactionCount: Int,
        expenseCount: Int,
        incomeCount: Int,
        averageDailySpending: Decimal,
        upiExpenses: Decimal,
        cashExpenses: Decimal,
        categoryBreakdown: [CategoryBreakdownSummary],
        topTransactions: [AITransactionSnippet],
        matchingTransactionsCount: Int,
        returnedTransactionsCount: Int? = nil,
        offset: Int = 0,
        isComplete: Bool? = nil,
        hasMoreTransactions: Bool? = nil,
        remainingTransactionsCount: Int? = nil,
        budgetStatuses: [AIBudgetStatusItem],
        budgetPeriodMonthISO: String?,
        budgetScopeNote: String?,
        friendSummary: FriendSummaryPayload,
        unsettledFriends: [AIFriendBalanceItem]
    ) {
        self.resultID = resultID
        self.financialScope = financialScope
        self.queryScope = queryScope
        self.dataClassification = dataClassification
        self.requestedFiltersSummary = requestedFiltersSummary
        self.financialDataRevision = financialDataRevision
        self.periodLabel = periodLabel
        self.startISO = startISO
        self.endISO = endISO
        self.totalIncome = totalIncome
        self.totalExpenses = totalExpenses
        self.netCashflow = netCashflow
        self.savingsRatePercent = savingsRatePercent
        self.transactionCount = transactionCount
        self.expenseCount = expenseCount
        self.incomeCount = incomeCount
        self.averageDailySpending = averageDailySpending
        self.upiExpenses = upiExpenses
        self.cashExpenses = cashExpenses
        self.categoryBreakdown = categoryBreakdown
        self.topTransactions = topTransactions
        self.matchingTransactionsCount = matchingTransactionsCount
        let actualReturned = returnedTransactionsCount ?? topTransactions.count
        self.returnedTransactionsCount = actualReturned
        self.offset = offset
        let remaining = remainingTransactionsCount ?? max(0, matchingTransactionsCount - (offset + actualReturned))
        self.remainingTransactionsCount = remaining
        self.hasMoreTransactions = hasMoreTransactions ?? (remaining > 0)
        self.isComplete = isComplete ?? (remaining == 0)
        self.budgetStatuses = budgetStatuses
        self.budgetPeriodMonthISO = budgetPeriodMonthISO
        self.budgetScopeNote = budgetScopeNote
        self.friendSummary = friendSummary
        self.unsettledFriends = unsettledFriends
    }

    nonisolated struct CategoryBreakdownSummary: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let categoryID: UUID?
        let name: String
        let colorHex: String
        let totalSpent: Decimal
        let percentageOfExpenses: Decimal
        let count: Int
    }

    nonisolated struct FriendSummaryPayload: Codable, Equatable, Sendable {
        let totalOwedToUser: Decimal
        let totalUserOwes: Decimal
        let netFriendBalance: Decimal
        let unsettledCount: Int
    }
}

nonisolated struct AIPeriodComparisonResult: Codable, Equatable, Sendable {
    let resultID: UUID
    let primaryLabel: String
    let comparisonLabel: String
    let primaryIncome: Decimal
    let comparisonIncome: Decimal
    let primaryExpenses: Decimal
    let comparisonExpenses: Decimal
    let expenseDelta: Decimal
    let expenseDeltaPercent: Decimal?
    let incomeDelta: Decimal
    let categoryMovements: [CategoryDeltaItem]

    nonisolated struct CategoryDeltaItem: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let categoryName: String
        let primarySpent: Decimal
        let comparisonSpent: Decimal
        let delta: Decimal
    }
}

@MainActor
enum FinancialQueryService {
    nonisolated static let maxQueryRecordLimit = 40

    /// Sanitizes untrusted user notes or receipt-extracted merchant strings before exposing them in model context.
    nonisolated static func sanitizeUntrustedText(_ raw: String, maxLength: Int = 110) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "<|im_start|>", with: " ")
            .replacingOccurrences(of: "<|im_end|>", with: " ")
            .replacingOccurrences(of: "<|endoftext|>", with: " ")
            .replacingOccurrences(of: "<think>", with: " ")
            .replacingOccurrences(of: "</think>", with: " ")
            .replacingOccurrences(of: "<tool_call>", with: " ")
            .replacingOccurrences(of: "</tool_call>", with: " ")
            .replacingOccurrences(of: "<tool_response>", with: " ")
            .replacingOccurrences(of: "</tool_response>", with: " ")
        let scalarSafe = cleaned.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || $0 == " "
        }
        let collapsed = String(String.UnicodeScalarView(scalarSafe))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !collapsed.isEmpty else { return "(No note)" }
        if collapsed.count > maxLength {
            return String(collapsed.prefix(maxLength)) + "…"
        }
        return collapsed
    }

    nonisolated static func resolveDateRange(
        preset: AIQueryPeriodPreset,
        customStartISO: String? = nil,
        customEndISO: String? = nil,
        monthYYYYMM: String? = nil,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> DateRangeWindow {
        if let monthYYYYMM, let parsedMonth = parseYearMonth(monthYYYYMM, calendar: calendar) {
            return LedgerCalculator.dateRange(for: .monthly, anchorDate: parsedMonth, calendar: calendar)
        }

        switch preset {
        case .today:
            return LedgerCalculator.dateRange(for: .daily, anchorDate: referenceDate, calendar: calendar)
        case .yesterday:
            let yday = calendar.date(byAdding: .day, value: -1, to: referenceDate) ?? referenceDate
            return LedgerCalculator.dateRange(for: .daily, anchorDate: yday, calendar: calendar)
        case .thisWeek:
            return LedgerCalculator.dateRange(for: .weekly, anchorDate: referenceDate, calendar: calendar)
        case .lastWeek:
            let anchor = LedgerCalculator.shiftedAnchorDate(referenceDate, for: .weekly, offset: -1, calendar: calendar)
            return LedgerCalculator.dateRange(for: .weekly, anchorDate: anchor, calendar: calendar)
        case .thisMonth:
            return LedgerCalculator.dateRange(for: .monthly, anchorDate: referenceDate, calendar: calendar)
        case .lastMonth:
            let anchor = LedgerCalculator.shiftedAnchorDate(referenceDate, for: .monthly, offset: -1, calendar: calendar)
            return LedgerCalculator.dateRange(for: .monthly, anchorDate: anchor, calendar: calendar)
        case .last30Days:
            let endStart = calendar.startOfDay(for: referenceDate)
            let start = calendar.date(byAdding: .day, value: -29, to: endStart) ?? endStart
            return LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate, customStart: start, customEnd: endStart, calendar: calendar)
        case .last3Months:
            let currentMonthStart = LedgerCalculator.dateRange(for: .monthly, anchorDate: referenceDate, calendar: calendar).start
            let start = calendar.date(byAdding: .month, value: -2, to: currentMonthStart) ?? currentMonthStart
            return LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate, customStart: start, customEnd: referenceDate, calendar: calendar)
        case .last6Months:
            let currentMonthStart = LedgerCalculator.dateRange(for: .monthly, anchorDate: referenceDate, calendar: calendar).start
            let start = calendar.date(byAdding: .month, value: -5, to: currentMonthStart) ?? currentMonthStart
            return LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate, customStart: start, customEnd: referenceDate, calendar: calendar)
        case .thisYear:
            let comps = calendar.dateComponents([.year], from: referenceDate)
            let jan1 = calendar.date(from: DateComponents(year: comps.year, month: 1, day: 1)) ?? referenceDate
            return LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate, customStart: jan1, customEnd: referenceDate, calendar: calendar)
        case .allTime:
            let start = Date(timeIntervalSince1970: 0)
            let endExclusive = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: referenceDate)) ?? referenceDate.addingTimeInterval(86_400)
            return DateRangeWindow(
                start: start,
                endExclusive: endExclusive,
                displayEnd: endExclusive.addingTimeInterval(-1),
                dayCount: max(1, calendar.dateComponents([.day], from: start, to: endExclusive).day ?? 365),
                title: "All Recorded History"
            )
        case .custom:
            let parsedStart = customStartISO.flatMap { parseISODate($0, calendar: calendar) }
            let parsedEnd = customEndISO.flatMap { parseISODate($0, calendar: calendar) }
            if let s = parsedStart, let e = parsedEnd {
                return LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate, customStart: s, customEnd: e, calendar: calendar)
            }
            if let s = parsedStart {
                return LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate, customStart: s, customEnd: referenceDate, calendar: calendar)
            }
            return LedgerCalculator.dateRange(for: .monthly, anchorDate: referenceDate, calendar: calendar)
        }
    }

    static func computeFinancialDataRevision(in context: ModelContext) -> String {
        guard let txs = try? context.fetch(FetchDescriptor<Transaction>()),
              let budgets = try? context.fetch(FetchDescriptor<Budget>()),
              let friends = try? context.fetch(FetchDescriptor<Friend>()) else { return "" }
        return computeFinancialDataRevision(transactions: txs, budgets: budgets, friends: friends)
    }

    static func computeFinancialDataRevision(
        transactions: [Transaction],
        budgets: [Budget],
        friends: [Friend]
    ) -> String {
        // Include edits that leave the transaction count, total and latest date unchanged.
        var ledgerHash = 0
        var maxDateEpoch: Int64 = 0
        for tx in transactions {
            var hash = Hasher()
            hash.combine(tx.id)
            hash.combine(tx.date)
            hash.combine(tx.amount)
            hash.combine(tx.category?.id)
            hash.combine(tx.category?.name)
            hash.combine(tx.paymentMethodRawValue)
            hash.combine(tx.typeRawValue)
            hash.combine(tx.note)
            ledgerHash ^= hash.finalize()
            let epoch = Int64(tx.date.timeIntervalSince1970)
            if epoch > maxDateEpoch { maxDateEpoch = epoch }
        }
        let budgetAmtSum = budgets.reduce(Decimal.zero) { $0 + $1.amount }
        let friendEntryCount = friends.reduce(0) { $0 + $1.ledgerEntries.count }
        return "ledger-\(ledgerHash)-\(transactions.count)-\(maxDateEpoch)-b\(budgets.count)-\(budgetAmtSum.hashValue)-f\(friends.count)-\(friendEntryCount)"
    }

    static func queryFinancialSummary(
        in context: ModelContext,
        preset: AIQueryPeriodPreset = .thisMonth,
        customStartISO: String? = nil,
        customEndISO: String? = nil,
        monthYYYYMM: String? = nil,
        categoryNameFilter: String? = nil,
        paymentMethodFilter: PaymentMethod? = nil,
        transactionTypeFilter: TransactionType? = nil,
        searchKeyword: String? = nil,
        minAmount: Decimal? = nil,
        maxAmount: Decimal? = nil,
        includeZeroCategories: Bool = false,
        sortByLargestAmount: Bool = false,
        limit: Int = 15,
        offset: Int = 0,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> AIFinancialSnapshotQueryResult {
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let allBudgets = try context.fetch(FetchDescriptor<Budget>())
        let allFriends = try context.fetch(FetchDescriptor<Friend>())
        let dataRevision = computeFinancialDataRevision(transactions: allTransactions, budgets: allBudgets, friends: allFriends)

        let range = resolveDateRange(
            preset: preset,
            customStartISO: customStartISO,
            customEndISO: customEndISO,
            monthYYYYMM: monthYYYYMM,
            referenceDate: referenceDate,
            calendar: calendar
        )

        var resolvedCategoryID: UUID?
        var filteredPersonal = LedgerCalculator.personalTransactions(in: allTransactions, within: range)
        let ignoredGenericCategories: Set<String> = ["all", "expense", "expenses", "spending", "income", "transaction", "transactions"]
        if let catFilter = categoryNameFilter?.trimmingCharacters(in: .whitespacesAndNewlines),
           !catFilter.isEmpty,
           !ignoredGenericCategories.contains(catFilter.lowercased()) {
            let categories = try context.fetch(FetchDescriptor<Category>())
            resolvedCategoryID = categories.first { $0.name.localizedCaseInsensitiveCompare(catFilter) == .orderedSame }?.id
            filteredPersonal = filteredPersonal.filter {
                if let resolvedCategoryID { return $0.category?.id == resolvedCategoryID }
                return $0.category == nil && catFilter.lowercased() == "uncategorized"
            }
        }
        if let pmFilter = paymentMethodFilter {
            filteredPersonal = filteredPersonal.filter { $0.paymentMethod == pmFilter }
        }
        if let typeFilter = transactionTypeFilter, typeFilter.isPersonalTransaction {
            filteredPersonal = filteredPersonal.filter { $0.type == typeFilter }
        }
        if let kw = searchKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            filteredPersonal = filteredPersonal.filter { tx in
                tx.note.localizedCaseInsensitiveContains(kw)
                    || (tx.category?.name ?? "").localizedCaseInsensitiveContains(kw)
            }
        }
        if let minAmount {
            filteredPersonal = filteredPersonal.filter { $0.amount >= minAmount }
        }
        if let maxAmount {
            filteredPersonal = filteredPersonal.filter { $0.amount <= maxAmount }
        }

        let summary = LedgerCalculator.reportSummary(from: filteredPersonal, within: range)
        var breakdown = LedgerCalculator.categoryBreakdown(from: filteredPersonal, within: range).map { item in
            AIFinancialSnapshotQueryResult.CategoryBreakdownSummary(
                id: item.id,
                categoryID: item.categoryID,
                name: item.name,
                colorHex: item.colorHex,
                totalSpent: item.totalSpent,
                percentageOfExpenses: item.percentageOfTotal,
                count: item.transactionCount
            )
        }

        if includeZeroCategories {
            let used = Set(breakdown.compactMap(\.categoryID))
            let inventory = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))
            for item in inventory where item.kind != .income && !used.contains(item.id) {
                if let filter = categoryNameFilter, item.name.localizedCaseInsensitiveCompare(filter) != .orderedSame { continue }
                breakdown.append(.init(id: item.id.uuidString, categoryID: item.id, name: item.name,
                    colorHex: item.colorHex, totalSpent: .zero, percentageOfExpenses: .zero, count: 0))
            }
        }

        let savingsRate: Decimal
        if summary.totalIncome > .zero {
            savingsRate = LedgerCalculator.roundDecimal((summary.netSavings * Decimal(100)) / summary.totalIncome, scale: 1)
        } else {
            savingsRate = .zero
        }

        let orderedTransactions: [Transaction]
        if sortByLargestAmount {
            orderedTransactions = filteredPersonal.sorted {
                if $0.amount != $1.amount { return $0.amount > $1.amount }
                return $0.date > $1.date
            }
        } else {
            orderedTransactions = filteredPersonal.sorted { $0.date > $1.date }
        }

        let boundedLimit = max(1, min(limit, maxQueryRecordLimit))
        let safeOffset = max(0, min(offset, orderedTransactions.count))
        let pageSlice = orderedTransactions.dropFirst(safeOffset).prefix(boundedLimit)
        let snippets = pageSlice.map { tx in
            AITransactionSnippet(
                id: tx.id,
                dateISO: isoDayString(tx.date),
                type: tx.type.rawValue,
                amount: tx.amount,
                amountFormatted: INRFormatter.string(from: tx.amount),
                categoryName: tx.category?.name ?? "Uncategorized",
                paymentMethod: tx.paymentMethod.displayName,
                sanitizedNote: sanitizeUntrustedText(tx.note),
                hasReceipt: tx.receiptPhotoFilename != nil
            )
        }
        var filterTags: [String] = ["period=\(preset.rawValue)"]
        if let monthYYYYMM, !monthYYYYMM.isEmpty { filterTags.append("month=\(monthYYYYMM)") }
        if let categoryNameFilter, !categoryNameFilter.isEmpty,
           !ignoredGenericCategories.contains(categoryNameFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            filterTags.append("category=\(categoryNameFilter)")
        }
        if let paymentMethodFilter { filterTags.append("payment=\(paymentMethodFilter.rawValue)") }
        if let transactionTypeFilter, transactionTypeFilter.isPersonalTransaction { filterTags.append("type=\(transactionTypeFilter.rawValue)") }
        if let searchKeyword, !searchKeyword.isEmpty { filterTags.append("keyword=\(sanitizeUntrustedText(searchKeyword, maxLength: 32))") }
        if let minAmount { filterTags.append("min=\(minAmount)") }
        if let maxAmount { filterTags.append("max=\(maxAmount)") }
        let filtersDesc = filterTags.joined(separator: ", ")

        // Resolve budget interval directly from queried range (P6-09):
        // never evaluate current-month budgets for historical `last_month` or multi-month labels.
        let (targetMonthDate, budgetMonthISO, budgetScopeNote) = resolveBudgetMonthContext(
            preset: preset,
            monthYYYYMM: monthYYYYMM,
            range: range,
            calendar: calendar
        )

        let budgetItems: [AIBudgetStatusItem]
        if let targetMonthDate {
            let activeBudgets = BudgetService.budgets(in: targetMonthDate, from: allBudgets, calendar: calendar)
            budgetItems = activeBudgets.map { budget -> AIBudgetStatusItem in
                let eval = BudgetService.evaluate(budget, transactions: allTransactions, calendar: calendar)
                let stateText: String = switch eval.alertState {
                case .normal: "normal"
                case .warning80: "warning_80_percent"
                case .exceeded100: "exceeded"
                }
                return AIBudgetStatusItem(
                    id: eval.id,
                    title: eval.title,
                    kind: eval.kind.rawValue,
                    limit: eval.limit,
                    spent: eval.spent,
                    remaining: eval.remaining,
                    usagePercentage: eval.usagePercentage,
                    alertState: stateText
                )
            }
        } else {
            budgetItems = []
        }

        let fSummary = LedgerCalculator.friendSummary(from: allFriends)
        let unsettled = allFriends
            .filter { $0.balance != .zero }
            .sorted { absDecimal($0.balance) > absDecimal($1.balance) }
            .prefix(20)
            .map { friend in
                let status: String
                if friend.balance > .zero {
                    status = "owes_you"
                } else if friend.balance < .zero {
                    status = "you_owe"
                } else {
                    status = "settled"
                }
                return AIFriendBalanceItem(
                    id: friend.id,
                    name: sanitizeUntrustedText(friend.name, maxLength: 60),
                    netBalance: friend.balance,
                    formattedAmount: INRFormatter.string(from: absDecimal(friend.balance)),
                    statusLabel: status,
                    ledgerEntryCount: friend.ledgerEntries.count
                )
            }

        let startISO = isoDayString(range.start, calendar: calendar)
        let endISO = isoDayString(range.displayEnd, calendar: calendar)
        let normalizedCatFilter: String? = {
            guard let catFilter = categoryNameFilter?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !catFilter.isEmpty,
                  !ignoredGenericCategories.contains(catFilter.lowercased()) else {
                return nil
            }
            return catFilter
        }()
        let normalizedKeyword: String? = {
            guard let kw = searchKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty else {
                return nil
            }
            return kw
        }()
        let canonicalScope = AIFinancialQueryScope(
            startISO: startISO,
            endISO: endISO,
            periodLabel: range.title,
            calendarIdentifier: String(describing: calendar.identifier),
            timezoneIdentifier: calendar.timeZone.identifier,
            dataRevision: dataRevision,
            transactionTypeFilter: (transactionTypeFilter?.isPersonalTransaction == true) ? transactionTypeFilter?.rawValue : nil,
            categoryFilter: normalizedCatFilter,
            paymentMethodFilter: paymentMethodFilter?.rawValue,
            searchKeyword: normalizedKeyword,
            isPersonalScope: true, minAmount: minAmount, maxAmount: maxAmount, includeZeroCategories: includeZeroCategories, categoryID: resolvedCategoryID
        )

        return AIFinancialSnapshotQueryResult(
            resultID: UUID(),
            financialScope: "personal_cashflow_excluding_friend_ledger",
            queryScope: canonicalScope,
            dataClassification: .recordedActual,
            requestedFiltersSummary: filtersDesc,
            financialDataRevision: dataRevision,
            periodLabel: range.title,
            startISO: startISO,
            endISO: endISO,
            totalIncome: summary.totalIncome,
            totalExpenses: summary.totalExpenses,
            netCashflow: summary.totalIncome - summary.totalExpenses,
            savingsRatePercent: savingsRate,
            transactionCount: summary.transactionCount,
            expenseCount: summary.expenseCount,
            incomeCount: summary.incomeCount,
            averageDailySpending: summary.averageDailySpending,
            upiExpenses: summary.upiExpenses,
            cashExpenses: summary.cashExpenses,
            categoryBreakdown: breakdown,
            topTransactions: snippets,
            matchingTransactionsCount: filteredPersonal.count,
            returnedTransactionsCount: snippets.count,
            offset: safeOffset,
            budgetStatuses: budgetItems,
            budgetPeriodMonthISO: budgetMonthISO,
            budgetScopeNote: budgetScopeNote,
            friendSummary: .init(
                totalOwedToUser: fSummary.totalOwedToMe,
                totalUserOwes: fSummary.totalIOwe,
                netFriendBalance: fSummary.netBalance,
                unsettledCount: fSummary.unsettledFriendsCount
            ),
            unsettledFriends: unsettled
        )
    }

    private static func resolveBudgetMonthContext(
        preset: AIQueryPeriodPreset,
        monthYYYYMM: String?,
        range: DateRangeWindow,
        calendar: Calendar
    ) -> (date: Date?, monthISO: String?, scopeNote: String?) {
        if let monthYYYYMM, let parsedMonth = parseYearMonth(monthYYYYMM, calendar: calendar) {
            return (parsedMonth, monthYYYYMM, "Monthly budget evaluation for \(monthYYYYMM).")
        }

        let startComps = calendar.dateComponents([.year, .month], from: range.start)
        let endComps = calendar.dateComponents([.year, .month], from: range.displayEnd)
        let sameMonth = startComps.year == endComps.year && startComps.month == endComps.month

        switch preset {
        case .today, .yesterday, .thisMonth, .lastMonth:
            let iso = String(format: "%04d-%02d", startComps.year ?? 2026, startComps.month ?? 1)
            return (range.start, iso, "Monthly budget evaluation for \(iso).")

        case .thisWeek, .lastWeek:
            let iso = String(format: "%04d-%02d", endComps.year ?? 2026, endComps.month ?? 1)
            return (range.displayEnd, iso, "Monthly budget evaluation for \(iso).")

        case .custom:
            if sameMonth || range.dayCount <= 32 {
                let iso = String(format: "%04d-%02d", endComps.year ?? 2026, endComps.month ?? 1)
                return (range.displayEnd, iso, "Monthly budget evaluation for \(iso).")
            }
            return (nil, nil, "Multi-month custom window (\(range.dayCount) days): monthly budgets are omitted so limits are not conflated with multi-month spending.")

        case .last30Days, .last3Months, .last6Months, .thisYear, .allTime:
            return (nil, nil, "Multi-month period (\(range.title)): query a single month (e.g., this_month or last_month) for monthly budget limits.")
        }
    }

    static func comparePeriods(
        in context: ModelContext,
        primaryPreset: AIQueryPeriodPreset = .thisMonth,
        comparisonPreset: AIQueryPeriodPreset = .lastMonth,
        primaryMonthYYYYMM: String? = nil,
        comparisonMonthYYYYMM: String? = nil,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> AIPeriodComparisonResult {
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())

        let primaryRange = resolveDateRange(preset: primaryPreset, monthYYYYMM: primaryMonthYYYYMM, referenceDate: referenceDate, calendar: calendar)
        let compareRange = resolveDateRange(preset: comparisonPreset, monthYYYYMM: comparisonMonthYYYYMM, referenceDate: referenceDate, calendar: calendar)

        let pSummary = LedgerCalculator.reportSummary(from: allTransactions, within: primaryRange)
        let cSummary = LedgerCalculator.reportSummary(from: allTransactions, within: compareRange)

        let expDelta = pSummary.totalExpenses - cSummary.totalExpenses
        let expDeltaPct: Decimal? = cSummary.totalExpenses > .zero
            ? LedgerCalculator.roundDecimal((expDelta * Decimal(100)) / cSummary.totalExpenses, scale: 1)
            : nil

        let pCategories = Dictionary(uniqueKeysWithValues: LedgerCalculator.categoryBreakdown(from: allTransactions, within: primaryRange).map { ($0.name, $0.totalSpent) })
        let cCategories = Dictionary(uniqueKeysWithValues: LedgerCalculator.categoryBreakdown(from: allTransactions, within: compareRange).map { ($0.name, $0.totalSpent) })
        let allNames = Set(pCategories.keys).union(cCategories.keys)

        let movements = allNames.map { name in
            let pVal = pCategories[name] ?? .zero
            let cVal = cCategories[name] ?? .zero
            return AIPeriodComparisonResult.CategoryDeltaItem(
                id: name,
                categoryName: name,
                primarySpent: pVal,
                comparisonSpent: cVal,
                delta: pVal - cVal
            )
        }.sorted { absDecimal($0.delta) > absDecimal($1.delta) }

        return AIPeriodComparisonResult(
            resultID: UUID(),
            primaryLabel: primaryRange.title,
            comparisonLabel: compareRange.title,
            primaryIncome: pSummary.totalIncome,
            comparisonIncome: cSummary.totalIncome,
            primaryExpenses: pSummary.totalExpenses,
            comparisonExpenses: cSummary.totalExpenses,
            expenseDelta: expDelta,
            expenseDeltaPercent: expDeltaPct,
            incomeDelta: pSummary.totalIncome - cSummary.totalIncome,
            categoryMovements: Array(movements.prefix(12))
        )
    }

    static func friendDetails(
        in context: ModelContext,
        friendNameQuery: String? = nil
    ) throws -> [AIFriendBalanceItem] {
        let allFriends = try context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))
        let filtered: [Friend]
        if let q = friendNameQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            filtered = allFriends.filter { $0.name.localizedCaseInsensitiveContains(q) }
        } else {
            filtered = allFriends
        }

        return filtered.map { friend in
            let status: String
            if friend.balance > .zero {
                status = "owes_you"
            } else if friend.balance < .zero {
                status = "you_owe"
            } else {
                status = "settled"
            }
            return AIFriendBalanceItem(
                id: friend.id,
                name: sanitizeUntrustedText(friend.name, maxLength: 60),
                netBalance: friend.balance,
                formattedAmount: INRFormatter.string(from: absDecimal(friend.balance)),
                statusLabel: status,
                ledgerEntryCount: friend.ledgerEntries.count
            )
        }
    }

    // MARK: - Formatting & Helpers

    nonisolated static func isoDayString(_ date: Date, calendar: Calendar = .current) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    nonisolated static func parseISODate(_ raw: String, calendar: Calendar = .current) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.date(from: trimmed)
    }

    nonisolated static func parseYearMonth(_ raw: String, calendar: Calendar = .current) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1...12).contains(month) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: 15))
    }

    // MARK: - Phase 7.3 Real-Time Natural Date Resolver & Comprehensive Queries

    nonisolated static func resolveNaturalDateExpression(
        in text: String,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> AINaturalDateResolution {
        let lower = text.lowercased()

        // Relative windows use calendar boundaries, including across DST and year changes.
        if let r = lower.range(of: #"\b(?:previous|last|past|prior)\s+(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fourteen|thirty)\s+(?:days?|weeks?|months?)\b"#, options: .regularExpression) {
            let words = lower[r].split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let numbers = ["one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,
                           "nine":9,"ten":10,"eleven":11,"twelve":12,"fourteen":14,"thirty":30]
            let unit: Calendar.Component = words[2].hasPrefix("day") ? .day : words[2].hasPrefix("week") ? .weekOfYear : .month
            let includeToday = lower.range(of: #"\b(including|include|through|ending|until|up to) today\b"#, options: .regularExpression) != nil
            let today = calendar.startOfDay(for: referenceDate)
            guard let n = Int(words[1]) ?? numbers[words[1]], (1...3660).contains(n),
                  let anchor = calendar.dateInterval(of: unit, for: today)?.start,
                  let start = calendar.date(byAdding: unit, value: -n + (includeToday ? 1 : 0), to: anchor),
                  let previous = calendar.date(byAdding: .day, value: -1, to: anchor) else {
                return .ambiguous("Please specify a valid date range.")
            }
            return .resolved(LedgerCalculator.dateRange(for: .custom, anchorDate: today,
                customStart: start, customEnd: includeToday ? today : previous, calendar: calendar), preset: .custom)
        }
        if lower.range(of: #"\b(?:previous|last|past|prior)\s+\w+\s+(days|weeks|months)\b"#, options: .regularExpression) != nil {
            return .ambiguous("How many days, weeks or months should I include?")
        }

        // 1. Exact ISO day (yyyy-MM-dd)
        if let match = lower.range(of: #"\b(20\d{2}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01]))\b"#, options: .regularExpression),
           let day = parseISODate(String(lower[match]), calendar: calendar) {
            return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: day, calendar: calendar), preset: .custom)
        }

        if lower.range(of: #"\b20\d\d-\d{1,2}-\d{1,2}\b"#, options: .regularExpression) != nil {
            return .ambiguous("Please specify a valid date in YYYY-MM-DD format.")
        }

        // 2. Named month day year: "December 13, 2026" / "Dec 13 2026"
        let monthNames = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec"
        if let match = lower.range(of: #"\b("# + monthNames + #")\s+(\d{1,2}),?\s+(20\d{2})\b"#, options: .regularExpression) {
            let parts = String(lower[match])
                .replacingOccurrences(of: ",", with: "")
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
            if parts.count == 3, let m = monthNumber(for: parts[0]), let d = Int(parts[1]), let y = Int(parts[2]),
               let date = validCalendarDate(year: y, month: m, day: d, calendar: calendar) {
                return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: date, calendar: calendar), preset: .custom)
            }
        }

        // 3. Day named-month year: "13 December 2026" / "13 Dec, 2026"
        if let match = lower.range(of: #"\b(\d{1,2})\s+("# + monthNames + #"),?\s+(20\d{2})\b"#, options: .regularExpression) {
            let parts = String(lower[match])
                .replacingOccurrences(of: ",", with: "")
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
            if parts.count == 3, let d = Int(parts[0]), let m = monthNumber(for: parts[1]), let y = Int(parts[2]),
               let date = validCalendarDate(year: y, month: m, day: d, calendar: calendar) {
                return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: date, calendar: calendar), preset: .custom)
            }
        }

        if lower.range(of: #"\b(?:(?:"# + monthNames + #")\s+\d{1,2},?\s+20\d{2}|\d{1,2}\s+(?:"# + monthNames + #"),?\s+20\d{2})\b"#, options: .regularExpression) != nil {
            return .ambiguous("Please specify a valid day for that month.")
        }
        if let match = lower.range(of: #"\b("# + monthNames + #")\s+20\d{2}\b"#, options: .regularExpression) {
            let parts = lower[match].split(whereSeparator: { $0.isWhitespace })
            if let m = monthNumber(for: String(parts[0])), let y = Int(parts[1]),
               let day = validCalendarDate(year: y, month: m, day: 1, calendar: calendar) {
                return .resolved(LedgerCalculator.dateRange(for: .monthly, anchorDate: day, calendar: calendar), preset: .custom)
            }
        }

        // Day and named month without a year use the device calendar year.
        if let r = lower.range(of: #"\b(?:(?:"# + monthNames + #")\s+\d{1,2}|\d{1,2}\s+(?:"# + monthNames + #"))\b"#, options: .regularExpression) {
            let parts = lower[r].split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if let m = monthNumber(for: parts[0]) ?? monthNumber(for: parts[1]),
               let d = Int(parts[0]) ?? Int(parts[1]),
               let day = validCalendarDate(year: calendar.component(.year, from: referenceDate), month: m, day: d, calendar: calendar) {
                return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: day, calendar: calendar), preset: .custom)
            }
            return .ambiguous("Please specify a valid day and month.")
        }

        // 4. Numeric slash date: dd/MM/yyyy (detects genuine ambiguity when both <= 12 and unequal)
        if let match = lower.range(of: #"\b(\d{1,2})/(\d{1,2})/(20\d{2})\b"#, options: .regularExpression) {
            let parts = String(lower[match]).split(separator: "/").compactMap { Int($0) }
            if parts.count == 3 {
                let first = parts[0], second = parts[1], year = parts[2]
                if first <= 12 && second <= 12 && first != second {
                    return .ambiguous("The date \(String(lower[match])) is ambiguous (could be day/month or month/day). Please clarify using a month name such as 'December 13, 2026' or '2026-12-13'.")
                }
                if first > 12, let date = validCalendarDate(year: year, month: second, day: first, calendar: calendar) {
                    return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: date, calendar: calendar), preset: .custom)
                }
                if second > 12, let date = validCalendarDate(year: year, month: first, day: second, calendar: calendar) {
                    return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: date, calendar: calendar), preset: .custom)
                }
                if first == second, let date = validCalendarDate(year: year, month: first, day: first, calendar: calendar) {
                    return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: date, calendar: calendar), preset: .custom)
                }
            }
        }

        if lower.range(of: #"\b\d{1,2}/\d{1,2}/20\d{2}\b"#, options: .regularExpression) != nil {
            return .ambiguous("Please specify a valid calendar date.")
        }
        // 5. Relative "last <weekday>"
        let weekdays: [(String, Int)] = [
            ("sunday", 1), ("monday", 2), ("tuesday", 3), ("wednesday", 4),
            ("thursday", 5), ("friday", 6), ("saturday", 7)
        ]
        for (name, targetWeekday) in weekdays where lower.contains("last \(name)") {
            let currentWeekday = calendar.component(.weekday, from: referenceDate)
            var delta = currentWeekday - targetWeekday
            if delta <= 0 { delta += 7 }
            if let targetDate = calendar.date(byAdding: .day, value: -delta, to: calendar.startOfDay(for: referenceDate)) {
                return .resolved(LedgerCalculator.dateRange(for: .daily, anchorDate: targetDate, calendar: calendar), preset: .custom)
            }
        }

        // 6. Standard named relative windows
        if lower.contains("today") {
            return .resolved(resolveDateRange(preset: .today, referenceDate: referenceDate, calendar: calendar), preset: .today)
        }
        if lower.contains("yesterday") {
            return .resolved(resolveDateRange(preset: .yesterday, referenceDate: referenceDate, calendar: calendar), preset: .yesterday)
        }
        if lower.contains("last week") {
            return .resolved(resolveDateRange(preset: .lastWeek, referenceDate: referenceDate, calendar: calendar), preset: .lastWeek)
        }
        if lower.contains("this week") {
            return .resolved(resolveDateRange(preset: .thisWeek, referenceDate: referenceDate, calendar: calendar), preset: .thisWeek)
        }
        if lower.contains("last month") {
            return .resolved(resolveDateRange(preset: .lastMonth, referenceDate: referenceDate, calendar: calendar), preset: .lastMonth)
        }
        if lower.contains("this month") {
            return .resolved(resolveDateRange(preset: .thisMonth, referenceDate: referenceDate, calendar: calendar), preset: .thisMonth)
        }
        if lower.contains("last year") {
            let year = calendar.component(.year, from: referenceDate) - 1
            if let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
               let dec31 = calendar.date(from: DateComponents(year: year, month: 12, day: 31)) {
                return .resolved(LedgerCalculator.dateRange(for: .custom, anchorDate: jan1, customStart: jan1, customEnd: dec31, calendar: calendar), preset: .custom)
            }
        }
        if lower.contains("this year") {
            return .resolved(resolveDateRange(preset: .thisYear, referenceDate: referenceDate, calendar: calendar), preset: .thisYear)
        }
        if lower.contains("all time") || lower.contains("all recorded history") || lower.contains("all history") {
            return .resolved(resolveDateRange(preset: .allTime, referenceDate: referenceDate, calendar: calendar), preset: .allTime)
        }

        // 7. ISO month (yyyy-MM)
        if let match = lower.range(of: #"\b(20\d{2}-(?:0[1-9]|1[0-2]))\b"#, options: .regularExpression),
           let monthDate = parseYearMonth(String(lower[match]), calendar: calendar) {
            return .resolved(LedgerCalculator.dateRange(for: .monthly, anchorDate: monthDate, calendar: calendar), preset: .custom)
        }

        return .none
    }

    private nonisolated static func monthNumber(for name: String) -> Int? {
        switch name.lowercased() {
        case "january", "jan": return 1
        case "february", "feb": return 2
        case "march", "mar": return 3
        case "april", "apr": return 4
        case "may": return 5
        case "june", "jun": return 6
        case "july", "jul": return 7
        case "august", "aug": return 8
        case "september", "sep", "sept": return 9
        case "october", "oct": return 10
        case "november", "nov": return 11
        case "december", "dec": return 12
        default: return nil
        }
    }

    private nonisolated static func validCalendarDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let date = calendar.date(from: comps) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return date
    }

    /// Queries the authoritative Category SwiftData table (active vs archived, kinds, used vs unused counts).
    static func queryCategoryInventory(
        in context: ModelContext,
        includeArchived: Bool = true
    ) throws -> AICategoryInventoryResult {
        let allCategories = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.name)]))
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let allBudgets = try context.fetch(FetchDescriptor<Budget>())
        let allFriends = try context.fetch(FetchDescriptor<Friend>())
        let dataRevision = computeFinancialDataRevision(transactions: allTransactions, budgets: allBudgets, friends: allFriends)

        var txCountByCat: [UUID: Int] = [:]
        var spentByCat: [UUID: Decimal] = [:]
        var incomeByCat: [UUID: Decimal] = [:]
        for tx in allTransactions where tx.isPersonalCashflow {
            guard let catID = tx.category?.id else { continue }
            txCountByCat[catID, default: 0] += 1
            if tx.type == .expense {
                spentByCat[catID, default: .zero] += tx.amount
            } else if tx.type == .income {
                incomeByCat[catID, default: .zero] += tx.amount
            }
        }

        let filtered = includeArchived ? allCategories : allCategories.filter { !$0.isArchived }
        let items = filtered.map { cat in
            AICategoryInventoryItem(
                id: cat.id,
                name: cat.name,
                kind: cat.kind.rawValue,
                isArchived: cat.isArchived,
                isDefault: cat.isDefault,
                transactionCount: txCountByCat[cat.id, default: 0],
                totalSpentAllTime: spentByCat[cat.id, default: .zero],
                totalIncomeAllTime: incomeByCat[cat.id, default: .zero]
            )
        }

        return AICategoryInventoryResult(
            resultID: UUID(),
            financialDataRevision: dataRevision,
            totalCategories: allCategories.count,
            activeCategories: allCategories.filter { !$0.isArchived }.count,
            archivedCategories: allCategories.filter(\.isArchived).count,
            expenseKindCount: allCategories.filter { $0.kind == .expense }.count,
            incomeKindCount: allCategories.filter { $0.kind == .income }.count,
            bothKindCount: allCategories.filter { $0.kind == .both }.count,
            usedCategoriesCount: allCategories.filter { txCountByCat[$0.id, default: 0] > 0 }.count,
            unusedCategoriesCount: allCategories.filter { txCountByCat[$0.id, default: 0] == 0 }.count,
            items: items
        )
    }

    /// Returns a comprehensive structured overview of all authorized PocketTrack data without exposing unnecessary raw notes.
    static func queryFinancialOverview(
        in context: ModelContext,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> AIFinancialOverviewResult {
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let allBudgets = try context.fetch(FetchDescriptor<Budget>())
        let allFriends = try context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))
        let dataRevision = computeFinancialDataRevision(transactions: allTransactions, budgets: allBudgets, friends: allFriends)

        let personal = allTransactions.filter(\.isPersonalCashflow)
        let sortedDates = personal.map(\.date).sorted()
        let coverageStart = sortedDates.first.map { isoDayString($0, calendar: calendar) }
        let coverageEnd = sortedDates.last.map { isoDayString($0, calendar: calendar) }

        let expenses = personal.filter { $0.type == .expense }
        let incomes = personal.filter { $0.type == .income }
        let totalExpenses = expenses.reduce(Decimal.zero) { $0 + $1.amount }
        let totalIncome = incomes.reduce(Decimal.zero) { $0 + $1.amount }
        let upiExpenses = expenses.filter { $0.paymentMethod == .upi }.reduce(Decimal.zero) { $0 + $1.amount }
        let cashExpenses = expenses.filter { $0.paymentMethod == .cash }.reduce(Decimal.zero) { $0 + $1.amount }
        let avgExpense: Decimal = expenses.isEmpty ? .zero : LedgerCalculator.roundDecimal(totalExpenses / Decimal(expenses.count), scale: 2)
        let largestExpense = expenses.map(\.amount).max()
        let smallestExpense = expenses.map(\.amount).min()

        let allTimeRange = resolveDateRange(preset: .allTime, referenceDate: referenceDate, calendar: calendar)
        let breakdown = LedgerCalculator.categoryBreakdown(from: personal, within: allTimeRange).map { item in
            AIFinancialSnapshotQueryResult.CategoryBreakdownSummary(
                id: item.id,
                categoryID: item.categoryID,
                name: item.name,
                colorHex: item.colorHex,
                totalSpent: item.totalSpent,
                percentageOfExpenses: item.percentageOfTotal,
                count: item.transactionCount
            )
        }

        let categoryInventory = try queryCategoryInventory(in: context, includeArchived: true)
        let activeBudgets = BudgetService.budgets(in: referenceDate, from: allBudgets, calendar: calendar)
        let budgetItems = activeBudgets.map { budget -> AIBudgetStatusItem in
            let eval = BudgetService.evaluate(budget, transactions: allTransactions, calendar: calendar)
            let stateText: String = switch eval.alertState {
            case .normal: "normal"
            case .warning80: "warning_80_percent"
            case .exceeded100: "exceeded"
            }
            return AIBudgetStatusItem(
                id: eval.id,
                title: eval.title,
                kind: eval.kind.rawValue,
                limit: eval.limit,
                spent: eval.spent,
                remaining: eval.remaining,
                usagePercentage: eval.usagePercentage,
                alertState: stateText
            )
        }
        let exceededCount = budgetItems.filter { $0.alertState == "exceeded" }.count

        let fSummary = LedgerCalculator.friendSummary(from: allFriends)
        let unsettled = allFriends
            .filter { $0.balance != .zero }
            .sorted { absDecimal($0.balance) > absDecimal($1.balance) }
            .prefix(20)
            .map { friend in
                let status: String = friend.balance > .zero ? "owes_you" : "you_owe"
                return AIFriendBalanceItem(
                    id: friend.id,
                    name: sanitizeUntrustedText(friend.name, maxLength: 60),
                    netBalance: friend.balance,
                    formattedAmount: INRFormatter.string(from: absDecimal(friend.balance)),
                    statusLabel: status,
                    ledgerEntryCount: friend.ledgerEntries.count
                )
            }

        return AIFinancialOverviewResult(
            resultID: UUID(),
            financialDataRevision: dataRevision,
            generatedAtISO: isoDayString(referenceDate, calendar: calendar),
            timezoneIdentifier: calendar.timeZone.identifier,
            dateCoverageStartISO: coverageStart,
            dateCoverageEndISO: coverageEnd,
            totalPersonalTransactions: personal.count,
            expenseTransactionCount: expenses.count,
            incomeTransactionCount: incomes.count,
            totalIncome: totalIncome,
            totalExpenses: totalExpenses,
            netCashflow: totalIncome - totalExpenses,
            upiExpenses: upiExpenses,
            cashExpenses: cashExpenses,
            averageExpense: avgExpense,
            largestExpense: largestExpense,
            smallestExpense: smallestExpense,
            categoryInventory: categoryInventory,
            categoryBreakdown: breakdown,
            budgetCount: allBudgets.count,
            exceededBudgetCount: exceededCount,
            budgetStatuses: budgetItems,
            totalFriendCount: allFriends.count,
            friendSummary: .init(
                totalOwedToUser: fSummary.totalOwedToMe,
                totalUserOwes: fSummary.totalIOwe,
                netFriendBalance: fSummary.netBalance,
                unsettledCount: fSummary.unsettledFriendsCount
            ),
            unsettledFriends: unsettled
        )
    }

    nonisolated static func absDecimal(_ value: Decimal) -> Decimal {
        value < .zero ? -value : value
    }

    static func decimalMedian(of sortedAscending: [Decimal]) -> Decimal? {
        guard !sortedAscending.isEmpty else { return nil }
        let count = sortedAscending.count
        if count % 2 == 1 {
            return sortedAscending[count / 2]
        }
        let lower = sortedAscending[(count / 2) - 1]
        let upper = sortedAscending[count / 2]
        return LedgerCalculator.roundDecimal((lower + upper) / Decimal(2), scale: 2)
    }

    struct ExtendedSnapshotStatistics: Equatable, Sendable {
        let expenseCount: Int
        let incomeCount: Int
        let averageExpense: Decimal
        let medianExpense: Decimal?
        let largestExpense: AITransactionSnippet?
        let smallestExpense: AITransactionSnippet?
        let upiExpenseCount: Int
        let cashExpenseCount: Int
    }

    static func computeExtendedStatistics(
        in context: ModelContext,
        preset: AIQueryPeriodPreset = .thisMonth,
        customStartISO: String? = nil,
        customEndISO: String? = nil,
        monthYYYYMM: String? = nil,
        categoryNameFilter: String? = nil,
        paymentMethodFilter: PaymentMethod? = nil,
        transactionTypeFilter: TransactionType? = nil,
        searchKeyword: String? = nil,
        minAmount: Decimal? = nil,
        maxAmount: Decimal? = nil,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> ExtendedSnapshotStatistics {
        let allTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let range = resolveDateRange(
            preset: preset,
            customStartISO: customStartISO,
            customEndISO: customEndISO,
            monthYYYYMM: monthYYYYMM,
            referenceDate: referenceDate,
            calendar: calendar
        )
        var filtered = LedgerCalculator.personalTransactions(in: allTransactions, within: range)
        let ignoredGenericCategories: Set<String> = ["all", "expense", "expenses", "spending", "income", "transaction", "transactions"]
        if let catFilter = categoryNameFilter?.trimmingCharacters(in: .whitespacesAndNewlines),
           !catFilter.isEmpty,
           !ignoredGenericCategories.contains(catFilter.lowercased()) {
            let categories = try context.fetch(FetchDescriptor<Category>())
            let resolvedID = categories.first { $0.name.localizedCaseInsensitiveCompare(catFilter) == .orderedSame }?.id
            filtered = filtered.filter {
                if let resolvedID { return $0.category?.id == resolvedID }
                return $0.category == nil && catFilter.lowercased() == "uncategorized"
            }
        }
        if let pmFilter = paymentMethodFilter {
            filtered = filtered.filter { $0.paymentMethod == pmFilter }
        }
        if let typeFilter = transactionTypeFilter, typeFilter.isPersonalTransaction {
            filtered = filtered.filter { $0.type == typeFilter }
        }
        if let kw = searchKeyword?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            filtered = filtered.filter { tx in
                tx.note.localizedCaseInsensitiveContains(kw)
                    || (tx.category?.name ?? "").localizedCaseInsensitiveContains(kw)
            }
        }
        if let minAmount { filtered = filtered.filter { $0.amount >= minAmount } }
        if let maxAmount { filtered = filtered.filter { $0.amount <= maxAmount } }

        let expenses = filtered.filter { $0.type == .expense }
        let incomes = filtered.filter { $0.type == .income }
        let sortedAscending = expenses.sorted {
            if $0.amount != $1.amount { return $0.amount < $1.amount }
            return $0.date > $1.date
        }
        let median = decimalMedian(of: sortedAscending.map(\.amount))
        let totalExp = expenses.reduce(Decimal.zero) { $0 + $1.amount }
        let avgExp: Decimal = expenses.isEmpty ? .zero : LedgerCalculator.roundDecimal(totalExp / Decimal(expenses.count), scale: 2)

        func snippet(for tx: Transaction?) -> AITransactionSnippet? {
            guard let tx else { return nil }
            return AITransactionSnippet(
                id: tx.id,
                dateISO: isoDayString(tx.date, calendar: calendar),
                type: tx.type.rawValue,
                amount: tx.amount,
                amountFormatted: INRFormatter.string(from: tx.amount),
                categoryName: tx.category?.name ?? "Uncategorized",
                paymentMethod: tx.paymentMethod.displayName,
                sanitizedNote: sanitizeUntrustedText(tx.note),
                hasReceipt: tx.receiptPhotoFilename != nil
            )
        }

        let largest = expenses.max { a, b in
            if a.amount != b.amount { return a.amount < b.amount }
            return a.date < b.date
        }
        return ExtendedSnapshotStatistics(
            expenseCount: expenses.count,
            incomeCount: incomes.count,
            averageExpense: avgExp,
            medianExpense: median,
            largestExpense: snippet(for: largest),
            smallestExpense: snippet(for: sortedAscending.first),
            upiExpenseCount: expenses.filter { $0.paymentMethod == .upi }.count,
            cashExpenseCount: expenses.filter { $0.paymentMethod == .cash }.count
        )
    }
}
