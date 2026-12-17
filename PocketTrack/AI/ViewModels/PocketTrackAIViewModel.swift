//
//  PocketTrackAIViewModel.swift
//  PocketTrack
//
//  Coordinates offline multi-turn chat, live token streaming, safe cancellation,
//  ephemeral/history deletion hygiene (P6-12), authorization enforcement (P6-03),
//  durable confirmation commits (P6-04), context usage telemetry, and on-device dictation.
//

@preconcurrency import Speech
import AVFAudio
import Foundation
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

@Observable
@MainActor
final class PocketTrackAIViewModel {
    let modelManager: LocalModelManager
    let chatStorage: AIChatStorageService
    let committedDraftLedger: AICommittedDraftLedger

    var currentConversation: AIConversation
    var draftInput: String = ""
    var activeReportsContext: DeepLinkRouter.ReportsAIContext?
    var progressStage: AIProgressStage = .idle
    var streamingAssistantText: String = ""
    var errorMessage: String?
    var actionFeedbackMessage: String?
    var latestContextUsage: AIContextUsageSnapshot?

    var isDictating: Bool = false
    var dictationAudioLevel: Double = 0.0
    var dictationErrorMessage: String?

    @ObservationIgnored private var lastAppliedReportsContextID: UUID?

    private var activeTask: Task<Void, Never>?
    private var activeGenerationID: UUID?
    private var watchdog: Task<Void, Never>?
    private var turnStarted = ContinuousClock.now
    private var lastProgress = ContinuousClock.now
    private var lastStreamingPublishClock = ContinuousClock.now
    private var pendingStreamingText = ""
    private var streamingFlushTask: Task<Void, Never>?
    private var lastObservedDeletionEpoch: Int
    private var lastObservedAuthRevision: Int

    @ObservationIgnored private let audioSessionCoordinator: VoiceAudioSessionCoordinator
    @ObservationIgnored private let dictationDriver: any VoiceCapturePipelineDriver
    @ObservationIgnored private let ownershipController: MicrophoneOwnershipController
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let ownershipID = UUID()

    @ObservationIgnored private var dictationGeneration: UInt64 = 0
    @ObservationIgnored private var activeDictationTask: Task<Void, Never>?
    @ObservationIgnored private var activeDeactivationTask: Task<Void, Never>?
    @ObservationIgnored private var legacyObserverTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var modernObserverTokens: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored private var isObservingDictationEvents = false
    @ObservationIgnored private var preDictationInput: String = ""

    @ObservationIgnored private var activeConversationID: UUID?
    @ObservationIgnored private var engineControlTask: Task<Void, Never>?
    @ObservationIgnored private var pendingReportsContextForTurn: DeepLinkRouter.ReportsAIContext?

    init(
        modelManager: LocalModelManager? = nil,
        chatStorage: AIChatStorageService? = nil,
        committedDraftLedger: AICommittedDraftLedger? = nil,
        audioSessionCoordinator: VoiceAudioSessionCoordinator? = nil,
        dictationDriver: (any VoiceCapturePipelineDriver)? = nil,
        ownershipController: MicrophoneOwnershipController? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        let resolvedManager = modelManager ?? .shared
        let resolvedStorage = chatStorage ?? .shared
        let resolvedLedger = committedDraftLedger ?? .shared
        self.modelManager = resolvedManager
        self.chatStorage = resolvedStorage
        self.committedDraftLedger = resolvedLedger
        self.audioSessionCoordinator = audioSessionCoordinator ?? .shared
        self.dictationDriver = dictationDriver ?? LiveVoiceCapturePipelineDriver()
        self.ownershipController = ownershipController ?? .shared
        self.notificationCenter = notificationCenter
        self.lastObservedDeletionEpoch = resolvedStorage.deletionEpoch
        self.lastObservedAuthRevision = resolvedStorage.authorizationRevision

        if let latest = resolvedStorage.conversations.first,
           !resolvedStorage.privacySettings.defaultEphemeralMode,
           !resolvedStorage.isConversationDeleted(latest.id) {
            self.currentConversation = latest
        } else {
            self.currentConversation = AIConversation(
                isEphemeral: resolvedStorage.privacySettings.defaultEphemeralMode
            )
        }
    }

