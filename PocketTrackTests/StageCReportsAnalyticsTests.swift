//
//  StageCReportsAnalyticsTests.swift
//  PocketTrackTests
//
//  Focused deterministic regression suite for Stage C Reports & Spending Rhythm:
//  - Single-pass financial aggregation & personal vs friend-ledger separation
//  - Leap-year & month-boundary Spending Rhythm calendar alignment
//  - Future-date exclusion and completed vs today distinction
//  - Zero-spending & zero-baseline comparison safety
//  - Partial period equivalent-span comparison & weekly partial labels
//  - Full chart-to-summary Decimal reconciliation
//  - Contextual Explore with Intelligence routing & Privacy Mode safety
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

typealias TestCategory = PocketTrack.Category

@MainActor
struct StageCReportsAnalyticsTests {
    private var fixedCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 19800)! // Asia/Kolkata (UTC+05:30)
        cal.firstWeekday = 1 // Sunday
        return cal
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 12,
        minute: Int = 0,
        second: Int = 0,
        calendar: Calendar? = nil
    ) -> Date {
        let cal = calendar ?? fixedCalendar
        let comps = DateComponents(
            calendar: cal,
            timeZone: cal.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return comps.date!
    }

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    // MARK: - 1. Aggregation & Personal vs Friend Ledger Separation

    @Test func personalTransactionsSeparatedAndReconciledAcrossAllCharts() throws {
        let cal = fixedCalendar
        let container = try makeContainer()
        let context = container.mainContext

        let food = TestCategory(name: "Food & Dining", iconName: "fork.knife", colorHex: "#34D399", kind: .expense)
        let travel = TestCategory(name: "Transport", iconName: "car.fill", colorHex: "#60A5FA", kind: .expense)
        let salary = TestCategory(name: "Salary", iconName: "indianrupeesign", colorHex: "#10B981", kind: .income)
        let friend = Friend(name: "Aarav")
        context.insert(food)
        context.insert(travel)
        context.insert(salary)
        context.insert(friend)

        let refNow = makeDate(year: 2026, month: 12, day: 16, hour: 18)

        let tx1 = Transaction(amount: Decimal(450), type: .expense, paymentMethod: .upi, category: food, note: "Lunch", date: makeDate(year: 2026, month: 12, day: 3))
        let tx2 = Transaction(amount: Decimal(1200), type: .expense, paymentMethod: .cash, category: travel, note: "Cab", date: makeDate(year: 2026, month: 12, day: 6))
        let tx3 = Transaction(amount: Decimal(350), type: .expense, paymentMethod: .upi, category: food, note: "Dinner", date: makeDate(year: 2026, month: 12, day: 12))
        let inc1 = Transaction(amount: Decimal(25000), type: .income, paymentMethod: .upi, category: salary, note: "Paycheck", date: makeDate(year: 2026, month: 12, day: 1))

        // Friend ledger transactions inside same period must NEVER pollute personal totals
        let fp = Transaction(amount: Decimal(5000), type: .friendPayment, paymentMethod: .upi, note: "Lent Aarav", date: makeDate(year: 2026, month: 12, day: 10), friend: friend)
        let fr = Transaction(amount: Decimal(2000), type: .friendRepayment, paymentMethod: .cash, note: "Repaid", date: makeDate(year: 2026, month: 12, day: 11), friend: friend)

        [tx1, tx2, tx3, inc1, fp, fr].forEach { context.insert($0) }

        let snapshot = ReportsAnalyticsService.buildReportsSnapshot(
            transactions: [tx1, tx2, tx3, inc1, fp, fr],
            periodKind: .monthly,
            anchorDate: refNow,
            referenceNow: refNow,
            calendar: cal
        )

        #expect(snapshot.summary.totalExpenses == Decimal(2000))
        #expect(snapshot.summary.totalIncome == Decimal(25000))
        #expect(snapshot.summary.netSavings == Decimal(23000))

        // Reconciliation invariants across derived series
        let dailySum = snapshot.dailySeries.reduce(Decimal.zero) { $0 + $1.dailyAmount }
        #expect(dailySum == snapshot.summary.totalExpenses)
        #expect(snapshot.dailySeries.last?.cumulativeAmount == snapshot.summary.totalExpenses)

        let weeklySum = snapshot.weeklyBuckets.reduce(Decimal.zero) { $0 + $1.totalSpent }
        #expect(weeklySum == snapshot.summary.totalExpenses)

        let categorySum = snapshot.categories.reduce(Decimal.zero) { $0 + $1.totalSpent }
        #expect(categorySum == snapshot.summary.totalExpenses)
        #expect(snapshot.categories.first?.name == "Transport")
        #expect(snapshot.categories.first?.totalSpent == Decimal(1200))

        #expect(snapshot.paymentHabits.upi.expenseAmount == Decimal(800))
        #expect(snapshot.paymentHabits.upi.expenseCount == 2)
        #expect(snapshot.paymentHabits.cash.expenseAmount == Decimal(1200))
        #expect(snapshot.paymentHabits.cash.expenseCount == 1)
        #expect(snapshot.insights.mostUsedPaymentMethod?.method == .upi)
        #expect(snapshot.insights.weekdayVsWeekend.hasSufficientData == true)
    }

    // MARK: - 1b. Spending Rhythm Intensity Scale & Weekday/Weekend Comparison

    @Test func spendingRhythmAssignsMonotonicIntensityAndSeparatesWeekdayWeekend() {
        let cal = fixedCalendar
        let refNow = makeDate(year: 2026, month: 12, day: 16, hour: 20, calendar: cal)

        // Dec 12 2026 is Saturday (weekend), Dec 14 2026 is Monday (weekday)
        let smallTx = Transaction(amount: Decimal(100), type: .expense, paymentMethod: .upi, date: makeDate(year: 2026, month: 12, day: 2, calendar: cal))
        let midTx = Transaction(amount: Decimal(400), type: .expense, paymentMethod: .upi, date: makeDate(year: 2026, month: 12, day: 8, calendar: cal))
        let satTx = Transaction(amount: Decimal(1200), type: .expense, paymentMethod: .cash, date: makeDate(year: 2026, month: 12, day: 12, calendar: cal))
        let monPeakTx = Transaction(amount: Decimal(2400), type: .expense, paymentMethod: .upi, date: makeDate(year: 2026, month: 12, day: 14, calendar: cal))

        let rhythm = ReportsAnalyticsService.buildSpendingRhythmMonth(
            transactions: [smallTx, midTx, satTx, monPeakTx],
            monthAnchor: refNow,
            referenceNow: refNow,
            calendar: cal
        )

        let zeroDay = rhythm.days.first { $0.dayNumber == 1 }
        let smallDay = rhythm.days.first { $0.dayNumber == 2 }
        let peakDay = rhythm.days.first { $0.dayNumber == 14 }
        #expect(zeroDay?.intensityLevel == 0)
        #expect((smallDay?.intensityLevel ?? 0) >= 1)
        #expect(peakDay?.intensityLevel == 4)

        #expect(rhythm.weekdayVsWeekend.weekendTotal == Decimal(1200))
        #expect(rhythm.weekdayVsWeekend.weekdayTotal == Decimal(2900))
        #expect(rhythm.weekdayVsWeekend.weekendTransactionCount == 1)
        #expect(rhythm.weekdayVsWeekend.weekdayTransactionCount == 3)
    }

    // MARK: - 2. Calendar Alignment (Leap Year & Month Boundaries)

    @Test func spendingRhythmCalendarHandlesLeapYearFebruaryAndBoundaries() throws {
        var cal = fixedCalendar
        cal.firstWeekday = 1 // Sunday
        // Feb 1, 2024 was a Thursday (weekday 5) -> leading spacers = 4 (Sun..Wed)
        let febAnchor = makeDate(year: 2024, month: 2, day: 15, calendar: cal)
        let refNow = makeDate(year: 2024, month: 3, day: 10, calendar: cal)

        let janEnd = Transaction(amount: Decimal(999), type: .expense, paymentMethod: .upi, date: makeDate(year: 2024, month: 1, day: 31, hour: 23, minute: 59, second: 59, calendar: cal))
        let febStart = Transaction(amount: Decimal(150), type: .expense, paymentMethod: .upi, date: makeDate(year: 2024, month: 2, day: 1, hour: 0, minute: 0, second: 0, calendar: cal))
        let febLeapDay = Transaction(amount: Decimal(600), type: .expense, paymentMethod: .cash, date: makeDate(year: 2024, month: 2, day: 29, hour: 22, minute: 0, calendar: cal))
        let marStart = Transaction(amount: Decimal(888), type: .expense, paymentMethod: .upi, date: makeDate(year: 2024, month: 3, day: 1, hour: 0, minute: 0, second: 0, calendar: cal))

        let rhythm = ReportsAnalyticsService.buildSpendingRhythmMonth(
            transactions: [janEnd, febStart, febLeapDay, marStart],
            monthAnchor: febAnchor,
            referenceNow: refNow,
            calendar: cal
        )

        #expect(rhythm.days.count == 29)
        #expect(rhythm.leadingSpacerCount == 4)
        #expect(rhythm.totalSpent == Decimal(750))
        #expect(rhythm.weeks.allSatisfy { $0.cells.count == 7 })
        #expect(rhythm.weeks.reduce(Decimal.zero) { $0 + $1.totalSpent } == Decimal(750))
        #expect(rhythm.highestSpendingDay?.dayNumber == 29)
        #expect(rhythm.noSpendCompletedDaysCount == 27)
        #expect(rhythm.containsFutureDates == false)

        // Monday-first calendar shifts leading spacers from 4 -> 3
        var mondayCal = cal
        mondayCal.firstWeekday = 2
        let mondayRhythm = ReportsAnalyticsService.buildSpendingRhythmMonth(
            transactions: [febStart, febLeapDay],
            monthAnchor: febAnchor,
            referenceNow: refNow,
            calendar: mondayCal
        )
        #expect(mondayRhythm.leadingSpacerCount == 3)
        #expect(mondayRhythm.weekdayHeaders.first?.isEmpty == false)
    }

    // MARK: - 3. Future Dates & Incomplete Current Day Handling

    @Test func futureDatesAndTodayExcludedFromCompletedNoSpendDays() throws {
        let cal = fixedCalendar
        let refNow = makeDate(year: 2026, month: 12, day: 16, hour: 11, calendar: cal)

        let txDay5 = Transaction(amount: Decimal(800), type: .expense, paymentMethod: .upi, date: makeDate(year: 2026, month: 12, day: 5, calendar: cal))
        let rhythm = ReportsAnalyticsService.buildSpendingRhythmMonth(
            transactions: [txDay5],
            monthAnchor: refNow,
            referenceNow: refNow,
            calendar: cal
        )

        #expect(rhythm.days.count == 31)
        #expect(rhythm.containsFutureDates == true)
        #expect(rhythm.elapsedDayCount == 16)
        #expect(rhythm.completedDayCount == 15) // Days 1..15
        #expect(rhythm.noSpendCompletedDaysCount == 14) // Days 1..15 excluding day 5

        let todayCell = rhythm.days.first { $0.dayNumber == 16 }
        #expect(todayCell?.temporalState == .todayInProgress)
        #expect(todayCell?.isNoSpendCompletedDay == false)

        let futureCells = rhythm.days.filter { $0.dayNumber > 16 }
        #expect(futureCells.count == 15)
        #expect(futureCells.allSatisfy { $0.temporalState == .future && !$0.isNoSpendCompletedDay })

        // 800 / 16 elapsed days = 50/day (NOT 800 / 31 future-diluted)
        #expect(rhythm.averageDailySpend == Decimal(50))
    }

    // MARK: - 4 & 5. Zero Baseline & Partial-Period Equivalent Comparison

    @Test func zeroPreviousBaselineAvoidsMisleadingPercentageAndPartialPeriodsCompareEquivalently() throws {
        let cal = fixedCalendar
        let refNow = makeDate(year: 2026, month: 12, day: 16, hour: 15, calendar: cal)

        // Scenario A: Zero prior period spend
        let decOnly = Transaction(amount: Decimal(1500), type: .expense, paymentMethod: .upi, date: makeDate(year: 2026, month: 12, day: 10, calendar: cal))
        let zeroBaselineSnap = ReportsAnalyticsService.buildReportsSnapshot(
            transactions: [decOnly],
            periodKind: .monthly,
            anchorDate: refNow,
            referenceNow: refNow,
            calendar: cal
        )

        #expect(zeroBaselineSnap.periodComparison.previousSpent == .zero)
        #expect(zeroBaselineSnap.periodComparison.percentageChange == nil)
        #expect(zeroBaselineSnap.periodComparison.isEquivalentPartialPeriod == true)

        // Scenario B: Nov 1..16 = ₹1000, Nov 25 = ₹9000 (after Dec 16 cutoff!), Dec 1..16 = ₹1500
        // Honest equivalent period-to-date comparison compares Dec 1-16 (₹1500) vs Nov 1-16 (₹1000) = +50%, NOT -85%!
        let novEarly = Transaction(amount: Decimal(1000), type: .expense, paymentMethod: .cash, date: makeDate(year: 2026, month: 11, day: 12, calendar: cal))
        let novLate = Transaction(amount: Decimal(9000), type: .expense, paymentMethod: .upi, date: makeDate(year: 2026, month: 11, day: 25, calendar: cal))

        let mtdSnap = ReportsAnalyticsService.buildReportsSnapshot(
            transactions: [decOnly, novEarly, novLate],
            periodKind: .monthly,
            anchorDate: refNow,
            referenceNow: refNow,
            calendar: cal
        )

        #expect(mtdSnap.periodComparison.currentSpent == Decimal(1500))
        #expect(mtdSnap.periodComparison.previousSpent == Decimal(1000))
        #expect(mtdSnap.periodComparison.deltaAmount == Decimal(500))
        #expect(mtdSnap.periodComparison.percentageChange == Decimal(50))
        #expect(mtdSnap.periodComparison.isEquivalentPartialPeriod == true)
        #expect(mtdSnap.periodComparison.isCurrentPeriodIncomplete == true)

        // Verify partial-week tagging inside Dec 2026 (Dec 1-5 is Tue..Sat < 7 days)
        #expect(mtdSnap.weeklyBuckets.first?.isPartialWeek == true)
    }

    // MARK: - 6. Zero Spending Period & Future Custom Range

    @Test func zeroSpendingPeriodHandledCleanlyWithoutFabricatedInsights() throws {
        let cal = fixedCalendar
        let refNow = makeDate(year: 2026, month: 12, day: 16, calendar: cal)

        let emptySnap = ReportsAnalyticsService.buildReportsSnapshot(
            transactions: [],
            periodKind: .monthly,
            anchorDate: refNow,
            referenceNow: refNow,
            calendar: cal
        )

        #expect(emptySnap.summary.totalExpenses == .zero)
        #expect(emptySnap.categories.isEmpty)
        #expect(emptySnap.insights.highestCategory == nil)
        #expect(emptySnap.insights.highestSpendingDay == nil)
        #expect(emptySnap.insights.mostUsedPaymentMethod == nil)
        #expect(emptySnap.insights.insufficientDataNote != nil)
        #expect(emptySnap.insights.noSpendDaysCount == 15)
    }

    // MARK: - 7. Contextual AI Routing & Privacy Mode

    @Test func exploreWithIntelligencePassesDateAndCategoryWithoutAutoInference() {
        let router = DeepLinkRouter.shared
        router.requestedTab = .reports
        _ = router.consumePendingReportsAIContext()

        let start = makeDate(year: 2026, month: 12, day: 1)
        let end = makeDate(year: 2026, month: 12, day: 16)

        router.openAIWithReportsContext(
            prompt: "Analyze Food & Dining",
            periodTitle: "December 2026",
            startDate: start,
            endDate: end,
            selectedCategoryName: "Food & Dining"
        )

        #expect(router.requestedTab == .ai)
        let ctx = router.consumePendingReportsAIContext()
        #expect(ctx?.prompt == "Analyze Food & Dining")
        #expect(ctx?.periodTitle == "December 2026")
        #expect(ctx?.selectedCategoryName == "Food & Dining")
        #expect(router.consumePendingReportsAIContext() == nil)
    }

    // MARK: - 8. Privacy Masking Conceals Amounts & Financial Insights

    @Test func privacyMaskingConcealsAmountsCategoriesAndNoSpendLabels() {
        let cal = fixedCalendar
        let refNow = makeDate(year: 2026, month: 12, day: 16, calendar: cal)
        let food = TestCategory(name: "Food & Dining", iconName: "fork.knife", colorHex: "#34D399", kind: .expense)
        let tx = Transaction(amount: Decimal(1450), type: .expense, paymentMethod: .upi, category: food, date: makeDate(year: 2026, month: 12, day: 5, calendar: cal))

        let rhythm = ReportsAnalyticsService.buildSpendingRhythmMonth(
            transactions: [tx],
            monthAnchor: refNow,
            referenceNow: refNow,
            calendar: cal
        )
        let spendCell = rhythm.days.first { $0.dayNumber == 5 }!
        let completedZeroCell = rhythm.days.first { $0.dayNumber == 4 }!

        let maskedSpendLabel = spendCell.accessibilitySummary(isPrivacyMasked: true)
        #expect(!maskedSpendLabel.contains("1,450"))
        #expect(!maskedSpendLabel.contains("₹"))
        #expect(maskedSpendLabel.contains("hidden"))

        let maskedZeroLabel = completedZeroCell.accessibilitySummary(isPrivacyMasked: true)
        #expect(!maskedZeroLabel.contains("no-spend"))
        #expect(maskedZeroLabel.contains("hidden"))

        let snap = ReportsAnalyticsService.buildReportsSnapshot(
            transactions: [tx],
            periodKind: .monthly,
            anchorDate: refNow,
            referenceNow: refNow,
            calendar: cal
        )
        let maskedRingLabel = ReportsAnalyticsService.spendingRingAccessibilitySummary(
            selectedCategory: snap.categories.first,
            totalExpenses: snap.summary.totalExpenses,
            categoryCount: snap.categories.count,
            isPrivacyMasked: true
        )
        #expect(!maskedRingLabel.contains("1,450"))
        #expect(!maskedRingLabel.contains("Food"))
        #expect(maskedRingLabel.contains("hidden"))

        let unmaskedRingLabel = ReportsAnalyticsService.spendingRingAccessibilitySummary(
            selectedCategory: snap.categories.first,
            totalExpenses: snap.summary.totalExpenses,
            categoryCount: snap.categories.count,
            isPrivacyMasked: false
        )
        #expect(unmaskedRingLabel.contains("Food & Dining"))
        #expect(unmaskedRingLabel.contains("1,450"))
    }
}
