//
//  LlamaCppEngine.swift
//  PocketTrack
//
//  Production llama.cpp (b13132) C FFI inference actor featuring:
//  - Explicit lifecycle state machine with single-session native ownership
//  - Cooperative OS-level abort signaling + external unload drain waiters (zero UAF)
//  - Architecture-aware KV cache quantization (FP16 / Q8_0 / Q8_K+Q4_V / Q4_0) with safe fallback
//  - Hybrid Gated DeltaNet & dense-attention prefix cache identity & isolation
//  - Ongoing thermal / memory-pressure checks inside decode loops
//

import Darwin
import Foundation
import LlamaRuntime
import os

nonisolated private enum LlamaAbortReason: Int32, Sendable {
    case none = 0
    case userOrSystemCancel = 1
    case thermalCritical = 2
    case memoryPressure = 3
    case authorizationRevoked = 4
}

nonisolated private final class LlamaAbortSignal: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: LlamaAbortReason.none)

    func reset() {
        lock.withLock { $0 = .none }
    }

    func requestAbort(reason: LlamaAbortReason = .userOrSystemCancel) {
        lock.withLock { current in
            if current == .none {
                current = reason
            }
        }
    }

    var reason: LlamaAbortReason {
        lock.withLock { $0 }
    }

    var isAborted: Bool {
        lock.withLock { $0 != .none }
    }
}

nonisolated private enum LlamaEngineCallbackScope {
    @TaskLocal static var activeGenerationID: UUID?
}

nonisolated private final class LlamaTechnicalLogSink: @unchecked Sendable {
    static let shared = LlamaTechnicalLogSink()

    private let lock = OSAllocatedUnfairLock(initialState: [String]())

    private init() {}

    func append(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock { logs in
            logs.append(trimmed)
            if logs.count > 40 {
                logs.removeFirst(logs.count - 40)
            }
        }
    }

    func recent() -> [String] {
        lock.withLock { $0 }
    }
}

private nonisolated let llamaCLogCallback: ggml_log_callback = { level, text, _ in
    guard let text else { return }
    if level.rawValue >= GGML_LOG_LEVEL_WARN.rawValue {
        LlamaTechnicalLogSink.shared.append(String(cString: text))
    }
}

private nonisolated let llamaCAbortCallback: ggml_abort_callback = { userData in
    guard let userData else { return false }
    let signal = Unmanaged<LlamaAbortSignal>.fromOpaque(userData).takeUnretainedValue()
    return signal.isAborted
}

nonisolated private enum LlamaBackendOnce {
    private static let initialized: Bool = {
        llama_log_set(llamaCLogCallback, nil)
        llama_backend_init()
        return true
    }()

    static func ensureInitialized() {
        _ = initialized
    }
}

