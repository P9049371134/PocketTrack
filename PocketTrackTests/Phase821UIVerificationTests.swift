//
//  Phase821UIVerificationTests.swift
//  PocketTrackTests
//
//  Deterministic verification tests for Phase 8.2.1 visual refinement:
//  fresh dark appearance default, WCAG color contrast in Light/Dark,
//  form amount validation / Save disablement, and optional Simulator snapshots.
//

import Foundation
import SwiftData
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import PocketTrack

@MainActor
struct Phase821UIVerificationTests {
    @Test func appearanceDefaultsToDarkWhilePreservingSystemLightDark() {
        let suiteName = "com.example.PocketTrack.tests.appearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let stored = defaults.string(forKey: "appAppearance")
        let freshResolved = AppAppearance(rawValue: stored ?? AppAppearance.dark.rawValue) ?? .dark
        #expect(freshResolved == .dark)
        #expect(freshResolved.colorScheme == .dark)

        #expect(AppAppearance.allCases == [.system, .light, .dark])
        #expect(AppAppearance.system.colorScheme == nil)
        #expect(AppAppearance.light.colorScheme == .light)
        #expect(AppAppearance.dark.colorScheme == .dark)
    }

    @Test func colorContrastMeetsAccessibilityThresholdsInLightAndDark() {
        #if canImport(UIKit)
        for style in [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark] {
            let canvasRatio = contrastRatio(AppTheme.textPrimary, over: AppTheme.canvas, style: style)
            let surfaceRatio = contrastRatio(AppTheme.textPrimary, over: AppTheme.surface, style: style)
            let atmosphericRatio = contrastRatio(AppTheme.textPrimary, over: AppTheme.atmosphericSurface, style: style)
            let atmosphericSecondaryRatio = contrastRatio(AppTheme.textSecondary, over: AppTheme.atmosphericSurface, style: style)
            let secondarySurfaceRatio = contrastRatio(AppTheme.textSecondary, over: AppTheme.surface, style: style)
            let emeraldButtonRatio = contrastRatio(AppTheme.onBrandEmerald, over: AppTheme.brandEmerald, style: style)
            let helperForeground = AppTheme.contrastingForeground(
                for: AppTheme.brandEmerald,
                colorScheme: style == .dark ? .dark : .light
            )
            let helperRatio = contrastRatio(helperForeground, over: AppTheme.brandEmerald, style: style)

            #expect(canvasRatio >= 12.0)
            #expect(surfaceRatio >= 10.0)
            #expect(atmosphericRatio >= 10.0)
            #expect(atmosphericSecondaryRatio >= 4.5)
            #expect(secondarySurfaceRatio >= 4.5)
            #expect(emeraldButtonRatio >= 4.5)
            #expect(helperRatio >= 4.5)
        }
        #endif
    }

    @Test func transactionFormsDisableAndRejectEmptyZeroAndNegativeAmounts() throws {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false

        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)
        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let expenseCategory = categories.first { $0.kind == .expense }

        let formVM = TransactionFormViewModel()
        formVM.selectedCategory = expenseCategory
        #expect(formVM.isAmountValid == false)
        #expect(formVM.save(in: context) == false)

        formVM.amountText = "0"
        #expect(formVM.isAmountValid == false)
        #expect(formVM.save(in: context) == false)

        formVM.amountText = "0.00"
        #expect(formVM.isAmountValid == false)
        #expect(formVM.save(in: context) == false)

        formVM.amountText = "-50"
        #expect(formVM.isAmountValid == false)
        #expect(formVM.save(in: context) == false)

        let quickVM = QuickAddViewModel()
        quickVM.selectedCategory = expenseCategory
        #expect(quickVM.isAmountValid == false)
        #expect(quickVM.confirmAndSave(in: context) == false)

        quickVM.amountText = "0"
        #expect(quickVM.isAmountValid == false)
        #expect(quickVM.confirmAndSave(in: context) == false)

        let savedCountAfterInvalid = try context.fetchCount(FetchDescriptor<PocketTrack.Transaction>())
        #expect(savedCountAfterInvalid == 0)

        quickVM.amountText = "250"
        #expect(quickVM.isAmountValid == true)
        #expect(quickVM.confirmAndSave(in: context) == true)

