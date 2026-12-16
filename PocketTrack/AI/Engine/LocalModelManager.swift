//
//  LocalModelManager.swift
//  PocketTrack
//
//  Manages local GGUF AI model installation, checked validation, SHA-256 verification,
//  isolated AI Lab paths, adaptive context allocation, idle unloading, thermal/memory/background
//  enforcement, and progressive device calibration.
//

import CryptoKit
import Foundation
import Observation

nonisolated enum ModelDownloadState: Equatable, Sendable {
    case idle
    case downloading(modelID: String, fractionCompleted: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(modelID: String)
    case failed(modelID: String, message: String)

    var activeModelID: String? {
        switch self {
        case .downloading(let id, _, _, _), .verifying(let id):
            return id
        case .idle, .failed:
            return nil
        }
    }
}

nonisolated enum LocalModelManagerError: LocalizedError, Equatable, Sendable {
    case insufficientDiskSpace(requiredMB: Int, availableMB: Int)
    case invalidDownloadURL
    case downloadCancelled
    case checksumMismatch(expected: String, actual: String)
    case duplicateModelName(String)
    case modelNotInstalled
    case storageUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .insufficientDiskSpace(let requiredMB, let availableMB):
            return "Not enough free storage (needs ~\(requiredMB) MB including safety headroom, only ~\(availableMB) MB available)."
        case .invalidDownloadURL:
            return "This model does not have a verified download URL configured. Import a GGUF file manually instead."
        case .downloadCancelled:
            return "Model download cancelled."
        case .checksumMismatch:
            return "Downloaded GGUF file failed SHA-256 verification and was discarded."
        case .duplicateModelName(let name):
            return "A model named '\(name)' is already installed."
        case .modelNotInstalled:
            return "The selected AI model is not installed on this device."
        case .storageUnavailable(let detail):
            return "AI model storage error: \(detail)"
        }
    }
}

@Observable
@MainActor
final class LocalModelManager: NSObject {
    static let shared = LocalModelManager()

    private(set) var installedModels: [InstalledModelRecord] = []
    private(set) var calibrations: [AICalibrationRecord] = []
    private(set) var activeModelID: String?
    private(set) var resourceProfile: AIResourceProfile = .balanced
    private(set) var effectiveProfile: AIResourceProfile = .balanced
    private(set) var preferredCachePrecision: AIKVCachePrecision = .q8_0
    private(set) var preferCPUBackend: Bool = false
    private(set) var downloadState: ModelDownloadState = .idle
    private(set) var lastErrorMessage: String?
    private(set) var activeAllocationNote: String?

    let engine: any LocalLLMEngine
    private let baseDirectoryURL: URL
    private let modelsDirectoryURL: URL
    private let configDirectoryURL: URL
    private let registerLifecycleObservers: Bool

    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadDescriptor: AIModelDescriptor?
    private var urlSession: URLSession?
    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var idleUnloadTask: Task<Void, Never>?
    private var lastContextOrBackendDowngradeAt: Date = .distantPast

    init(
        engine: (any LocalLLMEngine)? = nil,
        baseDirectoryURL: URL? = nil,
        registerLifecycleObservers: Bool? = nil
    ) {
        self.engine = engine ?? LlamaCppEngine()
        let root = baseDirectoryURL ?? Self.defaultBaseDirectoryURL()
        self.baseDirectoryURL = root
        self.modelsDirectoryURL = root.appendingPathComponent("Models", isDirectory: true)
        self.configDirectoryURL = root.appendingPathComponent("Config", isDirectory: true)
        self.registerLifecycleObservers = registerLifecycleObservers ?? (baseDirectoryURL == nil)
        super.init()
        ensureDirectories()
        loadPersistedState()
        if self.registerLifecycleObservers {
            attachRuntimeLifecycleHandlers()
        }
    }

    nonisolated static func defaultBaseDirectoryURL() -> URL {
        AppRuntimeIdentity.applicationSupportBaseURL()
            .appendingPathComponent("PocketTrackAI", isDirectory: true)
    }

    var activeModel: InstalledModelRecord? {
        if let activeModelID, let match = installedModels.first(where: { $0.id == activeModelID }) {
            return match
        }
        return installedModels.first
    }

    func modelFileURL(for record: InstalledModelRecord) -> URL {
        modelsDirectoryURL.appendingPathComponent(record.fileName, isDirectory: false)
    }

    func installedRecord(forDescriptorID descriptorID: String) -> InstalledModelRecord? {
        installedModels.first { $0.descriptorID == descriptorID || $0.id == descriptorID }
    }

