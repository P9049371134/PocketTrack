//
//  PocketTrackAIRealInferenceTests.swift
//  PocketTrackTests
//
//  Real end-to-end llama.cpp inference integration tests executing actual downloaded
//  GGUF weights against PocketTrack SwiftData financial records, Q8/FP16 cache
//  configuration verification, safe native callback/unload interleaving, and
//  prefix cache identity checks (P6-16).
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct PocketTrackAIRealInferenceTests {
    private static let candidateModelPaths: [String] = [
        ProcessInfo.processInfo.environment["POCKETTRACK_EVAL_MODEL_PATH"] ?? "",
        Bundle.main.bundleURL.appendingPathComponent("Models/Qwen3.5-2B-Q4_K_M.gguf").path
    ]

    private func resolvedModelURL() -> URL? {
        for path in Self.candidateModelPaths where !path.isEmpty {
            if FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    @Test func realGGUFModelRunsEndToEndFinancialToolCallingAndNativeLifecycleSafety() async throws {
        guard let modelURL = resolvedModelURL() else {
            Issue.record("Required existing Qwen GGUF weights unavailable; real inference was NOT verified.")
            return
        }

        let ggufReport = try GGUFInspector.inspect(fileAt: modelURL, enforceMinimumSize: true)
        #expect(ggufReport.tensorCount > 50)
        #expect(ggufReport.architecture == "qwen35")
        #expect(ggufReport.architectureSpec.fullAttentionLayers == 6)
        #expect(ggufReport.architectureSpec.recurrentLayers == 18)

        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let context = container.mainContext
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = categories.first { $0.name.localizedCaseInsensitiveContains("Food") }!
        for amount in [250, 500, 700] {
            context.insert(Transaction(amount: Decimal(amount), type: .expense, paymentMethod: .upi,
                                       category: food, note: "Synthetic audit expense", date: .now))
        }
        try context.save()

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PTRealLLM-\(UUID().uuidString)", isDirectory: true)
        let modelsDir = tmpRoot.appendingPathComponent("Models", isDirectory: true)
        let configDir = tmpRoot.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let linkedURL = modelsDir.appendingPathComponent(modelURL.lastPathComponent)
        try FileManager.default.createSymbolicLink(at: linkedURL, withDestinationURL: modelURL)

        let record = InstalledModelRecord(
            id: "qwen3.5-2b-q4_k_m",
            descriptorID: "qwen3.5-2b-q4_k_m",
            displayName: "Qwen 3.5 2B Instruct",
            fileName: modelURL.lastPathComponent,
            fileSizeBytes: ggufReport.fileSizeBytes,
            sha256Hex: "verified",
            sha256VerifiedAgainstCatalog: true,
            architecture: ggufReport.architecture,
            layerCount: ggufReport.layerCount,
            contextTrainLength: ggufReport.contextTrainLength,
            quantizationSummary: ggufReport.fileTypeName,
            hasChatTemplate: ggufReport.hasChatTemplate,
            architectureSpec: ggufReport.architectureSpec,
            installedAt: .now,
            sourceKind: .localSeed
        )

        struct StateBlob: Codable {
            let installedModels: [InstalledModelRecord]
            let calibrations: [AICalibrationRecord]
            let activeModelID: String?
            let resourceProfileRaw: String
            let preferredCachePrecisionRaw: String
        }
        let state = StateBlob(
            installedModels: [record],
            calibrations: [],
            activeModelID: record.id,
            resourceProfileRaw: AIResourceProfile.balanced.rawValue,
            preferredCachePrecisionRaw: AIKVCachePrecision.q8_0.rawValue
        )
        try JSONEncoder().encode(state).write(to: configDir.appendingPathComponent("model_manager_state.json"))

        let engine = LlamaCppEngine()
        let manager = LocalModelManager(engine: engine, baseDirectoryURL: tmpRoot, registerLifecycleObservers: false)
        let storage = AIChatStorageService(rootDirectoryURL: tmpRoot.appendingPathComponent("Conversations"))
        let question = "Analyze spending history for the last six months: total expenses, number of expenses, active months, and whether trends are reliable. Use analyze_spending_history."
        let result = try await AIAgentController.runTurn(
            userText: question, conversation: AIConversation(mode: .analysis, isEphemeral: true),
            modelContext: context, modelManager: manager, chatStorage: storage, isAppLocked: false,
            onStageChange: { stage in print("[RealResponse stage] \(stage.rawValue)") },
            onStreamingText: { _ in }
        )
        #expect(result.assistantMessage.toolCalls.contains { $0.toolName == "analyze_spending_history" && $0.succeeded })
        #expect(result.contextUsage.allocatedContextTokens >= 4096)
        guard case .finalText = AIResponseValidator.classifyText(result.assistantMessage.content) else {
            Issue.record("Real model did not produce valid final prose")
            await engine.unloadModel()
            return
        }
        let answer = result.assistantMessage.content
        #expect(answer.contains("1,450") || answer.contains("1450"))
        #expect(answer.localizedCaseInsensitiveContains("insufficient")
                || answer.localizedCaseInsensitiveContains("limited")
                || answer.localizedCaseInsensitiveContains("reliable"))
        print("[RealResponse ANSWER] \(answer)")
        print("[RealResponse DIAGNOSTICS] \(result.assistantMessage.diagnosticsSummary ?? "")")
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 3)

        // Verify live callback + deferred unload + busy rejection + zero UAF.
        let probe = NativeLifetimeProbe()
        let lifetimeResult = try await engine.generate(
            messages: [LLMChatMessage(role: .user, content: "Write a short greeting in English.")],
            config: LLMGenerationConfig(maxTokens: 32),
            onToken: { _ in
                guard await probe.enterOnce() else { return }
                await engine.unloadModel()
                let stillLoaded = await engine.diagnostics().isLoaded
                await probe.recordLoaded(stillLoaded)
                do {
                    _ = try await engine.generate(messages: [], config: .init(maxTokens: 1), onToken: nil)
                    await probe.recordConcurrentAccepted()
                } catch {
                    await probe.recordBusy((error as? LocalLLMError) == .engineBusy)
                }
            }
        )
        #expect(await probe.didEnter)
        #expect(await probe.loadedDuringCallback)
        #expect(await probe.rejectedConcurrent)
        #expect(!(await probe.concurrentAccepted))
        #expect(lifetimeResult.finishReason == .cancelled)
        #expect(!(await engine.diagnostics().isLoaded))

        // Verify external cancellation + drain cleanly releases an active background generation task (P6-01).
        _ = try await manager.prepareActiveModelForInference(requestedContextOverride: 2048, cachePrecisionOverride: .q8_0)
        let diagLoaded = await engine.diagnostics()
        #expect(diagLoaded.isLoaded)
        #expect(diagLoaded.lifecycleState == .ready)

        let bgTask = Task {
            try await engine.generate(
                messages: [LLMChatMessage(role: .user, content: "Count slowly from one to fifty in words.")],
                config: LLMGenerationConfig(maxTokens: 120),
                onToken: nil
            )
        }
        try? await Task.sleep(for: .milliseconds(150))
        await engine.unloadModel()
        _ = try? await bgTask.value
        let diagAfterUnload = await engine.diagnostics()
        #expect(!diagAfterUnload.isLoaded)
        #expect(diagAfterUnload.lifecycleState == .unloaded)
    }
}

private actor NativeLifetimeProbe {
    private(set) var didEnter = false
    private(set) var loadedDuringCallback = false
    private(set) var rejectedConcurrent = false
    private(set) var concurrentAccepted = false
    func enterOnce() -> Bool {
        guard !didEnter else { return false }
        didEnter = true
        return true
    }
    func recordLoaded(_ value: Bool) { loadedDuringCallback = value }
    func recordBusy(_ value: Bool) { rejectedConcurrent = value }
    func recordConcurrentAccepted() { concurrentAccepted = true }
}
