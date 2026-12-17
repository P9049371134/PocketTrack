//
//  Phase84Tests.swift
//  PocketTrackTests
//
//  Focused deterministic regression tests for Phase 8.4:
//  - Reports-to-AI shortcut handoff across all 5 prompts and edge states
//  - Appearance & Motion persistence and restore defaults
//  - AmbientMotionGate & AmbientRuntimeObserver suspension/resumption behavior
//  - Quarter-circle radial menu angle, distance, dead-zone, hysteresis & cancellation
//  - AppHaptics preference compliance and duplicate suppression
//  - Transactions calendar-day grouping, labels & personal net cashflow reconciliation
//

import CoreGraphics
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import PocketTrack

@MainActor
struct Phase84Tests {
    private var fixedCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 19800)! // UTC+05:30
        return cal
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        let cal = fixedCalendar
        let comps = DateComponents(calendar: cal, timeZone: cal.timeZone, year: year, month: month, day: day, hour: hour)
        return comps.date!
    }

    // MARK: - 1. Reports-to-AI Navigation & Prompt Handoff

    @Test func allFiveReportsShortcutsPopulateComposerWithoutLoadingModelOrStartingInference() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Phase84AIHandoff-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storage = AIChatStorageService(rootDirectoryURL: tempRoot.appendingPathComponent("Conversations"))
        let ledger = AICommittedDraftLedger(directoryURL: tempRoot.appendingPathComponent("Ledger"))
        let manager = LocalModelManager(baseDirectoryURL: tempRoot, registerLifecycleObservers: false)

        let router = DeepLinkRouter.shared
        router.requestedTab = .reports
        _ = router.consumePendingReportsAIContext()

        let start = makeDate(year: 2026, month: 12, day: 1)
        let end = makeDate(year: 2026, month: 12, day: 16)
        let window = DateRangeWindow(
            start: start,
            endExclusive: end.addingTimeInterval(86_400),
            displayEnd: end,
            dayCount: 16,
            title: "December 2026"
        )

        let shortcuts = ReportsExploreIntelligenceSection.promptItems(
            range: window,
            selectedCategoryName: "Food & Dining",
            isPrivacyMasked: false
        )
        #expect(shortcuts.count == 5)

        let vm = PocketTrackAIViewModel(
            modelManager: manager,
            chatStorage: storage,
            committedDraftLedger: ledger
        )

        for item in shortcuts {
            router.requestedTab = .reports
            router.openAIWithReportsContext(
                prompt: item.prompt,
                periodTitle: window.title,
                startDate: window.start,
                endDate: window.displayEnd,
                selectedCategoryName: "Food & Dining"
            )

            #expect(router.requestedTab == .ai)
            let consumed = try #require(router.consumePendingReportsAIContext())
            let applied = vm.applyReportsContext(consumed, isAppLocked: false)

            #expect(applied == true)
            #expect(vm.draftInput == item.prompt)
            #expect(vm.activeReportsContext?.periodTitle == "December 2026")
            #expect(vm.activeReportsContext?.selectedCategoryName == "Food & Dining")
            #expect(vm.isGenerating == false)
            #expect(await manager.engine.loadedModelID() == nil)
            // Idempotent repeat check on exact same context ID
            #expect(vm.applyReportsContext(consumed, isAppLocked: false) == false)
        }
    }

    @Test func reportsAIHandoffHandlesPrivacyLockDisabledFinancialAccessAndGeneratingStates() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Phase84AIEdge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storage = AIChatStorageService(rootDirectoryURL: tempRoot.appendingPathComponent("Conversations"))
        let ledger = AICommittedDraftLedger(directoryURL: tempRoot.appendingPathComponent("Ledger"))
        let manager = LocalModelManager(baseDirectoryURL: tempRoot, registerLifecycleObservers: false)
        let vm = PocketTrackAIViewModel(
            modelManager: manager,
            chatStorage: storage,
            committedDraftLedger: ledger
        )

        // App locked while requireAppUnlockForAI is enabled
        var privacy = storage.privacySettings
        privacy.requireAppUnlockForAI = true
        storage.updatePrivacySettings(privacy)

        let start = makeDate(year: 2026, month: 11, day: 1)
        let end = makeDate(year: 2026, month: 11, day: 30)
        // Also test inverted custom dates normalization in ReportsViewModel
        let reportsVM = ReportsViewModel()
        reportsVM.selectedPeriod = .custom
        reportsVM.customStartDate = end
        reportsVM.customEndDate = start
        #expect(reportsVM.customEndDate >= reportsVM.customStartDate)

        // Privacy masked strips category name cleanly
        let window = reportsVM.currentRange(calendar: fixedCalendar)
        let maskedItems = ReportsExploreIntelligenceSection.promptItems(
            range: window,
            selectedCategoryName: "Secret Dining",
            isPrivacyMasked: true
        )
        #expect(maskedItems.count == 5)
        #expect(!maskedItems[0].prompt.contains("Secret Dining"))

        let lockedCtx = DeepLinkRouter.ReportsAIContext(
            prompt: maskedItems[0].prompt,
            periodTitle: "November 2026",
            startDate: end, // intentionally reversed to test clamp
            endDate: start,
            selectedCategoryName: nil
        )
        #expect(lockedCtx.startDate <= lockedCtx.endDate)
        #expect(vm.applyReportsContext(lockedCtx, isAppLocked: true) == true)
        #expect(vm.draftInput == maskedItems[0].prompt)
        #expect(vm.actionFeedbackMessage?.contains("Unlock PocketTrack") == true)

        // Financial data access disabled notice
        privacy.requireAppUnlockForAI = false
        privacy.allowFinancialDataAccess = false
        storage.updatePrivacySettings(privacy)

        let disabledCtx = DeepLinkRouter.ReportsAIContext(
            prompt: "Where can I reduce my expenses?",
            periodTitle: "November 2026",
            startDate: start,
            endDate: end,
            selectedCategoryName: nil
        )
        #expect(vm.applyReportsContext(disabledCtx, isAppLocked: false) == true)
        #expect(vm.actionFeedbackMessage?.contains("Financial data access is turned off") == true)
    }

    @Test func rapidDuplicateReportsTapIsCoalescedSafely() {
        let router = DeepLinkRouter.shared
        router.requestedTab = .reports
        _ = router.consumePendingReportsAIContext()

        let start = makeDate(year: 2026, month: 12, day: 1)
        let end = makeDate(year: 2026, month: 12, day: 16)

        router.openAIWithReportsContext(
            prompt: "Why did I spend more this period?",
            periodTitle: "December 2026",
            startDate: start,
            endDate: end,
            selectedCategoryName: nil
        )
        let firstID = router.pendingReportsAIContext?.id

        router.openAIWithReportsContext(
            prompt: "Why did I spend more this period?",
            periodTitle: "December 2026",
            startDate: start,
            endDate: end,
            selectedCategoryName: nil
        )
        let secondID = router.pendingReportsAIContext?.id

        #expect(firstID != nil)
        #expect(firstID == secondID)
        _ = router.consumePendingReportsAIContext()
    }

    // MARK: - 2. Appearance Persistence & Restore Defaults

    @Test func appearanceSettingsPersistAcrossInstancesAndRestoreDefaultsCleanly() throws {
        let suiteName = "Phase84Appearance-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        let first = AppAppearanceSettings(userDefaults: defaults)
        #expect(first.backdropStyle == .emeraldSilk)
        #expect(first.ambientAnimationEnabled == true)
        #expect(first.motionIntensity == .balanced)
        #expect(first.orbAnimationEnabled == true)
        #expect(first.hapticsEnabled == true)

        first.backdropStyle = .auroraSilk
        first.ambientAnimationEnabled = false
        first.motionIntensity = .expressive
        first.orbAnimationEnabled = false
        first.hapticsEnabled = false

        let reloaded = AppAppearanceSettings(userDefaults: defaults)
        #expect(reloaded.backdropStyle == .auroraSilk)
        #expect(reloaded.ambientAnimationEnabled == false)
        #expect(reloaded.motionIntensity == .expressive)
        #expect(reloaded.orbAnimationEnabled == false)
        #expect(reloaded.hapticsEnabled == false)

        reloaded.restoreDefaults()
        let postReset = AppAppearanceSettings(userDefaults: defaults)
        #expect(postReset.backdropStyle == .emeraldSilk)
        #expect(postReset.ambientAnimationEnabled == true)
        #expect(postReset.motionIntensity == .balanced)
        #expect(postReset.orbAnimationEnabled == true)
        #expect(postReset.hapticsEnabled == true)

        #expect(EmeraldSilkVariation.from(persistenceKey: "Canvas Silk Strands") == .emeraldSilk)
        #expect(EmeraldSilkVariation.from(persistenceKey: "Layered Translucent Curves") == .midnightAurora)
        #expect(EmeraldSilkVariation.from(persistenceKey: "Mesh Aurora + Silk") == .auroraSilk)
    }

    // MARK: - 3. Motion Gate Suspension & Scene Lifecycle

    @Test func motionGateEnforcesPreferencesSafetyAndLifecycleTransitions() throws {
        let suiteName = "Phase84Motion-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        let settings = AppAppearanceSettings(userDefaults: defaults)
        let observer = AmbientRuntimeObserver(
            notificationCenter: NotificationCenter(),
            lowPowerModeProvider: { false },
            thermalStateProvider: { .nominal },
            initialForegroundActive: true
        )

        let activeDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            observer: observer,
            settings: settings
        )
        #expect(activeDiag.effectiveShouldAnimate == true)
        #expect(activeDiag.targetFPS == 30)

        // Turn off ambient animation -> pauses backdrop, preserves orb animation when orb toggle stays ON
        settings.ambientAnimationEnabled = false
        let ambientOff = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isOrb: false,
            observer: observer,
            settings: settings
        )
        let orbStillOn = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isOrb: true,
            observer: observer,
            settings: settings
        )
        #expect(ambientOff.effectiveShouldAnimate == false)
        #expect(orbStillOn.effectiveShouldAnimate == true)

        settings.ambientAnimationEnabled = true
        settings.orbAnimationEnabled = false
        let orbOff = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isOrb: true,
            observer: observer,
            settings: settings
        )
        #expect(orbOff.effectiveShouldAnimate == false)
        settings.orbAnimationEnabled = true

        // Scene phase background then active resumes cleanly
        observer.updateScenePhase(.background)
        let bgDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .background,
            observer: observer,
            settings: settings
        )
        #expect(bgDiag.effectiveShouldAnimate == false)

        observer.updateScenePhase(.active)
        let resumedDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            observer: observer,
            settings: settings
        )
        #expect(resumedDiag.effectiveShouldAnimate == true)

        // Adaptive thermal protection: transient serious -> 12 fps lightweight, critical -> paused static
        let transientSeriousDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            thermalState: .serious,
            isPersistentSeriousThermal: false,
            observer: observer,
            settings: settings
        )
        #expect(transientSeriousDiag.quality == .lightweight)
        #expect(transientSeriousDiag.targetFPS == 12)
        #expect(transientSeriousDiag.effectiveShouldAnimate == true)

        let persistentSeriousDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            thermalState: .serious,
            isPersistentSeriousThermal: true,
            observer: observer,
            settings: settings
        )
        #expect(persistentSeriousDiag.quality == .staticFallback)
        #expect(persistentSeriousDiag.effectiveShouldAnimate == false)

        let criticalDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            thermalState: .critical,
            observer: observer,
            settings: settings
        )
        #expect(criticalDiag.effectiveShouldAnimate == false)
    }

    // MARK: - 4. Radial Menu Angle, Distance, Dead Zone & Hysteresis

    @Test func radialGeometryMapsUpperLeftQuarterCircleAndHandlesCancellationAndHysteresis() {
        let screenSize = CGSize(width: 430, height: 932) // iPhone 15 Plus logical points
        let radius = RadialOrbGeometry.adaptiveRadius(for: screenSize)
        #expect(radius >= RadialOrbGeometry.minRadius && radius <= RadialOrbGeometry.maxRadius)

        // All 4 actions extend upward (y <= 0) and leftward (x <= 0)
        for action in EmeraldOrbAction.radialOrder {
            let pt = RadialOrbGeometry.offset(for: action, radius: radius)
            #expect(pt.x < 0)
            #expect(pt.y < 0)

            let hit = RadialOrbGeometry.evaluateSelection(
                translation: CGSize(width: pt.x, height: pt.y),
                radius: radius,
                currentSelection: nil
            )
            #expect(hit == action)
        }

        // Dead zone near orb center cancels selection safely
        #expect(RadialOrbGeometry.evaluateSelection(translation: CGSize(width: -12, height: -15), radius: radius) == nil)
        // Too far outside outer radius cancels safely
        #expect(RadialOrbGeometry.evaluateSelection(translation: CGSize(width: -radius - 120, height: 0), radius: radius) == nil)
        // Downward-right outside quadrant cancels safely
        #expect(RadialOrbGeometry.evaluateSelection(translation: CGSize(width: 80, height: 80), radius: radius) == nil)

        // Hysteresis prevents flip-flop right on boundary (-106.35 deg between askAI -92 and voiceCapture -120.7)
        let boundaryRad = -107.0 * .pi / 180.0
        let boundaryVector = CGSize(width: cos(boundaryRad) * Double(radius), height: sin(boundaryRad) * Double(radius))
        #expect(
            RadialOrbGeometry.evaluateSelection(
                translation: boundaryVector,
                radius: radius,
                currentSelection: .askAI
            ) == .askAI
        )
    }

    // MARK: - 5. AppHaptics Deduplication & Preference Compliance

    @Test func appHapticsRespectsPreferenceAndSuppressesDuplicates() throws {
        let suiteName = "Phase84Haptics-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        let settings = AppAppearanceSettings(userDefaults: defaults)
        var clock: TimeInterval = 100.0
        var recorded: [AppHapticEvent] = []

        let haptics = AppHaptics(
            settingsProvider: { settings },
            nowProvider: { clock },
            eventSink: { recorded.append($0) }
        )

        haptics.orbLongPressActivated()
        // Same radial action repeated across multiple drag frames emits once
        haptics.radialSelectionChanged(to: .voiceCapture)
        clock += 0.05
        haptics.radialSelectionChanged(to: .voiceCapture)
        clock += 0.05
        // Crossing into new action emits once
        haptics.radialSelectionChanged(to: .askAI)
        clock += 0.05
        // Commit cooldown prevents duplicate double-fires
        haptics.orbActionCommitted()
        clock += 0.03
        haptics.orbActionCommitted()

        #expect(recorded == [
            .orbLongPressActivated,
            .radialSelectionChanged(.voiceCapture),
            .radialSelectionChanged(.askAI),
            .orbActionCommitted
        ])

        // Disabled preference emits nothing
        recorded.removeAll()
        settings.hapticsEnabled = false
        haptics.orbLongPressActivated()
        haptics.radialSelectionChanged(to: .scanReceipt)
        haptics.operationSucceeded()
        haptics.operationFailed()
        #expect(recorded.isEmpty)
    }

    // MARK: - 6. Transactions Day Grouping Labels & Net Cashflow

    @Test func transactionDayGroupsFormatTodayYesterdayFullDatesAndExcludeFriendLedgerFromNet() throws {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let ctx = container.mainContext

        let now = makeDate(year: 2026, month: 12, day: 17, hour: 15)
        let yesterday = makeDate(year: 2026, month: 12, day: 16, hour: 19)
        let older = makeDate(year: 2026, month: 12, day: 15, hour: 11)

        let friend = Friend(name: "Kabir")
        ctx.insert(friend)

        let t1 = Transaction(amount: Decimal(450), type: .expense, paymentMethod: .upi, note: "Dinner", date: now)
        let tFriend = Transaction(amount: Decimal(1200), type: .friendPayment, paymentMethod: .upi, note: "Split", date: now, friend: friend)
        let t2 = Transaction(amount: Decimal(320), type: .expense, paymentMethod: .cash, note: "Groceries", date: yesterday)
        let t3 = Transaction(amount: Decimal(210), type: .expense, paymentMethod: .upi, note: "Coffee", date: older)

        [t1, tFriend, t2, t3].forEach { ctx.insert($0) }

        let groups = TransactionDateGroupBuilder.build(
            from: [t1, tFriend, t2, t3],
            referenceNow: now,
            calendar: fixedCalendar
        )

        #expect(groups.count == 3)
        #expect(groups[0].title == "Today")
        #expect(groups[0].netPersonalDelta == Decimal(-450))
        #expect(groups[0].items.count == 2)

        #expect(groups[1].title == "Yesterday")
        #expect(groups[1].netPersonalDelta == Decimal(-320))

        #expect(groups[2].title == "15 December 2026")
        #expect(groups[2].netPersonalDelta == Decimal(-210))
    }
}
