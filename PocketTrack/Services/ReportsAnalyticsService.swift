//
//  ReportsAnalyticsService.swift
//  PocketTrack
//
//  Single-pass deterministic Decimal analytics engine powering Stage C Reports,
//  Spending Rhythm calendar heatmap, weekly breakdowns, honest period comparisons,
//  and offline Spending Behaviour Insights.
//

import Foundation

// MARK: - Daily & Cumulative Series

struct ReportsDailySpendPoint: Identifiable, Equatable {
    let date: Date
    let dayNumber: Int
    let dailyAmount: Decimal
    let cumulativeAmount: Decimal
    let transactionCount: Int
    let isToday: Bool

    var id: Date { date }

    var dailyNumericAmount: Double {
        NSDecimalNumber(decimal: dailyAmount).doubleValue
    }

    var cumulativeNumericAmount: Double {
        NSDecimalNumber(decimal: cumulativeAmount).doubleValue
    }
}

// MARK: - Weekly Breakdown

struct WeeklySpendBucket: Identifiable, Equatable {
    let id: String
    let label: String
    let rangeLabel: String
    let startDate: Date
    let endDate: Date
    let totalSpent: Decimal
    let transactionCount: Int
    let dayCount: Int
    let isPartialWeek: Bool
    let isInProgress: Bool

    var numericTotal: Double {
        NSDecimalNumber(decimal: totalSpent).doubleValue
    }

    var badgeText: String? {
        if isInProgress {
            return "In progress"
        } else if isPartialWeek {
            return "Partial week"
        }
        return nil
    }
}

// MARK: - Spending Rhythm Calendar Models

enum SpendingDayTemporalState: Equatable {
    case completedPast
    case todayInProgress
    case future
}

struct SpendingRhythmDayCell: Identifiable {
    let id: Date
    let dayNumber: Int
    let date: Date
    let totalSpent: Decimal
    let transactionCount: Int
    let transactions: [Transaction]
    let temporalState: SpendingDayTemporalState
    /// Discrete scale `0` (no spend) through `4` (peak spend within the month).
    let intensityLevel: Int

    var isNoSpendCompletedDay: Bool {
        temporalState == .completedPast && totalSpent == .zero
    }

    func accessibilitySummary(isPrivacyMasked: Bool) -> String {
        let dayName = date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        if isPrivacyMasked {
            switch temporalState {
            case .future:
                return "\(dayName), future date"
            case .todayInProgress:
                return "\(dayName), today, spending hidden"
            case .completedPast:
                return "\(dayName), spending hidden"
            }
        }
        switch temporalState {
        case .future:
            return "\(dayName), future date, excluded from spending metrics"
        case .todayInProgress:
            return "\(dayName), today in progress, \(INRFormatter.string(from: totalSpent)) spent across \(transactionCount) expenses"
        case .completedPast:
            if totalSpent == .zero {
                return "\(dayName), completed no-spend day"
            }
            return "\(dayName), \(INRFormatter.string(from: totalSpent)) spent across \(transactionCount) expenses"
        }
    }
}

struct SpendingRhythmWeekRow: Identifiable {
    let id: String
    let weekLabel: String
    let cells: [SpendingRhythmDayCell?]
    let totalSpent: Decimal
    let transactionCount: Int
    let isPartialWeek: Bool
    let isInProgress: Bool
}

struct WeekdayWeekendSummary: Equatable {
    let weekdayTotal: Decimal
    let weekendTotal: Decimal
    let weekdayTransactionCount: Int
    let weekendTransactionCount: Int
    let weekdayDayCount: Int
    let weekendDayCount: Int
    let weekdayDailyAverage: Decimal
    let weekendDailyAverage: Decimal

    var hasSufficientData: Bool {
        weekdayDayCount > 0 && weekendDayCount > 0 && (weekdayTotal > .zero || weekendTotal > .zero)
    }

    var totalCombined: Decimal {
        weekdayTotal + weekendTotal
    }

    var weekendSharePercentage: Decimal {
        LedgerCalculator.decimalPercentage(weekendTotal, of: totalCombined)
    }
}

struct SpendingRhythmMonthSnapshot {
    let monthStart: Date
    let monthTitle: String
    let weekdayHeaders: [String]
    let leadingSpacerCount: Int
    let days: [SpendingRhythmDayCell]
    let weeks: [SpendingRhythmWeekRow]
    let totalSpent: Decimal
    let elapsedDayCount: Int
    let completedDayCount: Int
    let noSpendCompletedDaysCount: Int
    let highestSpendingDay: SpendingRhythmDayCell?
    let averageDailySpend: Decimal
    let weekdayVsWeekend: WeekdayWeekendSummary
    /// Threshold boundaries `[tier1Max, tier2Max, tier3Max, tier4Max]` for positive spend intensity.
    let intensityThresholds: [Decimal]
    let isCurrentMonth: Bool
    let containsFutureDates: Bool

    var hasAnySpending: Bool {
        totalSpent > .zero
    }
}

// MARK: - Period Comparison & Payment Habits & Insights

