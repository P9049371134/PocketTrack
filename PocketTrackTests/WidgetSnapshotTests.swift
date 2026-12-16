//
//  WidgetSnapshotTests.swift
//  PocketTrackTests
//
//  Tests financial calculations, friend ledger exclusion, archived-category retention,
//  budget thresholds, lossless Decimal JSON round-tripping, error/unavailable states,
//  privacy toggles, and midnight/month/timezone rollover rules using isolated storage.
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct WidgetSnapshotTests {
    private let istCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return cal
    }()

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, calendar: Calendar) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        return calendar.date(from: comps)!
    }

    private func makeIsolatedStore(
        appGroupAvailable: Bool = true
    ) throws -> (store: WidgetSnapshotStore, tempDir: URL, suiteName: String) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetSnapshotTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.example.PocketTrack.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let fallback = try #require(UserDefaults(suiteName: "\(suiteName).fallback"))
        let store = WidgetSnapshotStore(
            customDirectoryURL: tempDir,
            userDefaults: defaults,
            fallbackUserDefaults: fallback,
            appGroupAvailabilityOverride: appGroupAvailable
        )
        return (store, tempDir, suiteName)
    }

    private func cleanupStore(tempDir: URL, suiteName: String) {
        try? FileManager.default.removeItem(at: tempDir)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        UserDefaults.standard.removePersistentDomain(forName: "\(suiteName).fallback")
    }

    // MARK: - Financial Calculations (Tests 1-12)

    @Test func dailyMonthlyBudgetArchivedCategoriesAndFriendIsolationMetrics() throws {
        let refDate = makeDate(2026, 12, 9, hour: 15, calendar: istCalendar)
        let yesterday = makeDate(2026, 12, 8, calendar: istCalendar)

        let archivedFood = Category(name: "Old Dining", iconName: "fork.knife", colorHex: "#F97316", kind: .expense, isArchived: true)
        let salaryCat = Category(name: "Salary", iconName: "indianrupeesign.circle.fill", colorHex: "#0C8655", kind: .income)
        let friend = Friend(name: "Rahul")

        let todayExp1 = Transaction(amount: Decimal(string: "145.50")!, type: .expense, paymentMethod: .upi, category: archivedFood, note: "Lunch", date: refDate)
        let todayExp2 = Transaction(amount: Decimal(string: "254.50")!, type: .expense, paymentMethod: .cash, note: "Coffee", date: refDate)
        let monthExp3 = Transaction(amount: Decimal(string: "600.25")!, type: .expense, paymentMethod: .upi, category: archivedFood, note: "Groceries", date: yesterday)
        let monthInc = Transaction(amount: Decimal(string: "5000.75")!, type: .income, paymentMethod: .upi, category: salaryCat, note: "Bonus", date: refDate)

        // Friend ledger transactions MUST be excluded from personal & budget totals
        let friendLoan = Transaction(amount: Decimal(9000), type: .friendPayment, paymentMethod: .upi, note: "Loan", date: refDate, friend: friend)
        let friendRepay = Transaction(amount: Decimal(3000), type: .friendRepayment, paymentMethod: .cash, note: "Repay", date: refDate, friend: friend)

        // Category budget alone without `.overall` must NOT invent an overall budget
        let catOnlyBudget = Budget(amount: Decimal(500), kind: .category, category: archivedFood, startDate: makeDate(2026, 12, 1, hour: 0, calendar: istCalendar), endDate: makeDate(2026, 12, 31, hour: 23, calendar: istCalendar))

        let noOverallSnapshot = WidgetSnapshotService.buildSnapshot(
            transactions: [todayExp1, todayExp2, monthExp3, monthInc, friendLoan, friendRepay],
            budgets: [catOnlyBudget],
            referenceDate: refDate,
            calendar: istCalendar
        )

        #expect(noOverallSnapshot.dailyExpenses.value == Decimal(string: "400.00"))
        #expect(noOverallSnapshot.dailyExpenseTransactionCount == 2)
        #expect(noOverallSnapshot.dailyIncome.value == Decimal(string: "5000.75"))
        #expect(noOverallSnapshot.monthlyIncome.value == Decimal(string: "5000.75"))
        #expect(noOverallSnapshot.monthlyExpenses.value == Decimal(string: "1000.25"))
        #expect(noOverallSnapshot.monthlyNetCashflow.value == Decimal(string: "4000.50"))
        #expect(noOverallSnapshot.budgetState == .noMonthlyBudget)
        #expect(noOverallSnapshot.budgetLimit == nil)

        // Overall budget exceeded (> 100%)
        let overallExceededBudget = Budget(
            amount: Decimal(800),
            kind: .overall,
            category: nil,
            startDate: makeDate(2026, 12, 1, hour: 0, calendar: istCalendar),
            endDate: makeDate(2026, 12, 31, hour: 23, calendar: istCalendar)
        )
        let exceededSnapshot = WidgetSnapshotService.buildSnapshot(
            transactions: [todayExp1, todayExp2, monthExp3, friendLoan],
            budgets: [overallExceededBudget],
            referenceDate: refDate,
            calendar: istCalendar
        )

        #expect(exceededSnapshot.budgetState == .configured)
        #expect(exceededSnapshot.budgetLimit?.value == Decimal(800))
        #expect(exceededSnapshot.budgetSpent?.value == Decimal(string: "1000.25"))
        #expect(exceededSnapshot.budgetRemaining?.value == Decimal(string: "-200.25"))
        #expect((exceededSnapshot.budgetUtilizationPercentage?.value ?? .zero) > Decimal(100))

        // Negative net cashflow (expenses > income)
        let deficitSnapshot = WidgetSnapshotService.buildSnapshot(
            transactions: [todayExp1, todayExp2, monthExp3],
            budgets: [overallExceededBudget],
            referenceDate: refDate,
            calendar: istCalendar
        )
        #expect(deficitSnapshot.monthlyNetCashflow.value == Decimal(string: "-1000.25"))
    }

    // MARK: - Snapshot Storage, Precision, Error & Privacy States (Tests 13-21)

    @Test func snapshotStorageRoundTripPrecisionCorruptionUnavailableAndPrivacy() throws {
        let setup = try makeIsolatedStore()
        defer { cleanupStore(tempDir: setup.tempDir, suiteName: setup.suiteName) }

        // Missing snapshot before first write
        #expect(setup.store.loadSnapshot() == .missingSnapshot)

        // Write valid snapshot with tricky Decimal precision (123456.78)
        let refDate = makeDate(2026, 12, 9, calendar: istCalendar)
        let snapshot = WidgetFinancialSnapshot(
            updatedAt: refDate,
            calendar: istCalendar,
            dailyExpenses: Decimal(string: "123456.78")!,
            dailyIncome: .zero,
            dailyExpenseTransactionCount: 1,
            monthlyIncome: .zero,
            monthlyExpenses: Decimal(string: "123456.78")!,
            monthlyNetCashflow: Decimal(string: "-123456.78")!,
            monthlyTransactionCount: 1,
            budgetState: .noMonthlyBudget,
            budgetLimit: nil,
            budgetSpent: nil,
            budgetRemaining: nil,
            budgetUtilizationPercentage: nil
        )
        #expect(setup.store.writeSnapshot(snapshot) == true)

        if case .loaded(let decoded) = setup.store.loadSnapshot() {
            #expect(decoded.dailyExpenses.value == Decimal(string: "123456.78"))
            #expect(decoded.monthlyNetCashflow.value == Decimal(string: "-123456.78"))
        } else {
            Issue.record("Expected valid snapshot load")
        }

        // Valid zero-value snapshot is `.loaded` (NOT `.missingSnapshot`)
        let zeroSnapshot = WidgetFinancialSnapshot(
            updatedAt: refDate,
            calendar: istCalendar,
            dailyExpenses: .zero,
            dailyIncome: .zero,
            dailyExpenseTransactionCount: 0,
            monthlyIncome: .zero,
            monthlyExpenses: .zero,
            monthlyNetCashflow: .zero,
            monthlyTransactionCount: 0,
            budgetState: .noMonthlyBudget,
            budgetLimit: nil,
            budgetSpent: nil,
            budgetRemaining: nil,
            budgetUtilizationPercentage: nil
        )
        #expect(setup.store.writeSnapshot(zeroSnapshot) == true)
        if case .loaded(let loadedZero) = setup.store.loadSnapshot() {
            #expect(loadedZero.dailyExpenses.value == .zero)
            #expect(loadedZero.dailyExpenseTransactionCount == 0)
        } else {
            Issue.record("Expected legitimate zero snapshot to load cleanly")
        }

        // Unsupported version
        let fileURL = setup.tempDir.appendingPathComponent(WidgetSharedConfiguration.snapshotFilename)
        try Data(#"{"version": 99}"#.utf8).write(to: fileURL)
        #expect(setup.store.loadSnapshot() == .unsupportedVersion(found: 99))

        // Corrupted JSON
        try Data("{bad json".utf8).write(to: fileURL)
        #expect(setup.store.loadSnapshot() == .corrupted)

        // Privacy preference persistence & disabling sharing removes snapshot
        var prefs = WidgetPrivacyPreferences(showAmountsOnHomeScreen: false, showAmountsOnLockScreen: true, isFinancialSharingEnabled: false)
        setup.store.savePrivacyPreferences(prefs)
        setup.store.clearSnapshot()
        #expect(setup.store.loadPrivacyPreferences() == prefs)
        #expect(setup.store.loadSnapshot() == .sharingDisabled)
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)

        // App Group unavailable fallback (never fabricates data)
        prefs.isFinancialSharingEnabled = true
        let unavailableSetup = try makeIsolatedStore(appGroupAvailable: false)
        defer { cleanupStore(tempDir: unavailableSetup.tempDir, suiteName: unavailableSetup.suiteName) }
        #expect(unavailableSetup.store.writeSnapshot(zeroSnapshot) == false)
        #expect(unavailableSetup.store.loadSnapshot() == .appGroupUnavailable)
    }

    // MARK: - Calendar Rollover & Timezone Behavior (Tests 22-26)

    @Test func midnightMonthRolloverFutureTransactionsAndTimezoneChanges() {
        let dec31 = makeDate(2026, 12, 31, hour: 21, calendar: istCalendar)
        let jan1 = makeDate(2027, 1, 1, hour: 8, calendar: istCalendar)
        let jan20 = makeDate(2027, 1, 20, hour: 10, calendar: istCalendar)

        let decExpense = Transaction(amount: Decimal(450), type: .expense, paymentMethod: .upi, note: "New Year Eve", date: dec31)
        let janFutureRent = Transaction(amount: Decimal(12000), type: .expense, paymentMethod: .upi, note: "Jan Rent", date: jan1)
        let janBudget = Budget(
            amount: Decimal(25000),
            kind: .overall,
            category: nil,
            startDate: makeDate(2027, 1, 1, hour: 0, calendar: istCalendar),
            endDate: makeDate(2027, 1, 31, hour: 23, calendar: istCalendar)
        )

        let snapshot = WidgetSnapshotService.buildSnapshot(
            transactions: [decExpense, janFutureRent],
            budgets: [janBudget],
            referenceDate: dec31,
            calendar: istCalendar
        )

        // Same day
        let decState = snapshot.resolvedState(for: dec31, calendar: istCalendar)
        #expect(decState.freshness == .current)
        #expect(decState.dailyExpenses == Decimal(450))

        // Rolled over across midnight into Jan 1 -> future-dated Jan Rent & Jan budget resolved!
        let janState = snapshot.resolvedState(for: jan1, calendar: istCalendar)
        #expect(janState.freshness == .rolledOverCleanly)
        #expect(janState.dailyExpenses == Decimal(12000))
        #expect(janState.monthlyExpenses == Decimal(12000))
        #expect(janState.budgetState == .configured)
        #expect(janState.budgetLimit == Decimal(25000))

        // Beyond 7-day rollover horizon -> stale state requesting app open (NOT showing Jan 1 total!)
        let staleHorizon = snapshot.resolvedState(for: jan20, calendar: istCalendar)
        if case .staleNeedsAppOpen = staleHorizon.freshness {
            // Expected
        } else {
            Issue.record("Expected staleNeedsAppOpen beyond bounded rollover window")
        }

        // Timezone shift -> stale state requesting app sync
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let tzShifted = snapshot.resolvedState(for: dec31, calendar: utcCal)
        if case .staleNeedsAppOpen = tzShifted.freshness {
            // Expected
        } else {
            Issue.record("Expected staleNeedsAppOpen on timezone change")
        }
    }
}
