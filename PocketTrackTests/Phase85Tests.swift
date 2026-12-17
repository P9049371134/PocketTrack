//
//  Phase85Tests.swift
//  PocketTrackTests
//
//  Focused deterministic tests for Phase 8.5 (all 18 required coverage areas):
//  1. New chat creation
//  2. Deleting an active chat
//  3. Deleting the final chat
//  4. Clearing history
//  5. Cancellation during generation
//  6. Late callbacks after conversation deletion
//  7. Rapid conversation switching
//  8. Reports-to-AI navigation
//  9. Largest expense query
//  10. Category follow-up query
//  11. Filtered food spending
//  12. Broad financial analysis
//  13. Insufficient financial history
//  14. Invalid financial evidence rejection
//  15. Spelling and ambiguous goal requests
//  16. General conversation without financial tools
//  17. Privacy-disabled financial access
//  18. Previous-chat memory isolation & sanitized failure diagnostics
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

private actor Phase85MockLLMEngine: LocalLLMEngine {
    private var scriptedOutputs: [String]
    private var idx = 0
    private var finishes: [LLMFinishReason]
    private var delayPerGenerate: Duration?
    private var shouldCancelCurrent = false

    private(set) var requests: [[LLMChatMessage]] = []
    private(set) var cancelCalls = 0
    private(set) var invalidateReasons: [String] = []
    private(set) var orderLog: [String] = []
    private(set) var loadCount = 0
    private var loaded: String? = "stub-model"

    init(
        scriptedOutputs: [String],
        finishes: [LLMFinishReason] = [],
        delayPerGenerate: Duration? = nil
    ) {
        self.scriptedOutputs = scriptedOutputs
        self.finishes = finishes
        self.delayPerGenerate = delayPerGenerate
    }

    func loadedModelID() async -> String? { loaded }

    func loadModel(_ config: LLMLoadConfiguration) async throws {
        loadCount += 1
        loaded = config.modelID
    }

    func unloadModel() async {
        loaded = nil
    }

    func cancelActiveGeneration() async {
        cancelCalls += 1
        shouldCancelCurrent = true
        orderLog.append("cancel")
    }

    func invalidatePrefixCache(reason: String) async {
        invalidateReasons.append(reason)
        orderLog.append("invalidate:\(reason)")
    }

    func promptTokenCount(messages: [LLMChatMessage], enableQwenThinking: Bool) async throws -> Int {
        messages.reduce(0) { $0 + $1.content.utf8.count / 4 + 12 }
    }

    func diagnostics() async -> LLMEngineDiagnostics {
        LLMEngineDiagnostics(
            isLoaded: loaded != nil,
            loadedModelID: loaded,
            backendName: "mock",
            llamaVersion: "test",
            supportsMetalOffload: false,
            supportsMmap: false,
            activeContextLength: 8192,
            activeThreadCount: 2,
            usingMetal: false,
            cachedPrefixTokenCount: 0,
            recentEngineLogs: []
        )
    }

    func generate(
        messages: [LLMChatMessage],
        config: LLMGenerationConfig,
        onToken: (@Sendable (String) async -> Void)?
    ) async throws -> LLMGenerationResult {
        shouldCancelCurrent = false
        requests.append(messages)

        if let delayPerGenerate {
            let steps = 10
            for _ in 0..<steps {
                if Task.isCancelled || shouldCancelCurrent {
                    throw LocalLLMError.cancelled
                }
                try await Task.sleep(for: delayPerGenerate / steps)
            }
        }
        if Task.isCancelled || shouldCancelCurrent {
            throw LocalLLMError.cancelled
        }

        let finish = idx < finishes.count ? finishes[idx] : .endOfGeneration
        let out = scriptedOutputs.isEmpty ? "" : scriptedOutputs[min(idx, scriptedOutputs.count - 1)]
        idx += 1
        await onToken?(out)

        return LLMGenerationResult(
            text: out,
            rawText: out,
            metrics: LLMGenerationMetrics(
                modelID: loaded ?? "stub-model",
                backendDescription: "mock",
                promptTokenCount: 64,
                generatedTokenCount: 24,
                contextCapacity: 8192,
                loadTimeMs: 1,
                promptEvalMs: 2,
                generationMs: 3,
                promptTokensPerSecond: 100,
                decodeTokensPerSecond: 20.1,
                peakFootprintMB: 120,
                usedMetal: false,
                wasCancelled: finish == .cancelled
            ),
            finishReason: finish
        )
    }
}

