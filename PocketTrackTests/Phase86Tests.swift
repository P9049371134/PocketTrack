//
//  Phase86Tests.swift
//  PocketTrackTests
//
//  Focused deterministic tests for Phase 8.6 — Emerald Plasma Visual Identity,
//  Motion Safety Policies, Seamless Privacy Overlay Behavior, Floating Orb
//  Suppression / Radial Menu Integrity, and Metal Shader Target Compilation.
//

import CoreGraphics
import Foundation
import Metal
import SwiftUI
import Testing
@testable import PocketTrack

@MainActor
struct Phase86Tests {

    // MARK: - 1. Unified Plasma States & Core Mapping

    @Test func allTenPlasmaStatesAndCoreMappingsAreSupportedDeterministically() {
        let allStates: [EmeraldPlasmaState] = [
            .idle,
            .pressed,
            .expanded,
            .selecting(angleRadians: -Double.pi * 0.75),
            .listening,
            .thinking,
            .generating,
            .success,
            .locked,
            .static
        ]

        #expect(allStates.count == 10)
        for state in allStates {
            #expect(!state.accessibilityStateDescription.isEmpty)
        }

        // Verify semantic core-to-plasma mappings
        #expect(EmeraldCoreState.ready.plasmaState == .idle)
        #expect(EmeraldCoreState.listening.plasmaState == .listening)
        #expect(EmeraldCoreState.loadingModel.plasmaState == .thinking)
        #expect(EmeraldCoreState.processing.plasmaState == .thinking)
        #expect(EmeraldCoreState.generating.plasmaState == .generating)
        #expect(EmeraldCoreState.completed.plasmaState == .success)
        #expect(EmeraldCoreState.error.plasmaState == .idle)
    }

    // MARK: - 2. Continuous Phase Continuity Across State Transitions

    @Test func phaseClockAdvancesContinuouslyWithoutResettingOrJumpingOnResume() {
        var clock = EmeraldPlasmaPhaseClock(initialPhase: 2.0, initialTimestamp: 100.0)

        // Idle step (24 fps ~ 0.0416s)
        let p1 = clock.advance(to: 100.0416, speed: 0.85)
        #expect(p1 > 2.0)

        // Transition to faster listening/selecting speed: monotonically increases from prior phase
        let p2 = clock.advance(to: 100.075, speed: 1.40)
        #expect(p2 > p1)

        // Transition back to calm locked speed: still continuous forward
        let p3 = clock.advance(to: 100.116, speed: 0.56)
        #expect(p3 > p2)

        // Simulate 30-second background gap: delta clamped <= 0.08s so wave never jumps wildly
        let p4 = clock.advance(to: 130.116, speed: 1.0)
        #expect(p4 > p3)
        #expect((p4 - p3) <= 0.0801)
    }

    // MARK: - 3. Motion Safety, Performance, and Inference Policies

