//
//  PocketTrackAIViewModel.swift
//  PocketTrack
//
//  Coordinates offline multi-turn chat, live token streaming, safe cancellation,
//  ephemeral/history deletion hygiene (P6-12), authorization enforcement (P6-03),
//  durable confirmation commits (P6-04), context usage telemetry, and on-device dictation.
//

import AVFoundation
import Foundation
import Observation
import Speech
import SwiftData

@Observable
@MainActor
final class PocketTrackAIViewModel {
    let modelManager: LocalModelManager
    let chatStorage: AIChatStorageService
    let committedDraftLedger: AICommittedDraftLedger

    var currentConversation: AIConversation
    var draftInput: String = ""
    var progressStage: AIProgressStage = .idle
    var streamingAssistantText: String = ""
    var errorMessage: String?
    var actionFeedbackMessage: String?
    var latestContextUsage: AIContextUsageSnapshot?

    var isDictating: Bool = false
    var dictationErrorMessage: String?

    private var activeTask: Task<Void, Never>?
    private var activeGenerationID: UUID?
    private var watchdog: Task<Void, Never>?
    private var turnStarted = ContinuousClock.now
    private var lastProgress = ContinuousClock.now
    private var lastObservedDeletionEpoch: Int
    private var lastObservedAuthRevision: Int

    private var speechRecognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var preDictationInput: String = ""

    init(
        modelManager: LocalModelManager? = nil,
        chatStorage: AIChatStorageService? = nil,
        committedDraftLedger: AICommittedDraftLedger? = nil
    ) {
        let resolvedManager = modelManager ?? .shared
        let resolvedStorage = chatStorage ?? .shared
        let resolvedLedger = committedDraftLedger ?? .shared
        self.modelManager = resolvedManager
        self.chatStorage = resolvedStorage
        self.committedDraftLedger = resolvedLedger
        self.lastObservedDeletionEpoch = resolvedStorage.deletionEpoch
        self.lastObservedAuthRevision = resolvedStorage.authorizationRevision

        if let latest = resolvedStorage.conversations.first, !resolvedStorage.privacySettings.defaultEphemeralMode {
            self.currentConversation = latest
        } else {
            self.currentConversation = AIConversation(
                isEphemeral: resolvedStorage.privacySettings.defaultEphemeralMode
            )
        }
    }

    var isGenerating: Bool {
        activeGenerationID != nil
    }

    func syncExternalStateChanges() {
        if chatStorage.deletionEpoch != lastObservedDeletionEpoch {
            lastObservedDeletionEpoch = chatStorage.deletionEpoch
            let deletedID = chatStorage.lastDeletedConversationID
            if deletedID == nil || deletedID == currentConversation.id || chatStorage.isConversationDeleted(currentConversation.id) {
                stopGeneration()
                let convID = currentConversation.id
                currentConversation = AIConversation(isEphemeral: chatStorage.privacySettings.defaultEphemeralMode)
                latestContextUsage = nil
                Task {
                    await modelManager.engine.invalidatePrefixCache(reason: "conversation_deleted_\(convID.uuidString)")
                }
            }
        }

        if chatStorage.authorizationRevision != lastObservedAuthRevision {
            lastObservedAuthRevision = chatStorage.authorizationRevision
            if isGenerating {
                stopGeneration()
            }
            Task {
                await modelManager.engine.invalidatePrefixCache(reason: "privacy_or_auth_changed")
            }
        }
    }

    func startNewConversation(ephemeral: Bool? = nil) {
        stopGeneration()
        let isEph = ephemeral ?? chatStorage.privacySettings.defaultEphemeralMode
        currentConversation = AIConversation(isEphemeral: isEph)
        latestContextUsage = nil
        errorMessage = nil
        actionFeedbackMessage = nil
        Task {
            await modelManager.engine.invalidatePrefixCache(reason: "new_conversation")
        }
    }