    func latestCalibration(for modelID: String) -> AICalibrationRecord? {
        let device = AIRuntimeMonitor.currentDeviceIdentifier
        return calibrations
            .filter { $0.modelID == modelID && $0.deviceIdentifier == device }
            .sorted { $0.measuredAt > $1.measuredAt }
            .first
    }

    func suitability(for descriptor: AIModelDescriptor) -> AIHardwareSuitability {
        if let cal = latestCalibration(for: descriptor.id) {
            return cal.passedSafetyThreshold ? .calibratedSafe : .calibratedCaution
        }
        return descriptor.initialSuitability
    }

    func totalInstalledStorageBytes() -> Int64 {
        installedModels.reduce(0) { $0 + $1.fileSizeBytes }
    }

    func freeDiskSpaceMB() -> Int {
        guard let values = try? baseDirectoryURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else {
            return 0
        }
        return Int(bytes / (1024 * 1024))
    }

    func setResourceProfile(_ profile: AIResourceProfile) {
        guard resourceProfile != profile else { return }
        resourceProfile = profile
        saveSettings()
        Task {
            await engine.invalidatePrefixCache(reason: "resource_profile_changed")
        }
    }

    func setPreferredCachePrecision(_ precision: AIKVCachePrecision) {
        guard preferredCachePrecision != precision else { return }
        preferredCachePrecision = precision
        saveSettings()
        Task {
            await engine.invalidatePrefixCache(reason: "cache_precision_changed")
        }
    }

    func setPreferCPUBackend(_ preferCPU: Bool) {
        guard preferCPUBackend != preferCPU else { return }
        preferCPUBackend = preferCPU
        saveSettings()
        AIRuntimeMonitor.shared.recordConfigurationTransitions(
            fallbackReason: preferCPU ? .userSelectedCPU : .none,
            downgradeReason: .none,
            previousConfig: preferCPU ? "Metal" : "CPU",
            newConfig: preferCPU ? "CPU" : "Metal"
        )
    }

    func selectActiveModel(_ modelID: String) async {
        guard installedModels.contains(where: { $0.id == modelID }) else { return }
        if activeModelID != modelID {
            await unloadCurrentModel()
        }
        activeModelID = modelID
        saveSettings()
    }

    func prepareActiveModelForInference(
        requestedContextOverride: Int32? = nil,
        useMetalOverride: Bool? = nil,
        cachePrecisionOverride: AIKVCachePrecision? = nil,
        threadCountOverride: Int32? = nil,
        runtimeSnapshotOverride: AIRuntimeSnapshot? = nil,
        isCalibrationRetry: Bool = false
    ) async throws -> InstalledModelRecord {
        cancelIdleUnloadTimer()

        guard let record = activeModel else {
            throw LocalLLMError.noModelLoaded
        }
        let fileURL = modelFileURL(for: record)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw LocalLLMError.modelFileMissing
        }

        let snapshot = runtimeSnapshotOverride ?? AIRuntimeMonitor.shared.refreshSnapshot()
        if snapshot.isCriticallyHot || (isCalibrationRetry && snapshot.isThermallyConstrained) {
            await unloadCurrentModel()
            AIRuntimeMonitor.shared.recordEvent(
                kind: .thermalPolicy,
                summary: "Blocked inference start because thermal state is Critical."
            )
            throw LocalLLMError.thermalProtectionStop
        }

        let requestedMetal = useMetalOverride ?? (!preferCPUBackend && resourceProfile.useMetalByDefault)
        let resolvedPrecision = cachePrecisionOverride ?? preferredCachePrecision
        let targetProfileCtx = requestedContextOverride ?? resourceProfile.targetContextLength(for: record.family)
        let currentDiag = await engine.diagnostics()

        // 1. Retain already-loaded session cleanly across turns without double-counting mapped weights or triggering
        //    spurious Metal->CPU or 8K->2K reloads on transient memory/thermal fluctuations (P7.1-01 & P7.1-02).
        let isSameModelLoaded = currentDiag.isLoaded && currentDiag.loadedModelID == record.id
        let matchesCacheRequest = currentDiag.requestedCachePrecision == resolvedPrecision
        let matchesUserBackend = (useMetalOverride == nil || currentDiag.usingMetal == requestedMetal)
            && (!preferCPUBackend || !currentDiag.usingMetal)
        let matchesExplicitCtx = (requestedContextOverride == nil || currentDiag.activeContextLength == requestedContextOverride)