    @Test func plasmaPolicyRespectsFPSBudgetsSafetyGatesAndMetalInferenceGuards() {
        // Nominal: full quality 24 fps calm, 30 fps interactive, 24 fps low-cost thinking
        let idle = EmeraldPlasmaPolicy.resolve(
            state: .idle,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: false
        )
        #expect(idle.quality == .full)
        #expect(idle.renderMode == .metalShader)
        #expect(idle.targetFPS == 24)
        #expect(idle.shouldAnimate == true)

        let locked = EmeraldPlasmaPolicy.resolve(
            state: .locked,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: false
        )
        #expect(locked.quality == .full)
        #expect(locked.renderMode == .metalShader)
        #expect(locked.targetFPS == 24)

        // Interactive states target 30 fps under nominal headroom
        for interactive in [EmeraldPlasmaState.pressed, .expanded, .selecting(angleRadians: -2.0), .listening, .success] {
            let p = EmeraldPlasmaPolicy.resolve(
                state: interactive,
                reduceMotion: false,
                reduceTransparency: false,
                lowPowerMode: false,
                thermalState: .nominal,
                isAppForegroundActive: true,
                isVisible: true,
                isInferring: false
            )
            #expect(p.quality == .full)
            #expect(p.renderMode == .metalShader)
            #expect(p.targetFPS == 30)
        }

        // Fair thermal state steps down cleanly to balanced 24 fps reduced shader complexity
        let fairInteractive = EmeraldPlasmaPolicy.resolve(
            state: .listening,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .fair,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: false
        )
        #expect(fairInteractive.quality == .balanced)
        #expect(fairInteractive.renderMode == .metalLowCost)
        #expect(fairInteractive.targetFPS == 24)

        // Transient serious thermal uses lightweight 12–15 fps Canvas rather than freezing UI
        let seriousIdle = EmeraldPlasmaPolicy.resolve(
            state: .idle,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .serious,
            isPersistentSeriousThermal: false,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: false
        )
        #expect(seriousIdle.quality == .lightweight)
        #expect(seriousIdle.renderMode == .canvasLightweight)
        #expect(seriousIdle.targetFPS == 12)

        let seriousInteractive = EmeraldPlasmaPolicy.resolve(
            state: .pressed,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .serious,
            isPersistentSeriousThermal: false,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: false
        )
        #expect(seriousInteractive.quality == .lightweight)
        #expect(seriousInteractive.renderMode == .canvasLightweight)
        #expect(seriousInteractive.targetFPS == 15)

        // Thinking uses reduced-cost Metal mode under nominal thermal
        let thinking = EmeraldPlasmaPolicy.resolve(
            state: .thinking,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: false
        )
        #expect(thinking.renderMode == .metalLowCost)
        #expect(thinking.isLowCost == true)
        #expect(thinking.targetFPS == 24)

        // Local AI inference uses lightweight 15 fps Canvas when thermal resources permit
        let generatingNominal = EmeraldPlasmaPolicy.resolve(
            state: .generating,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: true
        )
        #expect(generatingNominal.quality == .lightweight)
        #expect(generatingNominal.renderMode == .canvasLightweight)
        #expect(generatingNominal.targetFPS == 15)
        #expect(generatingNominal.isLowCost == true)

        let orbWhileInferringNominal = EmeraldPlasmaPolicy.resolve(
            state: .idle,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: true,
            isOrbControl: true
        )
        #expect(orbWhileInferringNominal.quality == .lightweight)
        #expect(orbWhileInferringNominal.renderMode == .canvasLightweight)
        #expect(orbWhileInferringNominal.targetFPS == 15)

        // Local AI inference suspends decorative animation if thermal escalates to .serious
        let orbWhileInferringSerious = EmeraldPlasmaPolicy.resolve(
            state: .idle,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .serious,
            isAppForegroundActive: true,
            isVisible: true,
            isInferring: true,
            isOrbControl: true
        )
        #expect(orbWhileInferringSerious.renderMode == .staticCanvas)
        #expect(orbWhileInferringSerious.targetFPS == 0)

        // Hard safety conditions force static fallback (critical thermal, persistent serious, low power, offscreen, etc.)
        let safetyGates: [EmeraldPlasmaPolicy] = [
            EmeraldPlasmaPolicy.resolve(state: .static, reduceMotion: false, reduceTransparency: false, lowPowerMode: false, thermalState: .nominal, isAppForegroundActive: true, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: true, reduceTransparency: false, lowPowerMode: false, thermalState: .nominal, isAppForegroundActive: true, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: true, lowPowerMode: false, thermalState: .nominal, isAppForegroundActive: true, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: false, lowPowerMode: true, thermalState: .nominal, isAppForegroundActive: true, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: false, lowPowerMode: false, thermalState: .serious, isPersistentSeriousThermal: true, isAppForegroundActive: true, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: false, lowPowerMode: false, thermalState: .critical, isAppForegroundActive: true, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: false, lowPowerMode: false, thermalState: .nominal, isAppForegroundActive: false, isVisible: true, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: false, lowPowerMode: false, thermalState: .nominal, isAppForegroundActive: true, isVisible: false, isInferring: false),
            EmeraldPlasmaPolicy.resolve(state: .idle, reduceMotion: false, reduceTransparency: false, lowPowerMode: false, thermalState: .nominal, isAppForegroundActive: true, isVisible: true, isInferring: false, preferenceEnabled: false, isOrbControl: true)
        ]

        for gate in safetyGates {
            #expect(gate.renderMode == .staticCanvas)
            #expect(gate.targetFPS == 0)
            #expect(gate.shouldAnimate == false)
        }
    }