    isolated deinit {
        activeGenerationID = nil
        activeConversationID = nil
        activeTask?.cancel()
        watchdog?.cancel()
        streamingFlushTask?.cancel()
        activeDictationTask?.cancel()
        activeDeactivationTask?.cancel()
        engineControlTask?.cancel()
        removeDictationObservers()
        ownershipController.release(ownerID: ownershipID)
        dictationDriver.stopCapture()
        let coordinator = audioSessionCoordinator
        Task.detached {
            await coordinator.deactivateIfActive()
        }
    }

    var isGenerating: Bool {
        activeGenerationID != nil
    }

    private func isCurrentGeneration(_ generationID: UUID, for conversationID: UUID) -> Bool {
        activeGenerationID == generationID && activeConversationID == conversationID
    }

    private func scheduleSerializedEngineOperation(
        cancelGeneration: Bool,
        invalidatePrefixReason: String?
    ) {
        let engine = modelManager.engine
        let prior = engineControlTask
        engineControlTask = Task {
            _ = await prior?.value
            if cancelGeneration {
                await engine.cancelActiveGeneration()
            }
            if let invalidatePrefixReason {
                await engine.invalidatePrefixCache(reason: invalidatePrefixReason)
            }
        }
    }

    private func cancelActiveTurnForConversationTransition(invalidatePrefixReason: String?) {
        let hadActiveTurn = activeGenerationID != nil || activeTask != nil
        activeGenerationID = nil
        activeConversationID = nil
        activeTask?.cancel()
        activeTask = nil
        watchdog?.cancel()
        watchdog = nil
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        pendingStreamingText = ""
        streamingAssistantText = ""
        progressStage = .idle
        AmbientRuntimeObserver.shared.isLocalInferenceActive = false

        if hadActiveTurn || invalidatePrefixReason != nil {
            scheduleSerializedEngineOperation(
                cancelGeneration: hadActiveTurn,
                invalidatePrefixReason: modelManager.activeModel != nil ? invalidatePrefixReason : nil
            )
        }
    }

    func syncExternalStateChanges() {
        var didHandleDeletion = false
        if chatStorage.deletionEpoch != lastObservedDeletionEpoch {
            lastObservedDeletionEpoch = chatStorage.deletionEpoch
            let deletedID = chatStorage.lastDeletedConversationID
            if deletedID == nil || deletedID == currentConversation.id || chatStorage.isConversationDeleted(currentConversation.id) {
                let removedID = currentConversation.id
                stopDictation()
                cancelActiveTurnForConversationTransition(invalidatePrefixReason: "conversation_deleted_\(removedID.uuidString)")
                currentConversation = chatStorage.preferredFallbackConversation(excluding: removedID)
                activeReportsContext = nil
                pendingReportsContextForTurn = nil
                lastAppliedReportsContextID = nil
                draftInput = ""
                latestContextUsage = nil
                errorMessage = nil
                actionFeedbackMessage = nil
                didHandleDeletion = true
            }
        }

        if chatStorage.authorizationRevision != lastObservedAuthRevision {
            lastObservedAuthRevision = chatStorage.authorizationRevision
            if isGenerating && !didHandleDeletion {
                stopGeneration()
            }
            scheduleSerializedEngineOperation(cancelGeneration: false, invalidatePrefixReason: "privacy_or_auth_changed")
        }
    }

    func startNewConversation(ephemeral: Bool? = nil) {
        stopDictation()
        cancelActiveTurnForConversationTransition(invalidatePrefixReason: "new_conversation")
        let isEph = ephemeral ?? chatStorage.privacySettings.defaultEphemeralMode
        currentConversation = AIConversation(isEphemeral: isEph)
        draftInput = ""
        activeReportsContext = nil
        pendingReportsContextForTurn = nil
        lastAppliedReportsContextID = nil
        latestContextUsage = nil
        errorMessage = nil
        actionFeedbackMessage = nil
    }

