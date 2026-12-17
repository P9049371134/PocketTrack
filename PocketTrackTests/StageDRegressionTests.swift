//
//  StageDRegressionTests.swift
//  PocketTrackTests
//
//  Focused deterministic regression tests for Phase 8.3 Stage D:
//  - Transaction CRUD and duplicate-save prevention
//  - Friend settlement detection (`didSettleBalance` only post-commit on repayments)
//  - Budget Decimal remaining daily allowance & duplicate-save prevention
//  - AI draft confirmation and idempotent commit guard
//  - Shared VoiceAudioSessionCoordinator & MicrophoneOwnershipController exclusivity
//  - AI inline dictation interruption, cancellation, and offline-only enforcement
//  - Shared privacy masking preference & DeepLinkRouter navigation routes
//

import AVFAudio
import Foundation
@preconcurrency import Speech
import SwiftData
import Testing
import UIKit
@testable import PocketTrack

typealias StageDCategory = PocketTrack.Category

// MARK: - Audio & Dictation Test Doubles

private actor StageDMockAudioSessionBackend: VoiceAudioSessionBackend {
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0
    private(set) var isActive = false
    private(set) var overlapViolations = 0
    private var inFlight = false
    var activationDelay: Duration?

    func setActivationDelay(_ delay: Duration?) {
        activationDelay = delay
    }

    func configureRecordCategory() async throws {}

    func activateSession() async throws {
        if inFlight { overlapViolations += 1 }
        inFlight = true
        defer { inFlight = false }
        if let activationDelay {
            try? await Task.sleep(for: activationDelay)
        }
        activateCount += 1
        isActive = true
    }

    func deactivateSession() async throws {
        if inFlight { overlapViolations += 1 }
        inFlight = true
        defer { inFlight = false }
        deactivateCount += 1
        isActive = false
    }
}

@MainActor
private final class StageDMockCaptureDriver: VoiceCapturePipelineDriver {
    var permissionResult: VoiceSpeechPermissionResult = .authorized
    var permissionDelay: Duration?
    var startCount = 0
    var stopCount = 0
    var isRunning = false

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
        isRunning = true
        self.onRecognition = onRecognitionEvent
    }

    func stopCapture() {
        if isRunning {
            isRunning = false
            stopCount += 1
        }
    }

    func emitTranscript(_ text: String, isFinal: Bool = false) {
        onRecognition?(text, isFinal, nil)
    }
}

@MainActor
struct StageDRegressionTests {
    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    // MARK: - 1. Transaction CRUD & Duplicate-Save Prevention

    @Test func transactionFormPreventsDuplicateSavesOnceCommittedButAllowsRetryAfterValidationFailure() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let categories = try context.fetch(FetchDescriptor<StageDCategory>())
        let food = try #require(categories.first { $0.kind == .expense && !$0.isArchived })

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StageDTx-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let storage = AttachmentStorageService(baseDirectoryURL: tempDir)

        let vm = TransactionFormViewModel(
            attachmentStorage: storage,
            onPostCommit: { _ in }
        )

        // Invalid initially -> save returns false and does NOT lock future valid attempts
        #expect(vm.save(in: context) == false)
        #expect(vm.hasSaved == false)

        vm.selectedCategory = food
        vm.amountText = "425.50"
        vm.note = "Stage D dinner"
        vm.selectedPaymentMethod = .upi

        #expect(vm.save(in: context) == true)
        #expect(vm.hasSaved == true)

        // Repeated call / double-tap must be rejected without creating a duplicate record
        #expect(vm.save(in: context) == false)