    @Test func thermalEscalationAndCoolDownRecoveryRestoreQualityWithoutRestart() {
        let nc = NotificationCenter()
        var currentThermal: ProcessInfo.ThermalState = .nominal
        var clock: TimeInterval = 100.0

        let observer = AmbientRuntimeObserver(
            notificationCenter: nc,
            lowPowerModeProvider: { false },
            thermalStateProvider: { currentThermal },
            nowProvider: { clock },
            sustainedSeriousThermalInterval: 45.0,
            initialForegroundActive: true
        )

        #expect(observer.activeObserverCount == 4)
        #expect(observer.seriousThermalEnteredAt == nil)

        // Transition to .serious starts timer at t = 100; transient at t = 110 stays lightweight (12 fps)
        currentThermal = .serious
        observer.refreshSystemSignals()
        #expect(observer.seriousThermalEnteredAt == 100.0)
        clock = 110.0
        #expect(observer.isPersistentSeriousThermalPressure(now: clock) == false)
        let transientDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            observer: observer
        )
        #expect(transientDiag.quality == .lightweight)
        #expect(transientDiag.targetFPS == 12)

        // Sustained .serious at t = 150 suspends cleanly
        clock = 150.0
        #expect(observer.isPersistentSeriousThermalPressure(now: clock) == true)
        let sustainedDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            observer: observer
        )
        #expect(sustainedDiag.quality == .staticFallback)
        #expect(sustainedDiag.targetFPS == 0)

        // Cooling back to .fair or .nominal restores animation automatically via refresh/active scene
        currentThermal = .fair
        observer.updateScenePhase(.active)
        #expect(observer.seriousThermalEnteredAt == nil)
        let fairRecovery = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            observer: observer
        )
        #expect(fairRecovery.quality == .balanced)
        #expect(fairRecovery.targetFPS == 24)

        currentThermal = .nominal
        observer.refreshSystemSignals()
        let fullRecovery = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            observer: observer
        )
        #expect(fullRecovery.quality == .full)
        #expect(fullRecovery.targetFPS == 30)
    }

    @Test func floatingOrbLayoutAvoidsDoubleSafeAreaAcrossTabStatesAndOrientations() {
        // iPhone 17 / 15 Plus portrait with iOS 27 floating Liquid Glass tab bar:
        // window bottom safe area = 34 pt; unmodified tab root safe area = 88 pt (chrome height = 54 pt)
        let portrait = FloatingOrbLayoutCalculator.metrics(
            containerSafeBottom: 34,
            reportedTabSafeBottom: 88,
            isAccessibilitySize: false
        )
        #expect(portrait.orbDiameter >= 56 && portrait.orbDiameter <= 58)
        #expect(portrait.trailingMargin >= 16 && portrait.trailingMargin <= 20)
        #expect(portrait.gapAboveTabBar >= 12 && portrait.gapAboveTabBar <= 16)
        // Bottom offset above container safe area equals tab chrome (54) + gap (14) = 68 (never double-adding 34 or scroll clearance!)
        #expect(portrait.bottomOffsetFromContainerSafeArea == 68)

        // Minimized tab bar reduces chrome height -> orb follows tab bar downward cleanly
        let minimized = FloatingOrbLayoutCalculator.metrics(
            containerSafeBottom: 34,
            reportedTabSafeBottom: 62,
            isAccessibilitySize: false
        )
        #expect(minimized.bottomOffsetFromContainerSafeArea == 42)

        // Landscape adapts without hardcoded device height constants
        let landscape = FloatingOrbLayoutCalculator.metrics(
            containerSafeBottom: 21,
            reportedTabSafeBottom: 70,
            isAccessibilitySize: false
        )
        #expect(landscape.bottomOffsetFromContainerSafeArea == 63)

        // Accessibility Dynamic Type stays inside 56–58 pt spec
        let a11y = FloatingOrbLayoutCalculator.metrics(
            containerSafeBottom: 34,
            reportedTabSafeBottom: 88,
            isAccessibilitySize: true
        )
        #expect(a11y.orbDiameter == 58)
    }

    // MARK: - 4. Privacy Overlay Static vs Locked & Auth Protections

    @Test func privacySwitcherShieldIsStaticAndPreservesLockControllerProtections() async {
        // App Switcher cover state must always resolve to immediate static presentation
        let switcherPolicy = EmeraldPlasmaPolicy.resolve(
            state: .static,
            reduceMotion: false,
            reduceTransparency: false,
            lowPowerMode: false,
            thermalState: .nominal,
            isAppForegroundActive: false,
            isVisible: false,
            isInferring: false
        )
        #expect(switcherPolicy.renderMode == .staticCanvas)
        #expect(switcherPolicy.targetFPS == 0)

        // Verify AppLockController maintains immediate lock & switcher privacy defaults
        let suiteName = "Phase86Lock-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: AppLockController.PreferencesKey.appLockEnabled)
        let lockController = AppLockController(
            store: defaults,
            authenticator: Phase86MockBiometricAuthenticator(outcome: .cancelled)
        )
        #expect(lockController.isLocked == true)
        #expect(lockController.hideFinancialInfoInAppSwitcher == true)

        let didUnlock = await lockController.unlockIfNeeded()
        #expect(didUnlock == false)
        #expect(lockController.isLocked == true)
    }

    // MARK: - 5. Orb Suppression Reference Counting & Radial Menu Geometry

    @Test func orbSuppressionReferenceCountsNestedScreensSafely() {
        let router = DeepLinkRouter.shared
        let initialSuppressed = router.isOrbSuppressed

        let settingsToken = UUID()
        let nestedPrivacyToken = UUID()

        router.beginOrbSuppression(token: settingsToken)
        #expect(router.isOrbSuppressed == true)

        router.beginOrbSuppression(token: nestedPrivacyToken)
        #expect(router.isOrbSuppressed == true)

        // Popping nested PrivacySecurityView leaves SettingsView suppressed
        router.endOrbSuppression(token: nestedPrivacyToken)
        #expect(router.isOrbSuppressed == true)

        // Popping SettingsView restores prior suppression state
        router.endOrbSuppression(token: settingsToken)
        #expect(router.isOrbSuppressed == initialSuppressed)

        // Quarter-circle radial geometry preserves upper-left distribution & dead zone
        let radius = RadialOrbGeometry.adaptiveRadius(for: CGSize(width: 430, height: 932))
        for action in EmeraldOrbAction.radialOrder {
            let offset = RadialOrbGeometry.offset(for: action, radius: radius)
            let detected = RadialOrbGeometry.evaluateSelection(
                translation: CGSize(width: offset.x, height: offset.y),
                radius: radius
            )
            #expect(detected == action)
        }
        #expect(RadialOrbGeometry.evaluateSelection(translation: CGSize(width: -8, height: -8), radius: radius) == nil)
    }

    // MARK: - 6. Voice Dictation Audio Level Starts Silent Without Fake Audio

    @Test func voiceAndAIViewModelsStartSilentWithoutFakeAudioLevels() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("Phase86Voice-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storage = AIChatStorageService(rootDirectoryURL: tempRoot.appendingPathComponent("Conversations"))
        let ledger = AICommittedDraftLedger(directoryURL: tempRoot.appendingPathComponent("Ledger"))
        let manager = LocalModelManager(baseDirectoryURL: tempRoot, registerLifecycleObservers: false)

        let aiVM = PocketTrackAIViewModel(
            modelManager: manager,
            chatStorage: storage,
            committedDraftLedger: ledger
        )
        #expect(aiVM.isDictating == false)
        #expect(aiVM.dictationAudioLevel == 0.0)

        let voiceVM = VoiceCaptureViewModel()
        #expect(voiceVM.normalizedAudioLevel == 0.0)
        #expect(voiceVM.phase == .idle)
    }

    // MARK: - 7. Metal Shader Compilation & Pipeline Creation

    @Test func emeraldPlasmaMetalShaderCompilesAndBuildsPipelineOnMetalDevice() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            return
        }
        let library = try EmeraldPlasmaPipelineCache.compileLibrary(on: device)
        #expect(library.functionNames.contains("emeraldPlasmaVertex"))
        #expect(library.functionNames.contains("emeraldPlasmaFragment"))

        let cache = EmeraldPlasmaPipelineCache.shared
        #expect(cache.lastCompileErrorDescription == nil)
        #expect(cache.isSupported == true)
    }
}

private final class Phase86MockBiometricAuthenticator: BiometricAuthenticating {
    let outcome: BiometricAuthOutcome

    init(outcome: BiometricAuthOutcome) {
        self.outcome = outcome
    }

    func availability() -> AppLockAvailability {
        .faceID
    }

    func authenticate(reason: String) async -> BiometricAuthOutcome {
        outcome
    }
}