struct PeriodComparisonSnapshot: Equatable {
    let currentLabel: String
    let previousLabel: String
    let currentSpent: Decimal
    let previousSpent: Decimal
    let deltaAmount: Decimal
    /// `nil` whenever `previousSpent == .zero` so zero-baseline infinity/100% delusions are avoided.
    let percentageChange: Decimal?
    let isEquivalentPartialPeriod: Bool
    let isCurrentPeriodIncomplete: Bool
    let isFuturePeriod: Bool
    let statusDescription: String
}

struct PaymentRailStat: Identifiable, Equatable {
    let method: PaymentMethod
    let expenseAmount: Decimal
    let expensePercentage: Decimal
    let expenseCount: Int
    let incomeAmount: Decimal
    let incomePercentage: Decimal
    let incomeCount: Int

    var id: String { method.id }
}

struct PaymentHabitsSnapshot: Equatable {
    let upi: PaymentRailStat
    let cash: PaymentRailStat

    var stats: [PaymentRailStat] { [upi, cash] }

    var dominantExpenseMethod: PaymentRailStat? {
        let totalCount = upi.expenseCount + cash.expenseCount
        guard totalCount > 0 else { return nil }
        if upi.expenseCount != cash.expenseCount {
            return upi.expenseCount > cash.expenseCount ? upi : cash
        }
        return upi.expenseAmount >= cash.expenseAmount ? upi : cash
    }
}

struct SpendingBehaviourInsights: Equatable {
    let highestCategory: CategoryBreakdownItem?
    let highestSpendingDay: ReportsDailySpendPoint?
    let averageDailySpend: Decimal
    let elapsedDayCount: Int
    let completedDayCount: Int
    let noSpendDaysCount: Int
    let weekdayVsWeekend: WeekdayWeekendSummary
    let mostUsedPaymentMethod: PaymentRailStat?
    let periodComparison: PeriodComparisonSnapshot
    let insufficientDataNote: String?
}

struct ReportsAnalyticsSnapshot {
    let range: DateRangeWindow
    let summary: PeriodReportSummary
    let categories: [CategoryBreakdownItem]
    let dailySeries: [ReportsDailySpendPoint]
    let weeklyBuckets: [WeeklySpendBucket]
    let paymentHabits: PaymentHabitsSnapshot
    let periodComparison: PeriodComparisonSnapshot
    let insights: SpendingBehaviourInsights
    let weekdayVsWeekend: WeekdayWeekendSummary
    let personalExpenseTransactions: [Transaction]
    let personalIncomeTransactionCount: Int
}

// MARK: - Single-Pass Deterministic Aggregator