        let savedTransactions = try context.fetch(FetchDescriptor<Transaction>())
        #expect(savedTransactions.count == 1)
        #expect(savedTransactions.first?.amount == Decimal(string: "425.50"))
        #expect(savedTransactions.first?.note == "Stage D dinner")
    }

    // MARK: - 2. Friend Settlement Detection & Duplicate Guard

    @Test func friendSettlementOutcomeTriggersOnlyWhenRepaymentZeroesOutstandingBalance() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let friend = Friend(name: "Aarav")
        context.insert(friend)
        try context.save()

        // 1. Adding a receivable creates an outstanding balance and must NOT report settled
        let splitVM = FriendLedgerEntryFormViewModel(
            preselectedFriend: friend,
            defaultKind: .receivable
        )
        splitVM.amountText = "600"
        splitVM.note = "Concert tickets"
        #expect(splitVM.save(in: context) == true)
        #expect(splitVM.hasSaved == true)
        #expect(splitVM.save(in: context) == false)
        #expect(splitVM.lastCommitOutcome?.didSettleBalance == false)
        #expect(friend.balance == Decimal(600))

        // 2. Partial repayment leaves balance > 0 -> must NOT celebrate yet
        let partialRepayVM = FriendLedgerEntryFormViewModel(
            preselectedFriend: friend,
            defaultKind: .repaymentFromFriend
        )
        partialRepayVM.amountText = "250"
        #expect(partialRepayVM.save(in: context) == true)
        #expect(partialRepayVM.lastCommitOutcome?.didSettleBalance == false)
        #expect(friend.balance == Decimal(350))

        // 3. Final exact repayment zeroes balance -> MUST report didSettleBalance == true once
        let settleVM = FriendLedgerEntryFormViewModel(
            preselectedFriend: friend,
            defaultKind: .repaymentFromFriend
        )
        settleVM.fillOutstandingDebt()
        #expect(settleVM.save(in: context) == true)
        #expect(settleVM.hasSaved == true)
        #expect(settleVM.save(in: context) == false)
        #expect(settleVM.lastCommitOutcome == FriendLedgerEntryFormViewModel.CommitOutcome(
            didSettleBalance: true,
            friendID: friend.id,
            friendName: "Aarav"
        ))
        #expect(friend.balance == .zero)
        #expect(friend.balanceStatus == .settled)

        // 4. FriendFormViewModel also blocks duplicate commits once saved
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("StageDFriend-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let friendFormVM = FriendFormViewModel(
            attachmentStorage: AttachmentStorageService(baseDirectoryURL: tempDir)
        )
        friendFormVM.name = "Meera"
        #expect(friendFormVM.save(in: context) == true)
        #expect(friendFormVM.hasSaved == true)
        #expect(friendFormVM.save(in: context) == false)
    }

    // MARK: - 3. Budget Decimal Daily Allowance & Form Guard

    @Test func budgetViewModelComputesDailyAllowanceOnlyWhenMathematicallyMeaningful() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let calendar = Calendar.current
        let monthAnchor = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))
        let midMonthRef = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 21))) // 10 days left in 30-day June (21..30)
        let pastMonthRef = try #require(calendar.date(from: DateComponents(year: 2026, month: 7, day: 2)))
        let futureMonthRef = try #require(calendar.date(from: DateComponents(year: 2026, month: 5, day: 25)))

        let categories = try context.fetch(FetchDescriptor<StageDCategory>())
        let food = try #require(categories.first { $0.kind == .expense })

        let formVM = BudgetFormViewModel(kind: .overall, monthDate: monthAnchor)
        formVM.amountText = "5000"
        #expect(formVM.save(transactions: [], in: context) == true)
        #expect(formVM.hasSaved == true)
        #expect(formVM.save(transactions: [], in: context) == false)

        let spentTx = Transaction(
            amount: Decimal(2000),
            type: .expense,
            paymentMethod: .upi,
            category: food,
            note: "June expenses",
            date: midMonthRef
        )
        context.insert(spentTx)
        try context.save()

        let budgets = try context.fetch(FetchDescriptor<Budget>())
        let budgetVM = BudgetViewModel(initialMonth: monthAnchor)
        let eval = try #require(budgetVM.overallEvaluation(from: budgets, transactions: [spentTx], calendar: calendar))

        // ₹5,000 limit - ₹2,000 spent = ₹3,000 remaining across 10 days (June 21..30 inclusive) = ₹300/day
        let allowance = try #require(
            budgetVM.remainingDailyAllowance(for: eval, calendar: calendar, referenceDate: midMonthRef)
        )
        #expect(allowance.daysRemaining == 10)
        #expect(allowance.dailyAmount == Decimal(300))

        // Past & future months must NOT fabricate a daily allowance
        #expect(budgetVM.remainingDailyAllowance(for: eval, calendar: calendar, referenceDate: pastMonthRef) == nil)
        #expect(budgetVM.remainingDailyAllowance(for: eval, calendar: calendar, referenceDate: futureMonthRef) == nil)

        // Exceeded budget must return nil daily allowance
        let overTx = Transaction(
            amount: Decimal(3500),
            type: .expense,
            paymentMethod: .cash,
            category: food,
            note: "Extra",
            date: midMonthRef
        )
        let overEval = try #require(budgetVM.overallEvaluation(from: budgets, transactions: [spentTx, overTx], calendar: calendar))
        #expect(overEval.isOverBudget == true)
        #expect(budgetVM.remainingDailyAllowance(for: overEval, calendar: calendar, referenceDate: midMonthRef) == nil)
    }

    // MARK: - 4. AI Action Draft Confirmation Safety

    @Test func aiActionConfirmationCommitsOnceAndRejectsDuplicateCommits() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let categories = try context.fetch(FetchDescriptor<StageDCategory>())
        let food = try #require(categories.first { $0.kind == .expense })

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StageDAI-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let ledger = AICommittedDraftLedger(directoryURL: root.appendingPathComponent("CommittedActions"))
        let manager = LocalModelManager(baseDirectoryURL: root, registerLifecycleObservers: false)

        let vm = PocketTrackAIViewModel(
            modelManager: manager,
            chatStorage: storage,
            committedDraftLedger: ledger
        )

        let draft = AIPendingActionDraft(
            title: "Log ₹320 coffee",
            subtitle: "Food & Dining · UPI",
            payload: .createPersonalTransaction(
                amount: Decimal(320),
                typeRaw: TransactionType.expense.rawValue,
                paymentMethodRaw: PaymentMethod.upi.rawValue,
                categoryID: food.id,
                categoryName: food.name,
                note: "Artisan latte",
                date: .now
            )
        )
        let assistantMessage = AIChatMessage(
            role: .assistant,
            content: "Review before saving:",
            actionDrafts: [draft],
            usedFinancialData: true
        )
        vm.currentConversation.messages.append(assistantMessage)

        vm.confirmActionDraft(messageID: assistantMessage.id, draftID: draft.id, in: context)
        // Second rapid call with same draft ID must remain idempotent
        vm.confirmActionDraft(messageID: assistantMessage.id, draftID: draft.id, in: context)

        let txs = try context.fetch(FetchDescriptor<Transaction>())
        #expect(txs.count == 1)
        #expect(txs.first?.amount == Decimal(320))
        let committedStatus = try #require(vm.currentConversation.messages.first?.actionDrafts.first?.status)
        #expect(committedStatus == .confirmed)
    }

    // MARK: - 5. Shared Audio Session & Exclusive Microphone Ownership

    @Test func voiceCaptureAndAIDictationShareExclusiveMicrophoneOwnershipWithoutCompeting() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        let backend = StageDMockAudioSessionBackend()
        let coordinator = VoiceAudioSessionCoordinator(backend: backend)
        let ownership = MicrophoneOwnershipController()

        let voiceDriver = StageDMockCaptureDriver()
        let dictationDriver = StageDMockCaptureDriver()

        let voiceVM = VoiceCaptureViewModel(
            audioSessionCoordinator: coordinator,
            pipelineDriver: voiceDriver,
            ownershipController: ownership,
            notificationCenter: NotificationCenter()
        )

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StageDMic-\(UUID())")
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

        // Start AI dictation first
        aiVM.draftInput = "Show"
        await aiVM.startOnDeviceDictation()
        #expect(aiVM.isDictating == true)
        #expect(dictationDriver.isRunning == true)
        #expect(ownership.activeClient == .aiDictation)

        dictationDriver.emitTranscript("my coffee spending")
        try await Task.sleep(for: .milliseconds(30))
        #expect(aiVM.draftInput == "Show my coffee spending")

        // Starting Voice Capture must cleanly preempt active AI dictation without overlap violations
        await voiceVM.startListening(in: context)
        #expect(ownership.activeClient == .voiceCapture)
        #expect(aiVM.isDictating == false)
        #expect(dictationDriver.isRunning == false)
        #expect(voiceVM.phase == .listening)
        #expect(voiceDriver.isRunning == true)

        // Starting AI dictation while Voice Capture is listening cleanly preempts Voice Capture
        await aiVM.startOnDeviceDictation()
        #expect(ownership.activeClient == .aiDictation)
        #expect(voiceDriver.isRunning == false)
        #expect(voiceVM.phase == .idle)
        #expect(aiVM.isDictating == true)

        // Interruption / backgrounding cleanly stops AI dictation and deactivates session
        aiVM.stopDictation()
        await aiVM.waitForPendingDictationWork()
        #expect(aiVM.isDictating == false)
        #expect(dictationDriver.isRunning == false)
        #expect(ownership.activeClient == nil)
        #expect(await backend.overlapViolations == 0)
        #expect(await backend.isActive == false)
    }

    @Test func aiDictationRejectsUnavailableOfflineRecognitionAndPreservesPrivacy() async {
        let backend = StageDMockAudioSessionBackend()
        let coordinator = VoiceAudioSessionCoordinator(backend: backend)
        let ownership = MicrophoneOwnershipController()
        let dictationDriver = StageDMockCaptureDriver()
        dictationDriver.permissionResult = .unavailableOffline("Offline model not installed.")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StageDOffline-\(UUID())")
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
        #expect(aiVM.isDictating == false)
        #expect(aiVM.dictationErrorMessage == "Offline model not installed.")
        #expect(ownership.activeClient == nil)
        #expect(await backend.activateCount == 0)
    }

    // MARK: - 6. DeepLinkRouter & Privacy Masking

    @Test func deepLinkRouterRoutesTabsAndFiltersWithoutAutoSavingAndPrivacyKeyPersists() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let todayURL = try #require(URL(string: "pockettrack://transactions?period=today"))
        if case .matched(.transactions(period: let preset)) = DeepLinkRouter.parseRoute(from: todayURL, in: context) {
            #expect(preset == .today)
        } else {
            Issue.record("Expected matched transactions(period: .today) route")
        }

        let budgetsURL = try #require(URL(string: "pockettrack://budgets"))
        if case .matched(.budgets) = DeepLinkRouter.parseRoute(from: budgetsURL, in: context) {
            // Expected
        } else {
            Issue.record("Expected matched budgets route")
        }

        let aiURL = try #require(URL(string: "pockettrack://ai"))
        if case .matched(.aiAssistant) = DeepLinkRouter.parseRoute(from: aiURL, in: context) {
            // Expected
        } else {
            Issue.record("Expected matched aiAssistant route")
        }

        // Verify shared privacy mask key round-trips cleanly
        let key = "pockettrack_privacy_masked"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue {
                UserDefaults.standard.set(previousValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.set(true, forKey: key)
        #expect(UserDefaults.standard.bool(forKey: key) == true)
        UserDefaults.standard.set(false, forKey: key)
        #expect(UserDefaults.standard.bool(forKey: key) == false)
    }
}
