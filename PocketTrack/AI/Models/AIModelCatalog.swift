//
//  AIModelCatalog.swift
//  PocketTrack
//
//  Curated open-weight offline LLM model catalog, cache quantization options,
//  architecture-aware memory estimation, resource profiles, and device calibration records.
//

import Foundation

nonisolated enum AIModelFamily: String, Codable, CaseIterable, Identifiable, Sendable {
    case qwen35 = "qwen3_5"
    case qwen3 = "qwen3"
    case llama3 = "llama3"
    case customGGUF = "custom_gguf"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qwen35: return "Qwen 3.5"
        case .qwen3: return "Qwen 3"
        case .llama3: return "Llama 3.2"
        case .customGGUF: return "Custom GGUF"
        }
    }

    var licenseSummary: String {
        switch self {
        case .qwen35, .qwen3: return "Apache 2.0"
        case .llama3: return "Llama 3.2 Community License"
        case .customGGUF: return "User-provided"
        }
    }
}

nonisolated enum AIModelTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case balancedRecommended = "balanced_recommended"
    case highIntelligence = "high_intelligence"
    case lightweightFallback = "lightweight_fallback"
    case experimental = "experimental"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .balancedRecommended: return "Recommended"
        case .highIntelligence: return "High Intelligence"
        case .lightweightFallback: return "Lightweight"
        case .experimental: return "Experimental"
        case .custom: return "Imported"
        }
    }
}

nonisolated enum AIHardwareSuitability: String, Codable, Sendable, Equatable {
    case recommended
    case provisional
    case highMemoryRisk
    case calibratedSafe
    case calibratedCaution
    case calibratedUnsupported

    var badgeText: String {
        switch self {
        case .recommended: return "Provisional Recommended"
        case .provisional: return "Provisional (Needs Device Check)"
        case .highMemoryRisk: return "High RAM Risk on 6 GB iPhone"
        case .calibratedSafe: return "Verified on This Device"
        case .calibratedCaution: return "Caution on This Device"
        case .calibratedUnsupported: return "Unsafe on This Device"
        }
    }

    var isVerifiedOnCurrentDevice: Bool {
        switch self {
        case .calibratedSafe, .calibratedCaution, .calibratedUnsupported:
            return true
        case .recommended, .provisional, .highMemoryRisk:
            return false
        }
    }
}

nonisolated enum AIKVCachePrecision: String, Codable, CaseIterable, Identifiable, Sendable {
    case fp16 = "fp16"
    case q8_0 = "q8_0"
    case q8_k_q4_v = "q8_k_q4_v"
    case q4_0 = "q4_0"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fp16: return "FP16 (Unquantized)"
        case .q8_0: return "Q8_0 (Balanced Quantized)"
        case .q8_k_q4_v: return "Q8_0 K / Q4_0 V (Mixed)"
        case .q4_0: return "Q4_0 (High Compression)"
        }
    }

    var shortLabel: String {
        switch self {
        case .fp16: return "FP16"
        case .q8_0: return "Q8_0"
        case .q8_k_q4_v: return "Q8K/Q4V"
        case .q4_0: return "Q4_0"
        }
    }

    /// Average bytes per stored KV tensor element accounting for GGML quantization block headers.
    var averageBytesPerKeyElement: Double {
        switch self {
        case .fp16: return 2.0
        case .q8_0, .q8_k_q4_v: return 34.0 / 32.0
        case .q4_0: return 18.0 / 32.0
        }
    }

    var averageBytesPerValueElement: Double {
        switch self {
        case .fp16: return 2.0
        case .q8_0: return 34.0 / 32.0
        case .q8_k_q4_v, .q4_0: return 18.0 / 32.0
        }
    }

    var requiresFlashAttentionForValueQuantization: Bool {
        switch self {
        case .fp16, .q8_0: return false
        case .q8_k_q4_v, .q4_0: return true
        }
    }

    var fallbackSequence: [AIKVCachePrecision] {
        switch self {
        case .q4_0: return [.q4_0, .q8_k_q4_v, .q8_0, .fp16]
        case .q8_k_q4_v: return [.q8_k_q4_v, .q8_0, .fp16]
        case .q8_0: return [.q8_0, .fp16]
        case .fp16: return [.fp16]
        }
    }
}

