//
//  VoiceAudioCoordinator.swift
//  PocketTrack
//
//  Shared audio-session serialization, modern iOS 27 speech capture driver,
//  and exclusive microphone ownership coordinator shared by Voice Capture
//  and PocketTrack Intelligence inline dictation.
//

@preconcurrency import Speech
import AVFAudio
import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Audio Session Backend & Serialized Actor Coordinator

nonisolated protocol VoiceAudioSessionBackend: Sendable {
    func configureRecordCategory() async throws
    func activateSession() async throws
    func deactivateSession() async throws
}

nonisolated struct LiveVoiceAudioSessionBackend: VoiceAudioSessionBackend {
    init() {}

    func configureRecordCategory() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
    }

    func activateSession() async throws {
        let session = AVAudioSession.sharedInstance()
        if #available(iOS 27.0, *) {
            _ = try await session.activate(options: [])
        } else {
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        }
    }

    func deactivateSession() async throws {
        let session = AVAudioSession.sharedInstance()
        if #available(iOS 27.0, *) {
            _ = try await session.deactivate(options: .notifyOthersOnDeactivation)
        } else {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Serializes `AVAudioSession` activation and deactivation calls off the main thread
/// across all PocketTrack speech capture clients so rapid start, stop, cancel,
/// interruption, and handoff transitions never overlap or block MainActor.
actor VoiceAudioSessionCoordinator {
    static let shared = VoiceAudioSessionCoordinator()

    private let backend: any VoiceAudioSessionBackend
    private var tailTask: Task<Void, Never>?
    private(set) var isSessionActive = false

    init(backend: any VoiceAudioSessionBackend = LiveVoiceAudioSessionBackend()) {
        self.backend = backend
    }

    private func enqueue<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tailTask
        let task = Task<T, Error> {
            await previous?.value
            try Task.checkCancellation()
            return try await operation()
        }
        tailTask = Task {
            _ = try? await task.value
        }
        return try await task.value
    }

    func configureAndActivate() async throws {
        try await enqueue { [self] in
            try await self.performActivationLocked()
        }
    }

    func deactivateIfActive() async {
        do {
            try await enqueue { [self] in
                await self.performDeactivationLocked()
            }
        } catch {
            await performDeactivationLocked()
        }
    }

    private func performActivationLocked() async throws {
        try await backend.configureRecordCategory()
        try await backend.activateSession()
        isSessionActive = true
    }

    private func performDeactivationLocked() async {
        guard isSessionActive else { return }
        isSessionActive = false
        try? await backend.deactivateSession()
    }
}

// MARK: - Shared Exclusive Microphone Ownership Coordinator

enum MicrophoneClientKind: String, Equatable, Sendable {
    case voiceCapture
    case aiDictation

    var displayName: String {
        switch self {
        case .voiceCapture: return "Voice Capture"
        case .aiDictation: return "AI Dictation"
        }
    }
}

/// Ensures `VoiceCaptureViewModel` and `PocketTrackAIViewModel` never hold concurrent
/// microphone or `AVAudioEngine` ownership. Acquiring a lease cleanly preempts any
/// prior active holder before audio capture begins.
@MainActor
final class MicrophoneOwnershipController {
    static let shared = MicrophoneOwnershipController()

    private(set) var activeOwnerID: UUID?
    private(set) var activeClient: MicrophoneClientKind?
    private var activePreemptionHandler: (@MainActor () -> Void)?

    init() {}

    func acquire(
        ownerID: UUID,
        client: MicrophoneClientKind,
        preemptionHandler: @escaping @MainActor () -> Void
    ) {
        if let existingOwner = activeOwnerID, existingOwner != ownerID {
            let previousHandler = activePreemptionHandler
            activeOwnerID = ownerID
            activeClient = client
            activePreemptionHandler = preemptionHandler
            previousHandler?()
        } else {
            activeOwnerID = ownerID
            activeClient = client
            activePreemptionHandler = preemptionHandler
        }
    }

    func isCurrentOwner(_ ownerID: UUID) -> Bool {
        activeOwnerID == ownerID
    }

    func release(ownerID: UUID) {
        guard activeOwnerID == ownerID else { return }
        activeOwnerID = nil
        activeClient = nil
        activePreemptionHandler = nil
    }

    /// Stops any active microphone capture client immediately when app locks or enters background.
    func suspendForSecurityOrBackground(coordinator: VoiceAudioSessionCoordinator? = nil) {
        let handler = activePreemptionHandler
        activeOwnerID = nil
        activeClient = nil
        activePreemptionHandler = nil
        handler?()
        let resolvedCoordinator = coordinator ?? .shared
        Task.detached {
            await resolvedCoordinator.deactivateIfActive()
        }
    }
}

// MARK: - Modern On-Device Speech Capture Pipeline Driver

