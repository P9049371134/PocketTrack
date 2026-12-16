//
//  ReportsViewModel.swift
//  PocketTrack
//

import Foundation
import Observation

@Observable
final class ReportsViewModel {
    var selectedPeriod: ReportPeriodKind = .monthly {
        didSet {
            switch selectedPeriod {
            case .daily:
                comparisonGranularity = .daily
            case .weekly:
                comparisonGranularity = .weekly
            case .monthly:
                comparisonGranularity = .monthly
            case .custom:
                break
            }
        }
    }

    var anchorDate: Date = .now
    var customStartDate: Date = Calendar.current.date(byAdding: .day, value: -6, to: .now) ?? .now
    var customEndDate: Date = .now
    var comparisonGranularity: ComparisonGranularity = .monthly

    func currentRange(calendar: Calendar = .current) -> DateRangeWindow {
        LedgerCalculator.dateRange(
            for: selectedPeriod,
            anchorDate: anchorDate,
            customStart: customStartDate,
            customEnd: customEndDate,
            calendar: calendar
        )
    }

    func movePeriod(by offset: Int, calendar: Calendar = .current) {
        anchorDate = LedgerCalculator.shiftedAnchorDate(anchorDate, for: selectedPeriod, offset: offset, calendar: calendar)
    }

    func resetToCurrentPeriod() {
        anchorDate = .now
    }

    func reportSummary(from transactions: [Transaction], calendar: Calendar = .current) -> PeriodReportSummary {
        LedgerCalculator.reportSummary(from: transactions, within: currentRange(calendar: calendar))
    }

    func categoryBreakdown(from transactions: [Transaction], calendar: Calendar = .current) -> [CategoryBreakdownItem] {
        LedgerCalculator.categoryBreakdown(from: transactions, within: currentRange(calendar: calendar))
    }

    func comparisonBuckets(from transactions: [Transaction], calendar: Calendar = .current) -> [ComparisonBucket] {
        LedgerCalculator.comparisonBuckets(
            from: transactions,
            granularity: comparisonGranularity,
            anchorDate: anchorDate,
            calendar: calendar
        )
    }

    func transactionsForCategory(
        _ categoryID: UUID?,
        in transactions: [Transaction],
        calendar: Calendar = .current
    ) -> [Transaction] {
        let range = currentRange(calendar: calendar)
        return LedgerCalculator
            .personalTransactions(in: transactions, within: range)
            .filter { $0.type == .expense && $0.category?.id == categoryID }
    }

    func friendSummary(from friends: [Friend]) -> FriendLedgerSummary {
        LedgerCalculator.friendSummary(from: friends)
    }
}
