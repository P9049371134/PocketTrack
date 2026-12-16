//
//  WidgetFinancialSnapshot.swift
//  PocketTrack
//
//  Privacy-safe, versioned aggregate financial snapshot shared between PocketTrack
//  and PocketTrackWidgets. Preserves exact `Decimal` precision via canonical strings.
//

import Foundation

/// Exact lossless Codable wrapper encoding `Decimal` values as canonical strings
/// (`JSONEncoder` encodes raw `Decimal` via binary floating-point `Double` otherwise).
nonisolated struct CanonicalDecimal: Codable, Sendable, Equatable {
    let value: Decimal

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    init(_ value: Decimal) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let rawString = try? container.decode(String.self),
           let parsed = Decimal(string: rawString, locale: Self.posixLocale),
           !parsed.isNaN {
            self.value = parsed
            return
        }
        if let decimalNum = try? container.decode(Decimal.self), !decimalNum.isNaN {
            self.value = decimalNum
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid canonical decimal value.")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        var mutable = value
        try container.encode(NSDecimalString(&mutable, Self.posixLocale))
    }
}

/// Overall monthly budget state surfaced to widgets.
nonisolated enum WidgetBudgetAvailabilityState: String, Codable, Sendable, Equatable {
    case configured
    case noMonthlyBudget
}

/// Bounded per-day aggregate bucket used for deterministic midnight rollover handling.
nonisolated struct WidgetDailyRolloverBucket: Codable, Sendable, Equatable {
    var expenses: CanonicalDecimal
    var income: CanonicalDecimal
    var expenseTransactionCount: Int

    init(expenses: Decimal, income: Decimal, expenseTransactionCount: Int) {
        self.expenses = CanonicalDecimal(expenses)
        self.income = CanonicalDecimal(income)
        self.expenseTransactionCount = expenseTransactionCount
    }
}

/// Bounded per-month aggregate bucket used for deterministic month rollover handling.
nonisolated struct WidgetMonthlyRolloverBucket: Codable, Sendable, Equatable {
    var monthDisplayTitle: String
    var income: CanonicalDecimal
    var expenses: CanonicalDecimal
    var transactionCount: Int
    var budgetState: WidgetBudgetAvailabilityState
    var budgetLimit: CanonicalDecimal?

    var netCashflow: Decimal {
        income.value - expenses.value
    }

    init(
        monthDisplayTitle: String,
        income: Decimal,
        expenses: Decimal,
        transactionCount: Int,
        budgetState: WidgetBudgetAvailabilityState,
        budgetLimit: Decimal?
    ) {
        self.monthDisplayTitle = monthDisplayTitle
        self.income = CanonicalDecimal(income)
        self.expenses = CanonicalDecimal(expenses)
        self.transactionCount = transactionCount
        self.budgetState = budgetState
        self.budgetLimit = budgetLimit.map(CanonicalDecimal.init)
    }
}

/// Resolved snapshot projection for a specific display date & calendar inside WidgetKit.
nonisolated struct WidgetResolvedPeriodState: Sendable, Equatable {
    enum FreshnessStatus: Sendable, Equatable {
        case current
        case rolledOverCleanly
        case staleNeedsAppOpen(reason: String)
    }

    let freshness: FreshnessStatus
    let monthDisplayTitle: String
    let dailyExpenses: Decimal
    let dailyIncome: Decimal
    let dailyExpenseTransactionCount: Int
    let monthlyIncome: Decimal
    let monthlyExpenses: Decimal
    let monthlyNetCashflow: Decimal
    let monthlyTransactionCount: Int
    let budgetState: WidgetBudgetAvailabilityState
    let budgetLimit: Decimal?
    let budgetSpent: Decimal?
    let budgetRemaining: Decimal?
    let budgetUtilizationPercentage: Decimal?
    let updatedAt: Date
}

