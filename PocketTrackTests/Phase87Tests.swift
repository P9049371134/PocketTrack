//
//  Phase87Tests.swift
//  PocketTrackTests
//
//  Deterministic unit and integration tests for Phase 8.7:
//  - English, Hindi, Hinglish, Marathi & Devanagari spoken-number normalization (Decimal)
//  - Indian lakh/crore conventions, paise decimals, colloquial ambiguities ("two fifty")
//  - Quantity/date/time/phone/ID disambiguation & invalid/overflow amount rejection
//  - Structured multi-transaction segmentation & compound non-split protections
//  - Context-aware operation/date/payment propagation & self-correction resolution
//  - Deduplicated partial STT hypotheses & seamless pause continuation
//  - Atomic batch persistence, full rollback on failure, duplicate-tap prevention,
//    personal/friend isolation, microphone ownership, and grounded optional LLM guardrails
//

import Foundation
@preconcurrency import Speech
import SwiftData
import Testing
@testable import PocketTrack

typealias P87Category = PocketTrack.Category
typealias P87Transaction = PocketTrack.Transaction

@MainActor
private final class Phase87MockPipelineDriver: VoiceCapturePipelineDriver {
    var permissionResult: VoiceSpeechPermissionResult = .authorized
    var startCount = 0
    var stopCount = 0
    var pauseContinueCount = 0
    var finishAwaitCount = 0
    var isRunning = false
    var allowPauseContinuation = true
    private(set) var lastContextualStrings: [String] = []

    private var onWaveform: (@Sendable (CGFloat) -> Void)?
    private var onRecognition: (@Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void)?

    var supportsSeamlessPauseContinuation: Bool { allowPauseContinuation }

    func configureCapturePreferences(contextualStrings: [String]) {
        lastContextualStrings = contextualStrings
    }

    func checkAvailabilityAndRequestPermissions(localeIdentifier: String) async -> (SFSpeechRecognizer?, VoiceSpeechPermissionResult) {
        (nil, permissionResult)
    }

    func startCapture(
        recognizer: SFSpeechRecognizer?,
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) throws {
        startCount += 1
        isRunning = true
        self.onWaveform = onWaveformLevel
        self.onRecognition = onRecognitionEvent
    }

