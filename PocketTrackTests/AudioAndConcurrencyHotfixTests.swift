//
//  AudioAndConcurrencyHotfixTests.swift
//  PocketTrackTests
//
//  Focused deterministic tests for Audio & Swift Concurrency stabilization:
//  - VoiceCaptureViewModel lifecycle (start, partial transcript, stop, readyToReview)
//  - Serialized async audio session activation & deactivation without overlapping calls
//  - Cancellation mid-activation & rapid start/stop/cancel sequences never leave mic active
//  - Audio interruption, inactive state, backgrounding & resumption recommendation transitions
//  - Actor-isolated ModelContext parsing without premature/duplicate SwiftData saves
//  - AmbientRuntimeObserver + AmbientMotionGate suspension, resumption, and observer cleanup
//

import AVFAudio
import Foundation
@preconcurrency import Speech
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import PocketTrack

typealias HotfixCategory = PocketTrack.Category

// MARK: - Test Doubles

private actor MockVoiceAudioSessionBackend: VoiceAudioSessionBackend {
    private(set) var events: [String] = []
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0
    private(set) var currentlyActive = false
    private(set) var overlappingViolations = 0
    private var operationInFlight = false
    var activationDelay: Duration?

    func setActivationDelay(_ delay: Duration?) {
        activationDelay = delay
    }

    func configureRecordCategory() async throws {
        events.append("configure")
    }

    func activateSession() async throws {
        if operationInFlight { overlappingViolations += 1 }
        operationInFlight = true
        defer { operationInFlight = false }

        if let activationDelay {
            try? await Task.sleep(for: activationDelay)
        }
        activateCount += 1
        currentlyActive = true
        events.append("activate")
    }

    func deactivateSession() async throws {
        if operationInFlight { overlappingViolations += 1 }
        operationInFlight = true
        defer { operationInFlight = false }

        deactivateCount += 1
        currentlyActive = false
        events.append("deactivate")
    }
}

@MainActor
private final class MockVoiceCapturePipelineDriver: VoiceCapturePipelineDriver {
    var permissionResult: VoiceSpeechPermissionResult = .authorized
    var permissionDelay: Duration?
    var startCount = 0
    var stopCount = 0
    var isEngineRunning = false

    private var onWaveform: (@Sendable (CGFloat) -> Void)?
    private var onRecognition: (@Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void)?

    func checkAvailabilityAndRequestPermissions(localeIdentifier: String) async -> (SFSpeechRecognizer?, VoiceSpeechPermissionResult) {
        if let permissionDelay {
            try? await Task.sleep(for: permissionDelay)
        }
        return (nil, permissionResult)
    }

    func startCapture(
        recognizer: SFSpeechRecognizer?,
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) throws {
        startCount += 1
        isEngineRunning = true
        self.onWaveform = onWaveformLevel
        self.onRecognition = onRecognitionEvent
    }

    func stopCapture() {
        stopCount += 1
        isEngineRunning = false
    }

    func emitTranscript(_ text: String, isFinal: Bool = false) {
        onRecognition?(text, isFinal, nil)
    }

    func emitWaveform(_ level: CGFloat) {
        onWaveform?(level)
    }
}

// MARK: - Suite

@MainActor
struct AudioAndConcurrencyHotfixTests {
    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    // MARK: - 1. Voice Capture Lifecycle & Zero Premature Saves

    @Test func voiceCaptureLifecycleStartPartialStopAndNoAutoSave() async throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let food = HotfixCategory(name: "Food & Dining", iconName: "fork.knife", colorHex: "#34D399", kind: .expense)
        context.insert(food)
        try context.save()

        let backend = MockVoiceAudioSessionBackend()
        let driver = MockVoiceCapturePipelineDriver()
        let nc = NotificationCenter()
        let vm = VoiceCaptureViewModel(
            audioSessionCoordinator: VoiceAudioSessionCoordinator(backend: backend),
            pipelineDriver: driver,
            notificationCenter: nc
        )

        #expect(vm.phase == .idle)

        await vm.startListening(in: context)
        #expect(vm.phase == .listening)
        #expect(driver.startCount == 1)
        #expect(driver.isEngineRunning == true)
        #expect(await backend.events == ["configure", "activate"])
        #expect(await backend.currentlyActive == true)

        driver.emitTranscript("Spent 180 rupees on lunch using UPI")
        await Task.yield()
        await Task.yield()