enum VoiceSpeechPermissionResult: Sendable, Equatable {
    case authorized
    case speechDenied
    case microphoneDenied
    case unavailableOffline(String)
}

nonisolated struct VoiceSpeechLocaleOption: Identifiable, Sendable, Equatable {
    let id: String
    let label: String
    let isSupported: Bool
    let isOfflineAvailable: Bool
}

nonisolated enum VoiceSpeechLocaleCatalog {
    static let preferredChoices: [(id: String, label: String)] = [
        ("en-IN", "English (India)"),
        ("hi-IN", "Hindi (India)"),
        ("mr-IN", "Marathi (India)"),
        ("en-US", "English (US)")
    ]

    static func defaultStaticOptions() -> [VoiceSpeechLocaleOption] {
        preferredChoices.map {
            VoiceSpeechLocaleOption(
                id: $0.id,
                label: $0.label,
                isSupported: true,
                isOfflineAvailable: $0.id == "en-IN"
            )
        }
    }

    @MainActor
    static func inspectAvailableOptions() -> [VoiceSpeechLocaleOption] {
        let systemSupported = Set(SFSpeechRecognizer.supportedLocales().map { normalizedLocaleID($0.identifier) })
        return preferredChoices.map { choice in
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: choice.id))
            let normalizedChoice = normalizedLocaleID(choice.id)
            let isSupported = (recognizer != nil) || systemSupported.contains(normalizedChoice)
            let offlineReady = recognizer?.supportsOnDeviceRecognition ?? false
            return VoiceSpeechLocaleOption(
                id: choice.id,
                label: choice.label,
                isSupported: isSupported,
                isOfflineAvailable: offlineReady
            )
        }
    }

    @MainActor
    static func bestDefaultLocaleIdentifier() -> String {
        let options = inspectAvailableOptions()
        if let enIN = options.first(where: { $0.id == "en-IN" && $0.isOfflineAvailable }) {
            return enIN.id
        }
        if let firstOffline = options.first(where: { $0.isOfflineAvailable }) {
            return firstOffline.id
        }
        return "en-IN"
    }

    private static func normalizedLocaleID(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-").lowercased()
    }
}

protocol VoiceCapturePipelineDriver: AnyObject {
    @MainActor func checkAvailabilityAndRequestPermissions(localeIdentifier: String) async -> (SFSpeechRecognizer?, VoiceSpeechPermissionResult)
    @MainActor func startCapture(
        recognizer: SFSpeechRecognizer?,
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) throws
    @MainActor func stopCapture()
    @MainActor func configureCapturePreferences(contextualStrings: [String])
    @MainActor func finishCaptureAndAwaitFinal(timeoutDuration: Duration) async
    @MainActor func supportedLocaleOptions() -> [VoiceSpeechLocaleOption]
    @MainActor var supportsSeamlessPauseContinuation: Bool { get }
    @MainActor func continueCaptureAfterPause(
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) -> Bool
}

extension VoiceCapturePipelineDriver {
    @MainActor func configureCapturePreferences(contextualStrings: [String]) {}

    @MainActor func finishCaptureAndAwaitFinal(timeoutDuration: Duration) async {
        stopCapture()
    }

    @MainActor func supportedLocaleOptions() -> [VoiceSpeechLocaleOption] {
        VoiceSpeechLocaleCatalog.defaultStaticOptions()
    }

    @MainActor var supportsSeamlessPauseContinuation: Bool { false }

    @MainActor func continueCaptureAfterPause(
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) -> Bool {
        false
    }
}

@MainActor
final class LiveVoiceCapturePipelineDriver: VoiceCapturePipelineDriver {
    private var audioEngine: AVAudioEngine?
    private var activeRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let activeRequestLock = OSAllocatedUnfairLock<SFSpeechAudioBufferRecognitionRequest?>(initialState: nil)
    private var configuredContextualStrings: [String] = []
    private var pendingFinalContinuation: CheckedContinuation<Void, Never>?
    private var isFinishingCapture = false

    var supportsSeamlessPauseContinuation: Bool { true }

    func configureCapturePreferences(contextualStrings: [String]) {
        // SFSpeechRecognitionRequest header guidance: short custom phrases, <= 100 entries.
        var seen = Set<String>()
        var bounded: [String] = []
        for phrase in contextualStrings {
            let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            bounded.append(trimmed)
            if bounded.count >= 100 { break }
        }
        configuredContextualStrings = bounded
    }

    func supportedLocaleOptions() -> [VoiceSpeechLocaleOption] {
        VoiceSpeechLocaleCatalog.inspectAvailableOptions()
    }

