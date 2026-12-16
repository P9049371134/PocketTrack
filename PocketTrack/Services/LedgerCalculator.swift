//
//  LedgerCalculator.swift
//  PocketTrack
//

import Foundation

/// Aggregated personal cashflow metrics strictly excluding friend receivables/repayments.
struct PersonalFinancialSummary: Sendable, Equatable {
    let todayExpenses: Decimal
    let monthlyExpenses: Decimal
    let totalIncome: Decimal
    let totalExpenses: Decimal
    let netCashflow: Decimal
    let upiExpenseTotal: Decimal
    let cashExpenseTotal: Decimal
    let personalTransactionCount: Int

    static let zero = PersonalFinancialSummary(
        todayExpenses: .zero,
        monthlyExpenses: .zero,
        totalIncome: .zero,
        totalExpenses: .zero,
        netCashflow: .zero,
        upiExpenseTotal: .zero,
        cashExpenseTotal: .zero,
        personalTransactionCount: 0
    )
}

/// Aggregated friend ledger metrics calculated exclusively from `FriendLedgerEntry` balances.
struct FriendLedgerSummary: Sendable, Equatable {
    let totalOwedToMe: Decimal
    let totalIOwe: Decimal
    let netBalance: Decimal
    let unsettledFriendsCount: Int

    static let zero = FriendLedgerSummary(
        totalOwedToMe: .zero,
        totalIOwe: .zero,
        netBalance: .zero,
        unsettledFriendsCount: 0
    )
}

/// Supported date filter modes on the Reports dashboard.
nonisolated enum ReportPeriodKind: String, CaseIterable, Identifiable, Sendable {
    case daily
    case weekly
    case monthly
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .custom: return "Custom"
        }
    }
}

/// Granularity for Income vs Expense comparison charts.
enum ComparisonGranularity: String, CaseIterable, Identifiable, Sendable {
    case daily
    case weekly
    case monthly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        }
    }
}

/// Half-open `[start, endExclusive)` calendar date range for deterministic report filtering.
nonisolated struct DateRangeWindow: Equatable, Sendable {
    let start: Date
    let endExclusive: Date
    let displayEnd: Date
    let dayCount: Int
    let title: String

    func contains(_ date: Date) -> Bool {
        date >= start && date < endExclusive
    }
}

/// Period report summary computed exclusively from personal transactions using `Decimal`.
struct PeriodReportSummary: Sendable, Equatable {
    let totalIncome: Decimal
    let totalExpenses: Decimal
    let netSavings: Decimal
    let transactionCount: Int
    let expenseCount: Int
    let incomeCount: Int
    let averageDailySpending: Decimal
    let upiExpenses: Decimal
    let cashExpenses: Decimal
    let upiIncome: Decimal
    let cashIncome: Decimal
    let upiExpensePercentage: Decimal
    let cashExpensePercentage: Decimal
    let upiIncomePercentage: Decimal
    let cashIncomePercentage: Decimal

    static let zero = PeriodReportSummary(
        totalIncome: .zero,
        totalExpenses: .zero,
        netSavings: .zero,
        transactionCount: 0,
        expenseCount: 0,
        incomeCount: 0,
        averageDailySpending: .zero,
        upiExpenses: .zero,
        cashExpenses: .zero,
        upiIncome: .zero,
        cashIncome: .zero,
        upiExpensePercentage: .zero,
        cashExpensePercentage: .zero,
        upiIncomePercentage: .zero,
        cashIncomePercentage: .zero
    )
}

/// Category-wise expense aggregation item for charts and drill-down lists.
struct CategoryBreakdownItem: Identifiable, Sendable, Equatable {
    let id: String
    let categoryID: UUID?
    let name: String
    let iconName: String
    let colorHex: String
    let totalSpent: Decimal
    let percentageOfTotal: Decimal
    let transactionCount: Int
}

/// Time-bucketed Income vs Expense comparison item for Swift Charts.
struct ComparisonBucket: Identifiable, Sendable, Equatable {
    let id: String
    let label: String
    let income: Decimal
    let expenses: Decimal

    var netSavings: Decimal {
        income - expenses
    }
}