nonisolated struct AIModelArchitectureSpec: Codable, Equatable, Sendable {
    let architecture: String
    let totalLayers: Int
    let fullAttentionLayers: Int
    let recurrentLayers: Int
    let attentionHeadCountKV: Int
    let keyDim: Int
    let valueDim: Int
    let ssmInnerSize: Int
    let ssmStateSize: Int
    let ssmConvKernel: Int

    var isHybridRecurrent: Bool {
        recurrentLayers > 0 || architecture.lowercased().contains("qwen35") || architecture.lowercased().contains("qwen3_5")
    }

    static func estimate(
        architecture: String,
        layerCount: Int,
        fullAttentionInterval: Int? = nil,
        headCountKV: Int? = nil,
        keyDim: Int? = nil,
        valueDim: Int? = nil,
        ssmInnerSize: Int? = nil,
        ssmStateSize: Int? = nil,
        ssmConvKernel: Int? = nil
    ) -> AIModelArchitectureSpec {
        let lower = architecture.lowercased()
        let resolvedLayers = max(1, layerCount > 0 ? layerCount : (lower.contains("qwen35") || lower.contains("qwen3_5") ? 24 : 36))

        if lower.contains("qwen35") || lower.contains("qwen3_5") {
            let interval = max(1, fullAttentionInterval ?? 4)
            let attnLayers = max(1, resolvedLayers / interval)
            let recLayers = max(0, resolvedLayers - attnLayers)
            return AIModelArchitectureSpec(
                architecture: architecture,
                totalLayers: resolvedLayers,
                fullAttentionLayers: attnLayers,
                recurrentLayers: recLayers,
                attentionHeadCountKV: max(1, headCountKV ?? 2),
                keyDim: max(32, keyDim ?? 256),
                valueDim: max(32, valueDim ?? 256),
                ssmInnerSize: max(256, ssmInnerSize ?? 2048),
                ssmStateSize: max(16, ssmStateSize ?? 128),
                ssmConvKernel: max(2, ssmConvKernel ?? 4)
            )
        }

        let defaultHeads = lower.contains("qwen3") ? 8 : 8
        let defaultDim = 128
        return AIModelArchitectureSpec(
            architecture: architecture,
            totalLayers: resolvedLayers,
            fullAttentionLayers: resolvedLayers,
            recurrentLayers: 0,
            attentionHeadCountKV: max(1, headCountKV ?? defaultHeads),
            keyDim: max(32, keyDim ?? defaultDim),
            valueDim: max(32, valueDim ?? defaultDim),
            ssmInnerSize: 0,
            ssmStateSize: 0,
            ssmConvKernel: 0
        )
    }
}

nonisolated struct AIMemoryEstimateBreakdown: Equatable, Sendable {
    let weightsMappedMB: Int
    let attentionKVCacheMB: Int
    let recurrentStateMB: Int
    let computeAndScratchMB: Int
    let appAndOSReserveMB: Int
    let architectureLabel: String
    let cachePrecision: AIKVCachePrecision

    var runtimeActiveMB: Int {
        attentionKVCacheMB + recurrentStateMB + computeAndScratchMB
    }

    var totalEstimatedEnvelopeMB: Int {
        weightsMappedMB + runtimeActiveMB
    }

    var kvMBPer1KTokens: Double {
        attentionKVCacheMB > 0 ? Double(attentionKVCacheMB) : 0
    }
}