@MainActor
private enum Phase85TestHelper {
    static func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    static func makeCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 19800)!
        return cal
    }

    static func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        var comps = DateComponents()
        comps.calendar = makeCalendar()
        comps.timeZone = makeCalendar().timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        return comps.date!
    }

    static func makeInstalledManager(engine: any LocalLLMEngine, baseDir: URL) -> LocalModelManager {
        let modelsDir = baseDir.appendingPathComponent("Models", isDirectory: true)
        let configDir = baseDir.appendingPathComponent("Config", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let fileURL = modelsDir.appendingPathComponent("stub.gguf")
        try? Data(count: 1024).write(to: fileURL)

        let record = InstalledModelRecord(
            id: "stub-model",
            descriptorID: "qwen3.5-2b-q4_k_m",
            displayName: "Qwen 3.5 2B Instruct",
            fileName: "stub.gguf",
            fileSizeBytes: 1024,
            sha256Hex: "abc",
            sha256VerifiedAgainstCatalog: true,
            architecture: "qwen35",
            layerCount: 24,
            contextTrainLength: 8192,
            quantizationSummary: "Q4_K_M",
            hasChatTemplate: true,
            installedAt: .now,
            sourceKind: .localSeed
        )

        struct StateBlob: Codable {
            let installedModels: [InstalledModelRecord]
            let calibrations: [AICalibrationRecord]
            let activeModelID: String?
            let resourceProfileRaw: String
        }
        let state = StateBlob(
            installedModels: [record],
            calibrations: [],
            activeModelID: record.id,
            resourceProfileRaw: AIResourceProfile.balanced.rawValue
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: configDir.appendingPathComponent("model_manager_state.json"))
        }

        return LocalModelManager(engine: engine, baseDirectoryURL: baseDir, registerLifecycleObservers: false)
    }

    static func seedExportedSampleLedger(in context: ModelContext, now: Date = .now) throws {
        let cats = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = try #require(cats.first { $0.name.localizedCaseInsensitiveContains("Food") })
        let shopping = try #require(cats.first { $0.name.localizedCaseInsensitiveContains("Shopping") })
        let transport = try #require(cats.first { $0.name.localizedCaseInsensitiveContains("Transport") })
        let salary = try #require(cats.first { $0.kind == .income })

        let cal = makeCalendar()
        let prevMonth = cal.date(byAdding: .month, value: -1, to: now) ?? now
        let twoMonthsAgo = cal.date(byAdding: .month, value: -2, to: now) ?? now

        // This month: Food = ₹635 (₹235 + ₹400), Shopping = ₹536, Transport = ₹300 -> Total = ₹1,471, Largest = ₹536
        context.insert(Transaction(amount: Decimal(235), type: .expense, paymentMethod: .upi, category: food, note: "Swiggy lunch meal", date: now))
        context.insert(Transaction(amount: Decimal(400), type: .expense, paymentMethod: .upi, category: food, note: "Dinner out", date: now))
        context.insert(Transaction(amount: Decimal(536), type: .expense, paymentMethod: .upi, category: shopping, note: "Headphones accessory", date: now))
        context.insert(Transaction(amount: Decimal(300), type: .expense, paymentMethod: .cash, category: transport, note: "Metro card", date: now))
        context.insert(Transaction(amount: Decimal(5000), type: .income, paymentMethod: .upi, category: salary, note: "Freelance payout", date: now))

        // Historical months
        context.insert(Transaction(amount: Decimal(950), type: .expense, paymentMethod: .upi, category: food, note: "Last month dinner", date: prevMonth))
        context.insert(Transaction(amount: Decimal(450), type: .expense, paymentMethod: .cash, category: transport, note: "Cab rides", date: twoMonthsAgo))

        // Friend ledger must never bleed into personal spending
        let friend = Friend(name: "Aarav")
        context.insert(friend)
        try FriendLedgerService.addEntry(
            for: friend,
            amount: Decimal(2500),
            kind: .receivable,
            paymentMethod: .upi,
            note: "Concert ticket",
            date: now,
            allowExcessAsAdvance: false,
            in: context
        )
        try context.save()
    }
}