    func selectConversation(_ conversation: AIConversation) {
        syncExternalStateChanges()
        stopGeneration()
        guard !chatStorage.isConversationDeleted(conversation.id) else {
            startNewConversation()
            return
        }
        currentConversation = chatStorage.conversations.first { $0.id == conversation.id } ?? conversation
        latestContextUsage = nil
        errorMessage = nil
        actionFeedbackMessage = nil
        Task {
            await modelManager.engine.invalidatePrefixCache(reason: "conversation_switched")
        }
    }

    func toggleEphemeralMode() {
        currentConversation.isEphemeral.toggle()
        if currentConversation.isEphemeral {
            // Retroactively purge any previously stored copy when switching to Ephemeral (P6-12).
            chatStorage.removePersistedCopyForEphemeral(id: currentConversation.id)
            if let storageErr = chatStorage.lastStorageErrorMessage {
                errorMessage = storageErr
            }
        } else if !currentConversation.messages.isEmpty && !chatStorage.isConversationDeleted(currentConversation.id) {
            persistConversationIfAllowed(currentConversation)
        }
    }

    func setExecutionMode(_ mode: AIExecutionMode) {
        currentConversation.mode = mode
        if !currentConversation.isEphemeral && !currentConversation.messages.isEmpty {
            persistConversationIfAllowed(currentConversation)
        }
    }

    func sendCurrentDraft(in modelContext: ModelContext) {
        let trimmed = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        if isDictating {
            stopDictation()
        }
        draftInput = ""
        sendPrompt(trimmed, in: modelContext)
    }