enum ReportsAnalyticsService {
    /// Builds all derived metrics for the Reports screen in a single chronological pass
    /// over strictly personal transactions (never mixing friend receivables or repayments).
    static func buildReportsSnapshot(
        transactions: [Transaction],
        periodKind: ReportPeriodKind,
        anchorDate: Date,
        customStart: Date = .now,
        customEnd: Date = .now,
        referenceNow: Date = .now,
        calendar: Calendar = .current
    ) -> ReportsAnalyticsSnapshot {
        let range = LedgerCalculator.dateRange(
            for: periodKind,
            anchorDate: anchorDate,
            customStart: customStart,
            customEnd: customEnd,
            calendar: calendar
        )

        let todayStart = calendar.startOfDay(for: referenceNow)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? referenceNow

        // Compute previous equivalent window once so we can aggregate current & previous in one scan.
        let comparisonSetup = computeComparisonSetup(
            periodKind: periodKind,
            range: range,
            anchorDate: anchorDate,
            todayStart: todayStart,
            tomorrowStart: tomorrowStart,
            calendar: calendar
        )

        // Accumulators for the active period
        var totalExpenses: Decimal = .zero
        var totalIncome: Decimal = .zero
        var upiExpenses: Decimal = .zero
        var cashExpenses: Decimal = .zero
        var upiIncome: Decimal = .zero
        var cashIncome: Decimal = .zero
        var upiExpenseCount = 0
        var cashExpenseCount = 0
        var upiIncomeCount = 0
        var cashIncomeCount = 0
        var personalExpenseTransactions: [Transaction] = []
        var personalIncomeCount = 0

        struct CatAccumulator {
            let category: Category?
            var total: Decimal = .zero
            var count: Int = 0
        }
        var categoryBuckets: [String: CatAccumulator] = [:]

        var expensesByDayStart: [Date: (total: Decimal, count: Int)] = [:]
        var latestExpenseDayStart: Date?

        // Comparison period accumulators
        var currentComparisonSpent: Decimal = .zero
        var previousComparisonSpent: Decimal = .zero

        // Single pass over all transactions
        for tx in transactions {
            guard tx.isPersonalCashflow else { continue }

            let txDate = tx.date

            // Comparison window accumulation (expense only)
            if tx.type == .expense {
                if let currentWindow = comparisonSetup.currentWindow,
                   txDate >= currentWindow.start && txDate < currentWindow.endExclusive {
                    currentComparisonSpent += tx.amount
                }
                if let previousWindow = comparisonSetup.previousWindow,
                   txDate >= previousWindow.start && txDate < previousWindow.endExclusive {
                    previousComparisonSpent += tx.amount
                }
            }

            guard range.contains(txDate) else { continue }

            switch tx.type {
            case .expense:
                totalExpenses += tx.amount
                personalExpenseTransactions.append(tx)

                switch tx.paymentMethod {
                case .upi:
                    upiExpenses += tx.amount
                    upiExpenseCount += 1
                case .cash:
                    cashExpenses += tx.amount
                    cashExpenseCount += 1
                }

                let catKey = tx.category?.id.uuidString ?? "uncategorized"
                var catAcc = categoryBuckets[catKey] ?? CatAccumulator(category: tx.category)
                catAcc.total += tx.amount
                catAcc.count += 1
                categoryBuckets[catKey] = catAcc

                let dayStart = calendar.startOfDay(for: txDate)
                var dayAcc = expensesByDayStart[dayStart] ?? (.zero, 0)
                dayAcc.total += tx.amount
                dayAcc.count += 1
                expensesByDayStart[dayStart] = dayAcc

                if let currentLatest = latestExpenseDayStart {
                    if dayStart > currentLatest {
                        latestExpenseDayStart = dayStart
                    }
                } else {
                    latestExpenseDayStart = dayStart
                }

            case .income:
                totalIncome += tx.amount
                personalIncomeCount += 1

                switch tx.paymentMethod {
                case .upi:
                    upiIncome += tx.amount
                    upiIncomeCount += 1
                case .cash:
                    cashIncome += tx.amount
                    cashIncomeCount += 1
                }

            case .friendPayment, .friendRepayment:
                break
            }
        }

        personalExpenseTransactions.sort { $0.date > $1.date }

        let expenseCount = personalExpenseTransactions.count
        let totalPersonalCount = expenseCount + personalIncomeCount
        let avgDailySummary = LedgerCalculator.roundDecimal(totalExpenses / Decimal(max(1, range.dayCount)), scale: 2)

        let summary = PeriodReportSummary(
            totalIncome: totalIncome,
            totalExpenses: totalExpenses,
            netSavings: totalIncome - totalExpenses,
            transactionCount: totalPersonalCount,
            expenseCount: expenseCount,
            incomeCount: personalIncomeCount,
            averageDailySpending: avgDailySummary,
            upiExpenses: upiExpenses,
            cashExpenses: cashExpenses,
            upiIncome: upiIncome,
            cashIncome: cashIncome,
            upiExpensePercentage: LedgerCalculator.decimalPercentage(upiExpenses, of: totalExpenses),
            cashExpensePercentage: LedgerCalculator.decimalPercentage(cashExpenses, of: totalExpenses),
            upiIncomePercentage: LedgerCalculator.decimalPercentage(upiIncome, of: totalIncome),
            cashIncomePercentage: LedgerCalculator.decimalPercentage(cashIncome, of: totalIncome)
        )

        let categories: [CategoryBreakdownItem] = categoryBuckets.map { key, value in
            CategoryBreakdownItem(
                id: key,
                categoryID: value.category?.id,
                name: value.category?.name ?? "Uncategorized",
                iconName: CategoryCatalog.safeSymbolName(value.category?.iconName ?? "tag.fill"),
                colorHex: value.category?.colorHex ?? "#94A3B8",
                totalSpent: value.total,
                percentageOfTotal: LedgerCalculator.decimalPercentage(value.total, of: totalExpenses),
                transactionCount: value.count
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalSpent != rhs.totalSpent {
                return lhs.totalSpent > rhs.totalSpent
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        // Daily & Cumulative points (never fabricating future zero data while reconciling any post-dated record)
        let rangeStartDay = calendar.startOfDay(for: range.start)
        let rangeLastDay = calendar.startOfDay(for: range.displayEnd)
        let chartMaxDay: Date?
        if rangeStartDay > todayStart {
            chartMaxDay = latestExpenseDayStart
        } else {
            let naturalEnd = min(rangeLastDay, todayStart)
            if let latest = latestExpenseDayStart, latest > naturalEnd {
                chartMaxDay = latest
            } else {
                chartMaxDay = naturalEnd
            }
        }

        var dailySeries: [ReportsDailySpendPoint] = []
        var runningTotal: Decimal = .zero
        var highestDayPoint: ReportsDailySpendPoint?

        var weekdayTotal: Decimal = .zero
        var weekendTotal: Decimal = .zero
        var weekdayTxCount = 0
        var weekendTxCount = 0
        var weekdayDays = 0
        var weekendDays = 0
        var elapsedDays = 0
        var completedDays = 0
        var noSpendCompletedDays = 0

        if let maxDay = chartMaxDay, rangeStartDay <= maxDay {
            var cursor = rangeStartDay
            var dayNumber = 1
            while cursor <= maxDay {
                let dayAcc = expensesByDayStart[cursor] ?? (.zero, 0)
                runningTotal += dayAcc.total
                let isToday = calendar.isDate(cursor, inSameDayAs: todayStart)
                let point = ReportsDailySpendPoint(
                    date: cursor,
                    dayNumber: dayNumber,
                    dailyAmount: dayAcc.total,
                    cumulativeAmount: runningTotal,
                    transactionCount: dayAcc.count,
                    isToday: isToday
                )
                dailySeries.append(point)

                if dayAcc.total > .zero {
                    if let currentHigh = highestDayPoint {
                        if dayAcc.total > currentHigh.dailyAmount {
                            highestDayPoint = point
                        }
                    } else {
                        highestDayPoint = point
                    }
                }

                // Count elapsed days, completed past days, no-spend days, and weekday/weekend stats
                // strictly for non-future dates (`cursor <= todayStart`)
                if cursor <= todayStart {
                    elapsedDays += 1
                    if cursor < todayStart {
                        completedDays += 1
                        if dayAcc.total == .zero {
                            noSpendCompletedDays += 1
                        }
                    }
                    if calendar.isDateInWeekend(cursor) {
                        weekendDays += 1
                        weekendTotal += dayAcc.total
                        weekendTxCount += dayAcc.count
                    } else {
                        weekdayDays += 1
                        weekdayTotal += dayAcc.total
                        weekdayTxCount += dayAcc.count
                    }
                }

                guard let nextDay = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = nextDay
                dayNumber += 1
            }
        }

        // Weekly buckets covering the full selected `range`
        let weeklyBuckets = buildWeeklyBuckets(
            within: range,
            expensesByDayStart: expensesByDayStart,
            todayStart: todayStart,
            calendar: calendar
        )

        let weekdayDailyAverage = weekdayDays > 0
            ? LedgerCalculator.roundDecimal(weekdayTotal / Decimal(weekdayDays), scale: 0)
            : .zero
        let weekendDailyAverage = weekendDays > 0
            ? LedgerCalculator.roundDecimal(weekendTotal / Decimal(weekendDays), scale: 0)
            : .zero

        let weekdayWeekend = WeekdayWeekendSummary(
            weekdayTotal: weekdayTotal,
            weekendTotal: weekendTotal,
            weekdayTransactionCount: weekdayTxCount,
            weekendTransactionCount: weekendTxCount,
            weekdayDayCount: weekdayDays,
            weekendDayCount: weekendDays,
            weekdayDailyAverage: weekdayDailyAverage,
            weekendDailyAverage: weekendDailyAverage
        )

        let paymentHabits = PaymentHabitsSnapshot(
            upi: PaymentRailStat(
                method: .upi,
                expenseAmount: upiExpenses,
                expensePercentage: summary.upiExpensePercentage,
                expenseCount: upiExpenseCount,
                incomeAmount: upiIncome,
                incomePercentage: summary.upiIncomePercentage,
                incomeCount: upiIncomeCount
            ),
            cash: PaymentRailStat(
                method: .cash,
                expenseAmount: cashExpenses,
                expensePercentage: summary.cashExpensePercentage,
                expenseCount: cashExpenseCount,
                incomeAmount: cashIncome,
                incomePercentage: summary.cashIncomePercentage,
                incomeCount: cashIncomeCount
            )
        )

        let periodComparison = finalizeComparison(
            setup: comparisonSetup,
            currentSpent: currentComparisonSpent,
            previousSpent: previousComparisonSpent
        )

        let averageDailySpend = elapsedDays > 0
            ? LedgerCalculator.roundDecimal(totalExpenses / Decimal(elapsedDays), scale: 0)
            : .zero

        let insufficientDataNote: String?
        if comparisonSetup.isFuturePeriod {
            insufficientDataNote = "This reporting window begins in the future."
        } else if personalExpenseTransactions.isEmpty {
            insufficientDataNote = "No personal expenses recorded in \(range.title)."
        } else if completedDays < 2 && periodKind != .daily {
            insufficientDataNote = "More completed days will sharpen average and rhythm trends."
        } else {
            insufficientDataNote = nil
        }

        let insights = SpendingBehaviourInsights(
            highestCategory: categories.first,
            highestSpendingDay: highestDayPoint,
            averageDailySpend: averageDailySpend,
            elapsedDayCount: elapsedDays,
            completedDayCount: completedDays,
            noSpendDaysCount: noSpendCompletedDays,
            weekdayVsWeekend: weekdayWeekend,
            mostUsedPaymentMethod: paymentHabits.dominantExpenseMethod,
            periodComparison: periodComparison,
            insufficientDataNote: insufficientDataNote
        )

        return ReportsAnalyticsSnapshot(
            range: range,
            summary: summary,
            categories: categories,
            dailySeries: dailySeries,
            weeklyBuckets: weeklyBuckets,
            paymentHabits: paymentHabits,
            periodComparison: periodComparison,
            insights: insights,
            weekdayVsWeekend: weekdayWeekend,
            personalExpenseTransactions: personalExpenseTransactions,
            personalIncomeTransactionCount: personalIncomeCount
        )
    }

    // MARK: - Spending Rhythm Calendar Snapshot

    /// Builds a properly aligned calendar heatmap snapshot for a single calendar month.
    /// Future dates are never counted as no-spend days, and the current incomplete day is separated cleanly.
    static func buildSpendingRhythmMonth(
        transactions: [Transaction],
        monthAnchor: Date,
        referenceNow: Date = .now,
        calendar: Calendar = .current
    ) -> SpendingRhythmMonthSnapshot {
        let monthRange = LedgerCalculator.dateRange(for: .monthly, anchorDate: monthAnchor, calendar: calendar)
        let monthStart = calendar.startOfDay(for: monthRange.start)
        let dayCount = max(1, calendar.range(of: .day, in: .month, for: monthStart)?.count ?? monthRange.dayCount)

        let todayStart = calendar.startOfDay(for: referenceNow)
        let isCurrentMonth = calendar.isDate(monthStart, equalTo: todayStart, toGranularity: .month)
        let firstWeekday = calendar.firstWeekday // 1 = Sun ... 7 = Sat
        let firstDayWeekday = calendar.component(.weekday, from: monthStart)
        let leadingSpacerCount = (firstDayWeekday - firstWeekday + 7) % 7

        let weekdayHeaders = rotatedWeekdaySymbols(calendar: calendar)

        var txByDay: [Date: [Transaction]] = [:]
        var spendByDay: [Date: Decimal] = [:]
        var totalSpent: Decimal = .zero

        for tx in transactions where tx.isPersonalCashflow && tx.type == .expense && monthRange.contains(tx.date) {
            let day = calendar.startOfDay(for: tx.date)
            txByDay[day, default: []].append(tx)
            spendByDay[day, default: .zero] += tx.amount
            totalSpent += tx.amount
        }

        // Dynamic intensity scale derived from positive daily spends in this month
        let positiveSpends = spendByDay.values.filter { $0 > .zero }.sorted()
        let thresholds = computeIntensityThresholds(fromSortedPositiveAmounts: positiveSpends)

        var days: [SpendingRhythmDayCell] = []
        var elapsedDayCount = 0
        var completedDayCount = 0
        var noSpendCompletedDaysCount = 0
        var highestDay: SpendingRhythmDayCell?

        var weekdayTotal: Decimal = .zero
        var weekendTotal: Decimal = .zero
        var weekdayTxCount = 0
        var weekendTxCount = 0
        var weekdayDays = 0
        var weekendDays = 0
        var containsFutureDates = false

        for offset in 0..<dayCount {
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: monthStart) else { continue }
            let dayTransactions = (txByDay[dayDate] ?? []).sorted { $0.date > $1.date }
            let daySpend = spendByDay[dayDate] ?? .zero

            let temporalState: SpendingDayTemporalState
            if dayDate < todayStart {
                temporalState = .completedPast
                completedDayCount += 1
                elapsedDayCount += 1
            } else if calendar.isDate(dayDate, inSameDayAs: todayStart) {
                temporalState = .todayInProgress
                elapsedDayCount += 1
            } else {
                temporalState = .future
                containsFutureDates = true
            }

            if temporalState == .completedPast && daySpend == .zero {
                noSpendCompletedDaysCount += 1
            }

            if temporalState != .future {
                if calendar.isDateInWeekend(dayDate) {
                    weekendDays += 1
                    weekendTotal += daySpend
                    weekendTxCount += dayTransactions.count
                } else {
                    weekdayDays += 1
                    weekdayTotal += daySpend
                    weekdayTxCount += dayTransactions.count
                }
            }

            let level = intensityLevel(for: daySpend, thresholds: thresholds)
            let cell = SpendingRhythmDayCell(
                id: dayDate,
                dayNumber: offset + 1,
                date: dayDate,
                totalSpent: daySpend,
                transactionCount: dayTransactions.count,
                transactions: dayTransactions,
                temporalState: temporalState,
                intensityLevel: level
            )
            days.append(cell)

            if daySpend > .zero {
                if let currentHigh = highestDay {
                    if daySpend > currentHigh.totalSpent {
                        highestDay = cell
                    }
                } else {
                    highestDay = cell
                }
            }
        }

        // Partition into exact 7-column calendar rows with leading/trailing nil slots
        var paddedCells: [SpendingRhythmDayCell?] = Array(repeating: nil, count: leadingSpacerCount)
        paddedCells.append(contentsOf: days.map { Optional($0) })
        let remainder = paddedCells.count % 7
        if remainder != 0 {
            paddedCells.append(contentsOf: Array(repeating: nil, count: 7 - remainder))
        }

        var weeks: [SpendingRhythmWeekRow] = []
        let rowCount = paddedCells.count / 7
        for rowIndex in 0..<rowCount {
            let startIdx = rowIndex * 7
            let slice = Array(paddedCells[startIdx..<(startIdx + 7)])
            let realDays = slice.compactMap { $0 }
            let weekSpent = realDays.reduce(Decimal.zero) { $0 + $1.totalSpent }
            let weekTxCount = realDays.reduce(0) { $0 + $1.transactionCount }
            let isPartial = realDays.count < 7
            let isInProgress = realDays.contains { $0.temporalState == .todayInProgress || $0.temporalState == .future }

            let label: String
            if let first = realDays.first, let last = realDays.last {
                if first.dayNumber == last.dayNumber {
                    label = "\(first.date.formatted(.dateTime.month(.abbreviated).day()))"
                } else {
                    label = "\(first.date.formatted(.dateTime.month(.abbreviated).day()))–\(last.dayNumber)"
                }
            } else {
                label = "Week \(rowIndex + 1)"
            }

            weeks.append(
                SpendingRhythmWeekRow(
                    id: "\(monthStart.timeIntervalSince1970)-w\(rowIndex)",
                    weekLabel: label,
                    cells: slice,
                    totalSpent: weekSpent,
                    transactionCount: weekTxCount,
                    isPartialWeek: isPartial,
                    isInProgress: isInProgress
                )
            )
        }

        let averageDailySpend = elapsedDayCount > 0
            ? LedgerCalculator.roundDecimal(totalSpent / Decimal(elapsedDayCount), scale: 0)
            : .zero

        let weekdayDailyAverage = weekdayDays > 0
            ? LedgerCalculator.roundDecimal(weekdayTotal / Decimal(weekdayDays), scale: 0)
            : .zero
        let weekendDailyAverage = weekendDays > 0
            ? LedgerCalculator.roundDecimal(weekendTotal / Decimal(weekendDays), scale: 0)
            : .zero

        let weekdayWeekend = WeekdayWeekendSummary(
            weekdayTotal: weekdayTotal,
            weekendTotal: weekendTotal,
            weekdayTransactionCount: weekdayTxCount,
            weekendTransactionCount: weekendTxCount,
            weekdayDayCount: weekdayDays,
            weekendDayCount: weekendDays,
            weekdayDailyAverage: weekdayDailyAverage,
            weekendDailyAverage: weekendDailyAverage
        )

        return SpendingRhythmMonthSnapshot(
            monthStart: monthStart,
            monthTitle: monthRange.title,
            weekdayHeaders: weekdayHeaders,
            leadingSpacerCount: leadingSpacerCount,
            days: days,
            weeks: weeks,
            totalSpent: totalSpent,
            elapsedDayCount: elapsedDayCount,
            completedDayCount: completedDayCount,
            noSpendCompletedDaysCount: noSpendCompletedDaysCount,
            highestSpendingDay: highestDay,
            averageDailySpend: averageDailySpend,
            weekdayVsWeekend: weekdayWeekend,
            intensityThresholds: thresholds,
            isCurrentMonth: isCurrentMonth,
            containsFutureDates: containsFutureDates
        )
    }

    // MARK: - Private Helpers

    private struct ComparisonWindowSetup {
        let currentWindow: DateRangeWindow?
        let previousWindow: DateRangeWindow?
        let currentLabel: String
        let previousLabel: String
        let isEquivalentPartialPeriod: Bool
        let isCurrentPeriodIncomplete: Bool
        let isFuturePeriod: Bool
    }

    private static func computeComparisonSetup(
        periodKind: ReportPeriodKind,
        range: DateRangeWindow,
        anchorDate: Date,
        todayStart: Date,
        tomorrowStart: Date,
        calendar: Calendar
    ) -> ComparisonWindowSetup {
        let rangeStartDay = calendar.startOfDay(for: range.start)
        let rangeLastDay = calendar.startOfDay(for: range.displayEnd)

        if rangeStartDay > todayStart {
            let prevRange = previousRangeWindow(
                periodKind: periodKind,
                range: range,
                anchorDate: anchorDate,
                calendar: calendar
            )
            return ComparisonWindowSetup(
                currentWindow: nil,
                previousWindow: prevRange,
                currentLabel: range.title,
                previousLabel: prevRange.title,
                isEquivalentPartialPeriod: false,
                isCurrentPeriodIncomplete: true,
                isFuturePeriod: true
            )
        }

        let prevFullRange = previousRangeWindow(
            periodKind: periodKind,
            range: range,
            anchorDate: anchorDate,
            calendar: calendar
        )

        let containsToday = rangeStartDay <= todayStart && todayStart <= rangeLastDay
        let endsInFuture = rangeLastDay > todayStart

        if (containsToday || endsInFuture), periodKind != .daily {
            let elapsedDays = max(1, (calendar.dateComponents([.day], from: rangeStartDay, to: todayStart).day ?? 0) + 1)
            let clampedCurrentEnd = min(range.endExclusive, tomorrowStart)
            let currentPartial = DateRangeWindow(
                start: range.start,
                endExclusive: clampedCurrentEnd,
                displayEnd: todayStart,
                dayCount: min(elapsedDays, range.dayCount),
                title: formattedShortSpan(start: range.start, end: todayStart, calendar: calendar)
            )

            let prevDaysToTake = min(elapsedDays, prevFullRange.dayCount)
            let prevPartialEnd = calendar.date(byAdding: .day, value: prevDaysToTake, to: prevFullRange.start) ?? prevFullRange.endExclusive
            let clampedPrevEnd = min(prevPartialEnd, prevFullRange.endExclusive)
            let prevDisplayEnd = calendar.date(byAdding: .second, value: -1, to: clampedPrevEnd) ?? prevFullRange.displayEnd
            let prevPartial = DateRangeWindow(
                start: prevFullRange.start,
                endExclusive: clampedPrevEnd,
                displayEnd: prevDisplayEnd,
                dayCount: max(1, prevDaysToTake),
                title: formattedShortSpan(start: prevFullRange.start, end: prevDisplayEnd, calendar: calendar)
            )

            return ComparisonWindowSetup(
                currentWindow: currentPartial,
                previousWindow: prevPartial,
                currentLabel: currentPartial.title,
                previousLabel: prevPartial.title,
                isEquivalentPartialPeriod: endsInFuture || prevDaysToTake < prevFullRange.dayCount,
                isCurrentPeriodIncomplete: true,
                isFuturePeriod: false
            )
        }

        return ComparisonWindowSetup(
            currentWindow: range,
            previousWindow: prevFullRange,
            currentLabel: range.title,
            previousLabel: prevFullRange.title,
            isEquivalentPartialPeriod: false,
            isCurrentPeriodIncomplete: containsToday && periodKind == .daily,
            isFuturePeriod: false
        )
    }

    private static func previousRangeWindow(
        periodKind: ReportPeriodKind,
        range: DateRangeWindow,
        anchorDate: Date,
        calendar: Calendar
    ) -> DateRangeWindow {
        switch periodKind {
        case .daily, .weekly, .monthly:
            let prevAnchor = LedgerCalculator.shiftedAnchorDate(anchorDate, for: periodKind, offset: -1, calendar: calendar)
            return LedgerCalculator.dateRange(for: periodKind, anchorDate: prevAnchor, calendar: calendar)
        case .custom:
            let prevEndDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: range.start)) ?? range.start
            let prevStartDay = calendar.date(byAdding: .day, value: -(range.dayCount - 1), to: prevEndDay) ?? prevEndDay
            return LedgerCalculator.dateRange(
                for: .custom,
                anchorDate: anchorDate,
                customStart: prevStartDay,
                customEnd: prevEndDay,
                calendar: calendar
            )
        }
    }

