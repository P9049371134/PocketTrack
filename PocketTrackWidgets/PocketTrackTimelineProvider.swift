//
//  PocketTrackTimelineProvider.swift
//  PocketTrackWidgets
//
//  Read-only WidgetKit timeline provider reading versioned snapshots from
//  `WidgetSnapshotStore.shared` and scheduling clean day & month rollover entries.
//

import Foundation
import WidgetKit

/// Unified immutable timeline entry powering financial summary widgets.
nonisolated struct PocketTrackFinancialEntry: TimelineEntry {
    enum State: Sendable, Equatable {
        case ready(resolved: WidgetResolvedPeriodState, privacy: WidgetPrivacyPreferences)
        case sharingDisabled
        case appGroupUnavailable
        case missingSnapshot
        case unsupportedSnapshot(foundVersion: Int)
        case corrupted
    }

    let date: Date
    let state: State
    let isPreviewPlaceholder: Bool

    init(date: Date, state: State, isPreviewPlaceholder: Bool = false) {
        self.date = date
        self.state = state
        self.isPreviewPlaceholder = isPreviewPlaceholder
    }

    /// Synthetic preview data used ONLY for Widget Gallery / Xcode Previews (never written to live widgets).
    static func syntheticPreview(for date: Date = .now) -> PocketTrackFinancialEntry {
        let resolved = WidgetResolvedPeriodState(
            freshness: .current,
            monthDisplayTitle: WidgetFinancialSnapshot.makeMonthTitle(for: date, calendar: .current),
            dailyExpenses: Decimal(450),
            dailyIncome: .zero,
            dailyExpenseTransactionCount: 3,
            monthlyIncome: Decimal(50_000),
            monthlyExpenses: Decimal(18_450),
            monthlyNetCashflow: Decimal(31_550),
            monthlyTransactionCount: 24,
            budgetState: .configured,
            budgetLimit: Decimal(25_000),
            budgetSpent: Decimal(18_450),
            budgetRemaining: Decimal(6_550),
            budgetUtilizationPercentage: Decimal(string: "73.8")!,
            updatedAt: date
        )
        return PocketTrackFinancialEntry(
            date: date,
            state: .ready(
                resolved: resolved,
                privacy: WidgetPrivacyPreferences(
                    showAmountsOnHomeScreen: true,
                    showAmountsOnLockScreen: true,
                    isFinancialSharingEnabled: true
                )
            ),
            isPreviewPlaceholder: true
        )
    }
}

/// Shared timeline builder supporting deterministic testing of snapshot loads & midnight/month rollover.
nonisolated struct PocketTrackTimelineProvider: TimelineProvider {
    private let store: WidgetSnapshotStore
    private let calendar: Calendar

    init(store: WidgetSnapshotStore = .shared, calendar: Calendar = .current) {
        self.store = store
        self.calendar = calendar
    }

    func placeholder(in context: Context) -> PocketTrackFinancialEntry {
        .syntheticPreview()
    }

    func getSnapshot(in context: Context, completion: @escaping (PocketTrackFinancialEntry) -> Void) {
        if context.isPreview {
            completion(.syntheticPreview())
        } else {
            completion(makeEntry(for: .now))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PocketTrackFinancialEntry>) -> Void) {
        let now = Date()
        let currentEntry = makeEntry(for: now)
        var entries: [PocketTrackFinancialEntry] = [currentEntry]

        // Schedule next local midnight & start of next month so yesterday's numbers never masquerade as today's
        let nextMidnight = calendar.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0, second: 5),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(3600 * 6)

        entries.append(makeEntry(for: nextMidnight))

        let nextMonthComps = calendar.dateComponents([.year, .month], from: now)
        if let thisMonthStart = calendar.date(from: nextMonthComps),
           let nextMonthStart = calendar.date(byAdding: .month, value: 1, to: thisMonthStart),
           nextMonthStart > nextMidnight {
            entries.append(makeEntry(for: nextMonthStart.addingTimeInterval(5)))
        }

        let reloadDate = min(nextMidnight, now.addingTimeInterval(60 * 60 * 4))
        completion(Timeline(entries: entries, policy: .after(reloadDate)))
    }

    func makeEntry(for date: Date) -> PocketTrackFinancialEntry {
        switch store.loadSnapshot() {
        case .loaded(let snapshot):
            let resolved = snapshot.resolvedState(for: date, calendar: calendar)
            let privacy = store.loadPrivacyPreferences()
            return PocketTrackFinancialEntry(
                date: date,
                state: .ready(resolved: resolved, privacy: privacy)
            )
        case .sharingDisabled:
            return PocketTrackFinancialEntry(date: date, state: .sharingDisabled)
        case .appGroupUnavailable:
            return PocketTrackFinancialEntry(date: date, state: .appGroupUnavailable)
        case .missingSnapshot:
            return PocketTrackFinancialEntry(date: date, state: .missingSnapshot)
        case .unsupportedVersion(let found):
            return PocketTrackFinancialEntry(date: date, state: .unsupportedSnapshot(foundVersion: found))
        case .corrupted:
            return PocketTrackFinancialEntry(date: date, state: .corrupted)
        }
    }
}