    func checkAvailabilityAndRequestPermissions(localeIdentifier: String) async -> (SFSpeechRecognizer?, VoiceSpeechPermissionResult) {
        let requestedChoice = VoiceSpeechLocaleCatalog.preferredChoices.first(where: { $0.id == localeIdentifier })?.label ?? localeIdentifier
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))

        guard let recognizer else {
            return (nil, .unavailableOffline("Speech recognition for \(requestedChoice) is not supported on this device. Switch language or type below."))
        }

        guard recognizer.isAvailable else {
            return (nil, .unavailableOffline("On-device speech recognition for \(requestedChoice) is currently unavailable. Type or edit below."))
        }

        // Strict privacy rule: never silently fall back to cloud speech recognition.
        guard recognizer.supportsOnDeviceRecognition else {
            return (nil, .unavailableOffline("Offline voice asset for \(requestedChoice) is not downloaded on this device. Download it in iOS Settings › General › Keyboard › Dictation Languages, or switch to an available offline language."))
        }

        let speechStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            return (nil, .speechDenied)
        }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            return (nil, .microphoneDenied)
        }

        return (recognizer, .authorized)
    }

    func startCapture(
        recognizer: SFSpeechRecognizer?,
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) throws {
        stopCapture()

        guard let recognizer else {
            throw NSError(
                domain: "PocketTrack.VoiceCapture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Speech recognizer unavailable."]
            )
        }

        let engine = AVAudioEngine()
        let request = makeConfiguredRequest()

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw NSError(
                domain: "PocketTrack.VoiceCapture",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "No active microphone input format is available in this environment."]
            )
        }

        self.audioEngine = engine
        self.activeRecognizer = recognizer
        self.recognitionRequest = request
        self.activeRequestLock.withLock { $0 = request }
        self.isFinishingCapture = false

        let requestLock = self.activeRequestLock
        inputNode.removeTap(onBus: 0)
        if #available(iOS 27.0, *) {
            try inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { readOnlyBuffer, _ in
                let pcmBuffer = AVAudioPCMBuffer(copying: readOnlyBuffer)
                let currentRequest = requestLock.withLock { $0 }
                currentRequest?.append(pcmBuffer)
                let level = VoiceCaptureViewModel.computeNormalizedRMS(from: readOnlyBuffer)
                onWaveformLevel(level)
            }
        } else {
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                let currentRequest = requestLock.withLock { $0 }
                currentRequest?.append(buffer)
                let level = VoiceCaptureViewModel.computeNormalizedRMS(from: buffer)
                onWaveformLevel(level)
            }
        }

        engine.prepare()
        try engine.start()

        startRecognitionTask(
            recognizer: recognizer,
            request: request,
            onRecognitionEvent: onRecognitionEvent
        )
    }

    /// Seamlessly starts the next utterance recognition task on the active audio engine after a natural
    /// brief pause emits `isFinal`, so multi-transaction speech continues without stopping recording.
    func continueCaptureAfterPause(
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) -> Bool {
        guard !isFinishingCapture,
              let engine = audioEngine,
              engine.isRunning,
              let recognizer = activeRecognizer else {
            return false
        }
        _ = onWaveformLevel
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()

        let nextRequest = makeConfiguredRequest()
        recognitionRequest = nextRequest
        activeRequestLock.withLock { $0 = nextRequest }
        startRecognitionTask(
            recognizer: recognizer,
            request: nextRequest,
            onRecognitionEvent: onRecognitionEvent
        )
        return true
    }

    /// Gracefully stops microphone input, ends audio on the active request, and awaits final trailing words
    /// briefly before releasing the recognition task so closing syllables are not lost.
    func finishCaptureAndAwaitFinal(timeoutDuration: Duration) async {
        guard audioEngine != nil || recognitionTask != nil else {
            stopCapture()
            return
        }

        isFinishingCapture = true
        activeRequestLock.withLock { $0 = nil }
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()

        if recognitionTask != nil {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self] in
                    await withCheckedContinuation { continuation in
                        guard let self, self.recognitionTask != nil else {
                            continuation.resume()
                            return
                        }
                        self.pendingFinalContinuation?.resume()
                        self.pendingFinalContinuation = continuation
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: timeoutDuration)
                }
                await group.next()
                group.cancelAll()
            }
        }

        stopCapture()
    }

    func stopCapture() {
        isFinishingCapture = false
        activeRequestLock.withLock { $0 = nil }
        pendingFinalContinuation?.resume()
        pendingFinalContinuation = nil
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        activeRecognizer = nil
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func makeConfiguredRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        if !configuredContextualStrings.isEmpty {
            request.contextualStrings = configuredContextualStrings
        }
        return request
    }

    private func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) {
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errText = error?.localizedDescription
            Task { @MainActor [weak self] in
                if let self, isFinal || error != nil {
                    self.pendingFinalContinuation?.resume()
                    self.pendingFinalContinuation = nil
                }
                onRecognitionEvent(text, isFinal, errText)
            }
        }
    }
}