/// Pure calculation service using `Decimal` exclusively and ensuring personal expenses
/// and friend receivables never double count.
enum LedgerCalculator {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    // MARK: - Existing Phase 1-4 Summaries

    static func personalSummary(
        from transactions: [Transaction],
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> PersonalFinancialSummary {
        var todayExpenses: Decimal = .zero
        var monthlyExpenses: Decimal = .zero
        var income: Decimal = .zero
        var expenses: Decimal = .zero
        var upiExpenses: Decimal = .zero
        var cashExpenses: Decimal = .zero
        var count = 0

        for transaction in transactions where transaction.isPersonalCashflow {
            count += 1
            switch transaction.type {
            case .income:
                income += transaction.amount
            case .expense:
                expenses += transaction.amount

                if calendar.isDate(transaction.date, inSameDayAs: referenceDate) {
                    todayExpenses += transaction.amount
                }
                if calendar.isDate(transaction.date, equalTo: referenceDate, toGranularity: .month) {
                    monthlyExpenses += transaction.amount
                }

                switch transaction.paymentMethod {
                case .upi:
                    upiExpenses += transaction.amount
                case .cash:
                    cashExpenses += transaction.amount
                }
            case .friendPayment, .friendRepayment:
                break
            }
        }

        return PersonalFinancialSummary(
            todayExpenses: todayExpenses,
            monthlyExpenses: monthlyExpenses,
            totalIncome: income,
            totalExpenses: expenses,
            netCashflow: income - expenses,
            upiExpenseTotal: upiExpenses,
            cashExpenseTotal: cashExpenses,
            personalTransactionCount: count
        )
    }

    static func friendSummary(from friends: [Friend]) -> FriendLedgerSummary {
        var owedToMe: Decimal = .zero
        var iOwe: Decimal = .zero
        var unsettledCount = 0

        for friend in friends {
            let balance = friend.balance
            if balance > 0 {
                owedToMe += balance
                unsettledCount += 1
            } else if balance < 0 {
                iOwe += -balance
                unsettledCount += 1
            }
        }

        return FriendLedgerSummary(
            totalOwedToMe: owedToMe,
            totalIOwe: iOwe,
            netBalance: owedToMe - iOwe,
            unsettledFriendsCount: unsettledCount
        )
    }

    // MARK: - Phase 5 Date Ranges & Reports

    nonisolated static func dateRange(
        for period: ReportPeriodKind,
        anchorDate: Date,
        customStart: Date = .now,
        customEnd: Date = .now,
        calendar: Calendar = .current
    ) -> DateRangeWindow {
        switch period {
        case .daily:
            let start = calendar.startOfDay(for: anchorDate)
            let endExclusive = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            let displayEnd = endExclusive.addingTimeInterval(-1)
            let title = start.formatted(.dateTime.day().month(.abbreviated).year())
            return DateRangeWindow(start: start, endExclusive: endExclusive, displayEnd: displayEnd, dayCount: 1, title: title)

        case .weekly:
            let interval = calendar.dateInterval(of: .weekOfYear, for: anchorDate)
            let start = interval?.start ?? calendar.startOfDay(for: anchorDate)
            let endExclusive = interval?.end ?? (calendar.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400))
            let displayEnd = endExclusive.addingTimeInterval(-1)
            let days = max(1, calendar.dateComponents([.day], from: start, to: endExclusive).day ?? 7)
            let startLabel = start.formatted(.dateTime.day().month(.abbreviated))
            let endLabel = displayEnd.formatted(.dateTime.day().month(.abbreviated))
            return DateRangeWindow(start: start, endExclusive: endExclusive, displayEnd: displayEnd, dayCount: days, title: "\(startLabel) – \(endLabel)")

        case .monthly:
            let interval = calendar.dateInterval(of: .month, for: anchorDate)
            let start = interval?.start ?? calendar.startOfDay(for: anchorDate)
            let endExclusive = interval?.end ?? (calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(30 * 86_400))
            let displayEnd = endExclusive.addingTimeInterval(-1)
            let days = max(1, calendar.dateComponents([.day], from: start, to: endExclusive).day ?? 30)
            let title = start.formatted(.dateTime.month(.wide).year())
            return DateRangeWindow(start: start, endExclusive: endExclusive, displayEnd: displayEnd, dayCount: days, title: title)

        case .custom:
            let lower = calendar.startOfDay(for: min(customStart, customEnd))
            let upperDayStart = calendar.startOfDay(for: max(customStart, customEnd))
            let endExclusive = calendar.date(byAdding: .day, value: 1, to: upperDayStart) ?? upperDayStart.addingTimeInterval(86_400)
            let displayEnd = endExclusive.addingTimeInterval(-1)
            let days = max(1, calendar.dateComponents([.day], from: lower, to: endExclusive).day ?? 1)
            let startLabel = lower.formatted(.dateTime.day().month(.abbreviated))
            let endLabel = upperDayStart.formatted(.dateTime.day().month(.abbreviated).year())
            return DateRangeWindow(start: lower, endExclusive: endExclusive, displayEnd: displayEnd, dayCount: days, title: "\(startLabel) – \(endLabel)")
        }
    }