nonisolated enum AIResourceProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case batterySaver = "battery_saver"
    case balanced = "balanced"
    case extendedConversation = "extended_conversation"
    case maximumIntelligence = "maximum_intelligence"
    case experimental = "experimental"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .batterySaver: return "Battery Saver"
        case .balanced: return "Balanced"
        case .extendedConversation: return "Extended Conversation"
        case .maximumIntelligence: return "Maximum Intelligence"
        case .experimental: return "Experimental (32K)"
        }
    }

    var subtitle: String {
        switch self {
        case .batterySaver:
            return "2K context, CPU-first, low thermal & RAM footprint"
        case .balanced:
            return "Up to 8K for Qwen 3.5 (4K dense), Metal + Q8 KV cache"
        case .extendedConversation:
            return "Up to 16K for Qwen 3.5, deep conversation memory & retrieval"
        case .maximumIntelligence:
            return "Full validated capability for complex multi-step analysis"
        case .experimental:
            return "Up to 32K experimental allocation; requires explicit calibration"
        }
    }

    var isExperimentalOptIn: Bool {
        self == .experimental
    }

    var defaultContextLength: Int32 {
        switch self {
        case .batterySaver: return 2048
        case .balanced: return 8192
        case .extendedConversation: return 16384
        case .maximumIntelligence: return 8192
        case .experimental: return 32768
        }
    }

    func targetContextLength(for family: AIModelFamily) -> Int32 {
        switch (self, family) {
        case (.batterySaver, _):
            return 2048
        case (.balanced, .qwen35):
            return 8192
        case (.balanced, _):
            return 4096
        case (.extendedConversation, .qwen35):
            return 16384
        case (.extendedConversation, _):
            return 8192
        case (.maximumIntelligence, .qwen35):
            return 16384
        case (.maximumIntelligence, _):
            return 4096
        case (.experimental, .qwen35):
            return 32768
        case (.experimental, _):
            return 16384
        }
    }

    var batchSize: Int32 {
        switch self {
        case .batterySaver: return 128
        case .balanced: return 256
        case .extendedConversation: return 512
        case .maximumIntelligence: return 512
        case .experimental: return 512
        }
    }

    var physicalBatchSize: Int32 {
        switch self {
        case .batterySaver: return 64
        case .balanced: return 128
        case .extendedConversation: return 128
        case .maximumIntelligence: return 256
        case .experimental: return 128
        }
    }

    var maxResponseTokens: Int {
        switch self {
        case .batterySaver: return 512
        case .balanced: return 900
        case .extendedConversation: return 1000
        case .maximumIntelligence: return 1200
        case .experimental: return 1024
        }
    }

    var preferredThreadLimit: Int32 {
        switch self {
        case .batterySaver: return 2
        case .balanced: return 3
        case .extendedConversation: return 3
        case .maximumIntelligence: return 4
        case .experimental: return 3
        }
    }

    var useMetalByDefault: Bool {
        switch self {
        case .batterySaver: return false
        case .balanced, .extendedConversation, .maximumIntelligence, .experimental: return true
        }
    }

    var defaultKVCachePrecision: AIKVCachePrecision {
        switch self {
        case .batterySaver, .balanced, .extendedConversation, .maximumIntelligence, .experimental:
            return .q8_0
        }
    }

    var maxRetrievedMemorySnippets: Int {
        switch self {
        case .batterySaver: return 2
        case .balanced: return 4
        case .extendedConversation: return 8
        case .maximumIntelligence: return 6
        case .experimental: return 8
        }
    }
}

nonisolated struct AIModelDescriptor: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let displayName: String
    let subtitle: String
    let family: AIModelFamily
    let tier: AIModelTier
    let parameterSummary: String
    let quantization: String
    let defaultFileName: String
    let expectedByteSize: Int64
    let sha256Hex: String?
    let downloadURLString: String?
    let sourceRepoURLString: String?
    let estimatedPeakRAMMB: Int
    let minimumRecommendedContext: Int32
    let maxSafeContextOn6GBiPhone: Int32
    let maxCalibratedExperimentalContext: Int32
    let supportsThinkingControl: Bool
    let multilingualNotes: String
    let initialSuitability: AIHardwareSuitability
    let guidanceNotes: String

    var downloadURL: URL? {
        downloadURLString.flatMap { URL(string: $0) }
    }

    var formattedWeightSize: String {
        ByteCountFormatter.string(fromByteCount: expectedByteSize, countStyle: .file)
    }
}

nonisolated struct AICalibrationRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let modelID: String
    let deviceIdentifier: String
    let measuredAt: Date
    let contextLength: Int32
    let useMetal: Bool
    let kvCachePrecisionRaw: String?
    let loadDurationSeconds: Double
    let promptEvalTokensPerSecond: Double
    let decodeTokensPerSecond: Double
    let peakFootprintMB: Int
    let minAvailableMemoryMB: Int
    let maxThermalStateRaw: Int
    let toolCallPassCount: Int
    let toolCallTotalCount: Int
    let completedSustainedTurns: Int
    let passedSafetyThreshold: Bool
    let notes: String

    var kvCachePrecision: AIKVCachePrecision {
        kvCachePrecisionRaw.flatMap { AIKVCachePrecision(rawValue: $0) } ?? .q8_0
    }

    init(
        id: UUID,
        modelID: String,
        deviceIdentifier: String,
        measuredAt: Date,
        contextLength: Int32,
        useMetal: Bool,
        kvCachePrecisionRaw: String? = nil,
        loadDurationSeconds: Double,
        promptEvalTokensPerSecond: Double,
        decodeTokensPerSecond: Double,
        peakFootprintMB: Int,
        minAvailableMemoryMB: Int,
        maxThermalStateRaw: Int,
        toolCallPassCount: Int,
        toolCallTotalCount: Int,
        completedSustainedTurns: Int,
        passedSafetyThreshold: Bool,
        notes: String
    ) {
        self.id = id
        self.modelID = modelID
        self.deviceIdentifier = deviceIdentifier
        self.measuredAt = measuredAt
        self.contextLength = contextLength
        self.useMetal = useMetal
        self.kvCachePrecisionRaw = kvCachePrecisionRaw
        self.loadDurationSeconds = loadDurationSeconds
        self.promptEvalTokensPerSecond = promptEvalTokensPerSecond
        self.decodeTokensPerSecond = decodeTokensPerSecond
        self.peakFootprintMB = peakFootprintMB
        self.minAvailableMemoryMB = minAvailableMemoryMB
        self.maxThermalStateRaw = maxThermalStateRaw
        self.toolCallPassCount = toolCallPassCount
        self.toolCallTotalCount = toolCallTotalCount
        self.completedSustainedTurns = completedSustainedTurns
        self.passedSafetyThreshold = passedSafetyThreshold
        self.notes = notes
    }
}