        #expect(vm.transcript == "Spent 180 rupees on lunch using UPI")
        #expect(vm.parseResult?.amount.value == Decimal(180))
        #expect(vm.parseResult?.payment.method == .upi)

        vm.stopListening(in: context)
        await vm.waitForPendingSessionWork()

        #expect(vm.phase == .readyToReview)
        #expect(driver.isEngineRunning == false)
        #expect(await backend.activateCount == 1)
        #expect(await backend.deactivateCount == 1)
        #expect(await backend.currentlyActive == false)
        #expect(await backend.overlappingViolations == 0)

        // Confirm explicit confirmation rule: no transaction persisted automatically during voice parsing
        let savedTransactions = try context.fetchCount(FetchDescriptor<PocketTrack.Transaction>())
        #expect(savedTransactions == 0)

        let draft = vm.buildDirectConfirmedDraftIfComplete()
        #expect(draft != nil)
    }

    // MARK: - 2. Rapid Cancellation Mid-Activation & Repeated Interactions

    @Test func cancellationDuringAsyncActivationReleasesAudioSessionWithoutOverlap() async throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let backend = MockVoiceAudioSessionBackend()
        await backend.setActivationDelay(.milliseconds(45))
        let driver = MockVoiceCapturePipelineDriver()
        let nc = NotificationCenter()
        let vm = VoiceCaptureViewModel(
            audioSessionCoordinator: VoiceAudioSessionCoordinator(backend: backend),
            pipelineDriver: driver,
            notificationCenter: nc
        )

        let startTask = Task {
            await vm.startListening(in: context)
        }

        // Allow startListening to enter async audio activation, then cancel immediately.
        try await Task.sleep(for: .milliseconds(15))
        vm.cancelListening()
        await startTask.value
        await vm.waitForPendingSessionWork()

        #expect(vm.phase == .idle)
        #expect(driver.isEngineRunning == false)
        #expect(driver.startCount == 0)
        #expect(await backend.currentlyActive == false)
        #expect(await backend.activateCount == 1)
        #expect(await backend.deactivateCount == 1)
        #expect(await backend.overlappingViolations == 0)
    }

    @Test func repeatedStartStopAndCancelMaintainBalancedAudioState() async throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let backend = MockVoiceAudioSessionBackend()
        let driver = MockVoiceCapturePipelineDriver()
        let nc = NotificationCenter()
        let vm = VoiceCaptureViewModel(
            audioSessionCoordinator: VoiceAudioSessionCoordinator(backend: backend),
            pipelineDriver: driver,
            notificationCenter: nc
        )

        await vm.startListening(in: context)
        #expect(vm.phase == .listening)
        vm.cancelListening()
        await vm.waitForPendingSessionWork()
        #expect(vm.phase == .idle)

        await vm.startListening(in: context)
        #expect(vm.phase == .listening)
        driver.emitTranscript("Auto 50 cash")
        await Task.yield()
        vm.stopListening(in: context)
        await vm.waitForPendingSessionWork()
        #expect(vm.phase == .readyToReview)

        vm.cancelListening()
        await vm.waitForPendingSessionWork()

        #expect(driver.isEngineRunning == false)
        #expect(await backend.activateCount == 2)
        #expect(await backend.deactivateCount == 2)
        #expect(await backend.currentlyActive == false)
        #expect(await backend.overlappingViolations == 0)
    }

    // MARK: - 3. Interruption, Backgrounding & Resumption Transitions

    @Test func audioInterruptionAndBackgroundReleaseMicrophoneWithoutAutoRestart() async throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let backend = MockVoiceAudioSessionBackend()
        let driver = MockVoiceCapturePipelineDriver()
        let nc = NotificationCenter()
        let vm = VoiceCaptureViewModel(
            audioSessionCoordinator: VoiceAudioSessionCoordinator(backend: backend),
            pipelineDriver: driver,
            notificationCenter: nc
        )

        // Case A: Interruption with empty transcript transitions safely to .error and deactivates session
        await vm.startListening(in: context)
        vm.handleSystemInterruptionOrDeactivation(isInterruption: true, reasonLabel: "audio route disconnected")
        await vm.waitForPendingSessionWork()

        if case .error(let msg) = vm.phase {
            #expect(msg.contains("route disconnected"))
        } else {
            Issue.record("Expected .error phase on empty interrupted capture")
        }
        #expect(driver.isEngineRunning == false)
        #expect(await backend.currentlyActive == false)

        // Resumption recommendation updates hint WITHOUT secretly reactivating microphone
        vm.handleResumptionRecommendation(shouldResume: true)
        #expect(vm.canResumeAfterInterruption == true)
        #expect(await backend.activateCount == 1)

        // Case B: Background notification while transcript exists preserves text in .readyToReview & stops mic
        await vm.startListening(in: context)
        vm.transcript = "Paid 250 dinner UPI"
        nc.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await flushMainQueue()
        await vm.waitForPendingSessionWork()

        #expect(vm.phase == .readyToReview)
        #expect(driver.isEngineRunning == false)
        #expect(await backend.activateCount == 2)
        #expect(await backend.deactivateCount == 2)
        #expect(await backend.currentlyActive == false)
    }

    // MARK: - 4. EmeraldSilk AmbientRuntimeObserver & AmbientMotionGate

    @MainActor
    private final class MockRuntimeSignals {
        var lowPower = false
        var thermal: ProcessInfo.ThermalState = .nominal
    }

    @Test func ambientObserverSuspendsResumesAndCleansUpObservers() async {
        let testNC = NotificationCenter()
        let signals = MockRuntimeSignals()

        let observer = AmbientRuntimeObserver(
            notificationCenter: testNC,
            lowPowerModeProvider: { signals.lowPower },
            thermalStateProvider: { signals.thermal },
            initialForegroundActive: true
        )

        #expect(observer.activeObserverCount == 4)

        let baseline = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            isVisible: true,
            isInferring: false,
            observer: observer
        )
        #expect(baseline.effectiveShouldAnimate == true)
        #expect(baseline.targetFPS == 30)

        // Low Power Mode suspends -> clears -> resumes
        signals.lowPower = true
        testNC.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        await flushMainQueue()
        let lowPowerDiag = AmbientMotionGate.diagnostics(
            reduceMotion: false,
            reduceTransparency: false,
            scenePhase: .active,
            observer: observer
        )
        #expect(lowPowerDiag.effectiveShouldAnimate == false)
        #expect(lowPowerDiag.suspensionReasons.contains("Low Power Mode enabled"))

        signals.lowPower = false
        testNC.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        await flushMainQueue()
        #expect(AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer).effectiveShouldAnimate == true)

        // Transient serious thermal steps down adaptively -> critical suspends -> nominal recovers cleanly
        signals.thermal = .serious
        testNC.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        await flushMainQueue()
        let seriousDiag = AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer)
        #expect(seriousDiag.quality == .lightweight)
        #expect(seriousDiag.targetFPS == 12)
        #expect(seriousDiag.effectiveShouldAnimate == true)

        signals.thermal = .critical
        testNC.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        await flushMainQueue()
        let criticalDiag = AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer)
        #expect(criticalDiag.quality == .staticFallback)
        #expect(criticalDiag.targetFPS == 0)
        #expect(criticalDiag.effectiveShouldAnimate == false)

        signals.thermal = .nominal
        testNC.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        await flushMainQueue()
        let recoveredDiag = AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer)
        #expect(recoveredDiag.quality == .full)
        #expect(recoveredDiag.targetFPS == 30)
        #expect(recoveredDiag.effectiveShouldAnimate == true)

        // Backgrounding suspends -> foregrounding resumes
        testNC.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await flushMainQueue()
        #expect(AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .background, observer: observer).effectiveShouldAnimate == false)

        testNC.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await flushMainQueue()
        #expect(AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer).effectiveShouldAnimate == true)

        // AI inference & accessibility gates remain enforced
        observer.isLocalInferenceActive = true
        #expect(AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer).effectiveShouldAnimate == false)
        observer.isLocalInferenceActive = false
        #expect(AmbientMotionGate.diagnostics(reduceMotion: false, reduceTransparency: false, scenePhase: .active, observer: observer).effectiveShouldAnimate == true)

        // Re-registering does not duplicate observers; stopObserving cleans up and blocks stale callbacks
        observer.registerObservers()
        #expect(observer.activeObserverCount == 4)

        observer.stopObserving()
        #expect(observer.activeObserverCount == 0)

        testNC.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await flushMainQueue()
        #expect(observer.isAppForegroundActive == true)
    }

    private func flushMainQueue() async {
        await withCheckedContinuation { continuation in
            OperationQueue.main.addOperation {
                continuation.resume()
            }
        }
    }
}