    nonisolated static func shiftedAnchorDate(
        _ anchorDate: Date,
        for period: ReportPeriodKind,
        offset: Int,
        calendar: Calendar = .current
    ) -> Date {
        switch period {
        case .daily:
            return calendar.date(byAdding: .day, value: offset, to: anchorDate) ?? anchorDate
        case .weekly:
            return calendar.date(byAdding: .weekOfYear, value: offset, to: anchorDate) ?? anchorDate
        case .monthly:
            return calendar.date(byAdding: .month, value: offset, to: anchorDate) ?? anchorDate
        case .custom:
            return anchorDate
        }
    }

    /// Returns only personal transactions (`expense` and `income`) within `[range.start, range.endExclusive)`.
    static func personalTransactions(
        in transactions: [Transaction],
        within range: DateRangeWindow
    ) -> [Transaction] {
        transactions
            .filter { $0.isPersonalCashflow && range.contains($0.date) }
            .sorted { $0.date > $1.date }
    }

    static func reportSummary(
        from transactions: [Transaction],
        within range: DateRangeWindow
    ) -> PeriodReportSummary {
        let filtered = personalTransactions(in: transactions, within: range)
        guard !filtered.isEmpty else { return .zero }

        var totalIncome: Decimal = .zero
        var totalExpenses: Decimal = .zero
        var expenseCount = 0
        var incomeCount = 0
        var upiExpenses: Decimal = .zero
        var cashExpenses: Decimal = .zero
        var upiIncome: Decimal = .zero
        var cashIncome: Decimal = .zero

        for transaction in filtered {
            switch transaction.type {
            case .expense:
                expenseCount += 1
                totalExpenses += transaction.amount
                switch transaction.paymentMethod {
                case .upi: upiExpenses += transaction.amount
                case .cash: cashExpenses += transaction.amount
                }
            case .income:
                incomeCount += 1
                totalIncome += transaction.amount
                switch transaction.paymentMethod {
                case .upi: upiIncome += transaction.amount
                case .cash: cashIncome += transaction.amount
                }
            case .friendPayment, .friendRepayment:
                break
            }
        }

        let avgDaily = roundDecimal(totalExpenses / Decimal(max(1, range.dayCount)), scale: 2)

        return PeriodReportSummary(
            totalIncome: totalIncome,
            totalExpenses: totalExpenses,
            netSavings: totalIncome - totalExpenses,
            transactionCount: filtered.count,
            expenseCount: expenseCount,
            incomeCount: incomeCount,
            averageDailySpending: avgDaily,
            upiExpenses: upiExpenses,
            cashExpenses: cashExpenses,
            upiIncome: upiIncome,
            cashIncome: cashIncome,
            upiExpensePercentage: decimalPercentage(upiExpenses, of: totalExpenses),
            cashExpensePercentage: decimalPercentage(cashExpenses, of: totalExpenses),
            upiIncomePercentage: decimalPercentage(upiIncome, of: totalIncome),
            cashIncomePercentage: decimalPercentage(cashIncome, of: totalIncome)
        )
    }