    private static func finalizeComparison(
        setup: ComparisonWindowSetup,
        currentSpent: Decimal,
        previousSpent: Decimal
    ) -> PeriodComparisonSnapshot {
        if setup.isFuturePeriod {
            return PeriodComparisonSnapshot(
                currentLabel: setup.currentLabel,
                previousLabel: setup.previousLabel,
                currentSpent: .zero,
                previousSpent: previousSpent,
                deltaAmount: .zero,
                percentageChange: nil,
                isEquivalentPartialPeriod: setup.isEquivalentPartialPeriod,
                isCurrentPeriodIncomplete: true,
                isFuturePeriod: true,
                statusDescription: "This period starts in the future."
            )
        }

        let delta = currentSpent - previousSpent
        let percentageChange: Decimal?
        if previousSpent > .zero {
            let pct = (delta * Decimal(100)) / previousSpent
            percentageChange = LedgerCalculator.roundDecimal(pct, scale: 1)
        } else {
            percentageChange = nil
        }

        let statusDescription: String
        if previousSpent == .zero && currentSpent == .zero {
            statusDescription = "No expenses recorded in either period."
        } else if previousSpent == .zero {
            statusDescription = "No spending recorded in \(setup.previousLabel) to compute a percentage change."
        } else if delta == .zero {
            statusDescription = "Identical spending compared to \(setup.previousLabel)."
        } else if let pct = percentageChange {
            let absPct = pct < .zero ? -pct : pct
            let direction = delta > .zero ? "higher" : "lower"
            let prefix = setup.isEquivalentPartialPeriod ? "To-date pace is " : "Spending is "
            statusDescription = "\(prefix)\(LedgerCalculator.formattedPercentage(absPct)) \(direction) than \(setup.previousLabel)."
        } else {
            statusDescription = ""
        }

        return PeriodComparisonSnapshot(
            currentLabel: setup.currentLabel,
            previousLabel: setup.previousLabel,
            currentSpent: currentSpent,
            previousSpent: previousSpent,
            deltaAmount: delta,
            percentageChange: percentageChange,
            isEquivalentPartialPeriod: setup.isEquivalentPartialPeriod,
            isCurrentPeriodIncomplete: setup.isCurrentPeriodIncomplete,
            isFuturePeriod: false,
            statusDescription: statusDescription
        )
    }