    func sendPrompt(_ promptText: String, in modelContext: ModelContext) {
        syncExternalStateChanges()

        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        errorMessage = nil
        actionFeedbackMessage = nil

        let privacy = chatStorage.privacySettings
        let appLocked = AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked
        if privacy.requireAppUnlockForAI && appLocked {
            errorMessage = "PocketTrack is locked. Unlock the app before running AI queries."
            return
        }

        var userMsg = AIChatMessage(role: .user, content: trimmed)
        userMsg.turnStatus = .inProgress
        userMsg.turnMode = currentConversation.mode
        currentConversation.messages.append(userMsg)
        if currentConversation.title == "New PocketTrack AI Chat" || currentConversation.messages.count == 1 {
            currentConversation.title = String(trimmed.prefix(42))
        }
        currentConversation.updatedAt = .now
        if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(currentConversation.id) {
            persistConversationIfAllowed(currentConversation)
        }

        let generationID = userMsg.id
        activeGenerationID = generationID
        let conversationSnapshot = currentConversation
        streamingAssistantText = ""
        progressStage = .preparingContext

        turnStarted = .now
        lastProgress = turnStarted
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, self.activeGenerationID == generationID else { return }
                if self.lastProgress.duration(to: .now) >= .seconds(120) {
                    self.stopGeneration(timedOut: true)
                    return
                }
            }
        }
        activeTask = Task {
            guard self.activeGenerationID == generationID else { return }
            do {
                let result = try await AIAgentController.runTurn(
                    userText: trimmed,
                    conversation: conversationSnapshot,
                    modelContext: modelContext,
                    modelManager: self.modelManager,
                    chatStorage: self.chatStorage,
                    isAppLocked: AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked,
                    liveLockStatusProvider: {
                        AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked
                    },
                    onStageChange: { stage in
                        guard self.activeGenerationID == generationID else { return }
                        guard stage != .idle && stage != .failed && stage != .cancelled else { return }
                        if self.progressStage != stage { self.lastProgress = .now }
                        self.progressStage = stage
                    },
                    onStreamingText: { text in
                        guard self.activeGenerationID == generationID else { return }
                        if self.streamingAssistantText != text { self.lastProgress = .now }
                        self.streamingAssistantText = text
                    }
                )
                guard self.activeGenerationID == generationID, !Task.isCancelled else { return }
                var reply = result.assistantMessage
                reply.turnTelemetry = result.telemetry
                self.latestContextUsage = result.contextUsage
                self.currentConversation.memory = result.updatedMemory
                let status = reply.turnStatus ?? (reply.role == .systemNotice ? .failed : .completed)
                self.finish(generationID, status: status, message: reply)
            } catch {
                guard self.activeGenerationID == generationID else { return }
                let cancelled = error is CancellationError || (error as? LocalLLMError) == .cancelled
                    || (error as? LocalLLMError) == .authorizationRevoked || Task.isCancelled
                let notice = (error as? AIAgentResponseError)?.verifiedResults
                    ?? AIChatMessage(role: .systemNotice, content: error.localizedDescription)
                self.finish(generationID, status: cancelled ? .cancelled : .failed, message: notice)
            }
        }
    }

    private func finish(_ id: UUID, status: AITurnStatus, message: AIChatMessage) {
        guard activeGenerationID == id else { return }
        activeGenerationID = nil
        activeTask = nil
        watchdog?.cancel()
        watchdog = nil
        streamingAssistantText = ""
        let stage = progressStage.label
        progressStage = status == .failed ? .failed : status == .cancelled ? .cancelled : .idle
        guard currentConversation.messages.last?.id == id,
              !chatStorage.isConversationDeleted(currentConversation.id) else { return }
        let index = currentConversation.messages.count - 1
        currentConversation.messages[index].turnStatus = status
        var reply = message
        reply.turnMode = currentConversation.messages[index].turnMode
        reply.turnStatus = status
        if status == .failed || status == .cancelled {
            let elapsed = turnStarted.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            reply.diagnosticsSummary = "\(status.rawValue.capitalized) • \(stage) • \(ms) ms"
            if status == .failed {
                errorMessage = reply.content
                if draftInput.isEmpty { draftInput = currentConversation.messages[index].content }
            }
        }
        currentConversation.messages.append(reply)
        currentConversation.updatedAt = .now
        if !currentConversation.isEphemeral { persistConversationIfAllowed(currentConversation) }
    }

    func stopGeneration(timedOut: Bool = false) {
        guard let id = activeGenerationID else { return }
        activeTask?.cancel()
        let reason = timedOut ? "No progress for two minutes. Generation stopped. Please retry." : "Generation cancelled."
        finish(id, status: timedOut ? .failed : .cancelled, message: AIChatMessage(role: .systemNotice, content: reason))
        Task {
            guard activeGenerationID == nil else { return }
            await modelManager.engine.cancelActiveGeneration()
        }
    }

    func confirmActionDraft(messageID: UUID, draftID: UUID, in modelContext: ModelContext) {
        syncExternalStateChanges()
        errorMessage = nil
        actionFeedbackMessage = nil

        guard let mIdx = currentConversation.messages.firstIndex(where: { $0.id == messageID }),
              let dIdx = currentConversation.messages[mIdx].actionDrafts.firstIndex(where: { $0.id == draftID }) else {
            return
        }

        let draft = currentConversation.messages[mIdx].actionDrafts[dIdx]
        let isLocked = AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked

        do {
            let committed = try AITransactionDraftService.commitDraft(
                draft,
                in: modelContext,
                privacy: chatStorage.privacySettings,
                isAppLocked: isLocked,
                committedLedger: committedDraftLedger
            )
            currentConversation.messages[mIdx].actionDrafts[dIdx] = committed
            if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(currentConversation.id) {
                persistConversationIfAllowed(currentConversation)
            }
            actionFeedbackMessage = "Saved to PocketTrack."
        } catch {
            if let commitErr = error as? AIActionCommitError {
                switch commitErr {
                case .targetRecordModifiedExternally, .targetRecordNotFound:
                    var stale = draft
                    stale.status = .staleConflict
                    currentConversation.messages[mIdx].actionDrafts[dIdx] = stale
                case .actionAlreadyResolved:
                    var confirmed = draft
                    confirmed.status = .confirmed
                    currentConversation.messages[mIdx].actionDrafts[dIdx] = confirmed
                case .draftPreparationDisabled, .appLockedOrUnauthorized:
                    break
                }
                if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(currentConversation.id) {
                    persistConversationIfAllowed(currentConversation)
                }
            }
            errorMessage = error.localizedDescription
        }
    }

    func dismissActionDraft(messageID: UUID, draftID: UUID) {
        guard let mIdx = currentConversation.messages.firstIndex(where: { $0.id == messageID }),
              let dIdx = currentConversation.messages[mIdx].actionDrafts.firstIndex(where: { $0.id == draftID }) else {
            return
        }
        currentConversation.messages[mIdx].actionDrafts[dIdx].status = .dismissed
        if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(currentConversation.id) {
            persistConversationIfAllowed(currentConversation)
        }
    }

    func savePlanGoal(_ plan: AIPlanGoal) {
        chatStorage.savePlan(plan)
        if let storageErr = chatStorage.lastStorageErrorMessage {
            errorMessage = storageErr
        } else {
            actionFeedbackMessage = "Saved financial goal '\(plan.title)'."
        }
    }

    func togglePlanStep(messageID: UUID, planID: UUID, stepID: UUID) {
        if let mIdx = currentConversation.messages.firstIndex(where: { $0.id == messageID }),
           let pIdx = currentConversation.messages[mIdx].plans.firstIndex(where: { $0.id == planID }),
           let sIdx = currentConversation.messages[mIdx].plans[pIdx].steps.firstIndex(where: { $0.id == stepID }) {
            currentConversation.messages[mIdx].plans[pIdx].steps[sIdx].isCompleted.toggle()
            if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(currentConversation.id) {
                persistConversationIfAllowed(currentConversation)
            }
        }
        chatStorage.togglePlanStep(planID: planID, stepID: stepID)
        if let storageErr = chatStorage.lastStorageErrorMessage {
            errorMessage = storageErr
        }
    }

    private func persistConversationIfAllowed(_ conversation: AIConversation) {
        let saved = chatStorage.saveConversation(conversation)
        if !saved, let msg = chatStorage.lastStorageErrorMessage {
            errorMessage = msg
        }
    }

    // MARK: - On-Device Voice Dictation

    func toggleDictation() {
        if isDictating {
            stopDictation()
        } else {
            Task {
                await startOnDeviceDictation()
            }
        }
    }

    private func startOnDeviceDictation() async {
        dictationErrorMessage = nil

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-IN")) ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            dictationErrorMessage = "Speech recognition is currently unavailable. Use the keyboard microphone key instead."
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            dictationErrorMessage = "Offline on-device speech recognition is not downloaded for this locale; use the iOS keyboard dictation key to stay offline."
            return
        }

        let authStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard authStatus == .authorized else {
            dictationErrorMessage = "Enable Speech Recognition in iOS Settings to use the mic button."
            return
        }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            dictationErrorMessage = "Enable Microphone access in iOS Settings to dictate prompts."
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true

            preDictationInput = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
            self.speechRecognizer = recognizer
            self.audioEngine = engine
            self.recognitionRequest = request
            self.isDictating = true

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            try inputNode.__installTap(onBus: 0, bufferSize: 1024, format: format, error: ()) { buffer, _ in
                request.append(buffer)
            }

            engine.prepare()
            try engine.start()

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, err in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        let spoken = result.bestTranscription.formattedString
                        self.draftInput = self.preDictationInput.isEmpty ? spoken : "\(self.preDictationInput) \(spoken)"
                        if result.isFinal {
                            self.stopDictation()
                        }
                    } else if err != nil {
                        self.stopDictation()
                    }
                }
            }
        } catch {
            stopDictation()
            dictationErrorMessage = "Could not start on-device audio capture."
        }
    }

    func stopDictation() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isDictating = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