        if isSameModelLoaded && matchesCacheRequest && matchesUserBackend && matchesExplicitCtx {
            let recentWarning = AIRuntimeMonitor.shared.lastMemoryWarningDate.map { Date().timeIntervalSince($0) < 30 } ?? false
            let retainedCheck = AIRuntimeMonitor.assessRetainedContext(snapshot: snapshot, recentMemoryWarning: recentWarning)
            if retainedCheck.isSafeToLoad {
                // Keep currently validated backend & context stable (apply 45s hysteresis before upgrading after a downgrade).
                let withinHysteresis = Date().timeIntervalSince(lastContextOrBackendDowngradeAt) < 45
                let backendIsOptimalOrFallback = currentDiag.usingMetal || !requestedMetal || withinHysteresis || currentDiag.backendFallbackReason != .none
                if backendIsOptimalOrFallback {
                    scheduleIdleUnloadTimer()
                    return record
                }
            } else if snapshot.isCriticallyHot {
                await unloadCurrentModel()
                throw LocalLLMError.thermalProtectionStop
            } else {
                // Memory genuinely dropped below safe retention threshold: unload cleanly before reallocating smaller context.
                AIRuntimeMonitor.shared.recordEvent(
                    kind: .memoryPressure,
                    summary: "Releasing loaded context (\(currentDiag.activeContextLength) tok) due to tight memory margin (~\(snapshot.availableProcMemoryMB) MB)."
                )
                await engine.unloadModel()
            }
        }

        // 2. Cold load (or explicit configuration change): choose fastest safe backend & largest safe context.
        let candidates: [Int32]
        if isCalibrationRetry, let requestedContextOverride {
            candidates = [requestedContextOverride]
        } else {
            candidates = adaptiveContextCandidates(
                for: record,
                snapshot: snapshot,
                requestedOverride: requestedContextOverride
            )
        }

        var backendAttempts: [(useMetal: Bool, reason: AIBackendFallbackReason)] = []
        if let useMetalOverride {
            backendAttempts.append((useMetalOverride, useMetalOverride ? .none : .userSelectedCPU))
        } else if preferCPUBackend {
            backendAttempts.append((false, .userSelectedCPU))
        } else if resourceProfile.useMetalByDefault {
            backendAttempts.append((true, .none))
            backendAttempts.append((false, .nativeAllocationFailed))
        } else {
            backendAttempts.append((false, .userSelectedCPU))
        }

        var lastBlockReason: String?
        var lastError: Error?
        var metalAttemptFailedInit = false
        var nativeAllocationStepDownOccurred = false