    func continueCaptureAfterPause(
        onWaveformLevel: @escaping @Sendable (CGFloat) -> Void,
        onRecognitionEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ errorDescription: String?) -> Void
    ) -> Bool {
        guard allowPauseContinuation, isRunning else { return false }
        pauseContinueCount += 1
        self.onWaveform = onWaveformLevel
        self.onRecognition = onRecognitionEvent
        return true
    }

    func finishCaptureAndAwaitFinal(timeoutDuration: Duration) async {
        finishAwaitCount += 1
        stopCapture()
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

private actor Phase87MockAudioSessionBackend: VoiceAudioSessionBackend {
    private(set) var isActive = false
    func configureRecordCategory() async throws {}
    func activateSession() async throws { isActive = true }
    func deactivateSession() async throws { isActive = false }
}

private struct FailingSaveFaultError: LocalizedError {
    var errorDescription: String? { "Injected persistence failure" }
}

@MainActor
private final class Phase87MockLLMAssist: VoiceLLMAssisting {
    var readyState = false
    var callCount = 0
    func isReadyWithoutLoading() async -> Bool { readyState }
    func refineComplexTranscript(
        transcript: String,
        categories: [CategorySuggestionSnapshot],
        referenceDate: Date,
        calendar: Calendar
    ) async -> VoiceBatchExtractionResult? {
        callCount += 1
        return nil
    }
}

@MainActor
struct Phase87Tests {
    private let istCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return cal
    }()

    private var fixedReferenceDate: Date {
        var comps = DateComponents()
        comps.calendar = istCalendar
        comps.timeZone = istCalendar.timeZone
        comps.year = 2026
        comps.month = 12
        comps.day = 17
        comps.hour = 14
        comps.minute = 0
        return istCalendar.date(from: comps)!
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    private func sampleCategories(in context: ModelContext) -> [CategorySuggestionSnapshot] {
        let cats = (try? context.fetch(FetchDescriptor<P87Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        return cats.map {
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
    }

    // MARK: - 1. English, Lakh/Crore & Decimal/Paise Spoken Numbers

    @Test func englishSpokenNumbersIndianScalesAndPaiseDecimals() {
        let cases: [(String, Decimal)] = [
            ("ten rupees", Decimal(10)),
            ("twenty rupees", Decimal(20)),
            ("fifty rupees", Decimal(50)),
            ("hundred rupees", Decimal(100)),
            ("a hundred rupees", Decimal(100)),
            ("one hundred bucks", Decimal(100)),
            ("one hundred and twenty-five rupees", Decimal(125)),
            ("two hundred fifty rupees", Decimal(250)),
            ("five hundred and five", Decimal(505)),
            ("one thousand", Decimal(1000)),
            ("fifteen hundred", Decimal(1500)),
            ("one thousand five hundred", Decimal(1500)),
            ("ten thousand", Decimal(10_000)),
            ("twenty five thousand", Decimal(25_000)),
            ("one lakh", Decimal(100_000)),
            ("one lakh twenty thousand", Decimal(120_000)),
            ("two lakh fifty thousand", Decimal(250_000)),
            ("one crore", Decimal(10_000_000)),
            ("1 thousand", Decimal(1000)),
            ("2.5 thousand", Decimal(2500)),
            ("one and a half thousand", Decimal(1500)),
            ("five hundred rupees and fifty paise", Decimal(string: "500.50")!),
            ("twenty rupees fifty paise", Decimal(string: "20.50")!),
            ("twelve point five zero rupees", Decimal(string: "12.50")!)
        ]

        for (phrase, expected) in cases {
            let norm = SpokenNumberNormalizer.normalize(phrase)
            #expect(norm.spans.count == 1, "Expected 1 span for '\(phrase)'")
            #expect(norm.spans.first?.amount == expected, "Mismatch for '\(phrase)'")
            #expect(norm.originalText == phrase)
        }

        // Colloquial "two fifty" resolves to 250 with explicit ambiguity flag & alternatives
        let colloquial = SpokenNumberNormalizer.normalize("two fifty rupees")
        #expect(colloquial.spans.first?.amount == Decimal(250))
        #expect(colloquial.spans.first?.isAmbiguous == true)
        #expect(colloquial.spans.first?.alternativeAmounts.contains(Decimal(250)) == true)
        #expect(colloquial.spans.first?.alternativeAmounts.contains(Decimal(string: "2.50")!) == true)
    }

    // MARK: - 2. Hindi, Marathi, Hinglish & Devanagari Spoken Numbers

    @Test func hindiMarathiHinglishAndDevanagariRecognition() throws {
        let hindiCases: [(String, Decimal)] = [
            ("das", Decimal(10)),
            ("bees rupaye", Decimal(20)),
            ("pachaas", Decimal(50)),
            ("sau rupaye", Decimal(100)),
            ("ek sau", Decimal(100)),
            ("dedh sau", Decimal(150)),
            ("do sau", Decimal(200)),
            ("dhai sau", Decimal(250)),
            ("paanch sau", Decimal(500)),
            ("ek hazaar", Decimal(1000)),
            ("dedh hazaar", Decimal(1500)),
            ("do hazaar", Decimal(2000)),
            ("ek lakh", Decimal(100_000))
        ]
        for (phrase, expected) in hindiCases {
            let res = SpokenNumberNormalizer.normalize(phrase)
            #expect(res.spans.first?.amount == expected, "Hindi mismatch for '\(phrase)'")
        }

        let marathiCases: [(String, Decimal)] = [
            ("daha", Decimal(10)),
            ("vis", Decimal(20)),
            ("pannas", Decimal(50)),
            ("shambhar", Decimal(100)),
            ("didshe", Decimal(150)),
            ("don she", Decimal(200)),
            ("adichshe", Decimal(250)),
            ("pachshe", Decimal(500)),
            ("ek hajar", Decimal(1000)),
            ("don hajar", Decimal(2000)),
            ("चाय वर शंभर रुपये खर्च केले", Decimal(100))
        ]
        for (phrase, expected) in marathiCases {
            let res = SpokenNumberNormalizer.normalize(phrase)
            #expect(res.spans.first?.amount == expected, "Marathi mismatch for '\(phrase)'")
        }

        // Guard: English question "Did she pay 500?" must NOT parse "Did she" as 150!
        let didSheEnglish = SpokenNumberNormalizer.normalize("Did she pay 500?")
        #expect(didSheEnglish.spans.count == 1)
        #expect(didSheEnglish.spans.first?.amount == Decimal(500))

        let container = try makeInMemoryContainer()
        let categories = sampleCategories(in: container.mainContext)

        let s1 = VoiceTransactionExtractor.extract("Chai pe bees rupaye kharch kiye.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(s1.items.count == 1)
        #expect(s1.items[0].parsedAmount == Decimal(20))
        #expect(s1.items[0].operation == .expense)

        let s2 = VoiceTransactionExtractor.extract("Maine petrol ke liye do sau rupaye diye.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(s2.items.count == 1)
        #expect(s2.items[0].parsedAmount == Decimal(200))
        #expect(s2.items[0].operation == .expense)

        let s3 = VoiceTransactionExtractor.extract("Mi shambhar rupaye petrol var kharch kele.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(s3.items.count == 1)
        #expect(s3.items[0].parsedAmount == Decimal(100))
        #expect(s3.items[0].operation == .expense)

        // Ambiguous "kal" with past cue "spend kiya" resolves cleanly vs standalone ambiguous "Kal 500 petrol"
        let s4 = VoiceTransactionExtractor.extract("Kal dinner pe five hundred spend kiya.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(s4.items.count == 1)
        #expect(s4.items[0].parsedAmount == Decimal(500))
        #expect(istCalendar.component(.day, from: s4.items[0].date) == 16)

        let ambigKal = VoiceTransactionExtractor.extract("Kal 500 petrol", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(ambigKal.items[0].dateStatus == .ambiguous)
        #expect(ambigKal.items[0].dateCandidates.count == 2)

        let s5 = VoiceTransactionExtractor.extract("UPI se two hundred payment kiya.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(s5.items.count == 1)
        #expect(s5.items[0].parsedAmount == Decimal(200))
        #expect(s5.items[0].paymentMethod == .upi)
        #expect(s5.items[0].operation == .expense)

        let s6 = VoiceTransactionExtractor.extract("Tea ke twenty aur petrol ke hundred.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(s6.items.count == 2)
        #expect(s6.items[0].parsedAmount == Decimal(20))
        #expect(s6.items[1].parsedAmount == Decimal(100))
    }

    // MARK: - 3. Multi-Transaction Extraction & Compound "and" Non-Split Rules

    @Test func multiTransactionSegmentationAndCompoundNonSplitCases() throws {
        let container = try makeInMemoryContainer()
        let categories = sampleCategories(in: container.mainContext)

        // Case 1: Single spoken-word sentence
        let tea = VoiceTransactionExtractor.extract("I spent hundred rupees on tea.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(tea.items.count == 1)
        #expect(tea.items[0].parsedAmount == Decimal(100))
        #expect(tea.items[0].operation == .expense)

        // Case 2: Two spoken items with conjunction
        let foodPetrol = VoiceTransactionExtractor.extract("I spent one hundred on food and fifty on petrol.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(foodPetrol.items.count == 2)
        #expect(foodPetrol.items[0].parsedAmount == Decimal(100))
        #expect(foodPetrol.items[1].parsedAmount == Decimal(50))

        // Case 3: Three items with distinct categories
        let threeItems = VoiceTransactionExtractor.extract("I paid two hundred for groceries, three hundred for petrol and fifty for tea.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(threeItems.items.count == 3)
        #expect(threeItems.items[0].parsedAmount == Decimal(200))
        #expect(threeItems.items[1].parsedAmount == Decimal(300))
        #expect(threeItems.items[2].parsedAmount == Decimal(50))

        // Case 4: Distinct dates preserved independently
        let multiDates = VoiceTransactionExtractor.extract("Yesterday I spent 150 on dinner and today I spent 80 on breakfast.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(multiDates.items.count == 2)
        #expect(multiDates.items[0].parsedAmount == Decimal(150))
        #expect(istCalendar.component(.day, from: multiDates.items[0].date) == 16)
        #expect(multiDates.items[1].parsedAmount == Decimal(80))
        #expect(istCalendar.component(.day, from: multiDates.items[1].date) == 17)

        // Case 5: Mixed income and expense in one utterance
        let mixedIncomeExpense = VoiceTransactionExtractor.extract("I received twenty thousand salary and spent five thousand on rent.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(mixedIncomeExpense.items.count == 2)
        #expect(mixedIncomeExpense.items[0].operation == .income)
        #expect(mixedIncomeExpense.items[0].parsedAmount == Decimal(20_000))
        #expect(mixedIncomeExpense.items[1].operation == .expense)
        #expect(mixedIncomeExpense.items[1].parsedAmount == Decimal(5_000))

        // Case 6: Multiple payment methods
        let multiPayments = VoiceTransactionExtractor.extract("I paid 100 for lunch using UPI and 50 for tea in cash.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(multiPayments.items.count == 2)
        #expect(multiPayments.items[0].paymentMethod == .upi)
        #expect(multiPayments.items[1].paymentMethod == .cash)

        // Ensure payment method does NOT leak from item 1 to unrelated item 2 unless explicitly shared
        let nonLeak = VoiceTransactionExtractor.extract("I paid 100 for lunch using UPI and 50 for tea.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(nonLeak.items.count == 2)
        #expect(nonLeak.items[0].paymentMethod == .upi)
        #expect(nonLeak.items[1].paymentMethod == nil)

        // Case 7: Compact natural list
        let compactList = VoiceTransactionExtractor.extract("Tea twenty, petrol hundred, groceries two hundred.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(compactList.items.count == 3)
        #expect(compactList.items.compactMap(\.parsedAmount) == [Decimal(20), Decimal(100), Decimal(200)])

        // Case 8: Shared trailing payment qualifier
        let bothUPI = VoiceTransactionExtractor.extract("Petrol 500 and lunch 200, both through UPI", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(bothUPI.items.count == 2)
        #expect(bothUPI.items.allSatisfy { $0.paymentMethod == .upi })

        // Critical Non-Split Protections:
        let oneFifty = VoiceTransactionExtractor.extract("One hundred and fifty rupees on lunch", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(oneFifty.items.count == 1)
        #expect(oneFifty.items[0].parsedAmount == Decimal(150))

        let twoFiveTwoZero = VoiceTransactionExtractor.extract("Two thousand five hundred and twenty", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(twoFiveTwoZero.items.count == 1)
        #expect(twoFiveTwoZero.items[0].parsedAmount == Decimal(2520))

        let hundredFiftyPaise = VoiceTransactionExtractor.extract("One hundred rupees and fifty paise", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(hundredFiftyPaise.items.count == 1)
        #expect(hundredFiftyPaise.items[0].parsedAmount == Decimal(string: "100.50"))

        let teaAndSnacks = VoiceTransactionExtractor.extract("I spent 100 on tea and snacks", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(teaAndSnacks.items.count == 1)
        #expect(teaAndSnacks.items[0].parsedAmount == Decimal(100))

        let twoCoffees = VoiceTransactionExtractor.extract("I bought two coffees for hundred rupees", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(twoCoffees.items.count == 1)
        #expect(twoCoffees.items[0].parsedAmount == Decimal(100))
    }

    // MARK: - 4. Quantities, IDs, Invalid Amounts & Spoken Corrections

    @Test func noiseRejectionInvalidAmountsAndSpokenSelfCorrections() throws {
        let container = try makeInMemoryContainer()
        let categories = sampleCategories(in: container.mainContext)

        // Quantity / Time / Phone / Invoice ID must not be treated as currency amounts
        let noiseNorm = SpokenNumberNormalizer.normalize("Call 9876543210 about invoice 4455 at 5:30 PM or two days ago for 2 coffees")
        #expect(noiseNorm.spans.isEmpty)

        // Invalid zero, negative, overflow, excessive decimal places rejected
        for invalid in ["zero rupees", "minus fifty rupees", "hundred crore rupees", "twelve point three four five rupees"] {
            let norm = SpokenNumberNormalizer.normalize(invalid)
            let validAmounts = norm.spans.compactMap { $0.validationError == nil ? $0.amount : nil }
            #expect(validAmounts.isEmpty, "Invalid phrase '\(invalid)' must not yield valid Decimal")
        }

        // Unambiguous spoken corrections replace preceding transaction cleanly
        let corr1 = VoiceTransactionExtractor.extract("I spent 100 on tea, sorry, 50 on tea.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(corr1.items.count == 1)
        #expect(corr1.items[0].parsedAmount == Decimal(50))
        #expect(corr1.items[0].correctionSummary != nil)

        let corr2 = VoiceTransactionExtractor.extract("I paid 500 for petrol, actually it was 450.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(corr2.items.count == 1)
        #expect(corr2.items[0].parsedAmount == Decimal(450))
        #expect(corr2.items[0].correctionSummary != nil)

        // Ambiguous correction across multiple earlier clauses flags review warning without guessing
        let ambigCorr = VoiceTransactionExtractor.extract("I spent 100 on tea and 200 on petrol, actually 150.", categories: categories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(ambigCorr.items.count == 2)
        #expect(!ambigCorr.globalWarnings.isEmpty)
    }

    // MARK: - 5. Live STT Deduplication, Pause Continuation & Microphone Ownership

    @Test func partialDeduplicationPauseContinuationAndExclusiveMicOwnership() async throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let backend = Phase87MockAudioSessionBackend()
        let coordinator = VoiceAudioSessionCoordinator(backend: backend)
        let ownership = MicrophoneOwnershipController()
        let driver = Phase87MockPipelineDriver()

        let vm = VoiceCaptureViewModel(
            audioSessionCoordinator: coordinator,
            pipelineDriver: driver,
            ownershipController: ownership,
            notificationCenter: NotificationCenter()
        )

        await vm.startListening(in: context)
        #expect(vm.phase == .listening)
        #expect(!driver.lastContextualStrings.isEmpty)

        // Repeated identical partial callbacks must not duplicate text
        driver.emitTranscript("I spent")
        driver.emitTranscript("I spent")
        driver.emitTranscript("I spent hundred on breakfast")
        await Task.yield()
        #expect(vm.transcript == "I spent hundred on breakfast")
        #expect(vm.detectedTransactionCount == 1)

        // Brief pause emits `isFinal` mid-recording -> seamlessly continues without closing listening!
        driver.emitTranscript("I spent hundred on breakfast", isFinal: true)
        await Task.yield()
        #expect(vm.phase == .listening)
        #expect(driver.pauseContinueCount == 1)

        driver.emitTranscript("and fifty on petrol")
        try await Task.sleep(for: .milliseconds(160))
        #expect(vm.detectedTransactionCount == 2)
        #expect(vm.previewExpensesTotal == Decimal(150))

        // Finishing gracefully closes microphone cleanly and transitions to review without auto-saving
        await vm.finishListeningGracefully(in: context)
        await vm.waitForPendingSessionWork()
        #expect(vm.phase == .readyToReview)
        #expect(vm.editableDrafts.count == 2)
        #expect(await backend.isActive == false)
        #expect(ownership.activeClient == nil)
        #expect((try context.fetchCount(FetchDescriptor<P87Transaction>())) == 0)

        // Exclusive mic preemption between VoiceCapture & PocketTrackAI
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("P87AI-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let aiDriver = Phase87MockPipelineDriver()
        let aiVM = PocketTrackAIViewModel(
            modelManager: LocalModelManager(baseDirectoryURL: tempRoot, registerLifecycleObservers: false),
            chatStorage: AIChatStorageService(rootDirectoryURL: tempRoot.appendingPathComponent("Conv")),
            committedDraftLedger: AICommittedDraftLedger(directoryURL: tempRoot.appendingPathComponent("Committed")),
            audioSessionCoordinator: coordinator,
            dictationDriver: aiDriver,
            ownershipController: ownership,
            notificationCenter: NotificationCenter()
        )
        await vm.startListening(in: context)
        #expect(ownership.activeClient == .voiceCapture)
        await aiVM.startOnDeviceDictation()
        #expect(ownership.activeClient == .aiDictation)
        #expect(vm.phase != .listening)
        aiVM.stopDictation()
        await aiVM.waitForPendingDictationWork()
    }

    // MARK: - 6. Atomic Batch Commit, Full Rollback, Duplicate Prevention & Friend Isolation

    @Test func atomicBatchConfirmationRollbackDuplicatePreventionAndFriendIsolation() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext

        let rahul = Friend(name: "Rahul")
        context.insert(rahul)
        try context.save()

        let backend = Phase87MockAudioSessionBackend()
        let vm = VoiceCaptureViewModel(
            audioSessionCoordinator: VoiceAudioSessionCoordinator(backend: backend),
            pipelineDriver: Phase87MockPipelineDriver(),
            llmAssistanceService: Phase87MockLLMAssist(),
            notificationCenter: NotificationCenter()
        )

        // Personal expense + friend loan must preserve strict ledger separation
        vm.transcript = "I spent hundred on breakfast via UPI and lent 500 to Rahul via cash"
        vm.phase = .readyToReview
        vm.reparseTranscript(in: context)
        #expect(vm.editableDrafts.count == 2)
        // Clarify "lent 500 to Rahul via cash" -> friendReceivable for Rahul
        let friendIdx = try #require(vm.editableDrafts.firstIndex { $0.friendID == rahul.id })
        vm.editableDrafts[friendIdx].operation = .friendReceivable

        // 1. Atomic Rollback check: injected save failure leaves ZERO committed rows in SwiftData
        let failingOps = PersistenceContextOperations(
            save: { _ in throw FailingSaveFaultError() },
            fetchFriends: PersistenceContextOperations.live.fetchFriends,
            fetchTransactions: PersistenceContextOperations.live.fetchTransactions
        )
        let failedSummary = vm.commitBatch(in: context, operations: failingOps)
        #expect(failedSummary == nil)
        #expect(vm.hasCommittedCurrentBatch == false)
        #expect((try context.fetchCount(FetchDescriptor<P87Transaction>())) == 0)
        #expect((try context.fetchCount(FetchDescriptor<FriendLedgerEntry>())) == 0)
        #expect(rahul.balance == .zero)

        // 2. Real atomic commit succeeds cleanly and preserves personal vs friend ledger totals
        let successSummary = try #require(vm.commitBatch(in: context))
        #expect(successSummary.savedPersonalCount == 1)
        #expect(successSummary.savedFriendEntryCount == 1)
        #expect(vm.hasCommittedCurrentBatch == true)

        let allTx = try context.fetch(FetchDescriptor<P87Transaction>())
        let personalSummary = LedgerCalculator.personalSummary(from: allTx)
        #expect(personalSummary.totalExpenses == Decimal(100))
        #expect(rahul.balance == Decimal(500))

        // 3. Duplicate tap / replay protection blocks second commit call cleanly
        let duplicateCommit = vm.commitBatch(in: context)
        #expect(duplicateCommit == nil)
        #expect((try context.fetchCount(FetchDescriptor<P87Transaction>())) == 2)

        // 4. Optional LLM assistance NEVER auto-loads Qwen and validates amounts strictly against transcript
        let llmCheck = LiveVoiceLLMAssistanceService.validateJSONResponse(
            #"[{"segment":"tea","type":"expense","amount":99999,"category":"Food & Dining","payment":"UPI","note":"Hallucinated"},{"segment":"tea","type":"expense","amount":100,"category":"Food & Dining","payment":"UPI","note":"Tea"}]"#,
            againstTranscript: "I spent hundred on tea via UPI",
            normalization: SpokenNumberNormalizer.normalize("I spent hundred on tea via UPI"),
            categories: sampleCategories(in: context),
            referenceDate: fixedReferenceDate,
            calendar: istCalendar
        )
        #expect(llmCheck?.items.count == 1)
        #expect(llmCheck?.items.first?.parsedAmount == Decimal(100))
    }
}
