//
//  MainTabView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

/// Root five-tab navigation container for PocketTrack: Home, Transactions, Friends, Reports, AI.
struct MainTabView: View {
    enum Tab: Hashable {
        case home
        case transactions
        case friends
        case reports
        case ai
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @Bindable private var appLockController = AppLockController.shared
    @Bindable private var localModelManager = LocalModelManager.shared
    @State private var stagedReceiptDraft: ReceiptExpenseDraft?
    @State private var activeScannedReceiptDraft: ReceiptExpenseDraft?
    @State private var stagedSmartDraft: SmartAddConfirmedDraft?
    @State private var activeSmartPersonalDraft: SmartPersonalTransactionDraft?
    @State private var activeSmartFriendDraft: SmartFriendLedgerDraft?
    @State private var isPresentingVoiceCapture = false
    @State private var stagedVoiceTranscript: String?
    @State private var innerTabSafeAreaBottom: CGFloat = 0
    @State private var isKeyboardVisible = false

    var body: some View {
        GeometryReader { rootGeo in
            let orbLayout = FloatingOrbLayoutCalculator.metrics(
                containerSafeBottom: rootGeo.safeAreaInsets.bottom,
                reportedTabSafeBottom: innerTabSafeAreaBottom,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )

            ZStack(alignment: .bottomTrailing) {
                TabView(selection: $deepLinkRouter.requestedTab) {
                    HomeView()
                        .publishesTabBarSafeArea(isActive: deepLinkRouter.requestedTab == .home)
                        .tabItem {
                            Label("Home", systemImage: "house.fill")
                        }
                        .tag(Tab.home)

                    TransactionsView()
                        .publishesTabBarSafeArea(isActive: deepLinkRouter.requestedTab == .transactions)
                        .tabItem {
                            Label("Transactions", systemImage: "arrow.left.arrow.right")
                        }
                        .tag(Tab.transactions)

                    FriendsView()
                        .publishesTabBarSafeArea(isActive: deepLinkRouter.requestedTab == .friends)
                        .tabItem {
                            Label("Friends", systemImage: "person.2.fill")
                        }
                        .tag(Tab.friends)

                    ReportsView()
                        .publishesTabBarSafeArea(isActive: deepLinkRouter.requestedTab == .reports)
                        .tabItem {
                            Label("Reports", systemImage: "chart.bar.fill")
                        }
                        .tag(Tab.reports)

                    AIChatView(isEmbeddedInTab: true)
                        .tabItem {
                            Label("AI", systemImage: "sparkles")
                        }
                        .tag(Tab.ai)
                }
                .tint(AppTheme.brandEmerald)

                if shouldShowEmeraldOrb {
                    EmeraldOrbControl(
                        isVisible: shouldShowEmeraldOrb,
                        isInferring: AmbientRuntimeObserver.shared.isLocalInferenceActive,
                        orbVisualSize: orbLayout.orbDiameter,
                        trailingMargin: orbLayout.trailingMargin,
                        bottomClearance: orbLayout.bottomOffsetFromContainerSafeArea,
                        isScrollDimmed: deepLinkRouter.isPrimaryScrollInMotion
                    ) { action in
                        handleOrbAction(action)
                    }
                    .ignoresSafeArea(.keyboard)
                    .transition(.opacity)
                }
            }
            .onPreferenceChange(TabBarSafeAreaBottomPreferenceKey.self) { bottom in
                if bottom > 0 && abs(bottom - innerTabSafeAreaBottom) > 0.5 {
                    innerTabSafeAreaBottom = bottom
                }
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillShowNotification) {
                isKeyboardVisible = true
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillHideNotification) {
                isKeyboardVisible = false
            }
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
        .sheet(
            isPresented: $isPresentingVoiceCapture,
            onDismiss: {
                if let confirmed = stagedSmartDraft {
                    stagedSmartDraft = nil
                    switch confirmed {
                    case .personal(let draft):
                        activeSmartPersonalDraft = draft
                    case .friendLedger(let draft):
                        activeSmartFriendDraft = draft
                    }
                } else if let text = stagedVoiceTranscript {
                    stagedVoiceTranscript = nil
                    deepLinkRouter.presentSmartAdd(SmartAddLaunchRequest(initialText: text))
                }
            }
        ) {
            VoiceCaptureView(
                onProceedDirect: { confirmed in
                    stagedSmartDraft = confirmed
                },
                onProceedToSmartReview: { text in
                    stagedVoiceTranscript = text
                }
            )
        }
        .task {
            BudgetService.scheduleAlertEvaluationIfNeeded(in: modelContext)
            WidgetSnapshotService.scheduleRefresh(in: modelContext)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                WidgetSnapshotService.scheduleRefresh(in: modelContext)
                BudgetService.scheduleAlertEvaluationIfNeeded(in: modelContext)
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

    private var shouldShowEmeraldOrb: Bool {
        deepLinkRouter.requestedTab != .ai
            && !deepLinkRouter.isOrbSuppressed
            && !isKeyboardVisible
            && !appLockController.isLocked
            && !isPresentingVoiceCapture
            && deepLinkRouter.activeQuickAddDraft == nil
            && deepLinkRouter.activeSmartAddRequest == nil
            && activeSmartPersonalDraft == nil
            && activeSmartFriendDraft == nil
            && !deepLinkRouter.isPresentingReceiptScanner
            && activeScannedReceiptDraft == nil
            && !deepLinkRouter.isPresentingAIAssistant
    }

    private func handleOrbAction(_ action: EmeraldOrbAction) {
        switch action {
        case .quickCapture:
            deepLinkRouter.presentQuickAdd(QuickAddDraft())
        case .scanReceipt:
            deepLinkRouter.isPresentingReceiptScanner = true
        case .voiceCapture:
            isPresentingVoiceCapture = true
        case .askAI:
            deepLinkRouter.requestedTab = .ai
        }
    }
}

#Preview {
    MainTabView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