        for backendAttempt in backendAttempts {
            let wantMetal = backendAttempt.useMetal
            let resolvedFallbackReason: AIBackendFallbackReason = (!wantMetal && metalAttemptFailedInit)
                ? .metalInitFailed
                : backendAttempt.reason
            for candidateCtx in candidates {
                let calibration = isCalibrationRetry ? nil : calibrations
                    .filter {
                        $0.modelID == (record.descriptorID ?? record.id)
                            && $0.deviceIdentifier == AIRuntimeMonitor.currentDeviceIdentifier
                            && $0.useMetal == wantMetal && $0.kvCachePrecision == resolvedPrecision
                            && $0.contextLength <= candidateCtx
                    }
                    .max {
                        if $0.contextLength != $1.contextLength {
                            return $0.contextLength < $1.contextLength
                        }
                        return $0.measuredAt < $1.measuredAt
                    }
                let assessment = AIRuntimeMonitor.assessModelLoad(
                    fileSizeBytes: record.fileSizeBytes,
                    contextLength: candidateCtx,
                    useMetal: wantMetal,
                    architecture: record.architecture,
                    calibration: calibration,
                    snapshot: snapshot,
                    architectureSpec: record.resolvedArchitectureSpec,
                    cachePrecision: resolvedPrecision
                )

                guard assessment.isSafeToLoad else {
                    lastBlockReason = assessment.reason
                    continue
                }

                let downgradeReason: AIContextDowngradeReason
                if resourceProfile == .batterySaver && requestedContextOverride == nil {
                    downgradeReason = .userProfileBatterySaver
                } else if candidateCtx < targetProfileCtx {
                    if nativeAllocationStepDownOccurred {
                        downgradeReason = .nativeAllocationFailed
                    } else if let cal = calibration, !cal.passedSafetyThreshold, cal.contextLength <= targetProfileCtx {
                        downgradeReason = .calibrationRestriction
                    } else {
                        downgradeReason = .memoryBudgetExceeded
                    }
                } else {
                    downgradeReason = .none
                }

                let loadConfig = LLMLoadConfiguration(
                    modelID: record.id,
                    fileURL: fileURL,
                    contextLength: candidateCtx,
                    requestedContextLength: targetProfileCtx,
                    batchSize: resourceProfile.batchSize,
                    physicalBatchSize: resourceProfile.physicalBatchSize,
                    requestedMetal: requestedMetal,
                    useMetal: wantMetal,
                    kvCachePrecision: resolvedPrecision,
                    threadCountOverride: threadCountOverride ?? resourceProfile.preferredThreadLimit,
                    enableRecurrentStateSnapshots: true,
                    architectureHint: record.architecture,
                    fallbackReason: resolvedFallbackReason,
                    downgradeReason: downgradeReason
                )

                do {
                    try await engine.loadModel(loadConfig)
                    _ = AIRuntimeMonitor.shared.refreshSnapshot()
                    let postDiag = await engine.diagnostics()

                    self.effectiveProfile = effectiveProfileForContext(postDiag.activeContextLength, family: record.family)
                    if postDiag.activeContextLength < targetProfileCtx || postDiag.backendFallbackReason != .none {
                        lastContextOrBackendDowngradeAt = .now
                        AIRuntimeMonitor.shared.recordConfigurationTransitions(
                            fallbackReason: postDiag.backendFallbackReason,
                            downgradeReason: downgradeReason,
                            previousConfig: "\(requestedMetal ? "Metal" : "CPU")/\(targetProfileCtx)",
                            newConfig: "\(postDiag.usingMetal ? "Metal" : "CPU")/\(postDiag.activeContextLength)"
                        )
                    } else {
                        AIRuntimeMonitor.shared.recordConfigurationTransitions(
                            fallbackReason: .none,
                            downgradeReason: .none
                        )
                    }

                    if postDiag.activeContextLength < targetProfileCtx {
                        activeAllocationNote = "Adapted context safely to \(postDiag.activeContextLength) tokens (\(downgradeReason.displayTitle))."
                    } else {
                        activeAllocationNote = nil
                    }
                    scheduleIdleUnloadTimer()
                    return record
                } catch {
                    lastError = error
                    if case LocalLLMError.contextCreationFailed = error {
                        nativeAllocationStepDownOccurred = true
                        AIRuntimeMonitor.shared.recordEvent(
                            kind: .contextResized,
                            summary: "Native context allocation failed at \(candidateCtx) tokens (\(wantMetal ? "Metal" : "CPU")); stepping down safely."
                        )
                        continue
                    }
                    if wantMetal {
                        metalAttemptFailedInit = true
                        AIRuntimeMonitor.shared.recordEvent(
                            kind: .backendChanged,
                            summary: "Metal initialization failed at \(candidateCtx) tokens; trying CPU fallback preserving context."
                        )
                        break
                    }
                    throw error
                }
            }
        }

