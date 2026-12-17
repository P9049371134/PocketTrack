//
//  PocketTrackPhase7_1Tests.swift
//  PocketTrackTests
//
//  Deterministic automated regression tests covering every Phase 7.1 defect
//  observed on physical iPhone 15 Plus testing (P7.1-01 through P7.1-21):
//  - Backend retention & Metal->CPU fallback reasons without 8K->2K shrink
//  - Adaptive context sizing synchronization & 2281-at-2048 overflow recovery
//  - Conservative output reservation
//  - General-question routing & Chat-mode isolation without financial DB reads/leaks
//  - Semantic duplicate-tool suppression & chart artifact deduplication
//  - Bar -> Circular Donut presentation transformation without duplicate charts
//  - Complete 6-category ₹1,456 fixture without compaction slicing to ₹1,291
//  - Net cashflow = Income - Expenses sign/formula & actual-vs-projected checks
//  - Required metric completeness, bounded correction & deterministic suppression
//  - Cancellation, backward privacy settings decode & interactive draft default OFF
//  - Atomic SwiftData confirmation commit, rollback on failure & SQLite additive migration
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct PocketTrackPhase7_1Tests {
    private enum Phase71TestError: Error {
        case injectedSaveFailure
        case injectedMetalFailure
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    /// Reproduces the exact verified Observation G current-month ledger:
    /// ₹1,456 total UPI expenses across 20 transactions and 6 categories, ₹0 income, -₹1,456 net cashflow.
    private func seedObservationGMonthFixture(in context: ModelContext, now: Date = .now) throws {
        let cats = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        func cat(_ needle: String) -> PocketTrack.Category {
            cats.first { $0.name.localizedCaseInsensitiveContains(needle) } ?? cats[0]
        }

        let cal = Calendar.current
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now

        // 20 transactions matching verified totals:
        // Food & Dining: 635 (6 tx), Transport: 504 (5 tx), Groceries: 152 (3 tx),
        // Bills & Utilities: 130 (3 tx), Other: 30 (2 tx), Shopping: 5 (1 tx) => Total = 1456
        let breakdown: [(PocketTrack.Category, [Int], String)] = [
            (cat("Food"), [150, 125, 110, 95, 85, 70], "Meal"),
            (cat("Transport"), [140, 120, 104, 80, 60], "Ride"),
            (cat("Grocer"), [62, 50, 40], "Groceries"),
            (cat("Bills"), [60, 40, 30], "Utility"),
            (cat("Other"), [20, 10], "Misc"),
            (cat("Shopping"), [5], "Item")
        ]

        var dayOffset = 0
        for (category, amounts, notePrefix) in breakdown {
            for amt in amounts {
                let txDate = cal.date(byAdding: .hour, value: dayOffset * 4, to: monthStart) ?? now
                let tx = Transaction(
                    amount: Decimal(amt),
                    type: .expense,
                    paymentMethod: .upi,
                    category: category,
                    note: "\(notePrefix) #\(dayOffset + 1)",
                    date: txDate
                )
                context.insert(tx)
                dayOffset += 1
            }
        }
        try context.save()
    }

    private func makeConfiguredManager(
        engine: any LocalLLMEngine,
        baseDir: URL,
        profile: AIResourceProfile = .extendedConversation,
        precision: AIKVCachePrecision = .q8_0,
        recordID: String = AIModelCatalog.qwen35_2B_Q4_K_M.id
    ) throws -> (LocalModelManager, InstalledModelRecord) {
        let modelsDir = baseDir.appendingPathComponent("Models", isDirectory: true)
        let configDir = baseDir.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: modelsDir.appendingPathComponent("q35.gguf"))

        let record = InstalledModelRecord(
            id: recordID,
            descriptorID: AIModelCatalog.qwen35_2B_Q4_K_M.id,
            displayName: "Qwen 3.5 2B Instruct",
            fileName: "q35.gguf",
            fileSizeBytes: 1_280_000_000,
            sha256Hex: AIModelCatalog.qwen35_2B_Q4_K_M.sha256Hex ?? "stub",
            sha256VerifiedAgainstCatalog: true,
            architecture: "qwen35",
            layerCount: 28,
            contextTrainLength: 32_768,
            quantizationSummary: "Q4_K_M",
            hasChatTemplate: true,
            architectureSpec: nil,
            installedAt: .now,
            sourceKind: .localSeed
        )

        struct PersistedState: Codable {
            let installedModels: [InstalledModelRecord]
            let calibrations: [AICalibrationRecord]
            let activeModelID: String?
            let resourceProfileRaw: String
            let preferredCachePrecisionRaw: String
            let preferCPUBackend: Bool
        }
        let state = PersistedState(
            installedModels: [record],
            calibrations: [],
            activeModelID: record.id,
            resourceProfileRaw: profile.rawValue,
            preferredCachePrecisionRaw: precision.rawValue,
            preferCPUBackend: false
        )
        try JSONEncoder().encode(state).write(to: configDir.appendingPathComponent("model_manager_state.json"))
        let manager = LocalModelManager(engine: engine, baseDirectoryURL: baseDir, registerLifecycleObservers: false)
        return (manager, record)
    }

    // MARK: - 1. Backend Retention Under Serious Thermal & Realistic Free RAM (P7.1-01)

    @Test func backendAndContextStayRetainedAcrossTurnsWithoutSpuriousReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-Retention-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root, profile: .balanced)

        // Turn 1: nominal cold load allocates Metal 8192 Q8_0 (or host cap).
        let nominalSnap = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 259,
            availableProcMemoryMB: 2100,
            thermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        _ = try await manager.prepareActiveModelForInference(runtimeSnapshotOverride: nominalSnap)
        let diagAfterTurn1 = await mockEngine.diagnostics()
        let initialLoads = await mockEngine.loadCalls.count
        #expect(diagAfterTurn1.usingMetal == true)
        #expect(diagAfterTurn1.activeContextLength == 8192)
        #expect(initialLoads == 1)

        // Turn 2 & 3 (Observation B/C): thermal rises to .serious and availableProcMemoryMB fluctuates down to 280 MB,
        // footprint 268 MB. Retained context must NOT double-count mapped weights or reload Metal->CPU / 8192->2048.
        let warmTurnSnap = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 268,
            availableProcMemoryMB: 280,
            thermalStateRaw: ProcessInfo.ThermalState.serious.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        _ = try await manager.prepareActiveModelForInference(runtimeSnapshotOverride: warmTurnSnap)
        let diagAfterTurn2 = await mockEngine.diagnostics()
        let loadsAfterTurn2 = await mockEngine.loadCalls.count
        #expect(loadsAfterTurn2 == 1)
        #expect(diagAfterTurn2.usingMetal == true)
        #expect(diagAfterTurn2.activeContextLength == 8192)
    }

    // MARK: - 2. True Metal Init Fallback Reports Reason Without Collapsing Context (P7.1-01, P7.1-18)

    @Test func genuineMetalLoadFailureFallsBackToCPUWithReasonAndPreservedContext() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-Fallback-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [], failMetalLoad: true)
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root, profile: .balanced)
        let healthySnap = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 200,
            availableProcMemoryMB: 2400,
            thermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )

        _ = try await manager.prepareActiveModelForInference(runtimeSnapshotOverride: healthySnap)
        let diag = await mockEngine.diagnostics()
        #expect(diag.requestedMetal == true)
        #expect(diag.usingMetal == false)
        #expect(diag.backendFallbackReason == .metalInitFailed)
        #expect(diag.activeContextLength == 8192)
    }

    // MARK: - 3. Effective Profile & Live Diagnostics Context Sync (P7.1-02)

    @Test func adaptiveContextStepDownSyncsEffectiveProfileAndDowngradeReason() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-CtxSync-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root, profile: .extendedConversation)

        // Force 16384 and 12288 native failures so adaptive ladder steps down cleanly from .extendedConversation -> .balanced (8192).
        await mockEngine.setFailContexts([16384, 12288])
        let healthySnap = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 210,
            availableProcMemoryMB: 2600,
            thermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        _ = try await manager.prepareActiveModelForInference(runtimeSnapshotOverride: healthySnap)
        let diag = await mockEngine.diagnostics()
        #expect(diag.activeContextLength == 8192)
        #expect(diag.requestedContextLength == 16384)
        #expect(diag.contextDowngradeReason == .nativeAllocationFailed)
        #expect(manager.effectiveProfile == .balanced)
    }

    // MARK: - 4. Prompt Exceeding 2048 Context Overflow Recovery (Obs D / P7.1-03)

    @Test func tight2048ContextRecoversFrom2281OverflowWithoutCrashing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-Overflow-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)

        // Simulate a host constrained to 2048 tokens:
        // Pass 1 executes tool call; Pass 2 (with 8 long turns + toolCatalogPrompt + topTransactions)
        // exceeds 2048 in planning and transitions straight into compacted synthesis without crashing (Obs D).
        let mockEngine = MockPhase71LLMEngine(
            scriptedOutputs: [
                "<tool_call>{\"name\":\"query_financial_summary\",\"arguments\":{\"period\":\"this_month\"}}</tool_call>",
                "Expenses are ₹1,456 across Food & Dining ₹635, Transport ₹504, Groceries ₹152, Bills & Utilities ₹130, Other ₹30, and Shopping ₹5. Net cashflow is -₹1,456."
            ],
            forcedActiveContext: 2048,
            throwOverflowOnPromptTokensAbove: 1950,
            throwOverflowOnceBeforeRecovery: true
        )
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root, profile: .batterySaver)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        // Build a long prior conversation (> 8 heavy turns) to push level 0 prompt budget way up.
        var conversation = AIConversation(mode: .agent)
        for i in 1...8 {
            conversation.messages.append(AIChatMessage(role: .user, content: "Long prior turn \(i) with extensive budget narrative " + String(repeating: "details ", count: 35)))
            conversation.messages.append(AIChatMessage(role: .assistant, content: "Detailed prior answer \(i) " + String(repeating: "context ", count: 35), usedFinancialData: true))
        }

        let turnResult = try await AIAgentController.runTurn(
            userText: "Give me my current month spending summary and all categories",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(turnResult.assistantMessage.content.contains("₹1,456"))
        #expect(turnResult.contextUsage.allocatedContextTokens == 2048)
        #expect(turnResult.contextUsage.compactionApplied == true)
    }

    // MARK: - 5. Conservative Response Budget Reservation (P7.1-04)

    @Test func outputTokenBudgetNeverPushesPromptPlusResponsePastContextCapacity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-Budget-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try makeInMemoryContainer()
        let mockEngine = MockPhase71LLMEngine(
            scriptedOutputs: ["Machine learning lets computers learn patterns from examples automatically."],
            forcedActiveContext: 2048
        )
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root, profile: .batterySaver)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        _ = try await AIAgentController.runTurn(
            userText: "Explain machine learning in simple words",
            conversation: AIConversation(mode: .auto),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )

        let recordedCalls = await mockEngine.generateConfigs
        let tokenCounts = await mockEngine.lastMeasuredPromptTokens
        #expect(!recordedCalls.isEmpty)
        for (idx, cfg) in recordedCalls.enumerated() {
            let promptTok = idx < tokenCounts.count ? tokenCounts[idx] : 0
            #expect(promptTok + cfg.maxTokens <= 2048)
        }
    }

    // MARK: - 6. General Questions Isolate From Financial Tools & Disclaimers (Obs E / P7.1-05, P7.1-06)

    @Test func generalKnowledgePromptsSkipFinancialToolsAndPersonalContext() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-General-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [
            "Machine learning teaches software to learn patterns from data instead of following fixed rules.",
            "Docker packages an app and its dependencies into isolated lightweight containers that run consistently."
        ])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        // Even with prior financial context & memory populated, general prompts stay 100% isolated.
        var conversation = AIConversation(mode: .auto)
        conversation.memory.activeMonthISO = "2026-12"
        conversation.memory.activeCategoryName = "Food & Dining"
        conversation.messages.append(AIChatMessage(role: .user, content: "How much did I spend?"))
        conversation.messages.append(AIChatMessage(role: .assistant, content: "You spent ₹1,456.", usedFinancialData: true))

        let mlTurn = try await AIAgentController.runTurn(
            userText: "Explain machine learning in simple words",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(mlTurn.assistantMessage.toolCalls.isEmpty)
        #expect(mlTurn.assistantMessage.usedFinancialData == false)

        let dockerTurn = try await AIAgentController.runTurn(
            userText: "Explain how Docker works",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(dockerTurn.assistantMessage.toolCalls.isEmpty)
        #expect(dockerTurn.assistantMessage.usedFinancialData == false)

        let sentRequests = await mockEngine.requests
        #expect(sentRequests.count == 2)
        for req in sentRequests {
            let joined = req.map(\.content).joined(separator: "\n")
            #expect(!joined.contains("query_financial_summary"))
            #expect(!joined.contains("₹1,456"))
            #expect(!joined.contains("Recorded cashflow is not a bank balance"))
        }
    }

    // MARK: - 7. Chat Mode & Privacy Boundary Enforcement (P7.1-05, P7.1-06)

    @Test func chatModeBlocksPersonalFinancialReadsWithoutTouchingLedger() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-ChatMode-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [
            "An index fund tracks a market benchmark like Nifty 50 with low fees."
        ])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let blockedTurn = try await AIAgentController.runTurn(
            userText: "What is my spending this month?",
            conversation: AIConversation(mode: .chat),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(blockedTurn.assistantMessage.toolCalls.isEmpty)
        #expect(blockedTurn.assistantMessage.usedFinancialData == false)
        #expect(blockedTurn.assistantMessage.content.localizedCaseInsensitiveContains("Auto"))
        let engineCallsAfterBlocked = await mockEngine.requests.count
        #expect(engineCallsAfterBlocked == 0)

        let financeConceptTurn = try await AIAgentController.runTurn(
            userText: "What is an index fund?",
            conversation: AIConversation(mode: .chat),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(financeConceptTurn.assistantMessage.toolCalls.isEmpty)
        #expect(financeConceptTurn.assistantMessage.usedFinancialData == false)
    }

    // MARK: - 8 & 9. Semantic Duplicate Tool Suppression & Duplicate Chart Prevention (Obs F / P7.1-07)

    @Test func semanticCanonicalSignaturesDeduplicateEquivalentChartAndQueryCalls() async throws {
        let cal = Calendar.current
        let now = Date()
        let monthStr = String(format: "%04d-%02d", cal.component(.year, from: now), cal.component(.month, from: now))

        // Style/period/title aliases collapse to identical canonical signatures:
        let chartDefault = AIToolCallPayload(name: "generate_chart", arguments: [
            "chart_kind": .string("category_breakdown")
        ])
        let chartExplicitBar = AIToolCallPayload(name: "generate_chart", arguments: [
            "chart_kind": .string("category_breakdown"),
            "style": .string("bar"),
            "period": .string("this_month"),
            "title": .string("Monthly Spend Breakdown")
        ])
        let chartCircularAlias = AIToolCallPayload(name: "generate_chart", arguments: [
            "chart_kind": .string("category_breakdown"),
            "style": .string("circular"),
            "title": .string("Circular Breakdown")
        ])
        let chartDonut = AIToolCallPayload(name: "generate_chart", arguments: [
            "chart_kind": .string("category_breakdown"),
            "style": .string("donut")
        ])

        #expect(
            AIToolRegistry.canonicalSignature(for: chartDefault, referenceDate: now)
            == AIToolRegistry.canonicalSignature(for: chartExplicitBar, referenceDate: now)
        )
        #expect(
            AIToolRegistry.canonicalSignature(for: chartCircularAlias, referenceDate: now)
            == AIToolRegistry.canonicalSignature(for: chartDonut, referenceDate: now)
        )

        let queryThisMonth = AIToolCallPayload(name: "query_financial_summary", arguments: [
            "period": .string("this_month"),
            "category": .string("all")
        ])
        let queryYYYYMM = AIToolCallPayload(name: "query_financial_summary", arguments: [
            "period": .string("custom"),
            "month_yyyy_mm": .string(monthStr)
        ])
        #expect(
            AIToolRegistry.canonicalSignature(for: queryThisMonth, referenceDate: now)
            == AIToolRegistry.canonicalSignature(for: queryYYYYMM, referenceDate: now)
        )

        // End-to-end turn check: LLM tries 2 equivalent chart calls -> only 1 runs and only 1 chart renders.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-DupChart-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext, now: now)

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [
            "<tool_call>{\"name\":\"generate_chart\",\"arguments\":{\"chart_kind\":\"category_breakdown\",\"period\":\"this_month\"}}</tool_call>",
            "<tool_call>{\"name\":\"generate_chart\",\"arguments\":{\"chart_kind\":\"category_breakdown\",\"style\":\"bar\",\"title\":\"Duplicate\"}}</tool_call>",
            "Your total spending this month is ₹1,456."
        ])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turnResult = try await AIAgentController.runTurn(
            userText: "Show a spending chart for this month",
            conversation: AIConversation(mode: .agent),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect(turnResult.assistantMessage.charts.count == 1)
        #expect(turnResult.assistantMessage.toolCalls.count == 1)
        #expect((turnResult.telemetry?.reusedToolCount ?? 0) >= 1)
    }

    // MARK: - 9. Intra-Turn & Cross-Turn Read Cache Invalidates on Revision Change (P7.1-07)

    @Test func financialDataRevisionChangesAndInvalidatesCachedToolQueries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-RevCache-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        AIAgentController.clearReadToolCache()

        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)
        let rev1 = FinancialQueryService.computeFinancialDataRevision(in: container.mainContext)

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [
            "<tool_call>{\"name\":\"query_financial_summary\",\"arguments\":{\"period\":\"this_month\"}}</tool_call>",
            "READY",
            "Your total expenses are ₹1,456.",
            "<tool_call>{\"name\":\"query_financial_summary\",\"arguments\":{\"period\":\"this_month\"}}</tool_call>",
            "READY",
            "Your total expenses are ₹1,456.",
            "<tool_call>{\"name\":\"query_financial_summary\",\"arguments\":{\"period\":\"this_month\"}}</tool_call>",
            "READY",
            "Your total expenses are ₹1,556."
        ])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        var conversation = AIConversation(mode: .agent)

        let first = try await AIAgentController.runTurn(
            userText: "How much did I spend this month?",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        conversation.messages.append(first.assistantMessage)

        // Second identical turn on unchanged DB reuses cached tool output cleanly.
        let second = try await AIAgentController.runTurn(
            userText: "How much did I spend this month?",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect((second.telemetry?.reusedToolCount ?? 0) == 1)

        // Mutate database -> revision changes -> cache automatically invalidates and reflects new ₹1,556!
        let food = try container.mainContext.fetch(FetchDescriptor<PocketTrack.Category>()).first!
        container.mainContext.insert(Transaction(amount: Decimal(100), type: .expense, paymentMethod: .cash, category: food, note: "Extra", date: .now))
        try container.mainContext.save()
        let rev2 = FinancialQueryService.computeFinancialDataRevision(in: container.mainContext)
        #expect(rev1 != rev2)

        let third = try await AIAgentController.runTurn(
            userText: "How much did I spend this month?",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )
        #expect((third.telemetry?.reusedToolCount ?? 0) == 0)
        #expect(third.assistantMessage.content.contains("₹1,556"))
    }

    // MARK: - 10. Chart Format Transformation Without Duplicate Charts (Obs F / P7.1-08)

    @Test func chartFormatChangeProducesOneDonutWithoutRepeatingBarCharts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-ChartTransform-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)

        let summary = try FinancialQueryService.queryFinancialSummary(in: container.mainContext, preset: .thisMonth)
        let initialBarChart = AIChartService.buildCategoryBreakdownChart(from: summary, preferredKind: .bar)

        var conversation = AIConversation(mode: .agent)
        conversation.messages.append(AIChatMessage(role: .user, content: "Show this month spending as a chart"))
        conversation.messages.append(AIChatMessage(
            role: .assistant,
            content: "Here is your monthly spending bar chart.",
            charts: [initialBarChart],
            usedFinancialData: true
        ))

        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let transformedTurn = try await AIAgentController.runTurn(
            userText: "Change this bar chart into a circular donut chart showing the exact same data.",
            conversation: conversation,
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )

        #expect(transformedTurn.assistantMessage.charts.count == 1)
        #expect(transformedTurn.assistantMessage.charts[0].kind == .donut)
        #expect(transformedTurn.assistantMessage.charts[0].points.count == 6)
        #expect(transformedTurn.assistantMessage.charts[0].canonicalDatasetKey == initialBarChart.canonicalDatasetKey)
        #expect(await mockEngine.requests.isEmpty)
    }

    // MARK: - 11. Complete 6-Category ₹1,456 & All-Transactions List Card Integrity (Obs G / P7.1-09)

    @Test func sixCategoryFixturePreservesAllCategoriesAndFull20TxCount() async throws {
        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)

        let result = try FinancialQueryService.queryFinancialSummary(
            in: container.mainContext,
            preset: .thisMonth,
            limit: 20
        )

        #expect(result.totalExpenses == Decimal(1456))
        #expect(result.totalIncome == Decimal.zero)
        #expect(result.netCashflow == Decimal(-1456))
        #expect(result.matchingTransactionsCount == 20)
        #expect(result.upiExpenses == Decimal(1456))
        #expect(result.cashExpenses == Decimal.zero)
        #expect(result.categoryBreakdown.count == 6)
        #expect(result.categoryBreakdown.reduce(Decimal.zero) { $0 + $1.totalSpent } == Decimal(1456))
        #expect(result.isComplete == true)
        #expect(result.hasMoreTransactions == false)

        // Verify tool execution keeps all 6 categories in both summary & grounding facts,
        // and attaches AITransactionListCardData with all 20 matching records when requested.
        let output = AIToolRegistry.execute(
            call: AIToolCallPayload(name: "query_financial_summary", arguments: ["period": .string("this_month")]),
            in: container.mainContext,
            privacy: .default,
            isAppLocked: false,
            includeTransactionListCard: true
        )
        #expect(output.groundingFacts.categoryAmounts.count == 6)
        #expect(output.transactionListCard?.totalMatchingCount == 20)
        #expect(output.transactionListCard?.items.count == 20)
        #expect(output.groundingFacts.hasRecordedActualData == true)
        #expect(output.groundingFacts.hasProjectedForecastData == false)
    }

    // MARK: - 12. Category Misattribution Rejection & Deterministic Fallback Suppression (Obs G / P7.1-13)

    @Test func ungroundedCategoryMismatchTriggersCorrectionThenDeterministicSuppression() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P71-Suppress-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try makeInMemoryContainer()
        try seedObservationGMonthFixture(in: container.mainContext)

        // Twice produce wrong partial sum / swapped category prose (Obs G: ₹1,291 instead of ₹1,456, or wrong attribution):
        let mockEngine = MockPhase71LLMEngine(scriptedOutputs: [
            "<tool_call>{\"name\":\"query_financial_summary\",\"arguments\":{\"period\":\"this_month\"}}</tool_call>",
            "READY",
            "Food & Dining was ₹504 and Groceries ₹152, with total spending ₹1,291.",
            "Food & Dining was ₹504 with total spending ₹1,291."
        ])
        let (manager, _) = try makeConfiguredManager(engine: mockEngine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))

        let turnResult = try await AIAgentController.runTurn(
            userText: "Show all my spending categories and totals this month",
            conversation: AIConversation(mode: .agent),
            modelContext: container.mainContext,
            modelManager: manager,
            chatStorage: storage,
            isAppLocked: false,
            onStageChange: { _ in },
            onStreamingText: { _ in }
        )

        // Should have run: planning tool -> READY -> bad1 -> bad2 -> suppressed into deterministic truth.
        #expect(await mockEngine.requests.count == 4)
        #expect(!turnResult.assistantMessage.content.contains("₹1,291"))
        #expect(turnResult.assistantMessage.content.contains("₹1,456"))
        #expect(turnResult.assistantMessage.content.contains("Food & Dining: ₹635"))
        #expect(turnResult.assistantMessage.content.contains("Shopping: ₹5"))
    }

    // MARK: - 13. Net Cashflow Sign & Formula Guard (Obs H / P7.1-11)

    @Test func netCashflowValidatorCatchesInvertedFormulaAndMissingMinusSign() {
        let facts = AISemanticGroundingFacts(
            totalExpenses: Decimal(1456),
            totalIncome: Decimal(0),
            netCashflow: Decimal(-1456),
            upiExpenses: Decimal(1456),
            cashExpenses: Decimal.zero,
            matchingTransactionsCount: 20,
            categoryAmounts: ["Food & Dining": Decimal(635)],
            hasRecordedActualData: true,
            hasProjectedForecastData: false,
            requestedMetrics: [.income, .expenses, .netCashflow]
        )

        let badFormula = AIResponseValidator.validateFinalAnswer(
            rawText: "Total Income is ₹0, Total Expenses are ₹1,456, and Net Cashflow is expenses minus income = ₹1,456.",
            usedFinancialData: true,
            verifiedNumbers: [0, 1456, -1456],
            toolSummariesPresent: true,
            semanticFacts: facts
        )
        #expect(!badFormula.passesStrictGrounding)

        let badPositiveSign = AIResponseValidator.validateFinalAnswer(
            rawText: "Total Income: ₹0, Total Expenses: ₹1,456, Net Cashflow: ₹1,456.",
            usedFinancialData: true,
            verifiedNumbers: [0, 1456, -1456],
            toolSummariesPresent: true,
            semanticFacts: facts
        )
        #expect(!badPositiveSign.passesStrictGrounding)

        let valid = AIResponseValidator.validateFinalAnswer(
            rawText: "Total Income: ₹0, Total Expenses: ₹1,456, Net Cashflow (Income - Expenses): -₹1,456.",
            usedFinancialData: true,
            verifiedNumbers: [0, 1456, -1456],
            toolSummariesPresent: true,
            semanticFacts: facts
        )
        #expect(valid.passesStrictGrounding)
    }

    // MARK: - 14. Recorded Actual vs Projected Forecast Classification (Obs I / P7.1-12)

    @Test func actualHistoricalDataRejectsProjectedLabelsAndStripsFalseProjections() {
        let recordedFacts = AISemanticGroundingFacts(
            totalExpenses: Decimal(1456),
            totalIncome: Decimal.zero,
            netCashflow: Decimal(-1456),
            hasRecordedActualData: true,
            hasProjectedForecastData: false,
            requestedMetrics: [.expenses]
        )
        let badOutcome = AIResponseValidator.validateFinalAnswer(
            rawText: "Your projected spending this month is ₹1,456.",
            usedFinancialData: true,
            verifiedNumbers: [1456],
            toolSummariesPresent: true,
            semanticFacts: recordedFacts
        )
        #expect(!badOutcome.passesStrictGrounding)

        let okOutcome = AIResponseValidator.validateFinalAnswer(
            rawText: "Your actual recorded expenses this month total ₹1,456.",
            usedFinancialData: true,
            verifiedNumbers: [1456],
            toolSummariesPresent: true,
            semanticFacts: recordedFacts
        )
        #expect(okOutcome.passesStrictGrounding)
    }

    // MARK: - 15. Required Metric Completeness (Income, Expenses, Net Cashflow / P7.1-11)

    @Test func validatorRejectsOmittedNetCashflowWhenAllThreeFiguresRequested() {
        let facts = AISemanticGroundingFacts(
            totalExpenses: Decimal(1456),
            totalIncome: Decimal(0),
            netCashflow: Decimal(-1456),
            hasRecordedActualData: true,
            hasProjectedForecastData: false,
            requestedMetrics: [.income, .expenses, .netCashflow]
        )
        let incomplete = AIResponseValidator.validateFinalAnswer(
            rawText: "Income is ₹0 and Expenses are ₹1,456.",
            usedFinancialData: true,
            verifiedNumbers: [0, 1456, -1456],
            toolSummariesPresent: true,
            semanticFacts: facts
        )
        #expect(!incomplete.passesStrictGrounding)
        #expect(incomplete.missingRequestedMetrics == [.netCashflow])

        let deterministicFallback = AIResponseValidator.buildDeterministicGroundedFallback(
            facts: facts,
            periodLabel: "This Month",
            suppressedInvalidProse: true
        )
        #expect(deterministicFallback.contains("Total Income: ₹0"))
        #expect(deterministicFallback.contains("Total Expenses: ₹1,456"))
        #expect(deterministicFallback.contains("-₹1,456"))
    }

    // MARK: - 16. Cancellation, Legacy Privacy Decode & Safe Interactive Default (P7.1-19..21)

    @Test func cancellationAndPrivacyBackwardCompatibilityWorkSafely() async throws {
        // Legacy privacy JSON without `dismissKeyboardOnSend` decodes cleanly with true default.
        let legacyJSON = """
        {"allowFinancialDataAccess":true,"allowDraftPreparation":false,"requireAppUnlockForAI":true,"excludeAIChatsFromCloudBackup":true,"defaultEphemeralMode":false,"saveConversationSummaries":true}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AIPrivacySettings.self, from: legacyJSON)
        #expect(decoded.dismissKeyboardOnSend == true)
        #expect(decoded.allowDraftPreparation == false)

        // Fresh interactive storage launch (no privacy_settings.json yet) starts with draft prep disabled.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("P71-InteractiveDefault-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let interactiveStorage = AIChatStorageService(
            rootDirectoryURL: tmp.appendingPathComponent("Conversations"),
            interactiveDefaultDraftDisabled: true
        )
        #expect(interactiveStorage.privacySettings.allowDraftPreparation == false)

        // Cancelled generation maps cleanly to LocalLLMError.cancelled.
        let container = try makeInMemoryContainer()
        let cancelledEngine = MockPhase71LLMEngine(
            scriptedOutputs: [""],
            scriptedFinishes: [.cancelled]
        )
        let (manager, _) = try makeConfiguredManager(engine: cancelledEngine, baseDir: tmp)
        let testStorage = AIChatStorageService(rootDirectoryURL: tmp.appendingPathComponent("TestConv"))

        do {
            _ = try await AIAgentController.runTurn(
                userText: "Explain compounding",
                conversation: AIConversation(mode: .auto),
                modelContext: container.mainContext,
                modelManager: manager,
                chatStorage: testStorage,
                isAppLocked: false,
                onStageChange: { _ in },
                onStreamingText: { _ in }
            )
            Issue.record("Expected LocalLLMError.cancelled")
        } catch let err as LocalLLMError {
            #expect(err == .cancelled)
        }
    }

    // MARK: - 17. Atomic Financial Draft Commit, Rollback & SQLite Idempotency (P7.1-21)

    @Test func atomicDraftCommitRollsBackOnSaveFailureAndBlocksReplayWithoutJSONLedger() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("P71-AtomicDraft-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let ledger = AICommittedDraftLedger(directoryURL: tmp)

        let draft = try AITransactionDraftService.preparePersonalTransactionDraft(
            amount: Decimal(420),
            type: .expense,
            paymentMethod: .upi,
            categoryNameHint: "Food",
            note: "Atomic test meal",
            date: .now,
            in: context
        )

        // 1. Injected save failure rolls back BOTH Transaction and AICommittedActionRecord!
        let failingOps = PersistenceContextOperations(
            save: { _ in throw Phase71TestError.injectedSaveFailure },
            fetchFriends: { ctx in try ctx.fetch(FetchDescriptor<Friend>()) },
            fetchTransactions: { ctx in try ctx.fetch(FetchDescriptor<Transaction>()) }
        )
        #expect(throws: Phase71TestError.injectedSaveFailure) {
            _ = try AITransactionDraftService.commitDraft(
                draft,
                in: context,
                privacy: .default,
                isAppLocked: false,
                committedLedger: ledger,
                operations: failingOps
            )
        }
        #expect(try context.fetch(FetchDescriptor<Transaction>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<AICommittedActionRecord>()).isEmpty)
        #expect(!ledger.hasCommitted(draft.id))

        // 2. Successful commit writes BOTH Transaction and AICommittedActionRecord atomically.
        let committed = try AITransactionDraftService.commitDraft(
            draft,
            in: context,
            privacy: .default,
            isAppLocked: false,
            committedLedger: ledger
        )
        #expect(committed.status == .confirmed)
        #expect(try context.fetch(FetchDescriptor<Transaction>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<AICommittedActionRecord>()).count == 1)

        // 3. Even if secondary JSON ledger is wiped, SwiftData AICommittedActionRecord blocks replay.
        try ledger.clearAll()
        #expect(!ledger.hasCommitted(draft.id))
        var staleCardCopy = draft
        staleCardCopy.status = .awaitingConfirmation
        #expect(throws: AIActionCommitError.actionAlreadyResolved) {
            _ = try AITransactionDraftService.commitDraft(
                staleCardCopy,
                in: context,
                privacy: .default,
                isAppLocked: false,
                committedLedger: ledger
            )
        }
    }

    // MARK: - 18. Additive SwiftData Lightweight Migration From Pre-Phase-7.1 Store (P7.1-21)

    @Test func legacyStoreWithoutCommittedActionRecordMigratesCleanlyWithZeroDataLoss() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("P71-Migration-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("LegacyPocketTrack.sqlite")
        let legacySchema = Schema([
            Transaction.self,
            PocketTrack.Category.self,
            Friend.self,
            FriendLedgerEntry.self,
            Budget.self
        ])

        do {
            let legacyConfig = ModelConfiguration(schema: legacySchema, url: storeURL, cloudKitDatabase: .none)
            let legacyContainer = try ModelContainer(for: legacySchema, configurations: [legacyConfig])
            let cat = PocketTrack.Category(name: "LegacyFood", iconName: "fork.knife", colorHex: "#EA580C", kind: .expense, sortOrder: 1)
            let friend = Friend(name: "LegacyFriend")
            let tx = Transaction(amount: Decimal(777), type: .expense, paymentMethod: .upi, category: cat, note: "Before 7.1", date: .now)
            legacyContainer.mainContext.insert(cat)
            legacyContainer.mainContext.insert(friend)
            legacyContainer.mainContext.insert(tx)
            try legacyContainer.mainContext.save()
        }

        // Open exact same SQLite file with updated Phase 7.1 PersistenceController.schema (includes AICommittedActionRecord).
        let upgradedConfig = ModelConfiguration(schema: PersistenceController.schema, url: storeURL, cloudKitDatabase: .none)
        let upgradedContainer = try ModelContainer(for: PersistenceController.schema, configurations: [upgradedConfig])
        let fetchedTx = try upgradedContainer.mainContext.fetch(FetchDescriptor<Transaction>())
        let fetchedFriends = try upgradedContainer.mainContext.fetch(FetchDescriptor<Friend>())
        #expect(fetchedTx.count == 1)
        #expect(fetchedTx[0].amount == Decimal(777))
        #expect(fetchedFriends.contains { $0.name == "LegacyFriend" })

        let record = AICommittedActionRecord(draftID: UUID(), actionKind: "create_personal_transaction")
        upgradedContainer.mainContext.insert(record)
        try upgradedContainer.mainContext.save()
        #expect(try upgradedContainer.mainContext.fetch(FetchDescriptor<AICommittedActionRecord>()).count == 1)
    }
}

// MARK: - Deterministic Mock Engine

private actor MockPhase71LLMEngine: LocalLLMEngine {
    private let scriptedOutputs: [String]
    private let scriptedFinishes: [LLMFinishReason]
    private let failMetalLoad: Bool
    private let forcedActiveContext: Int32?
    private let throwOverflowOnPromptTokensAbove: Int?
    private let throwOverflowOnceBeforeRecovery: Bool

    private var cursor = 0
    private var loadedConfig: LLMLoadConfiguration?
    private var failedContexts: Set<Int32> = []
    private var overflowThrownCount = 0

    private(set) var loadCalls: [LLMLoadConfiguration] = []
    private(set) var requests: [[LLMChatMessage]] = []
    private(set) var generateConfigs: [LLMGenerationConfig] = []
    private(set) var lastMeasuredPromptTokens: [Int] = []

    init(
        scriptedOutputs: [String],
        scriptedFinishes: [LLMFinishReason] = [],
        failMetalLoad: Bool = false,
        forcedActiveContext: Int32? = nil,
        throwOverflowOnPromptTokensAbove: Int? = nil,
        throwOverflowOnceBeforeRecovery: Bool = false
    ) {
        self.scriptedOutputs = scriptedOutputs
        self.scriptedFinishes = scriptedFinishes
        self.failMetalLoad = failMetalLoad
        self.forcedActiveContext = forcedActiveContext
        self.throwOverflowOnPromptTokensAbove = throwOverflowOnPromptTokensAbove
        self.throwOverflowOnceBeforeRecovery = throwOverflowOnceBeforeRecovery
    }

    func setFailContexts(_ set: Set<Int32>) {
        failedContexts = set
    }

    func loadedModelID() async -> String? {
        loadedConfig?.modelID
    }

    func loadModel(_ config: LLMLoadConfiguration) async throws {
        loadCalls.append(config)
        if config.useMetal && failMetalLoad {
            throw LocalLLMError.modelLoadFailed("Injected Metal allocation failure")
        }
        if failedContexts.contains(config.contextLength) {
            throw LocalLLMError.contextCreationFailed("Injected context creation failure at \(config.contextLength)")
        }
        var stored = config
        if let forced = forcedActiveContext {
            stored = LLMLoadConfiguration(
                modelID: config.modelID,
                fileURL: config.fileURL,
                contextLength: forced,
                requestedContextLength: config.requestedContextLength,
                batchSize: config.batchSize,
                physicalBatchSize: config.physicalBatchSize,
                requestedMetal: config.requestedMetal,
                useMetal: config.useMetal,
                kvCachePrecision: config.kvCachePrecision,
                threadCountOverride: config.threadCountOverride,
                enableRecurrentStateSnapshots: config.enableRecurrentStateSnapshots,
                architectureHint: config.architectureHint,
                fallbackReason: config.fallbackReason,
                downgradeReason: config.downgradeReason
            )
        }
        loadedConfig = stored
    }

    func unloadModel() async {
        loadedConfig = nil
    }

    func cancelActiveGeneration() async {}
    func invalidatePrefixCache(reason: String) async {}

    func promptTokenCount(messages: [LLMChatMessage], enableQwenThinking: Bool) async throws -> Int {
        messages.reduce(0) { $0 + AIContextBuilder.estimateTokenCount($1.content) + 8 }
    }

    func diagnostics() async -> LLMEngineDiagnostics {
        let ctx = forcedActiveContext ?? loadedConfig?.contextLength ?? 0
        return LLMEngineDiagnostics(
            isLoaded: loadedConfig != nil,
            lifecycleState: loadedConfig != nil ? .ready : .unloaded,
            loadedModelID: loadedConfig?.modelID,
            backendName: "MockPhase71",
            llamaVersion: "test",
            supportsMetalOffload: !failMetalLoad,
            supportsMmap: true,
            activeContextLength: ctx,
            requestedContextLength: loadedConfig?.requestedContextLength ?? 0,
            activeThreadCount: loadedConfig?.threadCountOverride ?? 4,
            requestedMetal: loadedConfig?.requestedMetal ?? true,
            usingMetal: loadedConfig?.useMetal ?? false,
            backendFallbackReason: loadedConfig?.fallbackReason ?? .none,
            contextDowngradeReason: loadedConfig?.downgradeReason ?? .none,
            requestedCachePrecision: loadedConfig?.kvCachePrecision ?? .q8_0,
            effectiveCachePrecision: loadedConfig?.kvCachePrecision ?? .q8_0,
            didFallbackCachePrecision: false,
            cacheFallbackNote: nil,
            cachedPrefixTokenCount: 0,
            contextRebuildCount: max(0, loadCalls.count - 1),
            modelReloadCount: max(0, loadCalls.count - 1),
            estimatedNativeStateBytes: 0,
            recentEngineLogs: []
        )
    }

    func generate(
        messages: [LLMChatMessage],
        config: LLMGenerationConfig,
        onToken: (@Sendable (String) async -> Void)?
    ) async throws -> LLMGenerationResult {
        let promptToks = try await promptTokenCount(messages: messages, enableQwenThinking: config.enableQwenThinking)
        if let threshold = throwOverflowOnPromptTokensAbove,
           promptToks > threshold,
           (!throwOverflowOnceBeforeRecovery || overflowThrownCount == 0) {
            overflowThrownCount += 1
            throw LocalLLMError.promptExceedsContext(
                promptTokens: promptToks,
                maxTokens: Int(forcedActiveContext ?? 2048)
            )
        }

        requests.append(messages)
        generateConfigs.append(config)
        lastMeasuredPromptTokens.append(promptToks)

        let idx = cursor
        cursor += 1
        let text = idx < scriptedOutputs.count ? scriptedOutputs[idx] : "Mock reply"
        let finish = idx < scriptedFinishes.count ? scriptedFinishes[idx] : .endOfGeneration
        let activeCtx = forcedActiveContext ?? loadedConfig?.contextLength ?? 8192

        return LLMGenerationResult(
            text: text,
            rawText: text,
            metrics: LLMGenerationMetrics(
                modelID: loadedConfig?.modelID ?? "mock",
                backendDescription: (loadedConfig?.useMetal ?? false) ? "Metal" : "CPU",
                promptTokenCount: promptToks,
                generatedTokenCount: 16,
                contextCapacity: activeCtx,
                requestedContextCapacity: loadedConfig?.requestedContextLength ?? activeCtx,
                loadTimeMs: 5,
                promptEvalMs: 20,
                generationMs: 40,
                timeToFirstTokenMs: 25,
                promptTokensPerSecond: 200,
                decodeTokensPerSecond: 18,
                peakFootprintMB: 250,
                minAvailableMemoryMB: 1800,
                reusedPrefixTokens: 0,
                contextRebuildCount: 0,
                kvCachePrecision: loadedConfig?.kvCachePrecision ?? .q8_0,
                requestedMetal: loadedConfig?.requestedMetal ?? true,
                usedMetal: loadedConfig?.useMetal ?? false,
                backendFallbackReason: loadedConfig?.fallbackReason ?? .none,
                contextDowngradeReason: loadedConfig?.downgradeReason ?? .none,
                wasCancelled: finish == .cancelled
            ),
            finishReason: finish
        )
    }
}

// MARK: - Phase 7.4 (reuse the private mock engine and isolated manager)
extension PocketTrackPhase7_1Tests {
    private func phase74Ledger() throws -> ModelContainer {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        try seedObservationGMonthFixture(in: context)
        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        for (name, amount) in [("Groceries", 10), ("Shopping", 5)] {
            let category = try #require(categories.first { $0.name == name })
            context.insert(Transaction(amount: Decimal(amount), type: .expense, paymentMethod: .cash,
                                       category: category, note: "Extra", date: .now))
        }
        let earlier = try #require(Calendar.current.date(byAdding: .month, value: -1, to: Date.now))
        context.insert(Transaction(amount: 900, type: .income, paymentMethod: .cash, category: nil, note: "Earlier", date: earlier))
        try context.save()
        return container
    }

    @Test func phase74MonthlyScopeAcrossTurns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try phase74Ledger()
        let bad = #"<tool_call>{"name":"generate_chart","arguments":{"category":"Food & Dining","period":"all_time"}}</tool_call>"#
        let engine = MockPhase71LLMEngine(scriptedOutputs: [bad, bad, "Expenses ₹635"])
        let (manager, _) = try makeConfiguredManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        var conversation = AIConversation(mode: .agent)
        func ask(_ text: String) async throws -> AIAgentTurnResult {
            try await AIAgentController.runTurn(userText: text, conversation: conversation,
                modelContext: container.mainContext, modelManager: manager, chatStorage: storage,
                isAppLocked: false, onStageChange: { _ in }, onStreamingText: { _ in })
        }
        let food = try await ask("Chart my Food & Dining spending this month")
        #expect(food.assistantMessage.charts.first?.points.map(\.value) == [635])
        conversation.messages.append(food.assistantMessage)
        conversation.memory = food.updatedMemory
        let follow = try await ask("What about UPI?")
        #expect(follow.assistantMessage.verifiedScope?.categoryFilter == "Food & Dining")
        #expect(follow.assistantMessage.verifiedScope?.paymentMethodFilter == "upi")
        for question in [
            "Show my spending and income summary for this month with a category breakdown chart.",
            "Plot this month’s expenses by category with my earnings and cash flow",
            "Give me a monthly financial overview and a donut chart by category"
        ] {
            let turn = try await ask(question)
            let reply = turn.assistantMessage
            #expect(reply.toolCalls.count == 1)
            #expect(reply.charts.count == 1)
            let chart = try #require(reply.charts.first)
            #expect(chart.points.map(\.value).sorted() == [10,30,130,162,504,635])
            #expect(chart.points.reduce(Decimal.zero) { $0 + $1.value } == 1471)
            #expect(chart.sourceResultID == reply.summaryCards.first?.sourceResultID)
            #expect(reply.summaryCards.first?.metrics.prefix(3).map(\.valueText) == ["₹1,471","₹0","-₹1,471"])
            #expect(reply.content.contains("₹1,471"))
            for point in chart.points {
                #expect(reply.content.contains("\(point.label): \(INRFormatter.string(from: point.value))"))
            }
            #expect(turn.updatedMemory.activeCategoryName == nil)
            #expect(turn.telemetry?.llmPassCount == 0)
        }
        storage.updatePrivacySettings(AIPrivacySettings(allowFinancialDataAccess: false))
        let blocked = try await ask("Show my financial overview this month with a chart")
        #expect(!blocked.assistantMessage.usedFinancialData && blocked.assistantMessage.toolCalls.isEmpty)
        #expect(await engine.requests.isEmpty)
    }

    @Test func phase74RejectsNarrowSnapshotsAndFailedReads() throws {
        let container = try phase74Ledger()
        let context = container.mainContext
        let now = Date.now
        let intent = try #require(try AIFinancialIntent.resolve("This month income and spending by category chart",
            conversation: AIConversation(), context: context, referenceDate: now, list: false))
        let narrow = AIToolCallPayload(name: "query_financial_summary", arguments: [
            "category": .string("Food & Dining"), "transaction_type": .string("expense"),
            "payment_method": .string("upi"), "min_amount": .string("50"), "keyword": .string("meal")])
        func read(_ query: AIToolCallPayload) -> AIToolExecutionOutput {
            AIToolRegistry.execute(call: query, in: context, privacy: .default, isAppLocked: false, referenceDate: now)
        }
        let wrong = read(narrow)
        #expect(wrong.snapshotResult?.totalExpenses == 635)
        #expect(read(intent.validated(narrow)).snapshotResult?.totalExpenses == 1471)
        let chart = intent.validated(AIToolCallPayload(name: "generate_chart", arguments: narrow.arguments))
        let output = AIToolRegistry.execute(call: chart, in: context, privacy: .default, isAppLocked: false,
            authoritativeSnapshot: wrong.snapshotResult, referenceDate: now)
        #expect(output.chartSpec?.points.count == 6)
        let overview = AIToolCallPayload(name: "get_financial_overview", arguments: [:])
        #expect(read(overview).groundingFacts.totalIncome == 900)
        #expect(read(intent.validated(overview)).snapshotResult?.totalIncome == 0)
        var reads = 0
        let corrected = intent.answer { call in
            reads += 1
            return reads == 1 ? wrong : read(call)
        }
        #expect(reads == 2 && corrected.charts.first?.points.count == 6)
        let inconsistent = intent.answer { _ in wrong }
        #expect(!inconsistent.usedFinancialData && inconsistent.summaryCards.isEmpty)
        let failed = intent.answer { _ in
            AIToolExecutionOutput(toolRecord: AIToolCallRecord(id: UUID(), toolName: "query_financial_summary",
                argumentsJSON: "{}", succeeded: false, summaryText: "Read failed", durationMs: 0),
                responseJSONForLLM: "{}", verifiedNumericValues: [], usedFinancialData: false)
        }
        #expect(failed.charts.isEmpty && failed.summaryCards.isEmpty && !failed.content.contains("₹"))
    }
}

extension PocketTrackPhase7_1Tests {
    @Test func phase74AnalysisValidatesProposalsBeforeExecution() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try phase74Ledger()
        let bad = #"<tool_call>{"name":"generate_chart","arguments":{"category":"Food & Dining","payment_method":"cash","period":"all_time"}}</tool_call>"#
        let engine = MockPhase71LLMEngine(scriptedOutputs: [
            #"<tool_call>{"name":"get_financial_overview","arguments":{}}</tool_call>"#,
            bad, bad, "Personal income ₹0 and expenses ₹1,471. Net cashflow -₹1,471."
        ])
        let (manager, _) = try makeConfiguredManager(engine: engine, baseDir: root)
        let turn = try await AIAgentController.runTurn(
            userText: "Analyze this month's income and spending with a category chart",
            conversation: AIConversation(mode: .agent), modelContext: container.mainContext, modelManager: manager,
            chatStorage: AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations")),
            isAppLocked: false, onStageChange: { _ in }, onStreamingText: { _ in })
        let reply = turn.assistantMessage
        #expect(reply.toolCalls.map(\.toolName) == ["query_financial_summary", "generate_chart"])
        #expect(reply.charts.count == 1)
        #expect(reply.charts.first?.points.count == 6)
        #expect(reply.summaryCards.first?.sourceResultID == reply.charts.first?.sourceResultID)
        #expect(reply.content.contains("₹1,471"))
        #expect(await engine.requests.count > 0)
    }

    @Test func phase74CombinedFiltersAndLargeBreakdown() throws {
        let container = try phase74Ledger()
        let context = container.mainContext
        let now = Date.now
        func resolve(_ text: String) throws -> AIFinancialIntent {
            try #require(try AIFinancialIntent.resolve(text, conversation: AIConversation(), context: context,
                referenceDate: now, list: false))
        }
        let filtered = try resolve("Show my UPI spending this month for Food and Dining containing meal above ₹100 under ₹150")
        let reply = filtered.answer { call in
            AIToolRegistry.execute(call: call, in: context, privacy: .default, isAppLocked: false, referenceDate: now)
        }
        #expect(reply.summaryCards.first?.metrics.first?.valueText == "₹235")
        let historical = try resolve("Summarize spending from 2026-11-01 to 2026-11-25")
        #expect(historical.scope.startISO == "2026-11-01")
        #expect(historical.scope.endISO == "2026-11-25")
        #expect(historical.scope.minAmount == nil)
        let names = ["Health", "Entertainment", "Rent & Housing"]
        for category in try context.fetch(FetchDescriptor<PocketTrack.Category>()) where names.contains(category.name) {
            context.insert(Transaction(amount: 1, type: .expense, paymentMethod: .cash, category: category, note: "", date: now))
        }
        try context.save()
        let full = try resolve("My monthly spending by category in a pie chart")
        let result = full.answer { call in
            AIToolRegistry.execute(call: call, in: context, privacy: .default, isAppLocked: false, referenceDate: now)
        }
        #expect(result.charts.first?.points.count == 9)
        #expect(result.charts.first?.kind == .donut)
        context.insert(PocketTrack.Category(name: "Books", iconName: "book", colorHex: "#64748B"))
        try context.save()
        let includeZeros = try resolve("Chart my monthly spending by category including zero spending")
        let expanded = includeZeros.answer { call in
            AIToolRegistry.execute(call: call, in: context, privacy: .default, isAppLocked: false, referenceDate: now)
        }
        let extra = try #require(expanded.charts.first)
        #expect(extra.points.count > 9)
        #expect(extra.points.reduce(Decimal.zero) { $0 + $1.value } == 1474)
    }
}

// MARK: - Phase 7.5 · deterministic budget and date contracts
extension PocketTrackPhase7_1Tests {
    @Test func phase75BudgetAndFoodAcrossTurns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try makeInMemoryContainer()
        let db = container.mainContext
        let now = try #require(FinancialQueryService.parseISODate("2026-12-15"))
        let categories = try db.fetch(FetchDescriptor<PocketTrack.Category>())
        for (day, name, amount) in [(11,"Food",50),(12,"Food",110),(13,"Groceries",180),(14,"Food",70),(15,"Food",500)] {
            let date = try #require(FinancialQueryService.parseISODate("2026-12-\(day)"))
            let category = try #require(categories.first { $0.name.hasPrefix(name) })
            db.insert(Transaction(amount: Decimal(amount), type: .expense, paymentMethod: .upi, category: category, note: "", date: date))
        }
        try db.save()
        let engine = MockPhase71LLMEngine(scriptedOutputs: ["No plan could be generated."])
        let (manager, _) = try makeConfiguredManager(engine: engine, baseDir: root)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        var chat = AIConversation(mode: .auto)
        func ask(_ prompt: String) async throws -> AIChatMessage {
            chat.messages.append(.init(role: .user, content: prompt))
            let turn = try await AIAgentController.runTurn(userText: prompt, conversation: chat, modelContext: db,
                modelManager: manager, chatStorage: storage, isAppLocked: false, referenceDate: now,
                onStageChange: { _ in }, onStreamingText: { _ in })
            #expect(turn.telemetry?.llmPassCount == 0)
            chat.messages.append(turn.assistantMessage)
            chat.memory = turn.updatedMemory
            return turn.assistantMessage
        }
        let initial = try await ask("Help me plan my spending next month")
        #expect(initial.monthlyRequest?.monthISO == "2027-01")
        #expect(initial.monthlyRequest?.assumptions.assumedMonthlyIncome == nil)
        let allowance = try await ask("My father gives me a monthly budget around 3000, so plan the budget")
        #expect(allowance.monthlyRequest?.assumptions.assumedMonthlyIncome == 3000)
        let response = try await ask("My total income is about 3000. I want to spend 2500 this month and save 500. Make the plan for January next month.")
        #expect(response.plans.count == 1)
        let plan = try #require(response.plans.first)
        #expect(plan.horizonMonths == 1 && plan.targetAmount == 2500)
        #expect(plan.monthlyRequest?.monthlySaving == 500)
        #expect(plan.monthlyRequest?.assumptions.additionalMonthlyExpense == nil)
        #expect(plan.monthlyRequest?.assumptions.currentSavingsAvailable == nil)
        #expect(plan.monthlyAllocations?.reduce(Decimal.zero) { $0 + $1.amount } == 2500)
        #expect(response.content.contains("January 2027"))
        #expect(try db.fetchCount(FetchDescriptor<Budget>()) == 0)
        #expect(try db.fetchCount(FetchDescriptor<Transaction>()) == 5)
        let food = try await ask("How much did I spend on food over the previous three days?")
        let scope = try #require(food.verifiedScope)
        #expect(scope.startISO == "2026-12-12" && scope.endISO == "2026-12-14")
        #expect(scope.categoryFilter == "Food & Dining" && scope.categoryID != nil)
        #expect(food.content.contains("₹180") && !food.content.contains("Income"))
        let month = try FinancialQueryService.queryFinancialSummary(in: db, referenceDate: now)
        #expect(!AIResponseValidator.consistent(month, with: scope))
        let count = try await ask("How many UPI food transactions in the last 3 days including today?")
        #expect(count.content.contains("2 matching transactions"))
        #expect(count.verifiedScope?.startISO == "2026-12-13")
        let zero = try await ask("How much did I spend on food in the previous two months?")
        #expect(zero.content.contains("₹0"))
        #expect(zero.verifiedScope?.startISO == "2026-10-01")
        #expect(zero.verifiedScope?.endISO == "2026-11-30")
        #expect(await engine.requests.isEmpty)
        storage.updatePrivacySettings(AIPrivacySettings(allowFinancialDataAccess: false))
        let denied = try await ask("Plan my next month spending")
        #expect(!denied.usedFinancialData && denied.plans.isEmpty)
    }

    @Test func phase75StrictPeriodsAndFieldSpecificZero() throws {
        let container = try makeInMemoryContainer()
        func execute(_ name: String, _ args: [String:AnyCodableValue]) -> AIToolExecutionOutput {
            AIToolRegistry.execute(call: .init(name: name, arguments: args), in: container.mainContext, privacy: .default, isAppLocked: false)
        }
        let zero: [String:AnyCodableValue] = ["target_amount": .number(1000), "assumed_monthly_income": .number(0),
            "current_savings_available": .string("0.00"), "additional_monthly_expense": .number(0), "expected_monthly_expenses": .number(0)]
        let goal = execute("build_financial_plan", zero)
        #expect(goal.toolRecord.succeeded && goal.planGoal?.baselineMonthlyExpense == 0)
        #expect(!execute("prepare_transaction_draft", ["amount":.number(0), "type":.string("expense")]).toolRecord.succeeded)
        #expect(!execute("build_financial_plan", ["target_amount":.number(0)]).toolRecord.succeeded)
        let invalid: [String:AnyCodableValue] = ["period":.string("3 days"),"month_yyyy_mm":.string("2026-12"),"start_iso":.string("2026-12-14T00:00:00Z")]
        #expect(!execute("query_financial_summary", invalid).toolRecord.succeeded)
        #expect(!execute("generate_chart", invalid).toolRecord.succeeded)
        #expect(!execute("query_financial_summary", ["period":.string("custom"),"start_iso":.string("2026-12-15"),"end_iso":.string("2026-12-12")]).toolRecord.succeeded)
    }
}

extension PocketTrackPhase7_1Tests {
    @Test func phase75SuccessfulGoalStopsFurtherPlanning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try makeInMemoryContainer()
        let engine = MockPhase71LLMEngine(scriptedOutputs: [
            #"<tool_call>{"name":"query_financial_summary","arguments":{"min_amount":-1}}</tool_call>"#,
            #"<tool_call>{"name":"build_financial_plan","arguments":{"target_amount":8000,"assumed_monthly_income":2000,"additional_monthly_expense":500,"current_savings_available":500}}</tool_call>"#,
            #"<tool_call>{"name":"build_financial_plan","arguments":{"target_amount":1500}}</tool_call>"#,
            "No plan could be generated."
        ])
        let (manager, _) = try makeConfiguredManager(engine: engine, baseDir: root)
        var chat = AIConversation(mode: .agent)
        chat.memory.planningAssumptions = .init(assumedMonthlyIncome: 3000, expectedMonthlyExpenses: 2500)
        let result = try await AIAgentController.runTurn(userText: "Help me save ₹6,000 in 12 months",
            conversation: chat, modelContext: db.mainContext, modelManager: manager,
            chatStorage: AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations")),
            isAppLocked: false, onStageChange: { _ in }, onStreamingText: { _ in })
        let message = result.assistantMessage
        #expect(message.toolCalls.map(\.succeeded) == [false,true])
        #expect(message.plans.count == 1 && message.content.contains("₹6,000"))
        #expect(message.plans.first?.baselineMonthlyExpense == 2500)
        #expect(message.plans.first?.baselineMonthlyIncome == 3000)
        #expect(message.plans.first?.scenarios.first?.monthlyRequiredSaving == 500)
        #expect(result.telemetry?.passes?.map(\.purpose) == ["planning","planning"])
        #expect(await engine.requests.count == 2)
    }

    @Test func phase75DirectoryReadsAndCalendarBoundaries() throws {
        let container = try makeInMemoryContainer()
        let now = try #require(FinancialQueryService.parseISODate("2026-12-15"))
        for question in ["How many active categories do I have?", "Show my friend balances", "Show my budgets this month"] {
            let lookup = try #require(AIRecordRead.resolve(question, now: now))
            let output = AIToolRegistry.execute(call: lookup.query, in: container.mainContext, privacy: .default, isAppLocked: false, referenceDate: now)
            let message = lookup.response(output)
            #expect(message.usedFinancialData && message.toolCalls.count == 1)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        calendar.firstWeekday = 2
        let march = try #require(FinancialQueryService.parseISODate("2026-03-10", calendar: calendar))
        for (phrase, start, end) in [("previous three days","2026-03-07","2026-03-10"),
                                     ("last two weeks","2026-02-23","2026-03-09"),
                                     ("prior 2 months","2026-01-01","2026-03-01")] {
            guard case .resolved(let window, _) = FinancialQueryService.resolveNaturalDateExpression(in: phrase, referenceDate: march, calendar: calendar) else {
                Issue.record("Unresolved calendar interval")
                continue
            }
            #expect(FinancialQueryService.isoDayString(window.start, calendar: calendar) == start)
            #expect(FinancialQueryService.isoDayString(window.endExclusive, calendar: calendar) == end)
        }
    }
}
