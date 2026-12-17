//
//  VoiceCaptureViewModel.swift
//  PocketTrack
//
//  Native on-device Speech capture ViewModel for Stage B Voice Capture.
//  - Requests microphone & speech permissions strictly on demand
//  - Enforces `requiresOnDeviceRecognition = true` (never falls back to cloud)
//  - Shares `VoiceAudioSessionCoordinator.shared` and `MicrophoneOwnershipController`
//    with inline AI dictation so clients never compete for microphone ownership
//  - Uses iOS 27 `installAudioTap` + `AVAudioSession.DidBecomeInactiveMessage` /
//    `ResumptionRecommendationMessage` with availability-checked fallbacks
//  - Keeps ModelContext strictly on MainActor and passes only immutable Sendable values across closures
//

@preconcurrency import Speech
import AVFAudio
import Foundation
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

// MARK: - ViewModel

enum VoiceCapturePhase: Equatable, Sendable {
    case idle
    case requestingPermissions
    case listening
    case processing
    case readyToReview
    case permissionDenied(String)
    case unavailableOffline(String)
    case error(String)

    var coreState: EmeraldCoreState {
        switch self {
        case .idle: return .ready
        case .requestingPermissions, .processing: return .processing
        case .listening: return .listening
        case .readyToReview: return .completed
        case .permissionDenied, .unavailableOffline, .error: return .error
        }
    }

    var statusLabel: String {
        switch self {
        case .idle: return "Ready to listen on-device"
        case .requestingPermissions: return "Checking permissions…"
        case .listening: return "Listening on-device…"
        case .processing: return "Extracting details…"
        case .readyToReview: return "Review extracted details"
        case .permissionDenied: return "Permission required"
        case .unavailableOffline: return "Offline speech unavailable"
        case .error: return "Capture interrupted"
        }
    }
}

@Observable
@MainActor
final class VoiceCaptureViewModel {
    static let waveformBarCount = 32
    private static let maxAutoPauseContinuations = 6
    private static let liveParseThrottleInterval: Duration = .milliseconds(110)

    var transcript: String = ""
    var phase: VoiceCapturePhase = .idle
    var selectedLocaleIdentifier: String = "en-IN"
    var localeOptions: [VoiceSpeechLocaleOption] = []
    var waveformSamples: [CGFloat] = Array(repeating: 0.14, count: waveformBarCount)
    var normalizedAudioLevel: Double = 0.0
    var parseResult: SmartParseResult?
    var batchExtraction: VoiceBatchExtractionResult?
    var editableDrafts: [VoiceDraftItem] = []
    var highlightedNumberSpans: [NormalizedNumberSpan] = []
    var batchValidationErrors: [UUID: String] = [:]
    var batchGlobalError: String?
    var isCommittingBatch: Bool = false
    var hasCommittedCurrentBatch: Bool = false
    var isRefiningWithLLM: Bool = false
    var canOfferOptionalLLMRefine: Bool = false
    var resolvedCategories: [Category] = []
    var resolvedFriends: [Friend] = []
    private(set) var canResumeAfterInterruption: Bool = false

    // Strictly MainActor-bound reference (never passed into concurrent audio/notification closures).
    @ObservationIgnored private weak var boundModelContext: ModelContext?
    @ObservationIgnored private let audioSessionCoordinator: VoiceAudioSessionCoordinator
    @ObservationIgnored private let pipelineDriver: any VoiceCapturePipelineDriver
    @ObservationIgnored private let ownershipController: MicrophoneOwnershipController
    @ObservationIgnored private let llmAssistanceService: any VoiceLLMAssisting
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let ownershipID = UUID()

    @ObservationIgnored private var lifecycleGeneration: UInt64 = 0
    @ObservationIgnored private var activeDeactivationTask: Task<Void, Never>?
    @ObservationIgnored private var legacyObserverTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var modernObserverTokens: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored private var isObservingSessionEvents = false

    // Multi-clause pause continuation & deduplication state
    @ObservationIgnored private var committedSegments: [String] = []
    @ObservationIgnored private var activeSegmentTranscript: String = ""
    @ObservationIgnored private var lastObservedSegmentRaw: String = ""
    @ObservationIgnored private var pauseContinuationCount: Int = 0
    @ObservationIgnored private var isStoppingGracefully: Bool = false
    @ObservationIgnored private var debounceParseTask: Task<Void, Never>?
    @ObservationIgnored private var lastParseInstant: ContinuousClock.Instant = .now - .seconds(10)
    @ObservationIgnored private var currentBatchID = UUID()
    @ObservationIgnored private var committedBatchIDs: Set<UUID> = []