nonisolated struct InstalledModelRecord: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let descriptorID: String?
    let displayName: String
    let fileName: String
    let fileSizeBytes: Int64
    let sha256Hex: String
    let sha256VerifiedAgainstCatalog: Bool
    let architecture: String
    let layerCount: Int
    let contextTrainLength: Int
    let quantizationSummary: String
    let hasChatTemplate: Bool
    let architectureSpec: AIModelArchitectureSpec?
    let installedAt: Date
    let sourceKind: ModelSourceKind

    enum ModelSourceKind: String, Codable, Sendable {
        case catalogDownload = "catalog_download"
        case filesImport = "files_import"
        case localSeed = "local_seed"
    }

    init(
        id: String,
        descriptorID: String?,
        displayName: String,
        fileName: String,
        fileSizeBytes: Int64,
        sha256Hex: String,
        sha256VerifiedAgainstCatalog: Bool,
        architecture: String,
        layerCount: Int,
        contextTrainLength: Int,
        quantizationSummary: String,
        hasChatTemplate: Bool,
        architectureSpec: AIModelArchitectureSpec? = nil,
        installedAt: Date,
        sourceKind: ModelSourceKind
    ) {
        self.id = id
        self.descriptorID = descriptorID
        self.displayName = displayName
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.sha256Hex = sha256Hex
        self.sha256VerifiedAgainstCatalog = sha256VerifiedAgainstCatalog
        self.architecture = architecture
        self.layerCount = layerCount
        self.contextTrainLength = contextTrainLength
        self.quantizationSummary = quantizationSummary
        self.hasChatTemplate = hasChatTemplate
        self.architectureSpec = architectureSpec
        self.installedAt = installedAt
        self.sourceKind = sourceKind
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var family: AIModelFamily {
        if let desc = AIModelCatalog.descriptor(forID: descriptorID) {
            return desc.family
        }
        let lower = architecture.lowercased()
        if lower.contains("qwen35") || lower.contains("qwen3_5") { return .qwen35 }
        if lower.contains("qwen3") { return .qwen3 }
        if lower.contains("llama") { return .llama3 }
        return .customGGUF
    }

    var resolvedArchitectureSpec: AIModelArchitectureSpec {
        architectureSpec ?? AIModelArchitectureSpec.estimate(architecture: architecture, layerCount: layerCount)
    }

    var provenanceStatusText: String {
        if sha256VerifiedAgainstCatalog {
            return "Verified against PocketTrack catalog SHA-256"
        }
        return "Local file integrity SHA-256 recorded (custom publisher unverified)"
    }
}