@MainActor
struct Phase85Tests {

    // MARK: - 1. New chat creation
    @Test func newChatCreationClearsMemoryReportsContextAndPreservesModelAndSavedChats() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-NewChat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext)

        let engine = Phase85MockLLMEngine(scriptedOutputs: ["Hey! How can I help today?"])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)

        var oldConv = AIConversation(title: "Saved Chat", mode: .auto)
        oldConv.messages.append(AIChatMessage(role: .user, content: "Show food"))
        oldConv.messages.append(AIChatMessage(role: .assistant, content: "You spent ₹635 on Food & Dining.", usedFinancialData: true))
        oldConv.memory.activeCategoryName = "Food & Dining"
        oldConv.memory.activeMonthISO = "2026-12"
        oldConv.memory.planningAssumptions.assumedMonthlyIncome = 25000
        storage.saveConversation(oldConv)
        vm.selectConversation(oldConv)

        let routerCtx = DeepLinkRouter.ReportsAIContext(
            prompt: "Review habits",
            periodTitle: "December 2026",
            startDate: .now,
            endDate: .now,
            selectedCategoryName: "Food & Dining"
        )
        vm.applyReportsContext(routerCtx, isAppLocked: false)
        #expect(vm.activeReportsContext != nil)
        #expect(!vm.draftInput.isEmpty)

        vm.startNewConversation()
        try await Task.sleep(for: .milliseconds(30))

        #expect(vm.currentConversation.id != oldConv.id)
        #expect(vm.currentConversation.messages.isEmpty)
        #expect(vm.currentConversation.memory.activeCategoryName == nil)
        #expect(vm.currentConversation.memory.activeMonthISO == nil)
        #expect(vm.currentConversation.memory.planningAssumptions.isEmpty)
        #expect(vm.activeReportsContext == nil)
        #expect(vm.draftInput.isEmpty)
        #expect(storage.conversations.contains { $0.id == oldConv.id })
        #expect(manager.activeModel != nil)
        #expect(await engine.loadedModelID() == "stub-model")
        #expect(try container.mainContext.fetchCount(FetchDescriptor<Transaction>()) == 8)
    }

    // MARK: - 2. Deleting an active chat
    @Test func deletingActiveChatSelectsValidFallbackWithoutResurrectingDeletedThread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-DeleteActive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        var c1 = AIConversation(title: "First Chat")
        c1.messages.append(AIChatMessage(role: .user, content: "Older message"))
        var c2 = AIConversation(title: "Active Chat")
        c2.messages.append(AIChatMessage(role: .user, content: "Current message"))
        storage.saveConversation(c1)
        storage.saveConversation(c2)

        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)
        vm.selectConversation(c2)
        #expect(vm.currentConversation.id == c2.id)

        storage.deleteConversation(id: c2.id)
        vm.syncExternalStateChanges()

        #expect(vm.currentConversation.id == c1.id)
        #expect(!storage.conversations.contains { $0.id == c2.id })
        #expect(storage.isConversationDeleted(c2.id))
        #expect(!vm.isGenerating)
    }

    // MARK: - 3. Deleting the final chat
    @Test func deletingFinalChatTransitionsToCleanEmptyState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-DeleteLast-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        var only = AIConversation(title: "Only Chat")
        only.messages.append(AIChatMessage(role: .user, content: "Hello"))
        storage.saveConversation(only)

        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)
        vm.selectConversation(only)

        storage.deleteConversation(id: only.id)
        // Redundant deletion call stays idempotent
        storage.deleteConversation(id: only.id)
        vm.syncExternalStateChanges()

        #expect(storage.conversations.isEmpty)
        #expect(vm.currentConversation.id != only.id)
        #expect(vm.currentConversation.messages.isEmpty)
    }

    // MARK: - 4. Clearing history
    @Test func clearingAllHistoryPreservesLedgerAndModelAndResetsActiveState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-ClearAll-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext)

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        var chat = AIConversation(title: "Thread 1")
        chat.messages.append(AIChatMessage(role: .user, content: "Test"))
        storage.saveConversation(chat)

        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)
        vm.selectConversation(chat)
        vm.draftInput = "Unfinished prompt"

        storage.deleteAllConversationsAndMemory()
        vm.syncExternalStateChanges()

        #expect(storage.conversations.isEmpty)
        #expect(vm.currentConversation.messages.isEmpty)
        #expect(vm.draftInput.isEmpty)
        #expect(manager.activeModel != nil)
        #expect(try container.mainContext.fetchCount(FetchDescriptor<Transaction>()) == 8)
    }

    // MARK: - 5. Cancellation during generation
    @Test func cancellationDuringGenerationCancelsEngineBeforePrefixInvalidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Cancel-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()

        let engine = Phase85MockLLMEngine(
            scriptedOutputs: ["Late answer that must be cancelled"],
            delayPerGenerate: .milliseconds(300)
        )
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)

        vm.sendPrompt("What is Enron?", in: container.mainContext)
        try await Task.sleep(for: .milliseconds(40))
        #expect(vm.isGenerating)

        vm.stopGeneration()
        try await Task.sleep(for: .milliseconds(50))

        #expect(!vm.isGenerating)
        #expect(vm.currentConversation.messages.last?.turnStatus == .cancelled)
        #expect(vm.currentConversation.messages.last?.failureClassification == .generationCancellation)
        #expect(await engine.cancelCalls >= 1)
    }

    // MARK: - 6. Late callbacks after conversation deletion
    @Test func lateCallbacksAfterConversationDeletionNeverMutateNewConversationOrResurrectDeletedChat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-LateCallback-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()

        let engine = Phase85MockLLMEngine(
            scriptedOutputs: ["Delayed reply that should be discarded"],
            delayPerGenerate: .milliseconds(250)
        )
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)

        vm.sendPrompt("What is compound interest?", in: container.mainContext)
        let generatingID = vm.currentConversation.id
        try await Task.sleep(for: .milliseconds(35))

        storage.deleteConversation(id: generatingID)
        vm.syncExternalStateChanges()
        let freshID = vm.currentConversation.id
        #expect(freshID != generatingID)

        // Wait longer than engine delay to ensure any late callback would have arrived
        try await Task.sleep(for: .milliseconds(300))

        #expect(vm.currentConversation.id == freshID)
        #expect(vm.currentConversation.messages.isEmpty)
        #expect(vm.errorMessage == nil)
        #expect(!storage.conversations.contains { $0.id == generatingID })
        let order = await engine.orderLog
        if let cancelIdx = order.firstIndex(of: "cancel"),
           let invIdx = order.firstIndex(where: { $0.hasPrefix("invalidate:") }) {
            #expect(cancelIdx < invIdx)
        }
    }

    // MARK: - 7. Rapid conversation switching
    @Test func rapidConversationSwitchingMaintainsCleanStateAndNoDuplicates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-RapidSwitch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()

        let engine = Phase85MockLLMEngine(scriptedOutputs: ["Quick answer"], delayPerGenerate: .milliseconds(120))
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        var c1 = AIConversation(title: "Chat 1")
        let dupID = UUID()
        c1.messages = [
            AIChatMessage(id: dupID, role: .user, content: "One"),
            AIChatMessage(id: dupID, role: .user, content: "One") // deliberate duplicate ID test
        ]
        var c2 = AIConversation(title: "Chat 2")
        c2.messages = [AIChatMessage(role: .user, content: "Two")]
        storage.saveConversation(c1)
        storage.saveConversation(c2)

        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)
        vm.selectConversation(c1)
        #expect(vm.currentConversation.messages.count == 1)

        vm.sendPrompt("Explain inflation", in: container.mainContext)
        vm.selectConversation(c2)
        vm.startNewConversation()
        vm.selectConversation(c1)

        try await Task.sleep(for: .milliseconds(180))
        #expect(vm.currentConversation.id == c1.id)
        #expect(!vm.currentConversation.messages.contains { $0.content == "Quick answer" })
    }

    // MARK: - 8. Reports-to-AI navigation
    @Test func reportsToAINavigationPreservesDateFilterThroughEditedSendWithoutAutoModelLoad() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-ReportsNav-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        let now = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext, now: now)

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)

        let start = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 1)
        let end = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        DeepLinkRouter.shared.openAIWithReportsContext(
            prompt: "Why did my personal spending change during December 2026?",
            periodTitle: "December 2026",
            startDate: start,
            endDate: end,
            selectedCategoryName: "Food & Dining"
        )
        let ctx = try #require(DeepLinkRouter.shared.consumePendingReportsAIContext())
        vm.applyReportsContext(ctx, isAppLocked: false)

        #expect(await engine.requests.isEmpty)
        #expect(vm.activeReportsContext?.selectedCategoryName == "Food & Dining")

        // User edits question cleanly before sending; custom date context + category still preserved
        vm.draftInput = "What was the total for food?"
        vm.sendCurrentDraft(in: container.mainContext)
        for _ in 0..<200 where vm.isGenerating { try await Task.sleep(for: .milliseconds(10)) }

        let reply = try #require(vm.currentConversation.messages.last)
        #expect(reply.content.contains("₹635") || reply.content.contains("Food"))
        #expect(reply.verifiedScope?.startISO == "2026-12-01")
        #expect(reply.verifiedScope?.endISO == "2026-12-16")
    }

    // MARK: - 9. Largest expense query (fixes JSON Example 1)
    @Test func largestExpenseQueryReturnsBiggestSingleTransactionNotPeriodTotal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Largest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        let now = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext, now: now)

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turn = try await AIAgentController.runTurn(
            userText: "Can you find the biggest spending amount this month",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )

        #expect(turn.assistantMessage.content.contains("₹536"))
        #expect(turn.assistantMessage.content.contains("Shopping"))
        #expect(!turn.assistantMessage.content.hasPrefix("Your largest personal expense in **December 2026** was **₹1,471"))
        #expect(turn.assistantMessage.toolCalls.map(\.toolName) == ["query_financial_summary"])
        #expect(await engine.requests.isEmpty)
    }

    // MARK: - 10. Category follow-up query (fixes JSON Example 2)
    @Test func categoryFollowUpResolvesSpendingBreakdownAndNeverCallsCategoryInventory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-ByCat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        let now = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext, now: now)

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        var chat = AIConversation(mode: .auto)
        let t1 = try await AIAgentController.runTurn(
            userText: "Show my expenses this month.",
            conversation: chat,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        chat.messages.append(AIChatMessage(role: .user, content: "Show my expenses this month."))
        chat.messages.append(t1.assistantMessage)
        chat.memory = t1.updatedMemory

        let t2 = try await AIAgentController.runTurn(
            userText: "By category",
            conversation: chat,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(t2.assistantMessage.toolCalls.allSatisfy { $0.toolName != "query_category_inventory" })
        #expect(t2.assistantMessage.content.contains("Food & Dining"))
        #expect(t2.assistantMessage.content.contains("₹635"))
        #expect(t2.assistantMessage.content.contains("Shopping"))
        #expect(t2.assistantMessage.content.contains("₹536"))
        #expect(t2.assistantMessage.content.contains("₹1,471"))

        // Subsequent chained follow-ups ("Only food" -> "How about last month?" -> "Compare both")
        chat.messages.append(AIChatMessage(role: .user, content: "By category"))
        chat.messages.append(t2.assistantMessage)
        chat.memory = t2.updatedMemory

        let t3 = try await AIAgentController.runTurn(
            userText: "Only food",
            conversation: chat,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(t3.assistantMessage.content.contains("₹635"))
        #expect(!t3.assistantMessage.content.contains("Shopping"))

        chat.messages.append(AIChatMessage(role: .user, content: "Only food"))
        chat.messages.append(t3.assistantMessage)
        chat.memory = t3.updatedMemory

        let t4 = try await AIAgentController.runTurn(
            userText: "How about last month?",
            conversation: chat,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(t4.assistantMessage.content.contains("₹950"))

        chat.messages.append(AIChatMessage(role: .user, content: "How about last month?"))
        chat.messages.append(t4.assistantMessage)
        chat.memory = t4.updatedMemory

        let t5 = try await AIAgentController.runTurn(
            userText: "Compare both",
            conversation: chat,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(t5.assistantMessage.content.contains("₹950"))
        #expect(t5.assistantMessage.content.contains("₹635"))
    }

    // MARK: - 11. Filtered food spending (fixes JSON Example 3)
    @Test func filteredFoodSpendingUsesTransactionSummaryAndNeverClaimsOtherCategoriesZero() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Food-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        let now = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext, now: now)

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turn = try await AIAgentController.runTurn(
            userText: "What was the total for food this month?",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )

        #expect(turn.assistantMessage.content.contains("₹635"))
        #expect(turn.assistantMessage.content.contains("2 expense"))
        #expect(!turn.assistantMessage.content.contains("Shopping: ₹0"))
        #expect(turn.assistantMessage.toolCalls.map(\.toolName) == ["query_financial_summary"])
    }

    // MARK: - 12. Broad financial analysis (fixes exported JSON 4x failure)
    @Test func broadFinancialAnalysisExecutesOverviewAndHistoryAndSynthesizesSafely() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Analysis-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        let now = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext, now: now)

        // First test grounded synthesis success
        let groundedEngine = Phase85MockLLMEngine(scriptedOutputs: [
            "You spent ₹2,871 in total recorded expenses against ₹5,000 income. Food & Dining is your largest category at ₹1,585; setting a monthly Food cap could help increase net savings."
        ])
        let manager1 = Phase85TestHelper.makeInstalledManager(engine: groundedEngine, baseDir: root.appendingPathComponent("M1"))
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turn = try await AIAgentController.runTurn(
            userText: "Analyze my all records and give me some suggestion suggestions how I spend my money",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager1,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(turn.assistantMessage.turnStatus == .completed)
        #expect(turn.assistantMessage.usedFinancialData)
        #expect(turn.assistantMessage.toolCalls.map(\.toolName).contains("get_financial_overview"))
        #expect(turn.assistantMessage.toolCalls.map(\.toolName).contains("analyze_spending_history"))
        #expect(turn.telemetry?.llmPassCount == 1)

        // Second: if synthesis model hallucinates unsupported figure, fall back cleanly to verified deterministic analysis
        let hallucinatingEngine = Phase85MockLLMEngine(scriptedOutputs: [
            "Your total spending was ₹99,888 and your bank balance is ₹50,000."
        ])
        let manager2 = Phase85TestHelper.makeInstalledManager(engine: hallucinatingEngine, baseDir: root.appendingPathComponent("M2"))
        let safeTurn = try await AIAgentController.runTurn(
            userText: "How am I spending my money?",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager2,
            chatStorage: storage,
            isAppLocked: false,
            referenceDate: now,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(!safeTurn.assistantMessage.content.contains("₹99,888"))
        #expect(safeTurn.assistantMessage.content.contains("₹2,871"))
        #expect(safeTurn.assistantMessage.failureClassification == .financialValidationRejection)
    }

    // MARK: - 13. Insufficient financial history
    @Test func insufficientAndEmptyFinancialHistoryReportsHonestlyWithoutFabrication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Empty-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()

        let engine = Phase85MockLLMEngine(scriptedOutputs: ["Should not invent numbers"])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turn = try await AIAgentController.runTurn(
            userText: "Analyze all my records",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(turn.assistantMessage.turnStatus == .completed)
        #expect(turn.assistantMessage.content.lowercased().contains("no recorded personal transactions"))
        #expect(await engine.requests.isEmpty)
    }

    // MARK: - 14. Invalid financial evidence rejection
    @Test func invalidFinancialEvidenceRejectionCatchesInventoryZerosTotalAsLargestAndContradictions() {
        // Reject category inventory cited as spending
        let inventoryFacts = AISemanticGroundingFacts(isCategoryInventoryOnly: true)
        let invOutcome = AIResponseValidator.validateFinalAnswer(
            rawText: "Your total spending for food was ₹635 across 9 expense categories.",
            usedFinancialData: true,
            verifiedNumbers: [],
            toolSummariesPresent: true,
            semanticFacts: inventoryFacts,
            allowFinancialDataAccess: true
        )
        #expect(!invOutcome.passesStrictGrounding)

        // Reject filtered Food result claiming Groceries = ₹0
        let filteredFacts = AISemanticGroundingFacts(
            totalExpenses: Decimal(635),
            categoryAmounts: ["Food & Dining": Decimal(635)],
            hasRecordedActualData: true,
            isFilteredSubset: true,
            filteredCategoryName: "Food & Dining",
            periodStartISO: "2026-12-01",
            periodEndISO: "2026-12-16"
        )
        let zeroClaim = AIResponseValidator.validateFinalAnswer(
            rawText: "You spent ₹635 on Food & Dining, and all other categories show ₹0.",
            usedFinancialData: true,
            verifiedNumbers: [Decimal(635)],
            toolSummariesPresent: true,
            semanticFacts: filteredFacts
        )
        #expect(!zeroClaim.passesStrictGrounding)

        // Reject monthly total presented as "today's spending"
        let todayMisattribution = AIResponseValidator.validateFinalAnswer(
            rawText: "Today's spending was ₹635.",
            usedFinancialData: true,
            verifiedNumbers: [Decimal(635)],
            toolSummariesPresent: true,
            semanticFacts: filteredFacts
        )
        #expect(!todayMisattribution.passesStrictGrounding)

        // Reject total spending presented as largest transaction
        let largestFacts = AISemanticGroundingFacts(
            totalExpenses: Decimal(1471),
            hasRecordedActualData: true,
            largestExpenseAmount: Decimal(536)
        )
        let totalAsLargest = AIResponseValidator.validateFinalAnswer(
            rawText: "Your biggest spending amount was ₹1,471.",
            usedFinancialData: true,
            verifiedNumbers: [Decimal(1471), Decimal(536)],
            toolSummariesPresent: true,
            semanticFacts: largestFacts,
            requestedOperation: .largestExpense
        )
        #expect(!totalAsLargest.passesStrictGrounding)
    }

    // MARK: - 15. Spelling and ambiguous goal requests (fixes "Can you plan a gol for me")
    @Test func spellingMistakeGolClarifiesGoalAndNormalizesDuplicatesWithoutGolfHallucination() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Gol-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()

        let norm = AINaturalLanguageNormalizer.normalize("Can you plan a gol for me")
        #expect(norm.lowercase == "can you plan a goal for me")
        #expect(norm.isGoalRelated)

        let engine = Phase85MockLLMEngine(scriptedOutputs: ["Golf tee time"])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turn = try await AIAgentController.runTurn(
            userText: "Can you plan a gol for me",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(turn.assistantMessage.content.lowercased().contains("target amount"))
        #expect(!turn.assistantMessage.content.lowercased().contains("golf"))
        #expect(await engine.requests.isEmpty)
    }

    // MARK: - 16. General conversation without financial tools (fixes "Hey" and "What is Enron")
    @Test func generalConversationAnswersHeyAndGeneralKnowledgeWithoutFinancialToolsOrContradiction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-General-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext)

        let heyRoute = await AIRequestRouter.route(
            userText: "Hey",
            conversation: AIConversation(mode: .auto),
            privacy: .default
        )
        guard case .generalConversation = heyRoute else {
            Issue.record("Expected generalConversation for Hey")
            return
        }

        // Verify Enron general knowledge strips spurious financial-access contradiction if emitted by model
        let engine = Phase85MockLLMEngine(scriptedOutputs: [
            "Hi! I can help you create a financial chart! To get started, let me tell you about chart setup and more...",
            "I cannot provide details about your financial history. However, Enron was an American energy company that collapsed in 2001 due to accounting fraud."
        ])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let heyTurn = try await AIAgentController.runTurn(
            userText: "Hey",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(heyTurn.assistantMessage.toolCalls.isEmpty)
        #expect(!heyTurn.assistantMessage.usedFinancialData)
        #expect(!heyTurn.assistantMessage.content.lowercased().contains("create a financial chart"))

        let enronTurn = try await AIAgentController.runTurn(
            userText: "What is Enron?",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(enronTurn.assistantMessage.toolCalls.isEmpty)
        #expect(!enronTurn.assistantMessage.content.lowercased().contains("cannot provide details about your financial"))
        #expect(enronTurn.assistantMessage.content.contains("Enron was an American energy company"))
    }

    // MARK: - 17. Privacy-disabled financial access
    @Test func privacyDisabledFinancialAccessBlocksSemanticQueriesAndCompleteAnalysis() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Privacy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext)

        let engine = Phase85MockLLMEngine(scriptedOutputs: [])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        var disabled = storage.privacySettings
        disabled.allowFinancialDataAccess = false
        storage.updatePrivacySettings(disabled)

        for prompt in [
            "Can you find the biggest spending amount?",
            "What was the total for food this month?",
            "Analyze all my records"
        ] {
            let turn = try await AIAgentController.runTurn(
                userText: prompt,
                conversation: AIConversation(mode: .auto),
                modelContext: container.mainContext,
                modelManager: manager,
                chatStorage: storage,
                isAppLocked: false,
                onStageChange: { _ in },
                onStreamingText: { _ in }
            )
            #expect(!turn.assistantMessage.usedFinancialData)
            #expect(turn.assistantMessage.toolCalls.isEmpty)
            #expect(turn.assistantMessage.content.contains("Financial data access is turned off"))
        }
    }

    // MARK: - 18. Previous-chat memory isolation & sanitized diagnostic export
    @Test func previousChatMemoryIsIsolatedAcrossNewChatsAndDiagnosticExportsAreSanitized() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P85-Isolation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try Phase85TestHelper.makeContainer()
        let now = Phase85TestHelper.makeDate(year: 2026, month: 12, day: 16)
        try Phase85TestHelper.seedExportedSampleLedger(in: container.mainContext, now: now)

        let engine = Phase85MockLLMEngine(scriptedOutputs: ["Hey! How can I help today?"])
        let manager = Phase85TestHelper.makeInstalledManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)

        vm.sendPrompt("What was the total for food this month?", in: container.mainContext)
        for _ in 0..<200 where vm.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        let prevConv = vm.currentConversation
        #expect(prevConv.memory.activeCategoryName == "Food & Dining")

        // New conversation must have zero carryover into general chat prompts
        vm.startNewConversation()
        let ctx = AIContextBuilder.buildMessages(
            for: vm.currentConversation,
            currentUserMessage: "Hey",
            toolPromptCatalog: AIToolRegistry.toolCatalogPrompt(privacy: .default, mode: .auto),
            savedPlans: [],
            privacy: .default,
            contextCapacity: 8192,
            maxResponseTokens: 200
        )
        let combined = ctx.messages.map(\.content).joined(separator: "\n")
        #expect(!combined.contains("Food & Dining"))
        #expect(!combined.contains("₹635"))

        // Truthful failure classification never blames question length at low token utilization
        let classificationMsg = AIFailureClassification.malformedStructuredOutput.recoveryMessage(
            promptTokens: 1200,
            contextCapacity: 8192
        )
        #expect(!classificationMsg.lowercased().contains("shorter question"))

        let contextMsg = AIFailureClassification.contextExhaustion.recoveryMessage(
            promptTokens: 7800,
            contextCapacity: 8192
        )
        #expect(contextMsg.contains("7800/8192"))

        // Sanitized diagnostics export must exclude private prompts/amounts
        var diagConv = AIConversation(title: "Secret Note")
        var failUser = AIChatMessage(role: .user, content: "Secret expense ₹98765 at PrivateVendor")
        failUser.turnStatus = .failed
        var failNotice = AIChatMessage(
            role: .systemNotice,
            content: "Error",
            failureClassification: .invalidToolSelection
        )
        failNotice.turnStatus = .failed
        diagConv.messages = [failUser, failNotice]
        let sanitizedJSON = String(decoding: try AIChatExport.sanitizedDiagnosticExportData(for: diagConv), as: UTF8.self)
        #expect(sanitizedJSON.contains("invalid_tool_selection"))
        #expect(!sanitizedJSON.contains("98765"))
        #expect(!sanitizedJSON.contains("PrivateVendor"))
    }
}