actor LlamaCppEngine: LocalLLMEngine {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var loadedConfig: LLMLoadConfiguration?
    private var lifecycleState: LLMEngineLifecycleState = .unloaded
    private var activeGenerationID: UUID?
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    private var activeUseMetal: Bool = false
    private var requestedUseMetal: Bool = true
    private var activeThreadCount: Int32 = 4
    private var activeBackendFallbackReason: AIBackendFallbackReason = .none
    private var activeContextDowngradeReason: AIContextDowngradeReason = .none
    private var requestedCachePrecision: AIKVCachePrecision = .q8_0
    private var effectiveCachePrecision: AIKVCachePrecision = .q8_0
    private var didFallbackCachePrecision: Bool = false
    private var cacheFallbackNote: String?

    private var lastLoadTimeMs: Int = 0
    private var cachedPromptTokens: [llama_token] = []
    private var cachedPrefixIdentity: AIPrefixCacheIdentity?
    private var contextRebuildCount: Int = 0
    private var modelReloadCount: Int = 0

    private var unloadRequested = false
    nonisolated private let abortSignal = LlamaAbortSignal()

    deinit {
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
    }

    func loadedModelID() async -> String? {
        loadedConfig?.modelID
    }

    func unloadModel() async {
        abortSignal.requestAbort(reason: .userOrSystemCancel)
        if let activeID = activeGenerationID {
            if lifecycleState == .generating {
                lifecycleState = .cancelling
            }
            unloadRequested = true

            // If called re-entrantly from inside the active `onToken` callback, defer free until `generate`'s defer
            // so we never self-deadlock while keeping pointers valid until the callback unwinds.
            if LlamaEngineCallbackScope.activeGenerationID == activeID {
                return
            }

            // External unload / model switch / thermal shutdown waits deterministically until active inference exits.
            await waitForGenerationDrain()
            if activeGenerationID == nil {
                releaseNativeResources()
            }
            return
        }

        if lifecycleState == .loading {
            await waitForGenerationDrain()
        }
        releaseNativeResources()
    }

    private func waitForGenerationDrain() async {
        guard activeGenerationID != nil || lifecycleState == .loading || lifecycleState == .generating || lifecycleState == .cancelling else {
            return
        }
        await withCheckedContinuation { continuation in
            drainWaiters.append(continuation)
        }
    }

    private func notifyDrainWaiters() {
        guard !drainWaiters.isEmpty else { return }
        let waiters = drainWaiters
        drainWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func releaseNativeResources() {
        lifecycleState = .unloading
        unloadRequested = false
        clearPrefixCacheLocked()
        if let ctx {
            llama_free(ctx)
            self.ctx = nil
        }
        if let model {
            llama_model_free(model)
            self.model = nil
        }
        loadedConfig = nil
        activeUseMetal = false
        requestedUseMetal = true
        activeBackendFallbackReason = .none
        activeContextDowngradeReason = .none
        didFallbackCachePrecision = false
        cacheFallbackNote = nil
        lifecycleState = .unloaded
        notifyDrainWaiters()
    }

    nonisolated func cancelActiveGeneration() async {
        abortSignal.requestAbort(reason: .userOrSystemCancel)
    }

    func cancelForAuthorizationRevocation() async {
        abortSignal.requestAbort(reason: .authorizationRevoked)
        clearPrefixCacheLocked()
        await waitForGenerationDrain()
    }

    func invalidatePrefixCache(reason: String) async {
        clearPrefixCacheLocked()
        if let ctx, let mem = llama_get_memory(ctx), activeGenerationID == nil {
            llama_memory_clear(mem, true)
        }
    }

    private func clearPrefixCacheLocked() {
        cachedPromptTokens.removeAll()
        cachedPrefixIdentity = nil
    }

    func diagnostics() async -> LLMEngineDiagnostics {
        LlamaBackendOnce.ensureInitialized()
        let stateBytes: Int
        if activeGenerationID == nil, let ctx {
            stateBytes = Int(llama_state_seq_get_size(ctx, 0))
        } else {
            stateBytes = 0
        }
        return LLMEngineDiagnostics(
            isLoaded: model != nil && ctx != nil,
            lifecycleState: lifecycleState,
            loadedModelID: loadedConfig?.modelID,
            backendName: "llama.cpp (\(LlamaRuntimeMetadata.pinnedTag))",
            llamaVersion: LlamaRuntimeMetadata.libraryVersion,
            supportsMetalOffload: llama_supports_gpu_offload(),
            supportsMmap: llama_supports_mmap(),
            activeContextLength: loadedConfig?.contextLength ?? 0,
            requestedContextLength: loadedConfig?.requestedContextLength ?? 0,
            activeThreadCount: activeThreadCount,
            requestedMetal: requestedUseMetal,
            usingMetal: activeUseMetal,
            backendFallbackReason: activeBackendFallbackReason,
            contextDowngradeReason: activeContextDowngradeReason,
            requestedCachePrecision: requestedCachePrecision,
            effectiveCachePrecision: effectiveCachePrecision,
            didFallbackCachePrecision: didFallbackCachePrecision,
            cacheFallbackNote: cacheFallbackNote,
            cachedPrefixTokenCount: cachedPromptTokens.count,
            contextRebuildCount: contextRebuildCount,
            modelReloadCount: modelReloadCount,
            estimatedNativeStateBytes: stateBytes,
            recentEngineLogs: LlamaTechnicalLogSink.shared.recent()
        )
    }

    func loadModel(_ config: LLMLoadConfiguration) async throws {
        guard activeGenerationID == nil, lifecycleState != .generating, lifecycleState != .cancelling, lifecycleState != .loading else {
            throw LocalLLMError.engineBusy
        }
        LlamaBackendOnce.ensureInitialized()

        if let existing = loadedConfig,
           existing.modelID == config.modelID,
           existing.fileURL == config.fileURL,
           existing.contextLength == config.contextLength,
           existing.batchSize == config.batchSize,
           existing.physicalBatchSize == config.physicalBatchSize,
           existing.useMetal == config.useMetal,
           existing.kvCachePrecision == config.kvCachePrecision,
           existing.threadCountOverride == config.threadCountOverride,
           existing.architectureHint == config.architectureHint,
           model != nil,
           ctx != nil {
            lifecycleState = .ready
            return
        }

        // Validate container header before touching heavy tensors.
        do {
            _ = try GGUFInspector.inspect(fileAt: config.fileURL, enforceMinimumSize: false)
        } catch {
            throw LocalLLMError.invalidModelFormat(error.localizedDescription)
        }

        // Release any previous model completely before allocating the new one (never retain two large contexts).
        releaseNativeResources()
        lifecycleState = .loading
        abortSignal.reset()

        let startTime = DispatchTime.now().uptimeNanoseconds

        do {
            var effectiveFallback = config.fallbackReason
            #if targetEnvironment(simulator)
            if config.requestedMetal {
                effectiveFallback = .simulatorRestriction
            }
            try loadWithCacheFallback(config: config, attemptMetal: false)
            #else
            let wantMetal = config.useMetal && llama_supports_gpu_offload()
            if config.requestedMetal && !llama_supports_gpu_offload() && effectiveFallback == .none {
                effectiveFallback = .metalInitFailed
            }
            do {
                try loadWithCacheFallback(config: config, attemptMetal: wantMetal)
            } catch {
                if wantMetal {
                    effectiveFallback = .metalInitFailed
                    LlamaTechnicalLogSink.shared.append("Metal load failed; retrying safely on CPU without dropping context.")
                    try loadWithCacheFallback(config: config, attemptMetal: false)
                } else {
                    throw error
                }
            }
            #endif

            self.requestedUseMetal = config.requestedMetal
            self.activeBackendFallbackReason = effectiveFallback
            self.activeContextDowngradeReason = config.downgradeReason
            self.modelReloadCount += 1

            let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startTime) / 1_000_000)
            lastLoadTimeMs = elapsedMs
            lifecycleState = .ready
            notifyDrainWaiters()
        } catch {
            releaseNativeResources()
            throw error
        }
    }

    private func loadWithCacheFallback(config: LLMLoadConfiguration, attemptMetal: Bool) throws {
        let candidates = config.kvCachePrecision.fallbackSequence
        var lastError: Error?

        for (index, precision) in candidates.enumerated() {
            do {
                try loadInternal(config: config, attemptMetal: attemptMetal, cachePrecision: precision)
                self.requestedCachePrecision = config.kvCachePrecision
                self.effectiveCachePrecision = precision
                self.didFallbackCachePrecision = index > 0
                self.cacheFallbackNote = index > 0
                    ? "\(config.kvCachePrecision.shortLabel) unsupported by backend/architecture; active cache is \(precision.shortLabel)."
                    : nil
                return
            } catch {
                lastError = error
                LlamaTechnicalLogSink.shared.append("Context init failed with KV cache \(precision.shortLabel): \(error.localizedDescription)")
            }
        }
        throw lastError ?? LocalLLMError.contextCreationFailed("Unable to create context with any supported KV cache precision.")
    }

    private func loadInternal(
        config: LLMLoadConfiguration,
        attemptMetal: Bool,
        cachePrecision: AIKVCachePrecision
    ) throws {
        var mParams = llama_model_default_params()
        mParams.load_mode = LLAMA_LOAD_MODE_MMAP
        mParams.check_tensors = false
        mParams.n_gpu_layers = attemptMetal ? 999 : 0

        guard let loadedModel = config.fileURL.path.withCString({ cPath in
            llama_model_load_from_file(cPath, mParams)
        }) else {
            throw LocalLLMError.modelLoadFailed("Failed to memory-map GGUF weights from disk.")
        }

        let trainCtx = max(512, llama_model_n_ctx_train(loadedModel))
        let requestedCtx = min(config.contextLength, trainCtx)
        let threads = resolvedThreadCount(override: config.threadCountOverride)

        var cParams = llama_context_default_params()
        cParams.n_ctx = UInt32(max(512, requestedCtx))
        cParams.n_batch = UInt32(max(64, min(config.batchSize, requestedCtx)))
        cParams.n_ubatch = UInt32(max(32, min(config.physicalBatchSize, Int32(cParams.n_batch))))
        cParams.n_seq_max = 1
        cParams.n_rs_seq = (config.enableRecurrentStateSnapshots && (llama_model_is_hybrid(loadedModel) || llama_model_is_recurrent(loadedModel))) ? 4 : 0
        cParams.n_threads = threads
        cParams.n_threads_batch = threads
        cParams.offload_kqv = attemptMetal
        cParams.op_offload = attemptMetal
        cParams.flash_attn_type = cachePrecision.requiresFlashAttentionForValueQuantization
            ? LLAMA_FLASH_ATTN_TYPE_ENABLED
            : LLAMA_FLASH_ATTN_TYPE_AUTO

        cParams.type_k = ggmlCacheType(forKeyOf: cachePrecision)
        cParams.type_v = ggmlCacheType(forValueOf: cachePrecision)

        let abortPtr = Unmanaged.passUnretained(abortSignal).toOpaque()
        cParams.abort_callback = llamaCAbortCallback
        cParams.abort_callback_data = abortPtr

        guard let createdContext = llama_init_from_model(loadedModel, cParams) else {
            llama_model_free(loadedModel)
            throw LocalLLMError.contextCreationFailed("Insufficient memory for \(requestedCtx)-token context (\(cachePrecision.shortLabel)).")
        }

        self.model = loadedModel
        self.ctx = createdContext
        self.loadedConfig = config
        self.activeUseMetal = attemptMetal
        self.activeThreadCount = threads
        clearPrefixCacheLocked()
    }

    private func ggmlCacheType(forKeyOf precision: AIKVCachePrecision) -> ggml_type {
        switch precision {
        case .fp16: return GGML_TYPE_F16
        case .q8_0, .q8_k_q4_v: return GGML_TYPE_Q8_0
        case .q4_0: return GGML_TYPE_Q4_0
        }
    }

    private func ggmlCacheType(forValueOf precision: AIKVCachePrecision) -> ggml_type {
        switch precision {
        case .fp16: return GGML_TYPE_F16
        case .q8_0: return GGML_TYPE_Q8_0
        case .q8_k_q4_v, .q4_0: return GGML_TYPE_Q4_0
        }
    }

    private func resolvedThreadCount(override: Int32?) -> Int32 {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            return Int32(max(2, min(cores - 2, 3)))
        }
        if let override {
            return Int32(max(2, min(Int(override), max(2, cores))))
        }
        return Int32(max(2, min(cores - 1, 4)))
    }

    func promptTokenCount(messages: [LLMChatMessage], enableQwenThinking: Bool) throws -> Int {
        guard let model, let vocab = llama_model_get_vocab(model) else {
            throw LocalLLMError.noModelLoaded
        }
        return try tokenize(
            prompt: renderPrompt(messages: messages, model: model, enableQwenThinking: enableQwenThinking),
            vocab: vocab
        ).count
    }

    func generate(
        messages: [LLMChatMessage],
        config: LLMGenerationConfig,
        onToken: (@Sendable (String) async -> Void)? = nil
    ) async throws -> LLMGenerationResult {
        guard activeGenerationID == nil, lifecycleState == .ready else {
            if model == nil || ctx == nil {
                throw LocalLLMError.noModelLoaded
            }
            throw LocalLLMError.engineBusy
        }
        try Task.checkCancellation()
        guard let model, let ctx, let loadedConfig else {
            throw LocalLLMError.noModelLoaded
        }

        let generationID = UUID()
        abortSignal.reset()
        activeGenerationID = generationID
        lifecycleState = .generating

        defer {
            activeGenerationID = nil
            if unloadRequested {
                releaseNativeResources()
            } else {
                lifecycleState = (self.model != nil && self.ctx != nil) ? .ready : .unloaded
                notifyDrainWaiters()
            }
        }

        let formattedPrompt = renderPrompt(messages: messages, model: model, enableQwenThinking: config.enableQwenThinking)
        guard let vocab = llama_model_get_vocab(model) else {
            throw LocalLLMError.tokenizationFailed
        }

        let promptTokens = try tokenize(prompt: formattedPrompt, vocab: vocab)
        let nCtx = Int(llama_n_ctx(ctx))
        if promptTokens.count >= nCtx - 16 {
            throw LocalLLMError.promptExceedsContext(promptTokens: promptTokens.count, maxTokens: nCtx)
        }

        let availableOutput = nCtx - promptTokens.count - 4
        let maxAllowedGeneration = max(1, min(config.maxTokens, availableOutput))
        var finishReason: LLMFinishReason = availableOutput < config.maxTokens ? .contextLimit : .outputTokenLimit

        let commonPrefix = prepareMemoryPrefix(
            ctx: ctx,
            model: model,
            promptTokens: promptTokens,
            prefixIdentity: config.prefixCacheIdentity
        )

        let initialSnap = AIRuntimeMonitor.captureSnapshot()
        var minAvailableMB = initialSnap.availableProcMemoryMB
        var sampledPeakFootprintMB = initialSnap.footprintMB
        let prefillStart = DispatchTime.now().uptimeNanoseconds
        try prefill(
            ctx: ctx,
            tokens: promptTokens,
            startOffset: commonPrefix,
            batchLimit: Int(loadedConfig.batchSize)
        )
        let prefillEnd = DispatchTime.now().uptimeNanoseconds
        let postPrefillSnap = AIRuntimeMonitor.captureSnapshot()
        sampledPeakFootprintMB = max(sampledPeakFootprintMB, postPrefillSnap.footprintMB)
        minAvailableMB = min(minAvailableMB, postPrefillSnap.availableProcMemoryMB)

        if let abortErr = pendingAbortError() {
            clearPrefixCacheLocked()
            throw abortErr
        }

        let sampler = try buildSampler(vocab: vocab, config: config)
        defer { llama_sampler_free(sampler) }

        let decodeStart = DispatchTime.now().uptimeNanoseconds
        var firstTokenNs: UInt64?
        let nBatch = 1
        guard let decodeBatch = llama_batch_ext_init(ctx) else {
            throw LocalLLMError.decodingFailed(-99)
        }
        defer { llama_batch_ext_free(decodeBatch) }

        var rawGenerated = ""
        var visibleStreamed = ""
        var generatedTokens: [llama_token] = []
        var utf8Pending: [UInt8] = []
        var thinkFilter = ThinkingTagStreamFilter(stripThinking: config.stripThinkingTags)

        var currentPos = Int32(promptTokens.count)

        for step in 0..<maxAllowedGeneration {
            if step > 0 && step % 8 == 0 {
                let snap = AIRuntimeMonitor.captureSnapshot()
                sampledPeakFootprintMB = max(sampledPeakFootprintMB, snap.footprintMB)
                minAvailableMB = min(minAvailableMB, snap.availableProcMemoryMB)
                if snap.isCriticallyHot {
                    abortSignal.requestAbort(reason: .thermalCritical)
                }
            }

            if let abortReason = activeAbortReason() {
                finishReason = mapAbortReasonToFinishReason(abortReason)
                break
            }

            let nextToken = llama_sampler_sample(sampler, ctx, -1)
            if firstTokenNs == nil {
                firstTokenNs = DispatchTime.now().uptimeNanoseconds
            }
            if llama_vocab_is_eog(vocab, nextToken) {
                finishReason = .endOfGeneration
                break
            }
            llama_sampler_accept(sampler, nextToken)
            generatedTokens.append(nextToken)

            let pieceBytes = tokenToBytes(vocab: vocab, token: nextToken)
            utf8Pending.append(contentsOf: pieceBytes)
            let pieceText = flushValidUTF8(&utf8Pending)

            if !pieceText.isEmpty {
                rawGenerated += pieceText
                if matchesStopSequence(rawGenerated, stopSequences: config.stopSequences) {
                    finishReason = .stopSequence
                    let trimmed = stripStopSequences(rawGenerated, stopSequences: config.stopSequences)
                    let newlyVisible = thinkFilter.finalizeAndFlushRemainder(fullCleanRaw: trimmed, alreadyVisible: visibleStreamed)
                    if !newlyVisible.isEmpty, let onToken {
                        visibleStreamed += newlyVisible
                        await LlamaEngineCallbackScope.$activeGenerationID.withValue(generationID) {
                            await onToken(newlyVisible)
                        }
                    }
                    break
                }

                let delta = thinkFilter.consume(pieceText)
                if !delta.isEmpty, let onToken {
                    visibleStreamed += delta
                    await LlamaEngineCallbackScope.$activeGenerationID.withValue(generationID) {
                        await onToken(delta)
                    }
                }
            }

            if let abortReason = activeAbortReason() {
                finishReason = mapAbortReasonToFinishReason(abortReason)
                break
            }
            guard Int(currentPos) + nBatch < nCtx else {
                finishReason = .contextLimit
                break
            }

            llama_batch_ext_clear(decodeBatch)
            let idx = llama_batch_ext_add_token(decodeBatch, 0, nextToken)
            guard idx >= 0 else { throw LocalLLMError.decodingFailed(-97) }
            var pos = llama_pos(currentPos)
            _ = llama_batch_ext_set_pos(decodeBatch, idx, &pos)
            _ = llama_batch_ext_set_output_logits(decodeBatch, idx, true)

            let rc = llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, decodeBatch)
            if rc == 2 {
                finishReason = mapAbortReasonToFinishReason(abortSignal.reason)
                break
            } else if rc != 0 {
                finishReason = .nativeFailure(rc)
                break
            }
            currentPos += 1
        }

        if !utf8Pending.isEmpty && activeAbortReason() == nil {
            let tail = String(decoding: utf8Pending, as: UTF8.self)
            rawGenerated += tail
            let delta = thinkFilter.consume(tail)
            if !delta.isEmpty, let onToken {
                visibleStreamed += delta
                await LlamaEngineCallbackScope.$activeGenerationID.withValue(generationID) {
                    await onToken(delta)
                }
            }
        }

        let decodeEnd = DispatchTime.now().uptimeNanoseconds
        let abortAfter = activeAbortReason()
        let wasAborted = abortAfter != nil || unloadRequested

        if wasAborted {
            clearPrefixCacheLocked()
            if let abortAfter {
                finishReason = mapAbortReasonToFinishReason(abortAfter)
            }
        } else {
            cachedPromptTokens = promptTokens + generatedTokens
            cachedPrefixIdentity = config.prefixCacheIdentity
        }

        let promptEvalTokens = max(1, promptTokens.count - commonPrefix)
        let promptNs = max(1, prefillEnd - prefillStart)
        let decodeNs = max(1, decodeEnd - decodeStart)
        let ttftNs = max(promptNs, (firstTokenNs ?? decodeEnd) - prefillStart)

        let promptTPS = Double(promptEvalTokens) / (Double(promptNs) / 1_000_000_000.0)
        let decodeTPS = Double(generatedTokens.count) / (Double(decodeNs) / 1_000_000_000.0)
        let cleanedRaw = stripStopSequences(rawGenerated, stopSequences: config.stopSequences)
        let finalVisible = thinkFilter.stripCompletedThinking(from: cleanedRaw).trimmingCharacters(in: .whitespacesAndNewlines)

        let snapEnd = AIRuntimeMonitor.captureSnapshot()
        sampledPeakFootprintMB = max(sampledPeakFootprintMB, snapEnd.footprintMB)
        minAvailableMB = min(minAvailableMB, snapEnd.availableProcMemoryMB)

        let metrics = LLMGenerationMetrics(
            modelID: loadedConfig.modelID,
            backendDescription: "llama.cpp \(LlamaRuntimeMetadata.pinnedTag)",
            promptTokenCount: promptTokens.count,
            generatedTokenCount: generatedTokens.count,
            contextCapacity: Int32(nCtx),
            requestedContextCapacity: loadedConfig.requestedContextLength,
            loadTimeMs: lastLoadTimeMs,
            promptEvalMs: Int(promptNs / 1_000_000),
            generationMs: Int(decodeNs / 1_000_000),
            timeToFirstTokenMs: Int(ttftNs / 1_000_000),
            promptTokensPerSecond: (promptTPS * 10).rounded() / 10,
            decodeTokensPerSecond: (decodeTPS * 10).rounded() / 10,
            peakFootprintMB: sampledPeakFootprintMB,
            minAvailableMemoryMB: minAvailableMB,
            reusedPrefixTokens: commonPrefix,
            contextRebuildCount: contextRebuildCount,
            kvCachePrecision: effectiveCachePrecision,
            requestedMetal: requestedUseMetal,
            usedMetal: activeUseMetal,
            backendFallbackReason: activeBackendFallbackReason,
            contextDowngradeReason: activeContextDowngradeReason,
            wasCancelled: wasAborted
        )

        return LLMGenerationResult(
            text: finalVisible,
            rawText: cleanedRaw,
            metrics: metrics,
            finishReason: finishReason
        )
    }

    private func activeAbortReason() -> LlamaAbortReason? {
        if abortSignal.isAborted {
            return abortSignal.reason
        }
        if Task.isCancelled {
            return .userOrSystemCancel
        }
        return nil
    }

    private func pendingAbortError() -> LocalLLMError? {
        guard let reason = activeAbortReason() else { return nil }
        switch reason {
        case .thermalCritical: return .thermalProtectionStop
        case .memoryPressure: return .memoryPressureStop
        case .authorizationRevoked: return .authorizationRevoked
        case .userOrSystemCancel, .none: return .cancelled
        }
    }

    private func mapAbortReasonToFinishReason(_ reason: LlamaAbortReason) -> LLMFinishReason {
        switch reason {
        case .thermalCritical: return .thermalProtection
        case .memoryPressure: return .memoryPressure
        case .userOrSystemCancel, .authorizationRevoked, .none: return .cancelled
        }
    }

    // MARK: - Private Prompt & Memory Helpers

    private func renderPrompt(messages: [LLMChatMessage], model: OpaquePointer, enableQwenThinking: Bool) -> String {
        let tmplPtr = llama_model_chat_template(model, nil)
        let tmplString = tmplPtr.map { String(cString: $0) } ?? ""

        if tmplString.contains("<|im_start|>") || tmplString.isEmpty {
            var rendered = ""
            for msg in messages {
                rendered += "<|im_start|>\(msg.role.rawValue)\n\(msg.content)<|im_end|>\n"
            }
            rendered += "<|im_start|>assistant\n"
            if tmplString.contains("<think>") && !enableQwenThinking {
                rendered += "<think>\n\n</think>\n\n"
            }
            return rendered
        }

        return applyNativeTemplate(messages: messages, templatePtr: tmplPtr)
    }

    private func applyNativeTemplate(messages: [LLMChatMessage], templatePtr: UnsafePointer<CChar>?) -> String {
        var cRoles: [UnsafeMutablePointer<CChar>] = []
        var cContents: [UnsafeMutablePointer<CChar>] = []
        var chatMessages: [llama_chat_message] = []

        defer {
            cRoles.forEach { free($0) }
            cContents.forEach { free($0) }
        }

        for msg in messages {
            guard let rPtr = strdup(msg.role.rawValue), let cPtr = strdup(msg.content) else {
                continue
            }
            cRoles.append(rPtr)
            cContents.append(cPtr)
            chatMessages.append(llama_chat_message(role: rPtr, content: cPtr))
        }

        let estimated = max(4096, messages.reduce(0) { $0 + $1.content.utf8.count } * 3 + 512)
        var buffer = [CChar](repeating: 0, count: estimated)
        let requiredLen = chatMessages.withUnsafeBufferPointer { bufPtr in
            llama_chat_apply_template(templatePtr, bufPtr.baseAddress, bufPtr.count, true, &buffer, Int32(buffer.count))
        }

        if requiredLen > Int32(buffer.count) {
            buffer = [CChar](repeating: 0, count: Int(requiredLen) + 64)
            _ = chatMessages.withUnsafeBufferPointer { bufPtr in
                llama_chat_apply_template(templatePtr, bufPtr.baseAddress, bufPtr.count, true, &buffer, Int32(buffer.count))
            }
        } else if requiredLen < 0 {
            var fallback = ""
            for msg in messages {
                fallback += "<|im_start|>\(msg.role.rawValue)\n\(msg.content)<|im_end|>\n"
            }
            return fallback + "<|im_start|>assistant\n"
        }

        return String(cString: buffer)
    }

    private func tokenize(prompt: String, vocab: OpaquePointer) throws -> [llama_token] {
        let utf8Count = prompt.utf8.count
        var capacity = Int32(max(64, utf8Count + 16))
        var tokens = [llama_token](repeating: 0, count: Int(capacity))

        let actualCount = prompt.withCString { cPrompt in
            llama_tokenize(vocab, cPrompt, Int32(utf8Count), &tokens, capacity, true, true)
        }

        if actualCount < 0 {
            capacity = -actualCount + 8
            tokens = [llama_token](repeating: 0, count: Int(capacity))
            let retryCount = prompt.withCString { cPrompt in
                llama_tokenize(vocab, cPrompt, Int32(utf8Count), &tokens, capacity, true, true)
            }
            guard retryCount >= 0 else {
                throw LocalLLMError.tokenizationFailed
            }
            return Array(tokens.prefix(Int(retryCount)))
        }

        return Array(tokens.prefix(Int(actualCount)))
    }

    /// Reuses cached KV/recurrent state ONLY when identity matches and native rollback succeeds cleanly.
    private func prepareMemoryPrefix(
        ctx: OpaquePointer,
        model: OpaquePointer,
        promptTokens: [llama_token],
        prefixIdentity: AIPrefixCacheIdentity?
    ) -> Int {
        guard let memory = llama_get_memory(ctx) else {
            return 0
        }

        // Cross-conversation, permission/authorization change, model switch, or context/cache changes
        // MUST invalidate prior native memory state completely.
        if let prefixIdentity, let cachedIdentity = cachedPrefixIdentity, cachedIdentity != prefixIdentity {
            llama_memory_clear(memory, true)
            clearPrefixCacheLocked()
            contextRebuildCount += 1
            return 0
        }

        var shared = 0
        let limit = min(cachedPromptTokens.count, max(0, promptTokens.count - 1))
        while shared < limit && cachedPromptTokens[shared] == promptTokens[shared] {
            shared += 1
        }

        guard shared > 0 else {
            llama_memory_clear(memory, true)
            clearPrefixCacheLocked()
            if !cachedPromptTokens.isEmpty { contextRebuildCount += 1 }
            return 0
        }

        // Fast exact append: all cached tokens are an exact prefix of the new prompt.
        if shared == cachedPromptTokens.count {
            return shared
        }

        // For hybrid / recurrent architectures (Qwen 3.5 Gated DeltaNet), `llama_memory_seq_rm`
        // only succeeds when `n_rs_seq > 0` holds a recurrent state checkpoint at `shared - 1`.
        // Otherwise `llama_memory_seq_rm` returns false and we safely clear and rebuild cleanly.
        let isHybridOrRecurrent = llama_model_is_hybrid(model) || llama_model_is_recurrent(model)
        if llama_memory_seq_rm(memory, 0, llama_pos(shared), -1) {
            return shared
        } else {
            if isHybridOrRecurrent {
                LlamaTechnicalLogSink.shared.append("Hybrid state rollback unavailable at token \(shared); rebuilding compact context.")
            }
            llama_memory_clear(memory, true)
            clearPrefixCacheLocked()
            contextRebuildCount += 1
            return 0
        }
    }

    private func prefill(ctx: OpaquePointer, tokens: [llama_token], startOffset: Int, batchLimit: Int) throws {
        let total = tokens.count
        guard startOffset < total else { return }

        guard let batch = llama_batch_ext_init(ctx) else {
            throw LocalLLMError.decodingFailed(-98)
        }
        defer { llama_batch_ext_free(batch) }

        let chunkSize = max(32, batchLimit)
        var cursor = startOffset
        while cursor < total {
            if let abortErr = pendingAbortError() {
                throw abortErr
            }
            let end = min(cursor + chunkSize, total)
            llama_batch_ext_clear(batch)

            for posIdx in cursor..<end {
                let batchIdx = llama_batch_ext_add_token(batch, 0, tokens[posIdx])
                guard batchIdx >= 0 else {
                    throw LocalLLMError.decodingFailed(-97)
                }
                var pos = llama_pos(posIdx)
                _ = llama_batch_ext_set_pos(batch, batchIdx, &pos)
                let isLastTokenOverall = (posIdx == total - 1)
                _ = llama_batch_ext_set_output_logits(batch, batchIdx, isLastTokenOverall)
            }

            let rc = llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch)
            if rc == 2 {
                throw pendingAbortError() ?? .cancelled
            } else if rc != 0 {
                throw LocalLLMError.decodingFailed(rc)
            }
            cursor = end
        }
    }

    private func buildSampler(vocab: OpaquePointer, config: LLMGenerationConfig) throws -> UnsafeMutablePointer<llama_sampler> {
        let sparams = llama_sampler_chain_default_params()
        guard let chain = llama_sampler_chain_init(sparams) else {
            throw LocalLLMError.decodingFailed(-96)
        }

        if let grammar = config.gbnfGrammar, !grammar.isEmpty {
            let grammarSampler = grammar.withCString { gPtr in
                config.grammarRoot.withCString { rPtr in
                    llama_sampler_init_grammar(vocab, gPtr, rPtr)
                }
            }
            guard let grammarSampler else {
                llama_sampler_free(chain)
                throw LocalLLMError.grammarCompilationFailed
            }
            llama_sampler_chain_add(chain, grammarSampler)
        }

        let nVocab = llama_vocab_n_tokens(vocab)
        let s = config.sampling
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(nVocab, s.repeatLastN, s.repeatPenalty, 0.0, 0.0))
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(s.topK))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(s.topP, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_min_p(s.minP, 1))

        if s.temperature <= 0.01 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_temp(s.temperature))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(s.seed))
        }
        return chain
    }

    private func tokenToBytes(vocab: OpaquePointer, token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 128)
        let len = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if len < 0 {
            let needed = Int(-len) + 4
            buffer = [CChar](repeating: 0, count: needed)
            let len2 = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            guard len2 > 0 else { return [] }
            return buffer.prefix(Int(len2)).map { UInt8(bitPattern: $0) }
        }
        guard len > 0 else { return [] }
        return buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }
    }

    private func flushValidUTF8(_ pending: inout [UInt8]) -> String {
        guard !pending.isEmpty else { return "" }
        var splitIndex = pending.count
        var scan = pending.count - 1
        let floorIdx = max(0, pending.count - 4)
        while scan >= floorIdx {
            let byte = pending[scan]
            if byte < 0x80 {
                break
            } else if byte >= 0xC0 {
                let expectedLength: Int
                if byte & 0xE0 == 0xC0 { expectedLength = 2 }
                else if byte & 0xF0 == 0xE0 { expectedLength = 3 }
                else if byte & 0xF8 == 0xF0 { expectedLength = 4 }
                else { expectedLength = 1 }
                if pending.count - scan < expectedLength {
                    splitIndex = scan
                }
                break
            }
            scan -= 1
        }
        guard splitIndex > 0 else { return "" }
        let ready = Array(pending.prefix(splitIndex))
        pending.removeFirst(splitIndex)
        return String(decoding: ready, as: UTF8.self)
    }

    private func matchesStopSequence(_ text: String, stopSequences: [String]) -> Bool {
        for stop in stopSequences where !stop.isEmpty {
            if text.hasSuffix(stop) || text.contains(stop) {
                return true
            }
        }
        return false
    }

    private func stripStopSequences(_ text: String, stopSequences: [String]) -> String {
        var result = text
        for stop in stopSequences where !stop.isEmpty {
            if let range = result.range(of: stop) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result
    }
}