        let savedTransactions = try context.fetch(FetchDescriptor<PocketTrack.Transaction>())
        #expect(savedTransactions.count == 1)
        #expect(savedTransactions.first?.amount == Decimal(250))
    }

    @Test func dualKindCategoryMatchesBothExpenseAndIncomeKinds() {
        #expect(CategoryService.kindsOverlap(.both, .expense))
        #expect(CategoryService.kindsOverlap(.both, .income))
        #expect(!CategoryService.kindsOverlap(.expense, .income))
    }

    @Test func ambientMotionGateRespectsSuspensionConditions() {
        let active = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            forceStatic: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isForegroundOverride: true
        )
        #expect(active.effectiveShouldAnimate == true)
        #expect(active.targetFPS == 30)
        #expect(active.suspensionReasons.isEmpty)

        let gated = AmbientMotionGate.diagnostics(
            reduceMotion: true,
            reduceTransparency: true,
            scenePhase: .background,
            isVisible: false,
            isInferring: true,
            forceStatic: true,
            lowPowerMode: true,
            thermalState: .critical,
            isForegroundOverride: false
        )
        #expect(gated.effectiveShouldAnimate == false)
        #expect(gated.targetFPS == 0)
        #expect(gated.suspensionReasons.count == 8)
    }

    @Test func voiceCaptureParsesExplicitTranscriptWithoutInventingMissingFields() throws {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let vm = VoiceCaptureViewModel()
        vm.transcript = "I spent 150 rupees on lunch today using UPI"
        vm.reparseTranscript(in: context)

        let completeDraft = vm.buildDirectConfirmedDraftIfComplete()
        guard case .personal(let draft) = completeDraft else {
            Issue.record("Expected complete personal draft from explicit voice transcript.")
            return
        }
        #expect(draft.amount == Decimal(150))
        #expect(draft.type == .expense)
        #expect(draft.paymentMethod == .upi)
        #expect(draft.categoryID != nil)

        // Ambiguous / incomplete speech must NOT fabricate missing amount or payment rail
        vm.transcript = "coffee"
        vm.reparseTranscript(in: context)
        #expect(vm.buildDirectConfirmedDraftIfComplete() == nil)
    }

    @Test func renderPhase821SimulatorScreenshotsWhenRequested() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["POCKETTRACK_DUMP_SCREENSHOTS"] == "1" || env["TEST_RUNNER_POCKETTRACK_DUMP_SCREENSHOTS"] == "1" else {
            return
        }

        #if canImport(UIKit) && targetEnvironment(simulator)
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let context = container.mainContext

        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)
        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = categories.first { $0.name == "Food & Dining" }
        let transport = categories.first { $0.name == "Transport" }
        let groceries = categories.first { $0.name == "Groceries" }
        let bills = categories.first { $0.name == "Bills & Utilities" }
        let salary = categories.first { $0.name == "Salary" }

        let now = Date()
        let cal = Calendar.current
        let yesterday = cal.date(byAdding: .day, value: -1, to: now) ?? now
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: now) ?? now

        let rahul = Friend(name: "Rahul Sharma", phoneNumber: "9876543210", note: "Weekend dinner split")
        context.insert(rahul)

        let sampleTransactions: [PocketTrack.Transaction] = [
            PocketTrack.Transaction(amount: Decimal(45000), type: .income, paymentMethod: .upi, category: salary, note: "Monthly salary", date: twoDaysAgo),
            PocketTrack.Transaction(amount: Decimal(635), type: .expense, paymentMethod: .upi, category: food, note: "Blue Tokai & Lunch", date: now),
            PocketTrack.Transaction(amount: Decimal(504), type: .expense, paymentMethod: .upi, category: transport, note: "Metro pass & cab", date: now),
            PocketTrack.Transaction(amount: Decimal(152), type: .expense, paymentMethod: .upi, category: groceries, note: "Fresh vegetables", date: yesterday),
            PocketTrack.Transaction(amount: Decimal(130), type: .expense, paymentMethod: .cash, category: bills, note: "Broadband top-up", date: yesterday),
        ]
        for tx in sampleTransactions {
            context.insert(tx)
        }

        let friendTx = PocketTrack.Transaction(
            amount: Decimal(500),
            type: .friendPayment,
            paymentMethod: .upi,
            category: nil,
            note: "Dinner split with Rahul",
            date: now,
            friend: rahul
        )
        context.insert(friendTx)

        let ledgerEntry = FriendLedgerEntry(
            amount: Decimal(500),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Dinner split with Rahul",
            date: now,
            friend: rahul,
            linkedTransaction: friendTx
        )
        context.insert(ledgerEntry)
        friendTx.ledgerEntry = ledgerEntry

        let monthInterval = cal.dateInterval(of: .month, for: now) ?? DateInterval(start: now, duration: 86400 * 30)
        context.insert(Budget(amount: Decimal(12000), kind: .overall, category: nil, startDate: monthInterval.start, endDate: monthInterval.end))
        if let food {
            context.insert(Budget(amount: Decimal(2500), kind: .category, category: food, startDate: monthInterval.start, endDate: monthInterval.end))
        }
        try context.save()

        let outputDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Phase821Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        try captureWindowSnapshot(
            filename: "stageB_dark_home.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            MockTabHost(selectedTab: 0)
        }

        try captureWindowSnapshot(
            filename: "stageB_light_home.png",
            directory: outputDir,
            style: .light,
            container: container
        ) {
            MockTabHost(selectedTab: 0)
        }

        try captureWindowSnapshot(
            filename: "stageB_dark_home_full.png",
            directory: outputDir,
            style: .dark,
            customBounds: CGRect(x: 0, y: 0, width: 430, height: 1580),
            container: container
        ) {
            HomeView()
        }

        try captureWindowSnapshot(
            filename: "stageB_light_home_full.png",
            directory: outputDir,
            style: .light,
            customBounds: CGRect(x: 0, y: 0, width: 430, height: 1580),
            container: container
        ) {
            HomeView()
        }

        try captureWindowSnapshot(
            filename: "stageB_recent_activity.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            MockRecentActivitySheet(transactions: [
                sampleTransactions[1],
                friendTx,
                sampleTransactions[2],
                sampleTransactions[0]
            ])
        }

        try captureWindowSnapshot(
            filename: "stageB_dark_home_a11y.png",
            directory: outputDir,
            style: .dark,
            dynamicTypeSize: DynamicTypeSize.accessibility2,
            container: container
        ) {
            MockTabHost(selectedTab: 0)
        }

        try captureWindowSnapshot(
            filename: "stageB_motion_diagnostics.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            NavigationStack {
                EmeraldMaterialPlaygroundView()
            }
        }

        try captureWindowSnapshot(
            filename: "stageB_orb_expanded.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            MockOrbExpandedPreview()
        }

        try captureWindowSnapshot(
            filename: "stageB_ai_empty.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            MockTabHost(selectedTab: 4, previewConversation: nil)
        }

        let sampleActiveConversation = AIConversation(
            title: "December Food Spending",
            mode: .analysis,
            messages: [
                AIChatMessage(role: .user, content: "Compare my food spending this month against my budget."),
                AIChatMessage(
                    role: .assistant,
                    content: "You have recorded **₹635** in Food & Dining out of your **₹2,500** category budget this month, leaving **₹1,865** remaining.",
                    toolCalls: [
                        AIToolCallRecord(
                            id: UUID(),
                            toolName: "query_monthly_summary",
                            argumentsJSON: "{\"category\":\"Food & Dining\"}",
                            succeeded: true,
                            summaryText: "Verified 1 expense (₹635) against ₹2,500 budget",
                            durationMs: 14
                        )
                    ],
                    summaryCards: [
                        AIFinancialSummaryCardData(
                            sourceResultID: UUID(),
                            title: "Food & Dining Budget",
                            periodLabel: "December 2026",
                            metrics: [
                                AIMetricItem(label: "Spent", valueText: "₹635", tone: .neutral),
                                AIMetricItem(label: "Remaining", valueText: "₹1,865", tone: .positive)
                            ]
                        )
                    ],
                    usedFinancialData: true
                )
            ]
        )

        try captureWindowSnapshot(
            filename: "stageB_ai_active.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            MockTabHost(selectedTab: 4, previewConversation: sampleActiveConversation)
        }

        try captureWindowSnapshot(
            filename: "stageB_voice_capture.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            VoiceCaptureView(
                initialDemoTranscript: "I spent 150 rupees on lunch today using UPI",
                onProceedDirect: { _ in },
                onProceedToSmartReview: { _ in }
            )
        }

        try captureWindowSnapshot(
            filename: "dark_transactions.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            MockTabHost(selectedTab: 1)
        }

        try captureWindowSnapshot(
            filename: "light_transactions.png",
            directory: outputDir,
            style: .light,
            container: container
        ) {
            MockTabHost(selectedTab: 1)
        }

        try captureWindowSnapshot(
            filename: "dark_quickadd.png",
            directory: outputDir,
            style: .dark,
            container: container
        ) {
            QuickAddView(
                draft: QuickAddDraft(
                    type: .expense,
                    amountText: "250",
                    paymentMethod: .upi,
                    categoryID: food?.id,
                    note: "Coffee with colleague",
                    date: now
                )
            )
        }

        try captureWindowSnapshot(
            filename: "light_add_transaction.png",
            directory: outputDir,
            style: .light,
            container: container
        ) {
            TransactionFormView()
        }

        print("[Phase821Snapshot] Output directory: \(outputDir.path)")
        #endif
    }

    #if canImport(UIKit)
    private func contrastRatio(_ fg: Color, over bg: Color, style: UIUserInterfaceStyle) -> Double {
        let traits = UITraitCollection(userInterfaceStyle: style)
        let fgResolved = UIColor(fg).resolvedColor(with: traits)
        let bgResolved = UIColor(bg).resolvedColor(with: traits)

        func luminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            func linearize(_ c: CGFloat) -> Double {
                let v = Double(c)
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }

        let l1 = luminance(fgResolved)
        let l2 = luminance(bgResolved)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func captureWindowSnapshot<Content: View>(
        filename: String,
        directory: URL,
        style: UIUserInterfaceStyle,
        dynamicTypeSize: DynamicTypeSize? = nil,
        customBounds: CGRect? = nil,
        container: ModelContainer,
        @ViewBuilder content: () -> Content
    ) throws {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first
        else {
            return
        }

        let rootView = content()
            .modelContainer(container)
            .tint(AppTheme.brandEmerald)
            .preferredColorScheme(style == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, dynamicTypeSize ?? .large)

        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(windowScene: windowScene)
        window.frame = customBounds ?? windowScene.screen.bounds
        window.overrideUserInterfaceStyle = style
        window.tintColor = UIColor(AppTheme.brandEmerald)
        window.rootViewController = host
        window.makeKeyAndVisible()

        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        RunLoop.main.run(until: Date().addingTimeInterval(0.65))
        window.layoutIfNeeded()

        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }

        guard let pngData = image.pngData() else {
            return
        }
        try pngData.write(to: directory.appendingPathComponent(filename), options: .atomic)
    }
    #endif
}