    @discardableResult
    func applyReportsContext(
        _ context: DeepLinkRouter.ReportsAIContext,
        isAppLocked: Bool = false
    ) -> Bool {
        guard lastAppliedReportsContextID != context.id else {
            return false
        }
        lastAppliedReportsContextID = context.id
        errorMessage = nil
        dictationErrorMessage = nil

        let privacy = chatStorage.privacySettings
        let hasModel = modelManager.activeModel != nil

        if isGenerating {
            draftInput = context.prompt
            activeReportsContext = context
            pendingReportsContextForTurn = context
            actionFeedbackMessage = "Prepared Reports question (\(context.badgeSummary)) in the composer. Wait for the current reply or tap Stop before sending."
            return true
        }

        if !currentConversation.messages.isEmpty {
            startNewConversation()
            lastAppliedReportsContextID = context.id
        }

        draftInput = context.prompt
        activeReportsContext = context
        pendingReportsContextForTurn = context

        if privacy.requireAppUnlockForAI && isAppLocked {
            actionFeedbackMessage = "Unlock PocketTrack to run AI queries. Your Reports question (\(context.badgeSummary)) is ready in the composer."
        } else if !privacy.allowFinancialDataAccess {
            actionFeedbackMessage = "Financial data access is turned off in AI Privacy Settings. Review settings or edit your question before sending."
        } else if !hasModel {
            actionFeedbackMessage = "No offline AI model installed yet. Tap Setup Offline Model when ready — your Reports question (\(context.badgeSummary)) is preserved."
        } else {
            actionFeedbackMessage = "Loaded Reports context (\(context.badgeSummary)). Review and tap Send when ready."
        }
        return true
    }

    func clearReportsContext() {
        activeReportsContext = nil
        pendingReportsContextForTurn = nil
        actionFeedbackMessage = nil
    }

    func selectConversation(_ conversation: AIConversation) {
        syncExternalStateChanges()
        stopDictation()
        let wasAlreadyCurrent = conversation.id == currentConversation.id && !isGenerating
        if !wasAlreadyCurrent {
            cancelActiveTurnForConversationTransition(invalidatePrefixReason: "conversation_switched")
        }
        guard !chatStorage.isConversationDeleted(conversation.id) else {
            startNewConversation()
            return
        }
        currentConversation = chatStorage.conversations.first { $0.id == conversation.id } ?? conversation
        currentConversation.messages = AIChatStorageService.deduplicatedMessages(currentConversation.messages)
        activeReportsContext = nil
        pendingReportsContextForTurn = nil
        lastAppliedReportsContextID = nil
        latestContextUsage = nil
        errorMessage = nil
        actionFeedbackMessage = nil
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
        syncExternalStateChanges()
        let trimmed = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        guard !chatStorage.isConversationDeleted(currentConversation.id) else { return }

        let appLocked = AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked
        if chatStorage.privacySettings.requireAppUnlockForAI && appLocked {
            errorMessage = "PocketTrack is locked. Unlock the app before running AI queries."
            return
        }

        if isDictating {
            stopDictation()
        }
        draftInput = ""
        let reportsContext = activeReportsContext ?? pendingReportsContextForTurn
        activeReportsContext = nil
        pendingReportsContextForTurn = reportsContext
        sendPrompt(trimmed, in: modelContext)
    }