nonisolated private struct ThinkingTagStreamFilter {
    let stripThinking: Bool
    private var insideThinking = false
    private var buffer = ""

    init(stripThinking: Bool) {
        self.stripThinking = stripThinking
    }

    mutating func consume(_ chunk: String) -> String {
        guard stripThinking else { return chunk }
        buffer += chunk
        var output = ""

        while !buffer.isEmpty {
            if insideThinking {
                if let endRange = buffer.range(of: "</think>") {
                    buffer = String(buffer[endRange.upperBound...])
                    insideThinking = false
                } else {
                    if buffer.count > 16 {
                        buffer = String(buffer.suffix(12))
                    }
                    break
                }
            } else {
                if let startRange = buffer.range(of: "<think>") {
                    output += String(buffer[..<startRange.lowerBound])
                    buffer = String(buffer[startRange.upperBound...])
                    insideThinking = true
                } else {
                    let safeCount = max(0, buffer.count - 7)
                    if safeCount > 0 {
                        let idx = buffer.index(buffer.startIndex, offsetBy: safeCount)
                        output += String(buffer[..<idx])
                        buffer = String(buffer[idx...])
                    }
                    break
                }
            }
        }
        return output
    }

    mutating func finalizeAndFlushRemainder(fullCleanRaw: String, alreadyVisible: String) -> String {
        guard stripThinking else { return buffer }
        if !insideThinking && !buffer.isEmpty {
            let tail = buffer
            buffer = ""
            return tail
        }
        return ""
    }

    func stripCompletedThinking(from text: String) -> String {
        guard stripThinking else { return text }
        var output = text
        while let start = output.range(of: "<think>") {
            if let end = output.range(of: "</think>", range: start.upperBound..<output.endIndex) {
                output.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                output.removeSubrange(start.lowerBound..<output.endIndex)
            }
        }
        return output.replacingOccurrences(of: "</think>", with: "")
    }
}
