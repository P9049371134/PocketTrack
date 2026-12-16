//
//  MainTabView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

/// Root five-tab navigation container for PocketTrack.
struct MainTabView: View {
    enum Tab: Hashable {
        case home
        case transactions
        case friends
        case reports
        case settings
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Budget.createdAt) private var budgets: [Budget]
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]

    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @State private var stagedReceiptDraft: ReceiptExpenseDraft?
    @State private var activeScannedReceiptDraft: ReceiptExpenseDraft?
    @State private var stagedSmartDraft: SmartAddConfirmedDraft?
    @State private var activeSmartPersonalDraft: SmartPersonalTransactionDraft?
    @State private var activeSmartFriendDraft: SmartFriendLedgerDraft?

    var body: some View {
        TabView(selection: $deepLinkRouter.requestedTab) {
            HomeView()
                .tabItem {
                    Label("Home", systemImage: "house.fill")
                }
                .tag(Tab.home)

            TransactionsView()
                .tabItem {
                    Label("Transactions", systemImage: "arrow.left.arrow.right")
                }
                .tag(Tab.transactions)

            FriendsView()
                .tabItem {
                    Label("Friends", systemImage: "person.2.fill")
                }
                .tag(Tab.friends)

            ReportsView()
                .tabItem {
                    Label("Reports", systemImage: "chart.bar.fill")
                }
                .tag(Tab.reports)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(Tab.settings)
        }
        .sheet(item: $deepLinkRouter.activeQuickAddDraft) { draft in
            QuickAddView(draft: draft)
        }
        .sheet(
            item: $deepLinkRouter.activeSmartAddRequest,
            onDismiss: {
                if let confirmed = stagedSmartDraft {
                    stagedSmartDraft = nil
                    switch confirmed {
                    case .personal(let draft):
                        activeSmartPersonalDraft = draft
                    case .friendLedger(let draft):
                        activeSmartFriendDraft = draft
                    }
                }
            }
        ) { request in
            SmartAddView(
                initialText: request.initialText,
                launchWarningMessage: request.warningMessage
            ) { confirmed in
                stagedSmartDraft = confirmed
            }
        }
        .sheet(item: $activeSmartPersonalDraft) { draft in
            TransactionFormView(smartDraft: draft)
        }
        .sheet(item: $activeSmartFriendDraft) { draft in
            FriendLedgerEntryFormView(
                defaultKind: draft.ledgerKind,
                smartDraft: draft
            )
        }
        .sheet(
            isPresented: $deepLinkRouter.isPresentingReceiptScanner,
            onDismiss: {
                if let draft = stagedReceiptDraft {
                    stagedReceiptDraft = nil
                    activeScannedReceiptDraft = draft
                }
            }
        ) {
            ReceiptScannerView { draft in
                stagedReceiptDraft = draft
            }
        }
        .sheet(item: $activeScannedReceiptDraft) { draft in
            TransactionFormView(receiptDraft: draft)
        }
        .sheet(isPresented: $deepLinkRouter.isPresentingAIAssistant) {
            AIChatView()
        }
        .task {
            await BudgetService.evaluateAndNotifyIfNeeded(
                budgets: budgets,
                transactions: transactions,
                in: modelContext
            )
            WidgetSnapshotService.scheduleRefresh(in: modelContext)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                WidgetSnapshotService.scheduleRefresh(in: modelContext)
                BudgetService.scheduleAlertEvaluationIfNeeded(in: modelContext)
            }
        }
        .onChange(of: transactions.count) { _, _ in
            Task {
                await BudgetService.evaluateAndNotifyIfNeeded(
                    budgets: budgets,
                    transactions: transactions,
                    in: modelContext
                )
            }
        }
        .alert(
            "Switch to Widget Action?",
            isPresented: Binding(
                get: { deepLinkRouter.pendingDeferredRoute != nil },
                set: { if !$0 { deepLinkRouter.cancelPendingDeferredRoute() } }
            )
        ) {
            Button("Discard Draft & Switch", role: .destructive) {
                deepLinkRouter.confirmPendingDeferredRoute()
            }
            Button("Keep Editing", role: .cancel) {
                deepLinkRouter.cancelPendingDeferredRoute()
            }
        } message: {
            Text("You have an unsaved transaction draft open. Switching to the widget link will close the current draft.")
        }
        .alert(
            "Invalid Shortcut Link",
            isPresented: Binding(
                get: { deepLinkRouter.unsupportedURLMessage != nil },
                set: { if !$0 { deepLinkRouter.unsupportedURLMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                deepLinkRouter.unsupportedURLMessage = nil
            }
        } message: {
            Text(deepLinkRouter.unsupportedURLMessage ?? "")
        }
    }
}

#Preview {
    MainTabView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
