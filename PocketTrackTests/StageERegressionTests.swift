//
//  StageERegressionTests.swift
//  PocketTrackTests
//
//  Focused deterministic regression tests for Phase 8.3 Stage E1:
//  - App lock / background security suspension terminates Voice Capture & AI dictation
//  - AmbientMotionGate suspension invariants (visibility, AI inference, Reduce Motion/Transparency, power, thermal)
//  - Month-scoped transaction pre-filter reconciles 1:1 with full-history financial summaries & budgets
//  - AppLockController failure/cancel safety and app-switcher protection defaults
//

import AVFAudio
import Foundation
@preconcurrency import Speech
import SwiftData
import SwiftUI
import Testing
@testable import PocketTrack

typealias StageECategory = PocketTrack.Category

// MARK: - Stage E1 Audio Test Doubles

private actor StageEMockAudioSessionBackend: VoiceAudioSessionBackend {
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0
    private(set) var isActive = false

    func configureRecordCategory() async throws {}

    func activateSession() async throws {
        activateCount += 1
        isActive = true
    }

    func deactivateSession() async throws {
        deactivateCount += 1
        isActive = false
    }
}

@MainActor
private final class StageEMockPipelineDriver: VoiceCapturePipelineDriver {
    var permissionResult: VoiceSpeechPermissionResult = .authorized
    var isRunning = false
    var stopCount = 0

    func checkAvailabilityAndRequestPermissions(localeIdentifier: String) async -> (SFSpeechRecognizer?, VoiceSpeechPermissionResult) {
        (nil, permissionResult)
    }

    func startCapture(
        recognizer: SFSpeechRecognizer?,
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) throws {
        isRunning = true
    }

    func stopCapture() {
        if isRunning {
            isRunning = false
            stopCount += 1
        }
    }
}

nonisolated private final class StageEMockPreferencesStore: AppLockPreferencesStoring {
    var storage: [String: Any] = [:]

    func bool(forKey defaultName: String) -> Bool {
        (storage[defaultName] as? Bool) ?? false
    }

    func integer(forKey defaultName: String) -> Int {
        (storage[defaultName] as? Int) ?? 0
    }

    func object(forKey defaultName: String) -> Any? {
        storage[defaultName]
    }

    func set(_ value: Bool, forKey defaultName: String) {
        storage[defaultName] = value
    }

    func set(_ value: Int, forKey defaultName: String) {
        storage[defaultName] = value
    }
}

@MainActor
private final class StageEMockBiometricAuthenticator: BiometricAuthenticating {
    let fixedOutcome: BiometricAuthOutcome
    let fixedAvailability: AppLockAvailability

    init(fixedOutcome: BiometricAuthOutcome, fixedAvailability: AppLockAvailability) {
        self.fixedOutcome = fixedOutcome
        self.fixedAvailability = fixedAvailability
    }

    func availability() -> AppLockAvailability {
        fixedAvailability
    }

    func authenticate(reason: String) async -> BiometricAuthOutcome {
        fixedOutcome
    }
}

@MainActor
struct StageERegressionTests {
    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    // MARK: - 1. Security & Background Audio Suspension

    @Test func suspendingMicrophoneOwnershipOnAppLockStopsBothVoiceCaptureAndAIDictation() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        let backend = StageEMockAudioSessionBackend()
        let coordinator = VoiceAudioSessionCoordinator(backend: backend)
        let ownership = MicrophoneOwnershipController()

        let voiceDriver = StageEMockPipelineDriver()
        let voiceVM = VoiceCaptureViewModel(
            audioSessionCoordinator: coordinator,
            pipelineDriver: voiceDriver,
            ownershipController: ownership,
            notificationCenter: NotificationCenter()
        )

        await voiceVM.startListening(in: context)
        #expect(voiceVM.phase == .listening)
        #expect(voiceDriver.isRunning == true)
        #expect(ownership.activeClient == .voiceCapture)

        // Simulate app lock activating while Voice Capture is listening
        ownership.suspendForSecurityOrBackground(coordinator: coordinator)
        try await Task.sleep(for: .milliseconds(30))

        #expect(voiceDriver.isRunning == false)
        #expect(voiceVM.phase == .idle)
        #expect(ownership.activeClient == nil)
        #expect(await backend.isActive == false)

        // Now verify AI dictation is also suspended cleanly on lock/background
        let dictationDriver = StageEMockPipelineDriver()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StageELockMic-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let ledger = AICommittedDraftLedger(directoryURL: root.appendingPathComponent("CommittedActions"))
        let manager = LocalModelManager(baseDirectoryURL: root, registerLifecycleObservers: false)
        let aiVM = PocketTrackAIViewModel(
            modelManager: manager,
            chatStorage: storage,
            committedDraftLedger: ledger,
            audioSessionCoordinator: coordinator,
            dictationDriver: dictationDriver,
            ownershipController: ownership,
            notificationCenter: NotificationCenter()
        )

        await aiVM.startOnDeviceDictation()
        #expect(aiVM.isDictating == true)
        #expect(dictationDriver.isRunning == true)
        #expect(ownership.activeClient == .aiDictation)

        ownership.suspendForSecurityOrBackground(coordinator: coordinator)
        try await Task.sleep(for: .milliseconds(30))