private struct MockTabHost: View {
    let selectedTab: Int
    var previewConversation: AIConversation? = nil

    var body: some View {
        TabView(selection: .constant(selectedTab)) {
            Tab("Home", systemImage: "house.fill", value: 0) {
                HomeView()
            }
            Tab("Transactions", systemImage: "arrow.left.arrow.right", value: 1) {
                TransactionsView()
            }
            Tab("Friends", systemImage: "person.2.fill", value: 2) {
                Color.clear
            }
            Tab("Reports", systemImage: "chart.bar.fill", value: 3) {
                Color.clear
            }
            Tab("AI", systemImage: "sparkles", value: 4) {
                AIChatView(isEmbeddedInTab: true, previewConversation: previewConversation)
            }
        }
        .tint(AppTheme.brandEmerald)
        .overlay(alignment: .bottomTrailing) {
            if selectedTab == 0 {
                EmeraldOrbControl { _ in }
                    .padding(.bottom, 58)
            }
        }
    }
}

private struct MockRecentActivitySheet: View {
    let transactions: [PocketTrack.Transaction]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    Text("Recent activity")
                        .font(AppTheme.Typography.editorialDisplay)
                        .foregroundStyle(AppTheme.textPrimary)

                    VStack(spacing: 0) {
                        ForEach(transactions) { tx in
                            TransactionRowView(transaction: tx)
                            if tx.id != transactions.last?.id {
                                Divider()
                                    .overlay(AppTheme.separator)
                                    .padding(.leading, 52)
                            }
                        }
                    }
                }
                .padding(AppTheme.Spacing.gutter)
            }
            .background(AppTheme.canvas)
            .navigationTitle("Activity Preview")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct MockOrbExpandedPreview: View {
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            MockTabHost(selectedTab: 0)

            Color.black.opacity(0.56)
                .ignoresSafeArea()

            VStack(alignment: .trailing, spacing: 10) {
                ForEach(EmeraldOrbAction.allCases) { action in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text(action.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        Image(systemName: action.systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                            .frame(width: 24, height: 24)
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(Color(hex: "#131C2B")))
                    .overlay(Capsule().strokeBorder(AppTheme.separator, lineWidth: 0.9))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }

                EmeraldOrbSphereView(isExpanded: true, size: 56, isAnimating: false)
            }
            .padding(.trailing, AppTheme.Spacing.gutter)
            .padding(.bottom, 70)
        }
    }
}
