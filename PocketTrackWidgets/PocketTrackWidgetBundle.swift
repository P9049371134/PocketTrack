//
//  PocketTrackWidgetBundle.swift
//  PocketTrackWidgets
//
//  Registers all 6 PocketTrack Home Screen and Lock Screen widgets cleanly.
//

import SwiftUI
import WidgetKit

@main
struct PocketTrackWidgetBundle: WidgetBundle {
    var body: some Widget {
        DailySpendingWidget()
        MonthlyOverviewWidget()
        MonthlyBudgetWidget()
        QuickActionsWidget()
        LockScreenQuickAddWidget()
        LockScreenSpendingWidget()
    }
}