    // Cached snapshots populated once per session so live speech updates do not hammer SwiftData
    @ObservationIgnored private var cachedCategorySnapshots: [CategorySuggestionSnapshot] = []
    @ObservationIgnored private var cachedFriendSnapshots: [SmartFriendCandidateInput] = []
    @ObservationIgnored private var cachedHistoricalHints: [HistoricalCategoryHint] = []

    var supportedLocaleChoices: [(id: String, label: String)] {
        localeOptions.map { ($0.id, $0.label) }
    }

    init(
        audioSessionCoordinator: VoiceAudioSessionCoordinator? = nil,
        pipelineDriver: (any VoiceCapturePipelineDriver)? = nil,
        ownershipController: MicrophoneOwnershipController? = nil,
        llmAssistanceService: (any VoiceLLMAssisting)? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.audioSessionCoordinator = audioSessionCoordinator ?? .shared
        self.pipelineDriver = pipelineDriver ?? LiveVoiceCapturePipelineDriver()
        self.ownershipController = ownershipController ?? .shared
        self.llmAssistanceService = llmAssistanceService ?? LiveVoiceLLMAssistanceService.shared
        self.notificationCenter = notificationCenter
        self.localeOptions = self.pipelineDriver.supportedLocaleOptions()
    }

    // MARK: - Live Totals & Review Helpers

    var detectedTransactionCount: Int {
        editableDrafts.count
    }

    var shouldShowBatchReview: Bool {
        editableDrafts.count > 1 || (phase == .readyToReview && editableDrafts.count > 1)
    }

    var previewExpensesTotal: Decimal {
        editableDrafts.reduce(Decimal.zero) { total, item in
            guard item.operation == .expense, let val = item.parsedAmount else { return total }
            return total + val
        }
    }

    var previewIncomeTotal: Decimal {
        editableDrafts.reduce(Decimal.zero) { total, item in
            guard item.operation == .income, let val = item.parsedAmount else { return total }
            return total + val
        }
    }

    var previewFriendTotal: Decimal {
        editableDrafts.reduce(Decimal.zero) { total, item in
            guard let op = item.operation, !op.isPersonalTransaction, let val = item.parsedAmount else { return total }
            return total + val
        }
    }

    var hasMixedPersonalTypes: Bool {
        let hasExp = editableDrafts.contains { $0.operation == .expense && $0.parsedAmount != nil }
        let hasInc = editableDrafts.contains { $0.operation == .income && $0.parsedAmount != nil }
        return hasExp && hasInc
    }

    var missingPaymentItemCount: Int {
        editableDrafts.filter { $0.paymentMethod == nil }.count
    }

    isolated deinit {
        debounceParseTask?.cancel()
        removeObservers()
        ownershipController.release(ownerID: ownershipID)
        pipelineDriver.stopCapture()
        let coordinator = audioSessionCoordinator
        Task.detached {
            await coordinator.deactivateIfActive()
        }
    }

    func refreshLocaleOptions() {
        localeOptions = pipelineDriver.supportedLocaleOptions()
    }