    private static func buildWeeklyBuckets(
        within range: DateRangeWindow,
        expensesByDayStart: [Date: (total: Decimal, count: Int)],
        todayStart: Date,
        calendar: Calendar
    ) -> [WeeklySpendBucket] {
        let rangeStartDay = calendar.startOfDay(for: range.start)
        let rangeLastDay = calendar.startOfDay(for: range.displayEnd)
        guard rangeStartDay <= rangeLastDay else { return [] }

        var buckets: [WeeklySpendBucket] = []
        var cursor = rangeStartDay
        var weekNumber = 1

        while cursor <= rangeLastDay {
            let weekInterval = calendar.dateInterval(of: .weekOfYear, for: cursor)
            let naturalWeekEndDay: Date
            if let weekEndExclusive = weekInterval?.end,
               let inclusiveEnd = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: weekEndExclusive)) {
                naturalWeekEndDay = inclusiveEnd
            } else {
                naturalWeekEndDay = calendar.date(byAdding: .day, value: 6, to: cursor) ?? cursor
            }

            let sliceEndDay = min(naturalWeekEndDay, rangeLastDay)
            var sliceSpent: Decimal = .zero
            var sliceCount = 0
            var sliceDayCount = 0
            var containsFutureOrToday = false

            var dayCursor = cursor
            while dayCursor <= sliceEndDay {
                if let entry = expensesByDayStart[dayCursor] {
                    sliceSpent += entry.total
                    sliceCount += entry.count
                }
                if dayCursor >= todayStart {
                    containsFutureOrToday = true
                }
                sliceDayCount += 1
                guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayCursor) else { break }
                dayCursor = nextDay
            }

            let isPartial = sliceDayCount < 7
            let rangeText = formattedShortSpan(start: cursor, end: sliceEndDay, calendar: calendar)
            let label = range.dayCount <= 10 ? rangeText : "W\(weekNumber)"

            buckets.append(
                WeeklySpendBucket(
                    id: "wk-\(weekNumber)-\(cursor.timeIntervalSince1970)",
                    label: label,
                    rangeLabel: rangeText,
                    startDate: cursor,
                    endDate: sliceEndDay,
                    totalSpent: sliceSpent,
                    transactionCount: sliceCount,
                    dayCount: sliceDayCount,
                    isPartialWeek: isPartial,
                    isInProgress: containsFutureOrToday
                )
            )

            guard let nextStart = calendar.date(byAdding: .day, value: 1, to: sliceEndDay) else { break }
            cursor = nextStart
            weekNumber += 1
        }

        return buckets
    }

    private static func rotatedWeekdaySymbols(calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return ["S", "M", "T", "W", "T", "F", "S"] }
        let startIndex = max(0, min(6, calendar.firstWeekday - 1))
        return Array(symbols[startIndex...] + symbols[..<startIndex])
    }

    private static func computeIntensityThresholds(fromSortedPositiveAmounts sorted: [Decimal]) -> [Decimal] {
        guard let maxVal = sorted.last, maxVal > .zero else {
            return [.zero, .zero, .zero, .zero]
        }
        if sorted.count < 4 {
            // Proportional quarters against month maximum when sample size is small
            return [
                maxVal * Decimal(string: "0.25")!,
                maxVal * Decimal(string: "0.50")!,
                maxVal * Decimal(string: "0.75")!,
                maxVal
            ]
        }
        let q1 = sorted[max(0, (sorted.count - 1) / 4)]
        let q2 = sorted[max(0, (sorted.count - 1) / 2)]
        let q3 = sorted[max(0, ((sorted.count - 1) * 3) / 4)]
        return [q1, max(q1, q2), max(q2, q3), maxVal]
    }

    private static func intensityLevel(for amount: Decimal, thresholds: [Decimal]) -> Int {
        guard amount > .zero, thresholds.count == 4 else { return 0 }
        if amount <= thresholds[0] { return 1 }
        if amount <= thresholds[1] { return 2 }
        if amount <= thresholds[2] { return 3 }
        return 4
    }

    private static func formattedShortSpan(start: Date, end: Date, calendar cal: Calendar) -> String {
        if cal.isDate(start, inSameDayAs: end) {
            return start.formatted(.dateTime.month(.abbreviated).day())
        }
        if cal.isDate(start, equalTo: end, toGranularity: .month) {
            let monthPart = start.formatted(.dateTime.month(.abbreviated))
            let sDay = cal.component(.day, from: start)
            let eDay = cal.component(.day, from: end)
            return "\(monthPart) \(sDay)–\(eDay)"
        }
        return "\(start.formatted(.dateTime.month(.abbreviated).day()))–\(end.formatted(.dateTime.month(.abbreviated).day()))"
    }

    static func spendingRingAccessibilitySummary(
        selectedCategory: CategoryBreakdownItem?,
        totalExpenses: Decimal,
        categoryCount: Int,
        isPrivacyMasked: Bool
    ) -> String {
        if isPrivacyMasked {
            return "Category spending breakdown hidden in Privacy Mode"
        }
        if let selectedCategory {
            return "\(selectedCategory.name), \(INRFormatter.string(from: selectedCategory.totalSpent)), \(LedgerCalculator.formattedPercentage(selectedCategory.percentageOfTotal)) of period"
        }
        return "Total spent \(INRFormatter.string(from: totalExpenses)) across \(categoryCount) \(categoryCount == 1 ? "category" : "categories")"
    }
}
