//
//  WidgetSharedConfiguration.swift
//  PocketTrack
//
//  Shared App Group constants, privacy preference defaults, and validated deep-link
//  route definitions compiled into both `PocketTrack` and `PocketTrackWidgets`.
//

import Foundation

/// Privacy preferences controlling what financial figures may render on widgets.
nonisolated struct WidgetPrivacyPreferences: Codable, Sendable, Equatable {
    var showAmountsOnHomeScreen: Bool
    var showAmountsOnLockScreen: Bool
    var isFinancialSharingEnabled: Bool

    static let `default` = WidgetPrivacyPreferences(
        showAmountsOnHomeScreen: true,
        showAmountsOnLockScreen: false,
        isFinancialSharingEnabled: true
    )
}

/// Centralized configuration shared between the main app target and WidgetKit extension.
nonisolated enum WidgetSharedConfiguration {
    static let appGroupIdentifier = "group.com.example.PocketTrack"
    static let widgetBundleIdentifier = "com.example.PocketTrack.widgets"
    static let snapshotDirectoryName = "WidgetSnapshots"
    static let snapshotFilename = "widget-financial-snapshot.json"
    static let currentSnapshotVersion = 1

    static var urlScheme: String { AppRuntimeIdentity.urlScheme }

    enum PrivacyDefaultsKey {
        static let showAmountsOnHomeScreen = "pockettrack_widget_show_home_amounts"
        static let showAmountsOnLockScreen = "pockettrack_widget_show_lock_amounts"
        static let isFinancialSharingEnabled = "pockettrack_widget_sharing_enabled"
    }

    enum WidgetKind {
        static let dailySpending = "DailySpendingWidget"
        static let monthlyOverview = "MonthlyOverviewWidget"
        static let monthlyBudget = "MonthlyBudgetWidget"
        static let quickActions = "QuickActionsWidget"
        static let lockScreenQuickAdd = "LockScreenQuickAddWidget"
        static let lockScreenSpending = "LockScreenSpendingWidget"
    }

    // MARK: - Validated Widget Deep Links

    static var quickAddURL: URL { URL(string: "\(urlScheme)://quickadd")! }
    static var smartAddURL: URL { URL(string: "\(urlScheme)://smartadd")! }
    static var scanReceiptURL: URL { URL(string: "\(urlScheme)://scanreceipt")! }
    static var reportsURL: URL { URL(string: "\(urlScheme)://reports")! }
    static var budgetsURL: URL { URL(string: "\(urlScheme)://budgets")! }
    static var todayTransactionsURL: URL { URL(string: "\(urlScheme)://transactions?period=today")! }
    static var monthTransactionsURL: URL { URL(string: "\(urlScheme)://transactions?period=month")! }
}