    static func categoryBreakdown(
        from transactions: [Transaction],
        within range: DateRangeWindow
    ) -> [CategoryBreakdownItem] {
        let expenses = personalTransactions(in: transactions, within: range)
            .filter { $0.type == .expense }

        guard !expenses.isEmpty else { return [] }

        let totalExpenses = expenses.reduce(Decimal.zero) { $0 + $1.amount }

        struct Accumulator {
            let categoryID: UUID?
            let name: String
            let iconName: String
            let colorHex: String
            var total: Decimal
            var count: Int
        }

        var grouped: [String: Accumulator] = [:]

        for expense in expenses {
            let key = expense.category?.id.uuidString ?? "uncategorized"
            if var existing = grouped[key] {
                existing.total += expense.amount
                existing.count += 1
                grouped[key] = existing
            } else {
                grouped[key] = Accumulator(
                    categoryID: expense.category?.id,
                    name: expense.category?.name ?? "Uncategorized",
                    iconName: expense.category?.iconName ?? "square.grid.2x2",
                    colorHex: expense.category?.colorHex ?? "#64748B",
                    total: expense.amount,
                    count: 1
                )
            }
        }

        return grouped
            .map { key, value in
                CategoryBreakdownItem(
                    id: key,
                    categoryID: value.categoryID,
                    name: value.name,
                    iconName: value.iconName,
                    colorHex: value.colorHex,
                    totalSpent: value.total,
                    percentageOfTotal: decimalPercentage(value.total, of: totalExpenses),
                    transactionCount: value.count
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalSpent != rhs.totalSpent {
                    return lhs.totalSpent > rhs.totalSpent
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    /// Generates comparison buckets for Daily (7 days), Weekly (4 weeks), or Monthly (6 months)
    /// ending at `anchorDate` using strictly personal transactions.
    static func comparisonBuckets(
        from transactions: [Transaction],
        granularity: ComparisonGranularity,
        anchorDate: Date = .now,
        calendar: Calendar = .current
    ) -> [ComparisonBucket] {
        let personal = transactions.filter { $0.isPersonalCashflow }
        let bucketCount: Int = switch granularity {
        case .daily: 7
        case .weekly: 4
        case .monthly: 6
        }

        var buckets: [ComparisonBucket] = []

        for offset in stride(from: -(bucketCount - 1), through: 0, by: 1) {
            let shifted = switch granularity {
            case .daily:
                calendar.date(byAdding: .day, value: offset, to: anchorDate) ?? anchorDate
            case .weekly:
                calendar.date(byAdding: .weekOfYear, value: offset, to: anchorDate) ?? anchorDate
            case .monthly:
                calendar.date(byAdding: .month, value: offset, to: anchorDate) ?? anchorDate
            }

            let periodKind: ReportPeriodKind = switch granularity {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            }

            let window = dateRange(for: periodKind, anchorDate: shifted, calendar: calendar)

            var income: Decimal = .zero
            var expenses: Decimal = .zero
            for transaction in personal where window.contains(transaction.date) {
                if transaction.type == .income {
                    income += transaction.amount
                } else if transaction.type == .expense {
                    expenses += transaction.amount
                }
            }

            let label: String
            switch granularity {
            case .daily:
                label = window.start.formatted(.dateTime.weekday(.abbreviated))
            case .weekly:
                label = window.start.formatted(.dateTime.day().month(.abbreviated))
            case .monthly:
                label = window.start.formatted(.dateTime.month(.abbreviated))
            }

            buckets.append(
                ComparisonBucket(
                    id: "\(granularity.rawValue)-\(offset)",
                    label: label,
                    income: income,
                    expenses: expenses
                )
            )
        }

        return buckets
    }

    // MARK: - Pure Decimal Math Helpers

    static func roundDecimal(_ value: Decimal, scale: Int = 2) -> Decimal {
        var source = value
        var result = Decimal.zero
        NSDecimalRound(&result, &source, scale, .plain)
        return result
    }

    static func decimalPercentage(_ part: Decimal, of whole: Decimal) -> Decimal {
        guard whole > .zero, part > .zero else { return .zero }
        let raw = (part * Decimal(100)) / whole
        return roundDecimal(raw, scale: 1)
    }

    static func formattedPercentage(_ percentage: Decimal) -> String {
        var value = roundDecimal(percentage, scale: 1)
        let string = NSDecimalString(&value, posixLocale)
        if string.hasSuffix(".0") {
            return String(string.dropLast(2)) + "%"
        }
        return string + "%"
    }
}