    func sendPrompt(_ promptText: String, in modelContext: ModelContext) {
        syncExternalStateChanges()

        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        let targetConversationID = currentConversation.id
        guard !chatStorage.isConversationDeleted(targetConversationID) else { return }
        errorMessage = nil
        actionFeedbackMessage = nil

        let privacy = chatStorage.privacySettings
        let appLocked = AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked
        if privacy.requireAppUnlockForAI && appLocked {
            errorMessage = "PocketTrack is locked. Unlock the app before running AI queries."
            return
        }

        let capturedReportsContext = pendingReportsContextForTurn ?? activeReportsContext
        pendingReportsContextForTurn = nil
        activeReportsContext = nil

        var userMsg = AIChatMessage(role: .user, content: trimmed)
        userMsg.turnStatus = .inProgress
        userMsg.turnMode = currentConversation.mode
        currentConversation.messages.append(userMsg)
        if currentConversation.title == "New PocketTrack AI Chat" || currentConversation.messages.count == 1 {
            currentConversation.title = String(trimmed.prefix(42))
        }
        currentConversation.updatedAt = .now
        if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(targetConversationID) {
            persistConversationIfAllowed(currentConversation)
        }

        let generationID = userMsg.id
        activeGenerationID = generationID
        activeConversationID = targetConversationID
        AmbientRuntimeObserver.shared.isLocalInferenceActive = true
        let conversationSnapshot = currentConversation
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        pendingStreamingText = ""
        streamingAssistantText = ""
        progressStage = .preparingContext

        turnStarted = .now
        lastProgress = turnStarted
        let pendingEngineControl = engineControlTask
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, self.isCurrentGeneration(generationID, for: targetConversationID) else { return }
                if self.lastProgress.duration(to: .now) >= .seconds(120) {
                    self.stopGeneration(timedOut: true)
                    return
                }
            }
        }
        activeTask = Task { [weak self] in
            _ = await pendingEngineControl?.value
            guard let self,
                  self.isCurrentGeneration(generationID, for: targetConversationID),
                  !self.chatStorage.isConversationDeleted(targetConversationID),
                  !Task.isCancelled else {
                return
            }
            do {
                let effectiveUserText: String = {
                    guard let ctx = capturedReportsContext else { return trimmed }
                    let isoStart = FinancialQueryService.isoDayString(ctx.startDate)
                    let isoEnd = FinancialQueryService.isoDayString(ctx.endDate)
                    if trimmed.contains(isoStart) && trimmed.contains(isoEnd) {
                        return trimmed
                    }
                    let catNote = ctx.selectedCategoryName.map { " category \($0)" } ?? ""
                    return "\(trimmed) [Period context: \(isoStart) to \(isoEnd)\(catNote)]"
                }()
                let result = try await AIAgentController.runTurn(
                    userText: effectiveUserText,
                    conversation: conversationSnapshot,
                    modelContext: modelContext,
                    modelManager: self.modelManager,
                    chatStorage: self.chatStorage,
                    isAppLocked: AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked,
                    liveLockStatusProvider: {
                        AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked
                    },
                    onStageChange: { stage in
                        guard self.isCurrentGeneration(generationID, for: targetConversationID),
                              !self.chatStorage.isConversationDeleted(targetConversationID) else { return }
                        guard stage != .idle && stage != .failed && stage != .cancelled else { return }
                        if self.progressStage != stage { self.lastProgress = .now }
                        self.progressStage = stage
                    },
                    onStreamingText: { [weak self] text in
                        self?.handleStreamingText(text, generationID: generationID, conversationID: targetConversationID)
                    }
                )
                guard self.isCurrentGeneration(generationID, for: targetConversationID),
                      !self.chatStorage.isConversationDeleted(targetConversationID),
                      !Task.isCancelled else { return }
                var reply = result.assistantMessage
                reply.turnTelemetry = result.telemetry
                self.latestContextUsage = result.contextUsage
                self.currentConversation.memory = result.updatedMemory
                let status = reply.turnStatus ?? (reply.role == .systemNotice ? .failed : .completed)
                self.finish(generationID, conversationID: targetConversationID, status: status, message: reply)
            } catch {
                guard self.isCurrentGeneration(generationID, for: targetConversationID),
                      !self.chatStorage.isConversationDeleted(targetConversationID) else { return }
                let cancelled = error is CancellationError || (error as? LocalLLMError) == .cancelled
                    || (error as? LocalLLMError) == .authorizationRevoked || Task.isCancelled
                let classification: AIFailureClassification? = {
                    if cancelled { return .generationCancellation }
                    if let respErr = error as? AIAgentResponseError {
                        return respErr.classification
                    }
                    if let llmErr = error as? LocalLLMError {
                        switch llmErr {
                        case .promptExceedsContext: return .contextExhaustion
                        case .decodingFailed, .tokenizationFailed, .grammarCompilationFailed: return .nativeDecodingFailure
                        case .thermalProtectionStop, .memoryPressureStop, .resourceGuardBlocked: return .thermalOrMemoryProtection
                        case .classifiedFailure(let cls, _, _): return cls
                        case .cancelled, .authorizationRevoked: return .generationCancellation
                        case .engineBusy: return .conversationLifecycleConflict
                        case .responseIncomplete: return .malformedStructuredOutput
                        case .modelFileMissing, .invalidModelFormat, .modelLoadFailed, .contextCreationFailed, .noModelLoaded:
                            return .nativeDecodingFailure
                        }
                    }
                    return .nativeDecodingFailure
                }()
                var notice = (error as? AIAgentResponseError)?.verifiedResults
                    ?? AIChatMessage(role: .systemNotice, content: error.localizedDescription)
                if notice.failureClassification == nil {
                    notice.failureClassification = classification
                }
                self.finish(generationID, conversationID: targetConversationID, status: cancelled ? .cancelled : .failed, message: notice)
            }
        }
    }

    private func handleStreamingText(_ text: String, generationID: UUID, conversationID: UUID) {
        guard isCurrentGeneration(generationID, for: conversationID),
              !chatStorage.isConversationDeleted(conversationID) else { return }
        lastProgress = .now
        pendingStreamingText = text
        let elapsed = lastStreamingPublishClock.duration(to: .now)
        if elapsed >= .milliseconds(50) || streamingAssistantText.isEmpty {
            streamingFlushTask?.cancel()
            streamingFlushTask = nil
            lastStreamingPublishClock = .now
            if streamingAssistantText != text {
                streamingAssistantText = text
            }
        } else if streamingFlushTask == nil {
            streamingFlushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self,
                      self.isCurrentGeneration(generationID, for: conversationID),
                      !self.chatStorage.isConversationDeleted(conversationID) else { return }
                self.streamingFlushTask = nil
                self.lastStreamingPublishClock = .now
                let flushed = self.pendingStreamingText
                if self.streamingAssistantText != flushed {
                    self.streamingAssistantText = flushed
                }
            }
        }
    }

    private func finish(_ id: UUID, conversationID: UUID, status: AITurnStatus, message: AIChatMessage) {
        guard isCurrentGeneration(id, for: conversationID) else { return }
        activeGenerationID = nil
        activeConversationID = nil
        AmbientRuntimeObserver.shared.isLocalInferenceActive = false
        activeTask = nil
        watchdog?.cancel()
        watchdog = nil
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        pendingStreamingText = ""
        streamingAssistantText = ""
        let stage = progressStage.label
        progressStage = status == .failed ? .failed : status == .cancelled ? .cancelled : .idle
        guard currentConversation.id == conversationID,
              !chatStorage.isConversationDeleted(conversationID),
              let index = currentConversation.messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        currentConversation.messages[index].turnStatus = status
        var reply = message
        reply.turnMode = currentConversation.messages[index].turnMode
        reply.turnStatus = status
        if status == .failed || status == .cancelled {
            let elapsed = turnStarted.duration(to: .now).components
            let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            if reply.diagnosticsSummary == nil {
                let tag = reply.failureClassification.map { " • \($0.rawValue)" } ?? ""
                reply.diagnosticsSummary = "\(status.rawValue.capitalized) • \(stage)\(tag) • \(ms) ms"
            }
            if status == .failed {
                errorMessage = reply.content
                if draftInput.isEmpty { draftInput = currentConversation.messages[index].content }
            }
        }
        currentConversation.messages.append(reply)
        currentConversation.messages = AIChatStorageService.deduplicatedMessages(currentConversation.messages)
        currentConversation.updatedAt = .now
        if !currentConversation.isEphemeral && !chatStorage.isConversationDeleted(conversationID) {
            persistConversationIfAllowed(currentConversation)
        }
    }

    func stopGeneration(timedOut: Bool = false) {
        guard let id = activeGenerationID, let convID = activeConversationID else { return }
        activeTask?.cancel()
        let reason = timedOut ? "No progress for two minutes. Generation stopped. Please retry." : "Generation cancelled."
        var notice = AIChatMessage(role: .systemNotice, content: reason)
        notice.failureClassification = .generationCancellation
        finish(id, conversationID: convID, status: timedOut ? .failed : .cancelled, message: notice)
        scheduleSerializedEngineOperation(cancelGeneration: true, invalidatePrefixReason: nil)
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
            AppHaptics.shared.operationSucceeded()
            actionFeedbackMessage = "Saved to PocketTrack."
        } catch {
            AppHaptics.shared.operationFailed()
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
            activeDictationTask?.cancel()
            activeDictationTask = Task { [weak self] in
                await self?.startOnDeviceDictation()
            }
        }
    }

    func startOnDeviceDictation(localeIdentifier: String = "en-IN") async {
        guard !isGenerating else { return }

        dictationGeneration &+= 1
        let generation = dictationGeneration
        dictationErrorMessage = nil

        dictationDriver.stopCapture()
        removeDictationObservers()

        ownershipController.acquire(ownerID: ownershipID, client: .aiDictation) { [weak self] in
            self?.handleDictationPreemption()
        }

        let (recognizer, permissionResult) = await dictationDriver.checkAvailabilityAndRequestPermissions(
            localeIdentifier: localeIdentifier
        )

        guard !Task.isCancelled,
              generation == dictationGeneration,
              ownershipController.isCurrentOwner(ownershipID) else {
            return
        }

        switch permissionResult {
        case .authorized:
            break
        case .speechDenied:
            ownershipController.release(ownerID: ownershipID)
            dictationErrorMessage = "Enable Speech Recognition in iOS Settings to use the mic button."
            return
        case .microphoneDenied:
            ownershipController.release(ownerID: ownershipID)
            dictationErrorMessage = "Enable Microphone access in iOS Settings to dictate prompts."
            return
        case .unavailableOffline(let message):
            ownershipController.release(ownerID: ownershipID)
            dictationErrorMessage = message
            return
        }

        do {
            try await audioSessionCoordinator.configureAndActivate()
        } catch {
            if generation == dictationGeneration && !Task.isCancelled {
                ownershipController.release(ownerID: ownershipID)
                dictationErrorMessage = "Could not start on-device audio capture."
            }
            return
        }

        guard !Task.isCancelled,
              generation == dictationGeneration,
              ownershipController.isCurrentOwner(ownershipID) else {
            if ownershipController.isCurrentOwner(ownershipID) {
                ownershipController.release(ownerID: ownershipID)
                scheduleDictationSessionDeactivation()
            }
            return
        }

        registerDictationObservers(for: generation)
        preDictationInput = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            try dictationDriver.startCapture(
                recognizer: recognizer,
                onWaveformLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        guard let self, generation == self.dictationGeneration, self.isDictating else { return }
                        let clamped = min(max(Double(level), 0.0), 1.0)
                        // Exponential smoothing from live microphone buffer without synthetic noise
                        self.dictationAudioLevel = self.dictationAudioLevel * 0.65 + clamped * 0.35
                    }
                },
                onRecognitionEvent: { [weak self] recognizedText, isFinal, errorDescription in
                    Task { @MainActor [weak self] in
                        self?.handleDictationRecognitionEvent(
                            transcript: recognizedText,
                            isFinal: isFinal,
                            errorDescription: errorDescription,
                            generation: generation
                        )
                    }
                }
            )
            dictationAudioLevel = 0.0
            isDictating = true
        } catch {
            removeDictationObservers()
            dictationDriver.stopCapture()
            ownershipController.release(ownerID: ownershipID)
            isDictating = false
            dictationAudioLevel = 0.0
            scheduleDictationSessionDeactivation()
            dictationErrorMessage = "Could not start on-device audio capture."
        }
    }

    func stopDictation() {
        dictationGeneration &+= 1
        activeDictationTask?.cancel()
        activeDictationTask = nil
        dictationDriver.stopCapture()
        removeDictationObservers()

        let hadOwnership = ownershipController.isCurrentOwner(ownershipID)
        ownershipController.release(ownerID: ownershipID)
        let wasDictating = isDictating
        isDictating = false
        dictationAudioLevel = 0.0

        if hadOwnership || wasDictating {
            scheduleDictationSessionDeactivation()
        }
    }

    func waitForPendingDictationWork() async {
        await activeDictationTask?.value
        await activeDeactivationTask?.value
    }

    private func handleDictationRecognitionEvent(
        transcript recognizedText: String?,
        isFinal: Bool,
        errorDescription: String?,
        generation: UInt64
    ) {
        guard generation == dictationGeneration, isDictating else { return }

        if let recognizedText {
            draftInput = preDictationInput.isEmpty ? recognizedText : "\(preDictationInput) \(recognizedText)"
            if isFinal {
                stopDictation()
            }
        } else if let errorDescription {
            let previousTrimmed = preDictationInput
            stopDictation()
            if draftInput.trimmingCharacters(in: .whitespacesAndNewlines) == previousTrimmed {
                dictationErrorMessage = "Dictation stopped: \(errorDescription)"
            }
        }
    }

    private func handleDictationInterruptionOrDeactivation(isInterruption: Bool) {
        guard isDictating || ownershipController.isCurrentOwner(ownershipID) else { return }

        let previousTrimmed = preDictationInput
        dictationGeneration &+= 1
        activeDictationTask?.cancel()
        activeDictationTask = nil
        dictationDriver.stopCapture()
        removeDictationObservers()
        ownershipController.release(ownerID: ownershipID)
        isDictating = false
        dictationAudioLevel = 0.0
        scheduleDictationSessionDeactivation()

        if isInterruption && draftInput.trimmingCharacters(in: .whitespacesAndNewlines) == previousTrimmed {
            dictationErrorMessage = "Dictation paused due to an audio interruption. Tap the mic to continue."
        }
    }

    private func handleDictationPreemption() {
        dictationGeneration &+= 1
        activeDictationTask?.cancel()
        activeDictationTask = nil
        dictationDriver.stopCapture()
        removeDictationObservers()
        isDictating = false
        dictationAudioLevel = 0.0
    }

    private func registerDictationObservers(for generation: UInt64) {
        removeDictationObservers()
        isObservingDictationEvents = true
        let session = AVAudioSession.sharedInstance()

        if #available(iOS 27.0, *), notificationCenter === NotificationCenter.default {
            modernObserverTokens.append(
                notificationCenter.addObserver(
                    of: session,
                    for: AVAudioSession.DidBecomeInactiveMessage.self
                ) { [weak self] message in
                    guard let self, self.isObservingDictationEvents, self.dictationGeneration == generation else { return }
                    switch message.deactivationResult {
                    case .systemInterruption:
                        self.handleDictationInterruptionOrDeactivation(isInterruption: true)
                    case .appDeactivated:
                        self.handleDictationInterruptionOrDeactivation(isInterruption: false)
                    @unknown default:
                        self.handleDictationInterruptionOrDeactivation(isInterruption: true)
                    }
                }
            )
        } else {
            legacyObserverTokens.append(
                notificationCenter.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    MainActor.assumeIsolated {
                        guard let self, self.isObservingDictationEvents, self.dictationGeneration == generation else { return }
                        if #available(iOS 27.0, *) {
                            if rawType == 1 {
                                self.handleDictationInterruptionOrDeactivation(isInterruption: true)
                            }
                        } else if let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType), type == .began {
                            self.handleDictationInterruptionOrDeactivation(isInterruption: true)
                        }
                    }
                }
            )
        }

        #if canImport(UIKit)
        legacyObserverTokens.append(
            notificationCenter.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isObservingDictationEvents, self.dictationGeneration == generation else { return }
                    self.handleDictationInterruptionOrDeactivation(isInterruption: false)
                }
            }
        )
        #endif
    }

    private func removeDictationObservers() {
        isObservingDictationEvents = false
        for token in legacyObserverTokens {
            notificationCenter.removeObserver(token)
        }
        legacyObserverTokens.removeAll()
        for token in modernObserverTokens {
            notificationCenter.removeObserver(token)
        }
        modernObserverTokens.removeAll()
    }

    private func scheduleDictationSessionDeactivation() {
        let coordinator = audioSessionCoordinator
        activeDeactivationTask = Task {
            await coordinator.deactivateIfActive()
        }
    }
}