        #expect(aiVM.isDictating == false)
        #expect(dictationDriver.isRunning == false)
        #expect(ownership.activeClient == nil)
        #expect(await backend.isActive == false)
    }

    // MARK: - 2. Ambient Motion Gate Safety & FPS Bounds

    @Test func ambientMotionGateEnforcesVisibilityInferenceThermalPowerAndAccessibility() {
        let normal = AmbientMotionGate.diagnostics(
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
        #expect(normal.effectiveShouldAnimate == true)
        #expect(normal.targetFPS == 30)

        let offscreen = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: false,
            isInferring: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isForegroundOverride: true
        )
        #expect(offscreen.effectiveShouldAnimate == false)
        #expect(offscreen.targetFPS == 0)

        let inferring = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: true,
            lowPowerMode: false,
            thermalState: .nominal,
            isForegroundOverride: true
        )
        #expect(inferring.effectiveShouldAnimate == false)

        let reduceMotion = AmbientMotionGate.diagnostics(
            reduceMotion: true,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isForegroundOverride: true
        )
        #expect(reduceMotion.effectiveShouldAnimate == false)

        let lowPower = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            lowPowerMode: true,
            thermalState: .nominal,
            isForegroundOverride: true
        )
        #expect(lowPower.effectiveShouldAnimate == false)

        let thermalTransientSerious = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            lowPowerMode: false,
            thermalState: .serious,
            isPersistentSeriousThermal: false,
            isForegroundOverride: true
        )
        #expect(thermalTransientSerious.quality == .lightweight)
        #expect(thermalTransientSerious.targetFPS == 12)

        let thermalCritical = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            lowPowerMode: false,
            thermalState: .critical,
            isForegroundOverride: true
        )
        #expect(thermalCritical.effectiveShouldAnimate == false)
    }

    // MARK: - 3. Single-Pass Month Pre-Filter Financial Reconciliation

    @Test func monthScopedPreFilterMatchesFullHistorySummaryCategoriesAndBudgets() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let categories = try context.fetch(FetchDescriptor<StageECategory>())
        let food = try #require(categories.first { $0.kind == .expense && !$0.isArchived })
        let salary = try #require(categories.first { $0.kind == .income && !$0.isArchived })

        let calendar = Calendar.current
        let june10 = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10)))
        let june20 = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 20)))
        let may15 = try #require(calendar.date(from: DateComponents(year: 2026, month: 5, day: 15)))

        let friend = Friend(name: "Kabir")
        context.insert(friend)

        let tx1 = Transaction(amount: Decimal(480), type: .expense, paymentMethod: .upi, category: food, note: "Lunch", date: june10)
        let tx2 = Transaction(amount: Decimal(920), type: .expense, paymentMethod: .cash, category: food, note: "Dinner", date: june20)
        let txIncome = Transaction(amount: Decimal(25000), type: .income, paymentMethod: .upi, category: salary, note: "Pay", date: june10)
        let priorMonthTx = Transaction(amount: Decimal(1500), type: .expense, paymentMethod: .upi, category: food, note: "May meal", date: may15)
        let friendTx = Transaction(amount: Decimal(700), type: .friendPayment, paymentMethod: .upi, category: nil, note: "Cab", date: june20, friend: friend)

        for tx in [tx1, tx2, txIncome, priorMonthTx, friendTx] {
            context.insert(tx)
        }

        let range = LedgerCalculator.dateRange(for: .monthly, anchorDate: june10, calendar: calendar)
        let budget = Budget(amount: Decimal(5000), kind: .overall, startDate: range.start, endDate: range.endExclusive)
        context.insert(budget)
        try context.save()

        let allTxs = [tx1, tx2, txIncome, priorMonthTx, friendTx]
        let monthPreFiltered = allTxs.filter { $0.isPersonalCashflow && range.contains($0.date) }

        #expect(LedgerCalculator.reportSummary(from: allTxs, within: range) == LedgerCalculator.reportSummary(from: monthPreFiltered, within: range))
        #expect(LedgerCalculator.categoryBreakdown(from: allTxs, within: range) == LedgerCalculator.categoryBreakdown(from: monthPreFiltered, within: range))
        #expect(BudgetService.evaluate(budget, transactions: allTxs, calendar: calendar) == BudgetService.evaluate(budget, transactions: monthPreFiltered, calendar: calendar))
    }

    // MARK: - 4. App Lock Cancellation & Switcher Privacy Defaults

    @Test func appLockPreservesLockOnBiometricCancellationAndHidesAppSwitcherByDefault() async {
        let store = StageEMockPreferencesStore()
        store.set(true, forKey: AppLockController.PreferencesKey.appLockEnabled)

        let controller = AppLockController(
            store: store,
            authenticator: StageEMockBiometricAuthenticator(
                fixedOutcome: .cancelled,
                fixedAvailability: .faceID
            )
        )

        #expect(controller.isLocked == true)
        #expect(controller.hideFinancialInfoInAppSwitcher == true)

        let unlocked = await controller.unlockIfNeeded()
        #expect(unlocked == false)
        #expect(controller.isLocked == true)
        #expect(controller.lastAuthErrorMessage != nil)
    }
}