        if let lastError {
            throw lastError
        }
        throw LocalLLMError.resourceGuardBlocked(
            lastBlockReason ?? "Insufficient memory or thermal headroom to load \(record.displayName)."
        )
    }

    private func effectiveProfileForContext(_ ctx: Int32, family: AIModelFamily) -> AIResourceProfile {
        if ctx <= 2048 { return .batterySaver }
        if ctx >= 32768 { return .experimental }
        if ctx >= 16384 && family == .qwen35 { return .extendedConversation }
        if ctx == 8192 && family != .qwen35 { return .extendedConversation }
        return resourceProfile == .maximumIntelligence ? .maximumIntelligence : .balanced
    }

    func markInferenceActivityCompleted() {
        scheduleIdleUnloadTimer()
    }

    func unloadCurrentModel() async {
        cancelIdleUnloadTimer()
        await engine.unloadModel()
        _ = AIRuntimeMonitor.shared.refreshSnapshot()
    }

    func handlePrivacyOrLockRevocation() async {
        cancelIdleUnloadTimer()
        await engine.cancelActiveGeneration()
        await engine.invalidatePrefixCache(reason: "authorization_revoked")
        await engine.unloadModel()
    }

    private func scheduleIdleUnloadTimer() {
        cancelIdleUnloadTimer()
        guard registerLifecycleObservers else { return }
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled, let self else { return }
            let diag = await self.engine.diagnostics()
            if diag.isLoaded && diag.lifecycleState == .ready {
                await self.unloadCurrentModel()
            }
        }
    }

    private func cancelIdleUnloadTimer() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func attachRuntimeLifecycleHandlers() {
        AIRuntimeMonitor.shared.setMemoryWarningHandler { [weak self] in
            Task { @MainActor in
                await self?.unloadCurrentModel()
            }
        }
        AIRuntimeMonitor.shared.setThermalEscalationHandler { [weak self] snap in
            Task { @MainActor in
                guard snap.isCriticallyHot else { return }
                await self?.unloadCurrentModel()
            }
        }
        AIRuntimeMonitor.shared.setBackgroundHandler { [weak self] in
            Task { @MainActor in
                await self?.unloadCurrentModel()
            }
        }
    }

    // MARK: - Explicit Download (User Initiated Only)

    func downloadModel(_ descriptor: AIModelDescriptor) async throws {
        lastErrorMessage = nil
        guard let remoteURL = descriptor.downloadURL else {
            throw LocalModelManagerError.invalidDownloadURL
        }
        guard downloadState.activeModelID == nil else {
            return
        }

        let requiredMB = Int(descriptor.expectedByteSize / (1024 * 1024)) + 512
        let availableMB = freeDiskSpaceMB()
        if availableMB > 0 && availableMB < requiredMB {
            let err = LocalModelManagerError.insufficientDiskSpace(requiredMB: requiredMB, availableMB: availableMB)
            downloadState = .failed(modelID: descriptor.id, message: err.localizedDescription)
            throw err
        }

        ensureDirectories()
        activeDownloadDescriptor = descriptor
        downloadState = .downloading(
            modelID: descriptor.id,
            fractionCompleted: 0,
            receivedBytes: 0,
            totalBytes: descriptor.expectedByteSize
        )

        do {
            let downloadedTempURL = try await performURLSessionDownload(from: remoteURL)
            downloadState = .verifying(modelID: descriptor.id)
            defer { try? FileManager.default.removeItem(at: downloadedTempURL) }

            let record = try await installVerifiedFile(
                at: downloadedTempURL,
                targetFileName: descriptor.defaultFileName,
                descriptor: descriptor,
                sourceKind: .catalogDownload,
                enforceMinSize: true
            )

            upsertInstalledRecord(record)
            if activeModelID == nil {
                activeModelID = record.id
                saveSettings()
            }
            downloadState = .idle
        } catch {
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                downloadState = .idle
                throw LocalModelManagerError.downloadCancelled
            }
            downloadState = .failed(modelID: descriptor.id, message: error.localizedDescription)
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    func cancelActiveDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadDescriptor = nil
        downloadState = .idle
    }

    // MARK: - Native Files Import & Removal

    func importModel(from sourceURL: URL, enforceMinimumSize: Bool = true) async throws -> InstalledModelRecord {
        lastErrorMessage = nil
        ensureDirectories()

        let needsScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if needsScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let descriptor = AIModelCatalog.matchingFileName(sourceURL.lastPathComponent)
        let record = try await installVerifiedFile(
            at: sourceURL,
            targetFileName: sanitizedFileName(sourceURL.lastPathComponent),
            descriptor: descriptor,
            sourceKind: .filesImport,
            enforceMinSize: enforceMinimumSize
        )

        upsertInstalledRecord(record)
        if activeModelID == nil {
            activeModelID = record.id
            saveSettings()
        }
        return record
    }

    func deleteModel(_ modelID: String) async throws {
        guard let idx = installedModels.firstIndex(where: { $0.id == modelID }) else {
            throw LocalModelManagerError.modelNotInstalled
        }
        let record = installedModels[idx]
        if await engine.loadedModelID() == record.id {
            await unloadCurrentModel()
        }
        let fileURL = modelFileURL(for: record)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        installedModels.remove(at: idx)
        if activeModelID == modelID {
            activeModelID = installedModels.first?.id
        }
        saveSettings()
    }

    // MARK: - Progressive Device Calibration

    func runDeviceCalibration(
        for modelID: String,
        useMetalOverride: Bool? = nil,
        targetContexts: [Int32]? = nil
    ) async throws -> AICalibrationRecord {
        guard let record = installedModels.first(where: { $0.id == modelID }) else {
            throw LocalModelManagerError.modelNotInstalled
        }

        await selectActiveModel(record.id)
        await unloadCurrentModel()

        let stages = targetContexts ?? (record.family == .qwen35 ? [2048, 4096, 8192] : [2048, 4096])
        var bestRecord: AICalibrationRecord?

        for ctxTarget in stages {
            let preSnap = AIRuntimeMonitor.shared.refreshSnapshot()
            if preSnap.isThermallyConstrained {
                break
            }
            #if !targetEnvironment(simulator)
            if preSnap.availableProcMemoryMB > 0 && preSnap.availableProcMemoryMB < 340 && bestRecord != nil {
                break
            }
            #endif

            do {
                let stageRecord = try await executeCalibrationStage(
                    record: record,
                    contextLength: ctxTarget,
                    useMetalOverride: useMetalOverride
                )
                bestRecord = stageRecord
                if !stageRecord.passedSafetyThreshold {
                    break
                }
            } catch {
                if let previous = bestRecord {
                    calibrations.removeAll { $0.modelID == previous.modelID && $0.deviceIdentifier == previous.deviceIdentifier && $0.useMetal == previous.useMetal && $0.kvCachePrecision == previous.kvCachePrecision && $0.contextLength == previous.contextLength }
                    calibrations.append(previous)
                    saveSettings()
                }
                throw error
            }
        }

        guard let finalCal = bestRecord else {
            throw LocalLLMError.resourceGuardBlocked("Unable to complete calibration within device thermal and memory limits.")
        }

        calibrations.removeAll { $0.modelID == finalCal.modelID && $0.deviceIdentifier == finalCal.deviceIdentifier && $0.useMetal == finalCal.useMetal && $0.kvCachePrecision == finalCal.kvCachePrecision && $0.contextLength == finalCal.contextLength }
        calibrations.append(finalCal)
        saveSettings()
        if !finalCal.passedSafetyThreshold {
            await unloadCurrentModel()
        }
        return finalCal
    }

    private func executeCalibrationStage(
        record: InstalledModelRecord,
        contextLength: Int32,
        useMetalOverride: Bool?
    ) async throws -> AICalibrationRecord {
        await unloadCurrentModel()

        let startLoad = DispatchTime.now().uptimeNanoseconds
        _ = try await prepareActiveModelForInference(
            requestedContextOverride: contextLength,
            useMetalOverride: useMetalOverride,
            cachePrecisionOverride: preferredCachePrecision,
            isCalibrationRetry: true
        )
        let loadSec = Double(DispatchTime.now().uptimeNanoseconds - startLoad) / 1_000_000_000.0

        var minAvailable = AIRuntimeMonitor.shared.refreshSnapshot().availableProcMemoryMB
        var peakFootprint = AIRuntimeMonitor.currentProcessFootprintMB()
        var maxThermal = ProcessInfo.processInfo.thermalState.rawValue

        let prompts: [String] = [
            "Reply with <tool_call>{\"name\": \"query_financial_summary\", \"arguments\": {\"period\": \"this_month\"}}</tool_call>",
            "In one short sentence, explain why an emergency fund helps avoid debt."
        ]

        var promptSpeedSum = 0.0
        var decodeSpeedSum = 0.0
        var toolPasses = 0
        var completedTurns = 0

        for (index, prompt) in prompts.enumerated() {
            let messages = [
                LLMChatMessage(role: .system, content: "You are an offline financial assistant."),
                LLMChatMessage(role: .user, content: prompt)
            ]
            let config = LLMGenerationConfig(
                maxTokens: 120,
                sampling: index == 0 ? .toolPlanning : .conversational,
                enableQwenThinking: false
            )
            let result = try await engine.generate(messages: messages, config: config, onToken: nil)
            completedTurns += 1
            promptSpeedSum += result.metrics.promptTokensPerSecond
            decodeSpeedSum += result.metrics.decodeTokensPerSecond
            if index == 0 && result.rawText.contains("query_financial_summary") {
                toolPasses += 1
            }

            let snap = AIRuntimeMonitor.shared.refreshSnapshot()
            minAvailable = min(minAvailable, snap.availableProcMemoryMB)
            peakFootprint = max(peakFootprint, result.metrics.peakFootprintMB)
            maxThermal = max(maxThermal, snap.thermalStateRaw)
        }

        let avgPromptTPS = (promptSpeedSum / Double(max(1, completedTurns)) * 10).rounded() / 10
        let avgDecodeTPS = (decodeSpeedSum / Double(max(1, completedTurns)) * 10).rounded() / 10
        let diag = await engine.diagnostics()

        #if targetEnvironment(simulator)
        let safetyPassed = completedTurns == prompts.count && maxThermal < ProcessInfo.ThermalState.critical.rawValue
        #else
        let safetyPassed = completedTurns == prompts.count
            && minAvailable >= 260
            && maxThermal < ProcessInfo.ThermalState.serious.rawValue
        #endif

        return AICalibrationRecord(
            id: UUID(),
            modelID: record.descriptorID ?? record.id,
            deviceIdentifier: AIRuntimeMonitor.currentDeviceIdentifier,
            measuredAt: .now,
            contextLength: diag.activeContextLength,
            useMetal: diag.usingMetal,
            kvCachePrecisionRaw: diag.effectiveCachePrecision.rawValue,
            loadDurationSeconds: (loadSec * 100).rounded() / 100,
            promptEvalTokensPerSecond: avgPromptTPS,
            decodeTokensPerSecond: avgDecodeTPS,
            peakFootprintMB: peakFootprint,
            minAvailableMemoryMB: minAvailable,
            maxThermalStateRaw: maxThermal,
            toolCallPassCount: toolPasses,
            toolCallTotalCount: 1,
            completedSustainedTurns: completedTurns,
            passedSafetyThreshold: safetyPassed,
            notes: safetyPassed
                ? "Verified \(diag.activeContextLength) ctx (\(diag.effectiveCachePrecision.shortLabel)) within memory/thermal headroom."
                : "Memory or thermal safety threshold was not met at \(diag.activeContextLength) ctx."
        )
    }

    // MARK: - Adaptive Context Policy Helpers

    func adaptiveContextCandidates(
        for record: InstalledModelRecord,
        snapshot: AIRuntimeSnapshot,
        requestedOverride: Int32? = nil
    ) -> [Int32] {
        let trainCap: Int32 = Int32(exactly: max(512, record.contextTrainLength)) ?? Int32(262_144)
        let desired = requestedOverride ?? resourceProfile.targetContextLength(for: record.family)

        var maxTarget = desired
        if let descriptor = AIModelCatalog.descriptor(forID: record.descriptorID) {
            #if !targetEnvironment(simulator)
            if snapshot.physicalMemoryMB <= 7000 && !resourceProfile.isExperimentalOptIn && requestedOverride == nil {
                let calMax = latestCalibration(for: descriptor.id).flatMap { $0.passedSafetyThreshold ? $0.contextLength : nil }
                let safeCap = max(descriptor.maxSafeContextOn6GBiPhone, calMax ?? descriptor.maxSafeContextOn6GBiPhone)
                maxTarget = min(maxTarget, safeCap)
            }
            #endif
        }

        if snapshot.isCriticallyHot || (snapshot.isThermallyConstrained && snapshot.isLowPowerModeEnabled) {
            maxTarget = min(maxTarget, 2048)
        }
        maxTarget = max(512, min(maxTarget, trainCap))

        let ladder: [Int32] = [32768, 16384, 12288, 8192, 6144, 4096, 2048]
        var candidates = [maxTarget] + ladder.filter { $0 < maxTarget && $0 <= trainCap }
        var seen = Set<Int32>()
        candidates = candidates.filter { seen.insert($0).inserted }
        return candidates
    }

    // MARK: - Private File & Verification Helpers

    private func installVerifiedFile(
        at sourceURL: URL,
        targetFileName: String,
        descriptor: AIModelDescriptor?,
        sourceKind: InstalledModelRecord.ModelSourceKind,
        enforceMinSize: Bool
    ) async throws -> InstalledModelRecord {
        let destURL = modelsDirectoryURL.appendingPathComponent(targetFileName, isDirectory: false)
        let partURL = modelsDirectoryURL.appendingPathComponent("\(UUID().uuidString).part", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: partURL) }

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if fm.fileExists(atPath: partURL.path) {
                try fm.removeItem(at: partURL)
            }
            try fm.copyItem(at: sourceURL, to: partURL)

            let metadata = try GGUFInspector.inspect(fileAt: partURL, enforceMinimumSize: enforceMinSize)
            let actualSHA256 = try Self.streamingSHA256Hex(of: partURL)

            var verifiedCatalogMatch = false
            if let expectedSHA = descriptor?.sha256Hex {
                guard actualSHA256.caseInsensitiveCompare(expectedSHA) == .orderedSame else {
                    throw LocalModelManagerError.checksumMismatch(expected: expectedSHA, actual: actualSHA256)
                }
                verifiedCatalogMatch = true
            }

            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.moveItem(at: partURL, to: destURL)
            Self.applyModelFileProtection(to: destURL)

            let id = descriptor?.id ?? "custom-\(actualSHA256.prefix(12))"
            let displayName = descriptor?.displayName ?? metadata.modelName ?? destURL.deletingPathExtension().lastPathComponent
            return InstalledModelRecord(
                id: id,
                descriptorID: descriptor?.id,
                displayName: displayName,
                fileName: targetFileName,
                fileSizeBytes: metadata.fileSizeBytes,
                sha256Hex: actualSHA256,
                sha256VerifiedAgainstCatalog: verifiedCatalogMatch,
                architecture: metadata.architecture,
                layerCount: metadata.layerCount,
                contextTrainLength: metadata.contextTrainLength,
                quantizationSummary: metadata.fileTypeName,
                hasChatTemplate: metadata.hasChatTemplate,
                architectureSpec: metadata.architectureSpec,
                installedAt: .now,
                sourceKind: sourceKind
            )
        }.value
    }

    nonisolated private static func streamingSHA256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 4 * 1024 * 1024
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func applyModelFileProtection(to url: URL) {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(resourceValues)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUnlessOpen],
            ofItemAtPath: url.path
        )
    }

    private func performURLSessionDownload(from remoteURL: URL) async throws -> URL {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.allowsExpensiveNetworkAccess = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.urlSession = session

        return try await withCheckedThrowingContinuation { continuation in
            self.downloadContinuation = continuation
            let task = session.downloadTask(with: remoteURL)
            self.activeDownloadTask = task
            task.resume()
        }
    }

    private func upsertInstalledRecord(_ record: InstalledModelRecord) {
        if let idx = installedModels.firstIndex(where: { $0.id == record.id || $0.fileName == record.fileName }) {
            installedModels[idx] = record
        } else {
            installedModels.append(record)
        }
        saveSettings()
    }

    private func sanitizedFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.replacingOccurrences(of: "/", with: "_")
        if safe.lowercased().hasSuffix(".gguf") {
            return safe
        }
        return "\(safe).gguf"
    }

    private func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: configDirectoryURL, withIntermediateDirectories: true)

        for dir in [baseDirectoryURL, modelsDirectoryURL, configDirectoryURL] {
            var mutable = dir
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? mutable.setResourceValues(rv)
        }
    }

    private var stateFileURL: URL {
        configDirectoryURL.appendingPathComponent("model_manager_state.json")
    }

    private struct PersistedState: Codable {
        var installedModels: [InstalledModelRecord]
        var calibrations: [AICalibrationRecord]
        var activeModelID: String?
        var resourceProfileRaw: String
        var preferredCachePrecisionRaw: String?
        var preferCPUBackend: Bool?
    }

    private func loadPersistedState() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        self.installedModels = decoded.installedModels.filter {
            FileManager.default.fileExists(atPath: modelFileURL(for: $0).path)
        }
        self.calibrations = decoded.calibrations
        if let active = decoded.activeModelID, self.installedModels.contains(where: { $0.id == active }) {
            self.activeModelID = active
        } else {
            self.activeModelID = self.installedModels.first?.id
        }
        self.resourceProfile = AIResourceProfile(rawValue: decoded.resourceProfileRaw) ?? .balanced
        self.effectiveProfile = self.resourceProfile
        if let rawPrecision = decoded.preferredCachePrecisionRaw,
           let parsedPrecision = AIKVCachePrecision(rawValue: rawPrecision) {
            self.preferredCachePrecision = parsedPrecision
        }
        self.preferCPUBackend = decoded.preferCPUBackend ?? false
    }

    private func saveSettings() {
        ensureDirectories()
        let payload = PersistedState(
            installedModels: installedModels,
            calibrations: calibrations,
            activeModelID: activeModelID,
            resourceProfileRaw: resourceProfile.rawValue,
            preferredCachePrecisionRaw: preferredCachePrecision.rawValue,
            preferCPUBackend: preferCPUBackend
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: stateFileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }
}

