//
//  LocalLLMEngine.swift
//  PocketTrack
//
//  Model-independent abstraction for offline generative LLM inference,
//  structured GBNF generation, cache precision policies, safe prefix reuse,
//  explicit lifecycle state machine, and cooperative cancellation.
//

import Foundation

nonisolated struct LLMChatMessage: Codable, Equatable, Sendable {
    nonisolated enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    let role: Role
    let content: String

    init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

nonisolated struct LLMSamplingPolicy: Equatable, Sendable {
    var temperature: Float
    var topP: Float
    var topK: Int32
    var minP: Float
    var repeatPenalty: Float
    var repeatLastN: Int32
    var seed: UInt32

    static let toolPlanning = LLMSamplingPolicy(
        temperature: 0.15,
        topP: 0.90,
        topK: 40,
        minP: 0.05,
        repeatPenalty: 1.06,
        repeatLastN: 64,
        seed: 42
    )

    static let conversational = LLMSamplingPolicy(
        temperature: 0.35,
        topP: 0.92,
        topK: 40,
        minP: 0.05,
        repeatPenalty: 1.08,
        repeatLastN: 64,
        seed: 0xFFFF_FFFF
    )

    static let summarization = LLMSamplingPolicy(
        temperature: 0.20,
        topP: 0.90,
        topK: 40,
        minP: 0.05,
        repeatPenalty: 1.05,
        repeatLastN: 64,
        seed: 101
    )
}

nonisolated struct LLMGenerationConfig: Equatable, Sendable {
    var maxTokens: Int
    var sampling: LLMSamplingPolicy
    var gbnfGrammar: String?
    var grammarRoot: String
    var stopSequences: [String]
    var stripThinkingTags: Bool
    var enableQwenThinking: Bool
    var prefixCacheIdentity: AIPrefixCacheIdentity?

    init(
        maxTokens: Int = 700,
        sampling: LLMSamplingPolicy = .conversational,
        gbnfGrammar: String? = nil,
        grammarRoot: String = "root",
        stopSequences: [String] = ["<|im_end|>", "<|eot_id|>", "<|end|>"],
        stripThinkingTags: Bool = true,
        enableQwenThinking: Bool = false,
        prefixCacheIdentity: AIPrefixCacheIdentity? = nil
    ) {
        self.maxTokens = maxTokens
        self.sampling = sampling
        self.gbnfGrammar = gbnfGrammar
        self.grammarRoot = grammarRoot
        self.stopSequences = stopSequences
        self.stripThinkingTags = stripThinkingTags
        self.enableQwenThinking = enableQwenThinking
        self.prefixCacheIdentity = prefixCacheIdentity
    }
}

nonisolated struct AIPrefixCacheIdentity: Codable, Equatable, Hashable, Sendable {
    let modelID: String
    let contextLength: Int32
    let cachePrecision: AIKVCachePrecision
    let conversationID: UUID
    let authorizationRevision: Int
    let systemPromptVersion: String
    let toolCatalogVersion: String
    let assumptionHash: String

    init(
        modelID: String,
        contextLength: Int32,
        cachePrecision: AIKVCachePrecision,
        conversationID: UUID,
        authorizationRevision: Int,
        systemPromptVersion: String = "v7.0",
        toolCatalogVersion: String = "v7.0",
        assumptionHash: String = ""
    ) {
        self.modelID = modelID
        self.contextLength = contextLength
        self.cachePrecision = cachePrecision
        self.conversationID = conversationID
        self.authorizationRevision = authorizationRevision
        self.systemPromptVersion = systemPromptVersion
        self.toolCatalogVersion = toolCatalogVersion
        self.assumptionHash = assumptionHash
    }
}

nonisolated enum AIBackendFallbackReason: String, Codable, Equatable, Sendable {
    case none = "none"
    case userSelectedCPU = "user_selected_cpu"
    case metalInitFailed = "metal_init_failed"
    case nativeAllocationFailed = "native_allocation_failed"
    case thermalPolicy = "thermal_policy"
    case memoryPressure = "memory_pressure"
    case unsupportedCachePrecision = "unsupported_cache_precision"
    case calibrationRestriction = "calibration_restriction"
    case simulatorRestriction = "simulator_restriction"

    var displayTitle: String {
        switch self {
        case .none: return "None"
        case .userSelectedCPU: return "User selected CPU"
        case .metalInitFailed: return "Metal initialization failed"
        case .nativeAllocationFailed: return "Native allocation failed"
        case .thermalPolicy: return "Thermal policy activated"
        case .memoryPressure: return "Memory pressure detected"
        case .unsupportedCachePrecision: return "Unsupported cache precision"
        case .calibrationRestriction: return "Calibration restriction"
        case .simulatorRestriction: return "Simulator compatibility restriction"
        }
    }
}

nonisolated enum AIContextDowngradeReason: String, Codable, Equatable, Sendable {
    case none = "none"
    case userProfileBatterySaver = "user_profile_battery_saver"
    case nativeAllocationFailed = "native_allocation_failed"
    case memoryBudgetExceeded = "memory_budget_exceeded"
    case thermalCriticalPolicy = "thermal_critical_policy"
    case calibrationRestriction = "calibration_restriction"

    var displayTitle: String {
        switch self {
        case .none: return "None"
        case .userProfileBatterySaver: return "Battery Saver profile (2K)"
        case .nativeAllocationFailed: return "Native context allocation failed"
        case .memoryBudgetExceeded: return "Memory budget exceeded"
        case .thermalCriticalPolicy: return "Critical thermal protection"
        case .calibrationRestriction: return "Calibration safety restriction"
        }
    }
}

nonisolated struct LLMGenerationMetrics: Codable, Equatable, Sendable {
    let modelID: String
    let backendDescription: String
    let promptTokenCount: Int
    let generatedTokenCount: Int
    let contextCapacity: Int32
    let requestedContextCapacity: Int32
    let loadTimeMs: Int
    let promptEvalMs: Int
    let generationMs: Int
    let timeToFirstTokenMs: Int
    let promptTokensPerSecond: Double
    let decodeTokensPerSecond: Double
    let peakFootprintMB: Int
    let minAvailableMemoryMB: Int
    let reusedPrefixTokens: Int
    let contextRebuildCount: Int
    let kvCachePrecision: AIKVCachePrecision
    let requestedMetal: Bool
    let usedMetal: Bool
    let backendFallbackReason: AIBackendFallbackReason
    let contextDowngradeReason: AIContextDowngradeReason
    let wasCancelled: Bool

    init(
        modelID: String,
        backendDescription: String,
        promptTokenCount: Int,
        generatedTokenCount: Int,
        contextCapacity: Int32,
        requestedContextCapacity: Int32? = nil,
        loadTimeMs: Int,
        promptEvalMs: Int,
        generationMs: Int,
        timeToFirstTokenMs: Int = 0,
        promptTokensPerSecond: Double,
        decodeTokensPerSecond: Double,
        peakFootprintMB: Int,
        minAvailableMemoryMB: Int = 0,
        reusedPrefixTokens: Int = 0,
        contextRebuildCount: Int = 0,
        kvCachePrecision: AIKVCachePrecision = .q8_0,
        requestedMetal: Bool? = nil,
        usedMetal: Bool,
        backendFallbackReason: AIBackendFallbackReason = .none,
        contextDowngradeReason: AIContextDowngradeReason = .none,
        wasCancelled: Bool
    ) {
        self.modelID = modelID
        self.backendDescription = backendDescription
        self.promptTokenCount = promptTokenCount
        self.generatedTokenCount = generatedTokenCount
        self.contextCapacity = contextCapacity
        self.requestedContextCapacity = requestedContextCapacity ?? contextCapacity
        self.loadTimeMs = loadTimeMs
        self.promptEvalMs = promptEvalMs
        self.generationMs = generationMs
        self.timeToFirstTokenMs = timeToFirstTokenMs > 0 ? timeToFirstTokenMs : promptEvalMs
        self.promptTokensPerSecond = promptTokensPerSecond
        self.decodeTokensPerSecond = decodeTokensPerSecond
        self.peakFootprintMB = peakFootprintMB
        self.minAvailableMemoryMB = minAvailableMemoryMB
        self.reusedPrefixTokens = reusedPrefixTokens
        self.contextRebuildCount = contextRebuildCount
        self.kvCachePrecision = kvCachePrecision
        self.requestedMetal = requestedMetal ?? usedMetal
        self.usedMetal = usedMetal
        self.backendFallbackReason = backendFallbackReason
        self.contextDowngradeReason = contextDowngradeReason
        self.wasCancelled = wasCancelled
    }
}

nonisolated enum LLMFinishReason: Equatable, Sendable {
    case endOfGeneration
    case stopSequence
    case outputTokenLimit
    case contextLimit
    case cancelled
    case thermalProtection
    case memoryPressure
    case nativeFailure(Int32)

    var completedNormally: Bool {
        self == .endOfGeneration || self == .stopSequence
    }

    var displayTitle: String {
        switch self {
        case .endOfGeneration, .stopSequence:
            return "Completed"
        case .outputTokenLimit:
            return "Output limit reached"
        case .contextLimit:
            return "Context capacity exceeded"
        case .cancelled:
            return "Cancelled"
        case .thermalProtection:
            return "Thermal safety pause"
        case .memoryPressure:
            return "Memory limit pause"
        case .nativeFailure(let code):
            return "Generation failed (code \(code))"
        }
    }
}

nonisolated struct LLMGenerationResult: Equatable, Sendable {
    let text: String
    let rawText: String
    let metrics: LLMGenerationMetrics
    var finishReason: LLMFinishReason = .endOfGeneration
}

nonisolated struct LLMLoadConfiguration: Equatable, Sendable {
    let modelID: String
    let fileURL: URL
    let contextLength: Int32
    let requestedContextLength: Int32
    let batchSize: Int32
    let physicalBatchSize: Int32
    let requestedMetal: Bool
    let useMetal: Bool
    let kvCachePrecision: AIKVCachePrecision
    let threadCountOverride: Int32?
    let enableRecurrentStateSnapshots: Bool
    let architectureHint: String
    let fallbackReason: AIBackendFallbackReason
    let downgradeReason: AIContextDowngradeReason

    var quantizeKVCacheQ8: Bool {
        kvCachePrecision != .fp16
    }

    init(
        modelID: String,
        fileURL: URL,
        contextLength: Int32,
        requestedContextLength: Int32? = nil,
        batchSize: Int32,
        physicalBatchSize: Int32,
        requestedMetal: Bool? = nil,
        useMetal: Bool,
        quantizeKVCacheQ8: Bool = true,
        kvCachePrecision: AIKVCachePrecision? = nil,
        threadCountOverride: Int32? = nil,
        enableRecurrentStateSnapshots: Bool = true,
        architectureHint: String,
        fallbackReason: AIBackendFallbackReason = .none,
        downgradeReason: AIContextDowngradeReason = .none
    ) {
        self.modelID = modelID
        self.fileURL = fileURL
        self.contextLength = contextLength
        self.requestedContextLength = requestedContextLength ?? contextLength
        self.batchSize = batchSize
        self.physicalBatchSize = physicalBatchSize
        self.requestedMetal = requestedMetal ?? useMetal
        self.useMetal = useMetal
        self.kvCachePrecision = kvCachePrecision ?? (quantizeKVCacheQ8 ? .q8_0 : .fp16)
        self.threadCountOverride = threadCountOverride
        self.enableRecurrentStateSnapshots = enableRecurrentStateSnapshots
        self.architectureHint = architectureHint
        self.fallbackReason = fallbackReason
        self.downgradeReason = downgradeReason
    }
}

nonisolated enum LLMEngineLifecycleState: String, Equatable, Sendable {
    case unloaded
    case loading
    case ready
    case generating
    case cancelling
    case unloading
}

nonisolated struct LLMEngineDiagnostics: Equatable, Sendable {
    let isLoaded: Bool
    let lifecycleState: LLMEngineLifecycleState
    let loadedModelID: String?
    let backendName: String
    let llamaVersion: String
    let supportsMetalOffload: Bool
    let supportsMmap: Bool
    let activeContextLength: Int32
    let requestedContextLength: Int32
    let activeThreadCount: Int32
    let requestedMetal: Bool
    let usingMetal: Bool
    let backendFallbackReason: AIBackendFallbackReason
    let contextDowngradeReason: AIContextDowngradeReason
    let requestedCachePrecision: AIKVCachePrecision
    let effectiveCachePrecision: AIKVCachePrecision
    let didFallbackCachePrecision: Bool
    let cacheFallbackNote: String?
    let cachedPrefixTokenCount: Int
    let contextRebuildCount: Int
    let modelReloadCount: Int
    let estimatedNativeStateBytes: Int
    let recentEngineLogs: [String]

    init(
        isLoaded: Bool,
        lifecycleState: LLMEngineLifecycleState = .unloaded,
        loadedModelID: String?,
        backendName: String,
        llamaVersion: String,
        supportsMetalOffload: Bool,
        supportsMmap: Bool,
        activeContextLength: Int32,
        requestedContextLength: Int32? = nil,
        activeThreadCount: Int32,
        requestedMetal: Bool? = nil,
        usingMetal: Bool,
        backendFallbackReason: AIBackendFallbackReason = .none,
        contextDowngradeReason: AIContextDowngradeReason = .none,
        requestedCachePrecision: AIKVCachePrecision = .q8_0,
        effectiveCachePrecision: AIKVCachePrecision = .q8_0,
        didFallbackCachePrecision: Bool = false,
        cacheFallbackNote: String? = nil,
        cachedPrefixTokenCount: Int,
        contextRebuildCount: Int = 0,
        modelReloadCount: Int = 0,
        estimatedNativeStateBytes: Int = 0,
        recentEngineLogs: [String]
    ) {
        self.isLoaded = isLoaded
        self.lifecycleState = lifecycleState
        self.loadedModelID = loadedModelID
        self.backendName = backendName
        self.llamaVersion = llamaVersion
        self.supportsMetalOffload = supportsMetalOffload
        self.supportsMmap = supportsMmap
        self.activeContextLength = activeContextLength
        self.requestedContextLength = requestedContextLength ?? activeContextLength
        self.activeThreadCount = activeThreadCount
        self.requestedMetal = requestedMetal ?? usingMetal
        self.usingMetal = usingMetal
        self.backendFallbackReason = backendFallbackReason
        self.contextDowngradeReason = contextDowngradeReason
        self.requestedCachePrecision = requestedCachePrecision
        self.effectiveCachePrecision = effectiveCachePrecision
        self.didFallbackCachePrecision = didFallbackCachePrecision
        self.cacheFallbackNote = cacheFallbackNote
        self.cachedPrefixTokenCount = cachedPrefixTokenCount
        self.contextRebuildCount = contextRebuildCount
        self.modelReloadCount = modelReloadCount
        self.estimatedNativeStateBytes = estimatedNativeStateBytes
        self.recentEngineLogs = recentEngineLogs
    }
}

nonisolated enum LocalLLMError: LocalizedError, Equatable, Sendable {
    case modelFileMissing
    case invalidModelFormat(String)
    case resourceGuardBlocked(String)
    case modelLoadFailed(String)
    case contextCreationFailed(String)
    case noModelLoaded
    case promptExceedsContext(promptTokens: Int, maxTokens: Int)
    case tokenizationFailed
    case grammarCompilationFailed
    case decodingFailed(Int32)
    case cancelled
    case thermalProtectionStop
    case memoryPressureStop
    case authorizationRevoked
    case engineBusy
    case responseIncomplete
    case classifiedFailure(AIFailureClassification, promptTokens: Int?, contextCapacity: Int32?)

    var errorDescription: String? {
        switch self {
        case .modelFileMissing:
            return "The offline AI model file is not installed."
        case .invalidModelFormat(let detail):
            return detail
        case .resourceGuardBlocked(let reason):
            return reason
        case .modelLoadFailed(let detail):
            return "Unable to load local AI model: \(detail)"
        case .contextCreationFailed(let detail):
            return "Unable to allocate inference context: \(detail)"
        case .noModelLoaded:
            return "No offline AI model is currently loaded."
        case .promptExceedsContext(let promptTokens, let maxTokens):
            return "Prompt (\(promptTokens) tokens) exceeds active model context (\(maxTokens) tokens)."
        case .tokenizationFailed:
            return "Failed to tokenize input prompt for local model."
        case .grammarCompilationFailed:
            return "Failed to compile structured JSON grammar for local model."
        case .decodingFailed(let code):
            return "Local inference failed with runtime code \(code)."
        case .engineBusy:
            return "The previous generation is still stopping. Please retry shortly."
        case .responseIncomplete:
            return "The model could not finish a complete response. Your records were not changed. Rephrase simply or tap Retry."
        case .classifiedFailure(let classification, let promptTokens, let contextCapacity):
            return classification.recoveryMessage(promptTokens: promptTokens, contextCapacity: contextCapacity)
        case .cancelled:
            return "Generation stopped."
        case .thermalProtectionStop:
            return "Generation paused because your iPhone reached Critical thermal temperature. Your conversation is saved."
        case .memoryPressureStop:
            return "Generation paused due to low available iOS memory. Reduce context length or retry shortly."
        case .authorizationRevoked:
            return "Generation stopped because PocketTrack locked or AI financial permissions changed."
        }
    }
}

nonisolated protocol LocalLLMEngine: Sendable {
    func loadedModelID() async -> String?
    func loadModel(_ config: LLMLoadConfiguration) async throws
    func unloadModel() async
    func cancelActiveGeneration() async
    func invalidatePrefixCache(reason: String) async
    func promptTokenCount(messages: [LLMChatMessage], enableQwenThinking: Bool) async throws -> Int
    func diagnostics() async -> LLMEngineDiagnostics
    func generate(
        messages: [LLMChatMessage],
        config: LLMGenerationConfig,
        onToken: (@Sendable (String) async -> Void)?
    ) async throws -> LLMGenerationResult
}

extension LocalLLMEngine {
    func invalidatePrefixCache(reason: String) async {}
}