nonisolated enum AIModelCatalog {
    static let qwen35_2B_Q4_K_M = AIModelDescriptor(
        id: "qwen3.5-2b-q4_k_m",
        displayName: "Qwen 3.5 2B Instruct",
        subtitle: "Recommended everyday offline agent",
        family: .qwen35,
        tier: .balancedRecommended,
        parameterSummary: "2B hybrid DeltaNet + attention",
        quantization: "Q4_K_M",
        defaultFileName: "Qwen3.5-2B-Q4_K_M.gguf",
        expectedByteSize: 1_280_835_840,
        sha256Hex: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
        downloadURLString: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf",
        sourceRepoURLString: "https://huggingface.co/Qwen/Qwen3.5-2B",
        estimatedPeakRAMMB: 1780,
        minimumRecommendedContext: 2048,
        maxSafeContextOn6GBiPhone: 8192,
        maxCalibratedExperimentalContext: 16384,
        supportsThinkingControl: true,
        multilingualNotes: "Strong English, Hindi, and Marathi instruction following",
        initialSuitability: .recommended,
        guidanceNotes: "Hybrid Gated DeltaNet architecture (18 fixed-state DeltaNet layers + 6 attention layers, 2 KV heads, ~6.4 MB KV per 1K tokens at Q8_0) scales efficiently to 8K–16K on iPhone."
    )

    static let qwen3_4B_Instruct_Q4_K_M = AIModelDescriptor(
        id: "qwen3-4b-instruct-2507-q4_k_m",
        displayName: "Qwen 3 4B Instruct (2507)",
        subtitle: "Maximum reasoning & planning quality",
        family: .qwen3,
        tier: .highIntelligence,
        parameterSummary: "4B dense transformer",
        quantization: "Q4_K_M",
        defaultFileName: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
        expectedByteSize: 2_497_281_120,
        sha256Hex: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597",
        downloadURLString: "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
        sourceRepoURLString: "https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507",
        estimatedPeakRAMMB: 3050,
        minimumRecommendedContext: 2048,
        maxSafeContextOn6GBiPhone: 4096,
        maxCalibratedExperimentalContext: 8192,
        supportsThinkingControl: false,
        multilingualNotes: "Excellent English reasoning, Hindi/Marathi comprehension, and structured JSON output",
        initialSuitability: .provisional,
        guidanceNotes: "Dense 36-layer transformer (~76.5 MB KV per 1K tokens at Q8_0) with ~2.50 GB weights. Keep context at 2K–4K unless 8K passes device calibration."
    )

    static let qwen3_1_7B_Q8_0 = AIModelDescriptor(
        id: "qwen3-1.7b-q8_0",
        displayName: "Qwen 3 1.7B",
        subtitle: "High-precision compact Q8 model",
        family: .qwen3,
        tier: .lightweightFallback,
        parameterSummary: "1.7B dense transformer",
        quantization: "Q8_0",
        defaultFileName: "Qwen3-1.7B-Q8_0.gguf",
        expectedByteSize: 1_834_426_016,
        sha256Hex: nil,
        downloadURLString: "https://huggingface.co/Qwen/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q8_0.gguf",
        sourceRepoURLString: "https://huggingface.co/Qwen/Qwen3-1.7B-GGUF",
        estimatedPeakRAMMB: 2300,
        minimumRecommendedContext: 2048,
        maxSafeContextOn6GBiPhone: 4096,
        maxCalibratedExperimentalContext: 8192,
        supportsThinkingControl: true,
        multilingualNotes: "Good English/Hindi support with near-lossless 8-bit weights",
        initialSuitability: .provisional,
        guidanceNotes: "Fallback option if you prefer dense Q8_0 weights with moderate memory consumption."
    )

    static let llama32_3B_Q4_K_M = AIModelDescriptor(
        id: "llama-3.2-3b-instruct-q4_k_m",
        displayName: "Llama 3.2 3B Instruct",
        subtitle: "Compact English-focused alternative",
        family: .llama3,
        tier: .experimental,
        parameterSummary: "3.2B dense transformer",
        quantization: "Q4_K_M",
        defaultFileName: "Llama-3.2-3B-Instruct-Q4_K_M.gguf",
        expectedByteSize: 2_019_377_696,
        sha256Hex: nil,
        downloadURLString: "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf",
        sourceRepoURLString: "https://huggingface.co/meta-llama/Llama-3.2-3B-Instruct",
        estimatedPeakRAMMB: 2550,
        minimumRecommendedContext: 2048,
        maxSafeContextOn6GBiPhone: 4096,
        maxCalibratedExperimentalContext: 8192,
        supportsThinkingControl: false,
        multilingualNotes: "Strong English; weaker Hindi/Marathi than Qwen 3 / 3.5",
        initialSuitability: .provisional,
        guidanceNotes: "Optional Meta Llama alternative via manual import or download; Qwen 3.5 2B / Qwen 3 4B remain stronger for multilingual INR finance."
    )

    static let curatedModels: [AIModelDescriptor] = [
        qwen35_2B_Q4_K_M,
        qwen3_4B_Instruct_Q4_K_M,
        qwen3_1_7B_Q8_0,
        llama32_3B_Q4_K_M
    ]

    static func descriptor(forID id: String?) -> AIModelDescriptor? {
        guard let id else { return nil }
        return curatedModels.first { $0.id == id }
    }

    static func descriptor(matchingFileName fileName: String) -> AIModelDescriptor? {
        let lower = fileName.lowercased()
        return curatedModels.first { $0.defaultFileName.lowercased() == lower }
    }
}