/// Versioned, strictly aggregated JSON snapshot containing zero PII, friend names, notes, or raw DB records.
nonisolated struct WidgetFinancialSnapshot: Codable, Sendable, Equatable {
    let version: Int
    let updatedAt: Date
    let calendarIdentifier: String
    let timeZoneIdentifier: String
    let dayIdentifier: String
    let monthIdentifier: String
    let monthDisplayTitle: String

    let dailyExpenses: CanonicalDecimal
    let dailyIncome: CanonicalDecimal
    let dailyExpenseTransactionCount: Int

    let monthlyIncome: CanonicalDecimal
    let monthlyExpenses: CanonicalDecimal
    let monthlyNetCashflow: CanonicalDecimal
    let monthlyTransactionCount: Int

    let budgetState: WidgetBudgetAvailabilityState
    let budgetLimit: CanonicalDecimal?
    let budgetSpent: CanonicalDecimal?
    let budgetRemaining: CanonicalDecimal?
    let budgetUtilizationPercentage: CanonicalDecimal?

    let rolloverDays: [String: WidgetDailyRolloverBucket]
    let rolloverMonths: [String: WidgetMonthlyRolloverBucket]
    let privacy: WidgetPrivacyPreferences

    init(
        version: Int = WidgetSharedConfiguration.currentSnapshotVersion,
        updatedAt: Date,
        calendar: Calendar,
        dailyExpenses: Decimal,
        dailyIncome: Decimal,
        dailyExpenseTransactionCount: Int,
        monthlyIncome: Decimal,
        monthlyExpenses: Decimal,
        monthlyNetCashflow: Decimal,
        monthlyTransactionCount: Int,
        budgetState: WidgetBudgetAvailabilityState,
        budgetLimit: Decimal?,
        budgetSpent: Decimal?,
        budgetRemaining: Decimal?,
        budgetUtilizationPercentage: Decimal?,
        rolloverDays: [String: WidgetDailyRolloverBucket] = [:],
        rolloverMonths: [String: WidgetMonthlyRolloverBucket] = [:],
        privacy: WidgetPrivacyPreferences = .default
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.calendarIdentifier = String(describing: calendar.identifier)
        self.timeZoneIdentifier = calendar.timeZone.identifier
        self.dayIdentifier = Self.makeDayIdentifier(for: updatedAt, calendar: calendar)
        self.monthIdentifier = Self.makeMonthIdentifier(for: updatedAt, calendar: calendar)
        self.monthDisplayTitle = Self.makeMonthTitle(for: updatedAt, calendar: calendar)
        self.dailyExpenses = CanonicalDecimal(dailyExpenses)
        self.dailyIncome = CanonicalDecimal(dailyIncome)
        self.dailyExpenseTransactionCount = dailyExpenseTransactionCount
        self.monthlyIncome = CanonicalDecimal(monthlyIncome)
        self.monthlyExpenses = CanonicalDecimal(monthlyExpenses)
        self.monthlyNetCashflow = CanonicalDecimal(monthlyNetCashflow)
        self.monthlyTransactionCount = monthlyTransactionCount
        self.budgetState = budgetState
        self.budgetLimit = budgetLimit.map(CanonicalDecimal.init)
        self.budgetSpent = budgetSpent.map(CanonicalDecimal.init)
        self.budgetRemaining = budgetRemaining.map(CanonicalDecimal.init)
        self.budgetUtilizationPercentage = budgetUtilizationPercentage.map(CanonicalDecimal.init)
        self.rolloverDays = rolloverDays
        self.rolloverMonths = rolloverMonths
        self.privacy = privacy
    }

    // MARK: - Rollover & Staleness Resolution

    /// Resolves daily & monthly totals accurately for `targetDate`, respecting day/month rollovers
    /// and timezone changes rather than showing yesterday's spending as today's.
    func resolvedState(
        for targetDate: Date,
        calendar: Calendar = .current
    ) -> WidgetResolvedPeriodState {
        if calendar.timeZone.identifier != timeZoneIdentifier {
            return staleState(reason: "Time zone changed. Open PocketTrack to sync.")
        }

        let targetDayID = Self.makeDayIdentifier(for: targetDate, calendar: calendar)
        let targetMonthID = Self.makeMonthIdentifier(for: targetDate, calendar: calendar)

        // Resolve Daily
        let resolvedDailyExpenses: Decimal
        let resolvedDailyIncome: Decimal
        let resolvedDailyCount: Int
        var isRolledOver = false

        if targetDayID == dayIdentifier {
            resolvedDailyExpenses = dailyExpenses.value
            resolvedDailyIncome = dailyIncome.value
            resolvedDailyCount = dailyExpenseTransactionCount
        } else if let dayBucket = rolloverDays[targetDayID] {
            resolvedDailyExpenses = dayBucket.expenses.value
            resolvedDailyIncome = dayBucket.income.value
            resolvedDailyCount = dayBucket.expenseTransactionCount
            isRolledOver = true
        } else {
            return staleState(reason: "Data needs updating. Open PocketTrack to sync.")
        }

        // Resolve Monthly & Overall Budget
        let resolvedMonthTitle: String
        let resolvedMonthlyIncome: Decimal
        let resolvedMonthlyExpenses: Decimal
        let resolvedMonthlyNet: Decimal
        let resolvedMonthlyCount: Int
        let resolvedBudgetState: WidgetBudgetAvailabilityState
        let resolvedBudgetLimit: Decimal?
        let resolvedBudgetSpent: Decimal?
        let resolvedBudgetRemaining: Decimal?
        let resolvedBudgetUtilization: Decimal?

        if targetMonthID == monthIdentifier {
            resolvedMonthTitle = monthDisplayTitle
            resolvedMonthlyIncome = monthlyIncome.value
            resolvedMonthlyExpenses = monthlyExpenses.value
            resolvedMonthlyNet = monthlyNetCashflow.value
            resolvedMonthlyCount = monthlyTransactionCount
            resolvedBudgetState = budgetState
            resolvedBudgetLimit = budgetLimit?.value
            resolvedBudgetSpent = budgetSpent?.value
            resolvedBudgetRemaining = budgetRemaining?.value
            resolvedBudgetUtilization = budgetUtilizationPercentage?.value
        } else if let monthBucket = rolloverMonths[targetMonthID] {
            isRolledOver = true
            resolvedMonthTitle = monthBucket.monthDisplayTitle
            resolvedMonthlyIncome = monthBucket.income.value
            resolvedMonthlyExpenses = monthBucket.expenses.value
            resolvedMonthlyNet = monthBucket.netCashflow
            resolvedMonthlyCount = monthBucket.transactionCount
            resolvedBudgetState = monthBucket.budgetState
            if monthBucket.budgetState == .configured, let limit = monthBucket.budgetLimit?.value, limit > .zero {
                let spent = monthBucket.expenses.value
                let remaining = limit - spent
                resolvedBudgetLimit = limit
                resolvedBudgetSpent = spent
                resolvedBudgetRemaining = remaining
                resolvedBudgetUtilization = Self.roundedPercentage(spent: spent, limit: limit)
            } else {
                resolvedBudgetLimit = nil
                resolvedBudgetSpent = nil
                resolvedBudgetRemaining = nil
                resolvedBudgetUtilization = nil
            }
        } else {
            return staleState(reason: "New month started. Open PocketTrack to sync.")
        }

        return WidgetResolvedPeriodState(
            freshness: isRolledOver ? .rolledOverCleanly : .current,
            monthDisplayTitle: resolvedMonthTitle,
            dailyExpenses: resolvedDailyExpenses,
            dailyIncome: resolvedDailyIncome,
            dailyExpenseTransactionCount: resolvedDailyCount,
            monthlyIncome: resolvedMonthlyIncome,
            monthlyExpenses: resolvedMonthlyExpenses,
            monthlyNetCashflow: resolvedMonthlyNet,
            monthlyTransactionCount: resolvedMonthlyCount,
            budgetState: resolvedBudgetState,
            budgetLimit: resolvedBudgetLimit,
            budgetSpent: resolvedBudgetSpent,
            budgetRemaining: resolvedBudgetRemaining,
            budgetUtilizationPercentage: resolvedBudgetUtilization,
            updatedAt: updatedAt
        )
    }

    private func staleState(reason: String) -> WidgetResolvedPeriodState {
        WidgetResolvedPeriodState(
            freshness: .staleNeedsAppOpen(reason: reason),
            monthDisplayTitle: monthDisplayTitle,
            dailyExpenses: dailyExpenses.value,
            dailyIncome: dailyIncome.value,
            dailyExpenseTransactionCount: dailyExpenseTransactionCount,
            monthlyIncome: monthlyIncome.value,
            monthlyExpenses: monthlyExpenses.value,
            monthlyNetCashflow: monthlyNetCashflow.value,
            monthlyTransactionCount: monthlyTransactionCount,
            budgetState: budgetState,
            budgetLimit: budgetLimit?.value,
            budgetSpent: budgetSpent?.value,
            budgetRemaining: budgetRemaining?.value,
            budgetUtilizationPercentage: budgetUtilizationPercentage?.value,
            updatedAt: updatedAt
        )
    }

    // MARK: - Identifier Formatters

    static func makeDayIdentifier(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func makeMonthIdentifier(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        return String(format: "%04d-%02d", y, m)
    }

    static func makeMonthTitle(for date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_IN")
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: date)
    }

    static func roundedPercentage(spent: Decimal, limit: Decimal) -> Decimal {
        guard limit > .zero else { return .zero }
        var raw = (spent / limit) * Decimal(100)
        var rounded = Decimal.zero
        NSDecimalRound(&rounded, &raw, 1, .bankers)
        return rounded
    }
}