extension LocalModelManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = max(1, totalBytesExpectedToWrite)
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(total)))
        Task { @MainActor [weak self] in
            guard let self, let modelID = self.activeDownloadDescriptor?.id else { return }
            self.downloadState = .downloading(
                modelID: modelID,
                fractionCompleted: fraction,
                receivedBytes: totalBytesWritten,
                totalBytes: total
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let copyURL = FileManager.default.temporaryDirectory.appendingPathComponent("gguf-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.copyItem(at: location, to: copyURL)
            Task { @MainActor [weak self] in
                self?.downloadContinuation?.resume(returning: copyURL)
                self?.downloadContinuation = nil
                self?.activeDownloadTask = nil
                self?.activeDownloadDescriptor = nil
            }
        } catch {
            Task { @MainActor [weak self] in
                self?.downloadContinuation?.resume(throwing: error)
                self?.downloadContinuation = nil
                self?.activeDownloadTask = nil
                self?.activeDownloadDescriptor = nil
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor [weak self] in
            guard let self, let cont = self.downloadContinuation else { return }
            self.downloadContinuation = nil
            self.activeDownloadTask = nil
            self.activeDownloadDescriptor = nil
            cont.resume(throwing: error)
        }
    }
}

private extension AIModelCatalog {
    static func matchingFileName(_ fileName: String) -> AIModelDescriptor? {
        descriptor(matchingFileName: fileName)
    }
}