    func startListening(in modelContext: ModelContext) async {
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration

        debounceParseTask?.cancel()
        debounceParseTask = nil
        tearDownCaptureAndResetWaveform()
        removeObservers()
        boundModelContext = modelContext
        canResumeAfterInterruption = false
        committedSegments = []
        activeSegmentTranscript = ""
        lastObservedSegmentRaw = ""
        pauseContinuationCount = 0
        isStoppingGracefully = false
        hasCommittedCurrentBatch = false
        lastParseInstant = .now - .seconds(10)
        batchValidationErrors = [:]
        batchGlobalError = nil
        currentBatchID = UUID()
        phase = .requestingPermissions

        refreshLocaleOptions()
        refreshCachedContextSnapshots(from: modelContext)
        pipelineDriver.configureCapturePreferences(contextualStrings: buildContextualStrings())

        ownershipController.acquire(ownerID: ownershipID, client: .voiceCapture) { [weak self] in
            self?.handlePreemptionByAnotherClient()
        }

        let (recognizer, permissionResult) = await pipelineDriver.checkAvailabilityAndRequestPermissions(
            localeIdentifier: selectedLocaleIdentifier
        )

        guard !Task.isCancelled,
              generation == lifecycleGeneration,
              ownershipController.isCurrentOwner(ownershipID) else {
            return
        }

        switch permissionResult {
        case .authorized:
            break
        case .speechDenied:
            ownershipController.release(ownerID: ownershipID)
            phase = .permissionDenied("Enable Speech Recognition for PocketTrack in iOS Settings to transcribe transactions privately on-device.")
            return
        case .microphoneDenied:
            ownershipController.release(ownerID: ownershipID)
            phase = .permissionDenied("Enable Microphone access for PocketTrack in iOS Settings to capture voice transactions.")
            return
        case .unavailableOffline(let message):
            ownershipController.release(ownerID: ownershipID)
            phase = .unavailableOffline(message)
            return
        }

        do {
            try await audioSessionCoordinator.configureAndActivate()
        } catch {
            if generation == lifecycleGeneration && !Task.isCancelled {
                ownershipController.release(ownerID: ownershipID)
                phase = .error("Unable to start on-device audio session: \(error.localizedDescription)")
            }
            return
        }

        // Handle cancellation/stop/preemption triggered while awaiting async audio session activation.
        guard !Task.isCancelled,
              generation == lifecycleGeneration,
              ownershipController.isCurrentOwner(ownershipID) else {
            scheduleAsyncSessionDeactivation()
            return
        }

        registerLifecycleObservers(for: generation)

        do {
            try pipelineDriver.startCapture(
                recognizer: recognizer,
                onWaveformLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        self?.pushWaveformSampleIfListening(level, generation: generation)
                    }
                },
                onRecognitionEvent: { [weak self] recognizedText, isFinal, errorDescription in
                    Task { @MainActor [weak self] in
                        self?.handleRecognitionEvent(
                            transcript: recognizedText,
                            isFinal: isFinal,
                            errorDescription: errorDescription,
                            generation: generation
                        )
                    }
                }
            )
            phase = .listening
        } catch {
            removeObservers()
            ownershipController.release(ownerID: ownershipID)
            tearDownCaptureAndResetWaveform()
            scheduleAsyncSessionDeactivation()
            if (error as NSError).code == 2 {
                phase = .unavailableOffline(error.localizedDescription)
            } else {
                phase = .error("Unable to start on-device audio engine: \(error.localizedDescription)")
            }
        }
    }

    /// Used by the UI Stop Listening button: gently closes microphone input and briefly awaits trailing
    /// speech recognition words before finalizing into Review.
    func finishListeningGracefully(in modelContext: ModelContext) async {
        let generation = lifecycleGeneration
        isStoppingGracefully = true
        debounceParseTask?.cancel()
        debounceParseTask = nil

        await pipelineDriver.finishCaptureAndAwaitFinal(timeoutDuration: .milliseconds(450))

        guard generation == lifecycleGeneration else { return }
        stopListening(in: modelContext)
    }

    func stopListening(in modelContext: ModelContext) {
        lifecycleGeneration &+= 1
        isStoppingGracefully = false
        debounceParseTask?.cancel()
        debounceParseTask = nil
        boundModelContext = modelContext

        let currentTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        tearDownCaptureAndResetWaveform()
        removeObservers()
        ownershipController.release(ownerID: ownershipID)
        scheduleAsyncSessionDeactivation()

        if !currentTranscript.isEmpty {
            phase = .processing
            reparseTranscript(in: modelContext)
            phase = .readyToReview
            refreshOptionalLLMAvailability()
        } else if case .listening = phase {
            phase = .idle
        } else if case .requestingPermissions = phase {
            phase = .idle
        }
    }

    func cancelListening() {
        lifecycleGeneration &+= 1
        isStoppingGracefully = false
        debounceParseTask?.cancel()
        debounceParseTask = nil
        boundModelContext = nil
        canResumeAfterInterruption = false
        tearDownCaptureAndResetWaveform()
        removeObservers()
        ownershipController.release(ownerID: ownershipID)
        scheduleAsyncSessionDeactivation()
        phase = .idle
    }

    func waitForPendingSessionWork() async {
        await activeDeactivationTask?.value
    }

    func reparseTranscript(in modelContext: ModelContext) {
        debounceParseTask?.cancel()
        debounceParseTask = nil
        boundModelContext = modelContext
        refreshCachedContextSnapshots(from: modelContext)
        performParseUsingCachedContext()
    }

    // MARK: - Batch Editing & Persistence

    func addBlankDraft(in modelContext: ModelContext) {
        refreshCachedContextSnapshots(from: modelContext)
        let defaultExpenseCat = resolvedCategories.first(where: { !$0.isArchived && ($0.kind == .expense || $0.kind == .both) })
        let newDraft = VoiceDraftItem(
            id: UUID(),
            sourceSegment: "",
            normalizedSegment: "",
            operation: .expense,
            operationStatus: .defaulted,
            ambiguousOperationOptions: [],
            amountText: "",
            amountStatus: .missing,
            amountCandidates: [],
            amountUncertaintyReason: nil,
            categoryID: defaultExpenseCat?.id,
            categoryStatus: defaultExpenseCat != nil ? .defaulted : .missing,
            categorySuggestions: CategorySuggestionResult(primary: nil, alternatives: []),
            paymentMethod: nil,
            paymentStatus: .missing,
            unsupportedPaymentName: nil,
            date: .now,
            dateStatus: .defaulted,
            dateCandidates: [],
            hasExplicitTime: false,
            isFutureDate: false,
            note: "",
            friendID: nil,
            friendResolution: SmartFriendResolution(status: .detected, matchedFriend: nil, candidates: [], rawExtractedName: nil),
            allowExcessAsAdvance: false,
            warnings: [],
            correctionSummary: nil
        )
        editableDrafts.append(newDraft)
        currentBatchID = UUID()
        hasCommittedCurrentBatch = false
        batchGlobalError = nil
        if phase == .idle {
            phase = .readyToReview
        }
    }

    func removeDraft(id: UUID) {
        editableDrafts.removeAll { $0.id == id }
        batchValidationErrors.removeValue(forKey: id)
        batchGlobalError = nil
        currentBatchID = UUID()
        hasCommittedCurrentBatch = false
    }

    func applyPaymentMethodToMissing(_ method: PaymentMethod) {
        for index in editableDrafts.indices where editableDrafts[index].paymentMethod == nil {
            editableDrafts[index].paymentMethod = method
            editableDrafts[index].paymentStatus = .detected
            batchValidationErrors.removeValue(forKey: editableDrafts[index].id)
        }
        batchGlobalError = nil
    }

    func clearBatchValidationError(for id: UUID) {
        batchValidationErrors.removeValue(forKey: id)
        batchGlobalError = nil
    }

    @discardableResult
    func commitBatch(
        in modelContext: ModelContext,
        operations: PersistenceContextOperations = .live
    ) -> VoiceBatchPersistenceService.CommitSummary? {
        guard !isCommittingBatch, !hasCommittedCurrentBatch else {
            return nil
        }

        batchGlobalError = nil
        let perItemErrors = VoiceBatchPersistenceService.validateBatch(editableDrafts, in: modelContext)
        batchValidationErrors = perItemErrors

        guard perItemErrors.isEmpty else {
            batchGlobalError = perItemErrors.values.first ?? "Fix highlighted fields before confirming."
            return nil
        }

        isCommittingBatch = true
        defer { isCommittingBatch = false }

        do {
            let summary = try VoiceBatchPersistenceService.commitBatch(
                editableDrafts,
                batchID: currentBatchID,
                committedBatchIDs: &committedBatchIDs,
                in: modelContext,
                operations: operations
            )
            hasCommittedCurrentBatch = true
            return summary
        } catch {
            batchGlobalError = error.localizedDescription
            return nil
        }
    }

    func refineWithOptionalLLM(in modelContext: ModelContext) async {
        guard !isRefiningWithLLM, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        refreshCachedContextSnapshots(from: modelContext)
        guard await llmAssistanceService.isReadyWithoutLoading() else {
            canOfferOptionalLLMRefine = false
            return
        }

        isRefiningWithLLM = true
        defer { isRefiningWithLLM = false }

        if let refined = await llmAssistanceService.refineComplexTranscript(
            transcript: transcript,
            categories: cachedCategorySnapshots,
            referenceDate: .now,
            calendar: .current
        ) {
            batchExtraction = refined
            editableDrafts = refined.items
            highlightedNumberSpans = refined.numberSpans
            currentBatchID = UUID()
            hasCommittedCurrentBatch = false
            batchValidationErrors = [:]
            batchGlobalError = nil
        }
    }

    /// Builds a validated `SmartAddConfirmedDraft` ONLY when a single unambiguous transaction was detected;
    /// returns `nil` for multi-transaction batches or when missing/ambiguous fields require review.
    func buildDirectConfirmedDraftIfComplete() -> SmartAddConfirmedDraft? {
        guard editableDrafts.count <= 1 else { return nil }
        guard let result = parseResult,
              let operation = result.operation.value,
              result.ambiguousOperationOptions.isEmpty,
              let amount = result.amount.value,
              amount > .zero,
              result.amount.status != .ambiguous,
              let payment = result.payment.method,
              !result.hasMultipleTransactionsSignal else {
            return nil
        }

        let dateValue = result.date.value ?? .now
        let noteValue = result.purposeNote.value ?? ""

        if operation.isPersonalTransaction, let txType = operation.personalTransactionType {
            let categoryID = result.categorySuggestions.primary?.categoryID
            guard categoryID != nil else { return nil }
            return .personal(
                SmartPersonalTransactionDraft(
                    type: txType,
                    amount: amount,
                    paymentMethod: payment,
                    categoryID: categoryID,
                    note: noteValue,
                    date: dateValue,
                    warnings: result.warnings
                )
            )
        }

        if let kind = operation.friendLedgerKind,
           let matchedFriend = result.friendResolution.matchedFriend,
           !result.friendResolution.hasAnyResolutionNeed {
            return .friendLedger(
                SmartFriendLedgerDraft(
                    friendID: matchedFriend.id,
                    ledgerKind: kind,
                    amount: amount,
                    paymentMethod: payment,
                    note: noteValue,
                    date: dateValue,
                    allowExcessAsAdvance: false,
                    warnings: result.warnings
                )
            )
        }

        return nil
    }

    // MARK: - MainActor State Transitions & Lifecycle Handlers

    func handleRecognitionEvent(
        transcript recognizedText: String?,
        isFinal: Bool,
        errorDescription: String?,
        generation: UInt64
    ) {
        guard generation == lifecycleGeneration else { return }

        if let recognizedText {
            let trimmedSegment = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)

            // Deduplicate identical partial callbacks (SFSpeechRecognizer frequently repeats identical strings)
            if trimmedSegment == lastObservedSegmentRaw && !isFinal {
                return
            }
            lastObservedSegmentRaw = trimmedSegment
            activeSegmentTranscript = trimmedSegment

            let combined = Self.combineTranscriptSegments(
                committed: committedSegments,
                activeSegment: activeSegmentTranscript
            )
            if combined != transcript {
                transcript = combined
                scheduleThrottledLiveParse()
            }

            if isFinal {
                if !trimmedSegment.isEmpty {
                    Self.appendUniqueSegment(&committedSegments, segment: trimmedSegment)
                }
                activeSegmentTranscript = ""
                lastObservedSegmentRaw = ""
                transcript = committedSegments.joined(separator: ", ")

                // If the user paused mid-recording (did NOT tap Stop) AND the live driver supports
                // seamless utterance continuation, keep listening for subsequent transactions.
                if !isStoppingGracefully,
                   case .listening = phase,
                   pipelineDriver.supportsSeamlessPauseContinuation,
                   pauseContinuationCount < Self.maxAutoPauseContinuations,
                   pipelineDriver.continueCaptureAfterPause(
                       onWaveformLevel: { [weak self] level in
                           Task { @MainActor [weak self] in
                               self?.pushWaveformSampleIfListening(level, generation: generation)
                           }
                       },
                       onRecognitionEvent: { [weak self] nextText, nextFinal, nextError in
                           Task { @MainActor [weak self] in
                               self?.handleRecognitionEvent(
                                   transcript: nextText,
                                   isFinal: nextFinal,
                                   errorDescription: nextError,
                                   generation: generation
                               )
                           }
                       }
                   ) {
                    pauseContinuationCount += 1
                    scheduleThrottledLiveParse()
                    return
                }

                if let context = boundModelContext {
                    stopListening(in: context)
                } else {
                    tearDownCaptureAndResetWaveform()
                    removeObservers()
                    ownershipController.release(ownerID: ownershipID)
                    scheduleAsyncSessionDeactivation()
                    phase = transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .idle : .readyToReview
                }
            }
        } else if let errorDescription {
            if case .listening = phase {
                lifecycleGeneration &+= 1
                debounceParseTask?.cancel()
                debounceParseTask = nil
                tearDownCaptureAndResetWaveform()
                removeObservers()
                ownershipController.release(ownerID: ownershipID)
                scheduleAsyncSessionDeactivation()

                if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    phase = .error("Speech capture stopped: \(errorDescription)")
                } else {
                    if let context = boundModelContext {
                        reparseTranscript(in: context)
                    }
                    phase = .readyToReview
                }
            }
        }
    }

    // MARK: - Private Parsing & Throttle Helpers

    private func refreshCachedContextSnapshots(from modelContext: ModelContext) {
        resolvedCategories = (try? modelContext.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        resolvedFriends = (try? modelContext.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))) ?? []
        let recentPersonal = ReceiptCategorySuggestionService.fetchRecentPersonalTransactions(in: modelContext, limit: 150)

        cachedCategorySnapshots = resolvedCategories.map {
            CategorySuggestionSnapshot(
                id: $0.id,
                name: $0.name,
                iconName: $0.iconName,
                colorHex: $0.colorHex,
                kind: $0.kind,
                sortOrder: $0.sortOrder,
                isArchived: $0.isArchived
            )
        }
        cachedFriendSnapshots = resolvedFriends.map {
            SmartFriendCandidateInput(id: $0.id, name: $0.name, balance: $0.balance)
        }
        cachedHistoricalHints = recentPersonal.compactMap { tx in
            guard tx.type.isPersonalTransaction,
                  let cat = tx.category,
                  !cat.isArchived else {
                return nil
            }
            return HistoricalCategoryHint(type: tx.type, note: tx.note, categoryID: cat.id)
        }
    }

    private func scheduleThrottledLiveParse() {
        let elapsed = ContinuousClock.now - lastParseInstant
        if elapsed >= Self.liveParseThrottleInterval {
            performParseUsingCachedContext()
        } else {
            debounceParseTask?.cancel()
            let remaining = Self.liveParseThrottleInterval - elapsed
            debounceParseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: remaining)
                guard !Task.isCancelled, let self else { return }
                self.performParseUsingCachedContext()
            }
        }
    }

    private func performParseUsingCachedContext() {
        lastParseInstant = .now
        let cleaned = VoiceTransactionExtractor.sanitizeTranscript(transcript)
        guard !cleaned.isEmpty else {
            parseResult = nil
            batchExtraction = nil
            editableDrafts = []
            highlightedNumberSpans = []
            currentBatchID = UUID()
            hasCommittedCurrentBatch = false
            return
        }

        let batch = VoiceTransactionExtractor.extract(
            cleaned,
            categories: cachedCategorySnapshots,
            friends: cachedFriendSnapshots,
            historicalHints: cachedHistoricalHints
        )
        batchExtraction = batch
        editableDrafts = batch.items
        highlightedNumberSpans = batch.numberSpans
        currentBatchID = UUID()
        hasCommittedCurrentBatch = false
        batchValidationErrors = [:]
        batchGlobalError = nil

        if batch.items.count <= 1 {
            parseResult = NaturalLanguageDraftParser.parse(
                cleaned,
                categories: cachedCategorySnapshots,
                friends: cachedFriendSnapshots,
                historicalHints: cachedHistoricalHints
            )
        } else {
            // Preserve non-destructive multi-signal summary without flattening individual drafts
            let singleSummary = NaturalLanguageDraftParser.parse(
                cleaned,
                categories: cachedCategorySnapshots,
                friends: cachedFriendSnapshots,
                historicalHints: cachedHistoricalHints
            )
            parseResult = singleSummary
        }
    }

    private func refreshOptionalLLMAvailability() {
        let service = llmAssistanceService
        Task { @MainActor [weak self] in
            let ready = await service.isReadyWithoutLoading()
            self?.canOfferOptionalLLMRefine = ready
        }
    }

    private func buildContextualStrings() -> [String] {
        var terms: [String] = [
            "rupees", "rupaye", "paise", "bucks", "INR",
            "UPI", "GPay", "Google Pay", "PhonePe", "Paytm", "cash",
            "hundred", "thousand", "lakh", "crore",
            "sau", "hazaar", "shambhar", "pannas", "didshe", "donshe", "adichshe", "pachshe",
            "breakfast", "lunch", "dinner", "chai", "tea", "coffee",
            "petrol", "diesel", "groceries", "rent", "salary",
            "yesterday", "today", "kal", "udya", "kharch"
        ]
        for category in resolvedCategories where !category.isArchived {
            terms.append(category.name)
        }
        return Array(terms.prefix(100))
    }

    nonisolated static func appendUniqueSegment(_ list: inout [String], segment: String) {
        let cleaned = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if let last = list.last?.lowercased() {
            let candidateLower = cleaned.lowercased()
            if last == candidateLower {
                return
            }
            if candidateLower.hasPrefix(last) && candidateLower.count > last.count {
                list[list.count - 1] = cleaned
                return
            }
        }
        list.append(cleaned)
    }

    nonisolated static func combineTranscriptSegments(committed: [String], activeSegment: String) -> String {
        var parts = committed
        let trimmedActive = activeSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedActive.isEmpty {
            appendUniqueSegment(&parts, segment: trimmedActive)
        }
        return parts.joined(separator: ", ")
    }

    func handleSystemInterruptionOrDeactivation(isInterruption: Bool, reasonLabel: String?) {
        let shouldInterrupt: Bool
        switch phase {
        case .listening, .requestingPermissions:
            shouldInterrupt = true
        default:
            shouldInterrupt = false
        }
        guard shouldInterrupt else { return }

        lifecycleGeneration &+= 1
        isStoppingGracefully = false
        debounceParseTask?.cancel()
        debounceParseTask = nil
        tearDownCaptureAndResetWaveform()
        removeObservers()
        ownershipController.release(ownerID: ownershipID)
        scheduleAsyncSessionDeactivation()

        let hasSpokenText = !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasSpokenText {
            if let context = boundModelContext {
                reparseTranscript(in: context)
            }
            phase = .readyToReview
        } else if isInterruption {
            let reasonSuffix = reasonLabel.map { " (\($0))" } ?? ""
            phase = .error("Audio capture paused due to a system interruption\(reasonSuffix). Tap Speak to try again.")
        } else {
            phase = .error("Audio session became inactive. Tap Speak to resume capturing.")
        }
    }

    private func handlePreemptionByAnotherClient() {
        lifecycleGeneration &+= 1
        isStoppingGracefully = false
        debounceParseTask?.cancel()
        debounceParseTask = nil
        let shouldTransitionPhase: Bool
        switch phase {
        case .listening, .requestingPermissions:
            shouldTransitionPhase = true
        default:
            shouldTransitionPhase = false
        }
        tearDownCaptureAndResetWaveform()
        removeObservers()
        guard shouldTransitionPhase else { return }

        let hasSpokenText = !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasSpokenText {
            if let context = boundModelContext {
                reparseTranscript(in: context)
            }
            phase = .readyToReview
        } else {
            phase = .idle
        }
    }

    func handleResumptionRecommendation(shouldResume: Bool) {
        canResumeAfterInterruption = shouldResume
    }

    // MARK: - Private Observer Management

    private func registerLifecycleObservers(for generation: UInt64) {
        removeObservers()
        isObservingSessionEvents = true
        let session = AVAudioSession.sharedInstance()

        if #available(iOS 27.0, *), notificationCenter === NotificationCenter.default {
            modernObserverTokens.append(
                notificationCenter.addObserver(
                    of: session,
                    for: AVAudioSession.DidBecomeInactiveMessage.self
                ) { [weak self] message in
                    guard let self, self.isObservingSessionEvents, self.lifecycleGeneration == generation else { return }
                    switch message.deactivationResult {
                    case .systemInterruption(let context):
                        self.handleSystemInterruptionOrDeactivation(
                            isInterruption: true,
                            reasonLabel: Self.interruptionReasonDescription(context.reason)
                        )
                    case .appDeactivated:
                        self.handleSystemInterruptionOrDeactivation(isInterruption: false, reasonLabel: nil)
                    @unknown default:
                        self.handleSystemInterruptionOrDeactivation(isInterruption: true, reasonLabel: nil)
                    }
                }
            )

            modernObserverTokens.append(
                notificationCenter.addObserver(
                    of: session,
                    for: AVAudioSession.ResumptionRecommendationMessage.self
                ) { [weak self] message in
                    guard let self, self.isObservingSessionEvents else { return }
                    self.handleResumptionRecommendation(shouldResume: message.recommendation == .shouldResume)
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
                    let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                    MainActor.assumeIsolated {
                        guard let self, self.isObservingSessionEvents else { return }
                        if #available(iOS 27.0, *) {
                            if rawType == 1 { // Began
                                self.handleSystemInterruptionOrDeactivation(isInterruption: true, reasonLabel: nil)
                            } else if rawType == 0, let rawOptions, rawOptions & 1 != 0 {
                                self.handleResumptionRecommendation(shouldResume: true)
                            }
                        } else if let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) {
                            switch type {
                            case .began:
                                self.handleSystemInterruptionOrDeactivation(isInterruption: true, reasonLabel: nil)
                            case .ended:
                                let shouldResume = rawOptions.map {
                                    AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume)
                                } ?? false
                                self.handleResumptionRecommendation(shouldResume: shouldResume)
                            @unknown default:
                                break
                            }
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
                    guard let self, self.isObservingSessionEvents else { return }
                    self.handleSystemInterruptionOrDeactivation(
                        isInterruption: false,
                        reasonLabel: nil
                    )
                }
            }
        )
        #endif
    }

    private func removeObservers() {
        isObservingSessionEvents = false
        for token in legacyObserverTokens {
            notificationCenter.removeObserver(token)
        }
        legacyObserverTokens.removeAll()
        for token in modernObserverTokens {
            notificationCenter.removeObserver(token)
        }
        modernObserverTokens.removeAll()
    }

    private func tearDownCaptureAndResetWaveform() {
        pipelineDriver.stopCapture()
        normalizedAudioLevel = 0.0
        waveformSamples = Array(repeating: 0.14, count: Self.waveformBarCount)
    }

    private func scheduleAsyncSessionDeactivation() {
        let coordinator = audioSessionCoordinator
        activeDeactivationTask = Task {
            await coordinator.deactivateIfActive()
        }
    }

    private func pushWaveformSampleIfListening(_ level: CGFloat, generation: UInt64) {
        guard generation == lifecycleGeneration, case .listening = phase else { return }
        normalizedAudioLevel = Double(level)
        var next = waveformSamples
        if !next.isEmpty {
            next.removeFirst()
        }
        next.append(max(0.12, min(1.0, level)))
        waveformSamples = next
    }

    @available(iOS 27.0, *)
    private static func interruptionReasonDescription(_ reason: AVAudioSession.InterruptionReason) -> String? {
        switch reason {
        case .builtInMicMuted:
            return "microphone muted"
        case .routeDisconnected:
            return "audio route disconnected"
        default:
            return nil
        }
    }

    // MARK: - Sendable RMS Extraction Helpers

    @available(iOS 27.0, *)
    nonisolated static func computeNormalizedRMS(from buffer: AVReadOnlyAudioPCMBuffer) -> CGFloat {
        let frameLength = buffer.frameLength
        guard frameLength > 0, buffer.format.channelCount > 0 else { return 0.12 }

        var sumSquares: Float = 0
        switch buffer.channelData(0) {
        case .float(let span):
            for idx in span.indices {
                let sample = span[idx]
                sumSquares += sample * sample
            }
        case .int16(let span):
            let scale = 1.0 / Float(Int16.max)
            for idx in span.indices {
                let sample = Float(span[idx]) * scale
                sumSquares += sample * sample
            }
        case .int32(let span):
            let scale = 1.0 / Float(Int32.max)
            for idx in span.indices {
                let sample = Float(span[idx]) * scale
                sumSquares += sample * sample
            }
        @unknown default:
            return 0.12
        }

        return normalizeRMSSum(sumSquares: sumSquares, frameCount: frameLength)
    }

    nonisolated static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData?[0] else { return 0.12 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0.12 }

        var sumSquares: Float = 0
        for idx in 0..<frameLength {
            let sample = channelData[idx]
            sumSquares += sample * sample
        }
        return normalizeRMSSum(sumSquares: sumSquares, frameCount: frameLength)
    }

    nonisolated private static func normalizeRMSSum(sumSquares: Float, frameCount: Int) -> CGFloat {
        guard frameCount > 0 else { return 0.12 }
        let rms = sqrt(sumSquares / Float(frameCount))
        let db = 20 * log10(max(rms, 1e-5))
        let normalized = max(0.0, min(1.0, (db + 50.0) / 45.0))
        return CGFloat(normalized)
    }
}
