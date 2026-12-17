//
//  AIRuntimeMonitor.swift
//  PocketTrack
//
//  Real-time iOS memory, thermal state, Low Power Mode, background lifecycle,
//  and architecture-aware resource safety monitoring for local LLM inference.
//

import Darwin
import Foundation
import Observation
import UIKit

nonisolated struct AIRuntimeSnapshot: Codable, Equatable, Sendable {
    let physicalMemoryMB: Int
    let footprintMB: Int
    let availableProcMemoryMB: Int
    let thermalStateRaw: Int
    let isLowPowerModeEnabled: Bool
    let capturedAt: Date

    var thermalStateDescription: String {
        switch ProcessInfo.ThermalState(rawValue: thermalStateRaw) ?? .nominal {
        case .nominal: return "Nominal"
        case .fair: return "Warm (Fair)"
        case .serious: return "Hot (Serious)"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    var isThermallyConstrained: Bool {
        thermalStateRaw >= ProcessInfo.ThermalState.serious.rawValue
    }

    var isCriticallyHot: Bool {
        thermalStateRaw >= ProcessInfo.ThermalState.critical.rawValue
    }
}

nonisolated struct AIModelSafetyAssessment: Equatable, Sendable {
    let isSafeToLoad: Bool
    let isRecommendedForSustainedUse: Bool
    let estimatedTotalMB: Int
    let availableBudgetMB: Int
    let breakdown: AIMemoryEstimateBreakdown?
    let reason: String

    init(
        isSafeToLoad: Bool,
        isRecommendedForSustainedUse: Bool,
        estimatedTotalMB: Int,
        availableBudgetMB: Int,
        breakdown: AIMemoryEstimateBreakdown? = nil,
        reason: String
    ) {
        self.isSafeToLoad = isSafeToLoad
        self.isRecommendedForSustainedUse = isRecommendedForSustainedUse
        self.estimatedTotalMB = estimatedTotalMB
        self.availableBudgetMB = availableBudgetMB
        self.breakdown = breakdown
        self.reason = reason
    }
}

@Observable
@MainActor
final class AIRuntimeMonitor {
    static let shared = AIRuntimeMonitor()

    private(set) var latestSnapshot: AIRuntimeSnapshot
    private(set) var memoryWarningCount: Int = 0
    private(set) var lastMemoryWarningDate: Date?
    private(set) var thermalEscalationCount: Int = 0
    private(set) var diagnosticEvents: [AIDiagnosticEvent] = []
    private(set) var latestTurnTelemetry: AITurnDiagnosticsTelemetry?
    private(set) var latestBackendFallbackReason: AIBackendFallbackReason = .none
    private(set) var latestContextDowngradeReason: AIContextDowngradeReason = .none

    @ObservationIgnored private var memoryWarningHandler: (@Sendable () -> Void)?
    @ObservationIgnored private var thermalEscalationHandler: (@Sendable (AIRuntimeSnapshot) -> Void)?
    @ObservationIgnored private var backgroundHandler: (@Sendable () -> Void)?
    @ObservationIgnored private var powerStateChangedHandler: (@Sendable (AIRuntimeSnapshot) -> Void)?

    private init() {
        self.latestSnapshot = Self.captureSnapshot()
        let monitor = self

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                monitor.handleMemoryWarning()
            }
        }

        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                monitor.handleThermalChange()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                monitor.handleBackgroundEntry()
            }
        }

        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                monitor.handlePowerStateChange()
            }
        }
    }

    func setMemoryWarningHandler(_ handler: (@Sendable () -> Void)?) {
        memoryWarningHandler = handler
    }

    func setThermalEscalationHandler(_ handler: (@Sendable (AIRuntimeSnapshot) -> Void)?) {
        thermalEscalationHandler = handler
    }

    func setBackgroundHandler(_ handler: (@Sendable () -> Void)?) {
        backgroundHandler = handler
    }

    func setPowerStateChangedHandler(_ handler: (@Sendable (AIRuntimeSnapshot) -> Void)?) {
        powerStateChangedHandler = handler
    }

    func recordEvent(
        kind: AIDiagnosticEventKind,
        summary: String,
        failureClassification: AIFailureClassification? = nil
    ) {
        // Event details can contain model output, filters, and financial values.
        // Keep only the app-defined event kind and sanitized failure enum in both the UI and exported report.
        diagnosticEvents.append(
            AIDiagnosticEvent(
                kind: kind,
                summary: Self.sanitizedEventSummary(kind: kind, failureClassification: failureClassification),
                failureClassification: failureClassification
            )
        )
        if diagnosticEvents.count > 60 {
            diagnosticEvents.removeFirst(diagnosticEvents.count - 60)
        }
    }

    nonisolated static func sanitizedEventSummary(
        kind: AIDiagnosticEventKind,
        failureClassification: AIFailureClassification? = nil
    ) -> String {
        if let failureClassification {
            return "Event: \(kind.rawValue) [\(failureClassification.rawValue)]"
        }
        return "Event: \(kind.rawValue)"
    }

    func recordConfigurationTransitions(
        fallbackReason: AIBackendFallbackReason,
        downgradeReason: AIContextDowngradeReason,
        previousConfig: String? = nil,
        newConfig: String? = nil
    ) {
        latestBackendFallbackReason = fallbackReason
        latestContextDowngradeReason = downgradeReason
        if fallbackReason != .none {
            let detail = [previousConfig, newConfig].compactMap { $0 }.joined(separator: " → ")
            recordEvent(
                kind: .backendChanged,
                summary: "Backend fallback (\(fallbackReason.displayTitle))\(detail.isEmpty ? "" : ": \(detail)")"
            )
        }
        if downgradeReason != .none {
            let detail = [previousConfig, newConfig].compactMap { $0 }.joined(separator: " → ")
            recordEvent(
                kind: .contextResized,
                summary: "Context adjusted (\(downgradeReason.displayTitle))\(detail.isEmpty ? "" : ": \(detail)")"
            )
        }
    }

    func updateTurnTelemetry(_ telemetry: AITurnDiagnosticsTelemetry) {
        latestTurnTelemetry = telemetry
    }

    @discardableResult
    func refreshSnapshot() -> AIRuntimeSnapshot {
        let snap = Self.captureSnapshot()
        latestSnapshot = snap
        return snap
    }

    private func handleMemoryWarning() {
        memoryWarningCount += 1
        lastMemoryWarningDate = .now
        let snap = refreshSnapshot()
        recordEvent(kind: .memoryPressure, summary: "iOS memory warning (footprint \(snap.footprintMB) MB, avail ~\(snap.availableProcMemoryMB) MB)")
        memoryWarningHandler?()
    }

    private func handleThermalChange() {
        let snap = refreshSnapshot()
        if snap.isThermallyConstrained {
            thermalEscalationCount += 1
            recordEvent(kind: .thermalPolicy, summary: "Thermal state changed to \(snap.thermalStateDescription)")
            thermalEscalationHandler?(snap)
        }
    }

    private func handleBackgroundEntry() {
        _ = refreshSnapshot()
        recordEvent(kind: .modelUnloaded, summary: "App moved to background; unloading active model to protect RAM")
        backgroundHandler?()
    }

    private func handlePowerStateChange() {
        let snap = refreshSnapshot()
        powerStateChangedHandler?(snap)
    }

    /// Evaluates whether an ALREADY loaded, active model session can safely be retained for the next turn
    /// without double-counting already-mapped weights or active KV/Metal scratch buffers (P7.1-01 / P7.1-02).
    nonisolated static func assessRetainedContext(
        snapshot: AIRuntimeSnapshot,
        recentMemoryWarning: Bool = false
    ) -> AIModelSafetyAssessment {
        if snapshot.isCriticallyHot {
            return AIModelSafetyAssessment(
                isSafeToLoad: false,
                isRecommendedForSustainedUse: false,
                estimatedTotalMB: snapshot.footprintMB,
                availableBudgetMB: snapshot.availableProcMemoryMB,
                reason: "Thermal state reached Critical; pausing active inference cleanly."
            )
        }

        // Only force unload/shrink on an ALREADY loaded model when genuine OS memory pressure shrinks free margin below 140 MB.
        #if !targetEnvironment(simulator)
        let criticalMarginMB = recentMemoryWarning ? 220 : 140
        if snapshot.availableProcMemoryMB > 0 && snapshot.availableProcMemoryMB < criticalMarginMB {
            return AIModelSafetyAssessment(
                isSafeToLoad: false,
                isRecommendedForSustainedUse: false,
                estimatedTotalMB: snapshot.footprintMB,
                availableBudgetMB: snapshot.availableProcMemoryMB,
                reason: "Remaining available memory (~\(snapshot.availableProcMemoryMB) MB) fell below retention margin (\(criticalMarginMB) MB)."
            )
        }
        #endif

        return AIModelSafetyAssessment(
            isSafeToLoad: true,
            isRecommendedForSustainedUse: !snapshot.isThermallyConstrained,
            estimatedTotalMB: snapshot.footprintMB,
            availableBudgetMB: snapshot.availableProcMemoryMB,
            reason: "Retaining already-loaded model & context safely within current memory margin."
        )
    }

    func formattedSanitizedDiagnosticReport(
        activeModelName: String?,
        diagnostics: LLMEngineDiagnostics?,
        requestedProfile: AIResourceProfile,
        effectiveProfile: AIResourceProfile
    ) -> String {
        let snap = latestSnapshot
        let diagLines = [
            "PocketTrack AI Sanitized Diagnostic Report",
            "Device: \(Self.currentDeviceIdentifier) | Physical RAM: \(snap.physicalMemoryMB) MB",
            "Active Model: \(activeModelName ?? "None") | State: \(diagnostics?.lifecycleState.rawValue ?? "unloaded")",
            "Requested vs Actual Backend: \((diagnostics?.requestedMetal ?? true) ? "Metal" : "CPU") -> \((diagnostics?.usingMetal ?? false) ? "Metal" : "CPU")",
            "Requested vs Actual Context: \(diagnostics?.requestedContextLength ?? 0) -> \(diagnostics?.activeContextLength ?? 0) tok",
            "Requested vs Effective Profile: \(requestedProfile.displayName) -> \(effectiveProfile.displayName)",
            "KV Cache: \(diagnostics?.effectiveCachePrecision.shortLabel ?? "Q8_0") (requested: \(diagnostics?.requestedCachePrecision.shortLabel ?? "Q8_0"))",
            "Fallback Reason: \(latestBackendFallbackReason.displayTitle)",
            "Downgrade Reason: \(latestContextDowngradeReason.displayTitle)",
            "Process Footprint: \(snap.footprintMB) MB | Available Memory: ~\(snap.availableProcMemoryMB) MB",
            "Thermal: \(snap.thermalStateDescription) | Low Power: \(snap.isLowPowerModeEnabled ? "On" : "Off")",
            "Model Reloads: \(diagnostics?.modelReloadCount ?? 0) | Context Rebuilds: \(diagnostics?.contextRebuildCount ?? 0) | Reused Prefix: \(diagnostics?.cachedPrefixTokenCount ?? 0) tok",
            latestTurnTelemetry.map { t in
                let classTag = t.failureClassification.map { ", classification: \($0.rawValue)" } ?? ""
                return "Last Turn: \(t.llmPassCount) passes, \(t.executedToolCount) tools (\(t.reusedToolCount) reused), prefill \(t.prefillDurationMs)ms, TTFT \(t.timeToFirstTokenMs)ms, synth \(t.synthesisDurationMs)ms, total \(t.totalDurationMs)ms, speed \(t.decodeTokensPerSecond) tok/s, finish: \(t.finishReasonDisplay)\(classTag), sampledPeak: \(t.sampledPeakFootprintMB) MB"
            } ?? "Last Turn: No generation telemetry recorded yet.",
            "Recent Non-Sensitive Events:",
            diagnosticEvents.suffix(12).map { "- [\($0.kind.rawValue)] \($0.summary)" }.joined(separator: "\n")
        ]
        return diagLines.joined(separator: "\n")
    }

    nonisolated static func captureSnapshot() -> AIRuntimeSnapshot {
        let physicalMB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        let footprintMB = currentProcessFootprintMB()
        let availableBytes = os_proc_available_memory()
        let availableMB = availableBytes > 0 ? Int(availableBytes / (1024 * 1024)) : max(0, physicalMB / 2 - footprintMB)
        let thermalRaw = ProcessInfo.processInfo.thermalState.rawValue
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return AIRuntimeSnapshot(
            physicalMemoryMB: physicalMB,
            footprintMB: footprintMB,
            availableProcMemoryMB: availableMB,
            thermalStateRaw: thermalRaw,
            isLowPowerModeEnabled: lowPower,
            capturedAt: .now
        )
    }

    nonisolated static func currentProcessFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    /// Computes separate estimates for file-mapped weights, attention KV cache, fixed recurrent SSM state,
    /// compute/GPU working buffers, and reserved PocketTrack app headroom.
    nonisolated static func estimateMemoryBreakdown(
        fileSizeBytes: Int64,
        contextLength: Int32,
        useMetal: Bool,
        architecture: String,
        architectureSpec: AIModelArchitectureSpec? = nil,
        cachePrecision: AIKVCachePrecision = .q8_0,
        physicalMemoryMB: Int = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
    ) -> AIMemoryEstimateBreakdown {
        let weightMB = max(64, Int(fileSizeBytes / (1024 * 1024)))
        let spec = architectureSpec ?? AIModelArchitectureSpec.estimate(architecture: architecture, layerCount: 0)
        let ctxTokens = Double(max(512, contextLength))

        // Attention KV cache scales linearly ONLY across full-attention layers, using actual K/V element byte widths.
        let kBytesPerToken = Double(spec.fullAttentionLayers * spec.attentionHeadCountKV * spec.keyDim) * cachePrecision.averageBytesPerKeyElement
        let vBytesPerToken = Double(spec.fullAttentionLayers * spec.attentionHeadCountKV * spec.valueDim) * cachePrecision.averageBytesPerValueElement
        let kvMB = max(4, Int(ceil(((kBytesPerToken + vBytesPerToken) * ctxTokens) / (1024.0 * 1024.0))))

        // Hybrid Gated DeltaNet recurrent state is O(1) per sequence, independent of context length.
        let recurrentMB: Int
        if spec.isHybridRecurrent {
            let convBytes = Double(spec.recurrentLayers * max(2, spec.ssmConvKernel) * max(256, spec.ssmInnerSize)) * 4.0
            let ssmBytes = Double(spec.recurrentLayers * max(16, spec.ssmStateSize) * max(256, spec.ssmInnerSize)) * 2.0
            recurrentMB = max(18, min(64, Int(ceil((convBytes + ssmBytes) / (1024.0 * 1024.0))) + 14))
        } else {
            recurrentMB = 0
        }

        // Compute buffers & GPU working memory scale slightly with context & backend.
        let baseComputeMB = useMetal ? 210 : 105
        let contextGraphMB = max(12, Int(contextLength / 2048) * (useMetal ? 18 : 10))
        let computeScratchMB = baseComputeMB + contextGraphMB

        // Reserve memory for SwiftUI, SwiftData, CoreGraphics/Vision OCR, and iOS safety margin.
        let appReserveMB = physicalMemoryMB <= 7000 ? 340 : 280

        return AIMemoryEstimateBreakdown(
            weightsMappedMB: weightMB,
            attentionKVCacheMB: kvMB,
            recurrentStateMB: recurrentMB,
            computeAndScratchMB: computeScratchMB,
            appAndOSReserveMB: appReserveMB,
            architectureLabel: spec.isHybridRecurrent
                ? "\(spec.architecture) (\(spec.fullAttentionLayers) attn + \(spec.recurrentLayers) DeltaNet)"
                : "\(spec.architecture) (\(spec.fullAttentionLayers) full-attn)",
            cachePrecision: cachePrecision
        )
    }

    /// Evaluates hard thermal and memory gates ALWAYS FIRST before consulting calibration history (P6-02).
    nonisolated static func assessModelLoad(
        fileSizeBytes: Int64,
        contextLength: Int32,
        useMetal: Bool,
        architecture: String,
        calibration: AICalibrationRecord?,
        snapshot: AIRuntimeSnapshot = captureSnapshot(),
        architectureSpec: AIModelArchitectureSpec? = nil,
        cachePrecision: AIKVCachePrecision = .q8_0
    ) -> AIModelSafetyAssessment {
        let breakdown = estimateMemoryBreakdown(
            fileSizeBytes: fileSizeBytes,
            contextLength: contextLength,
            useMetal: useMetal,
            architecture: architecture,
            architectureSpec: architectureSpec,
            cachePrecision: cachePrecision,
            physicalMemoryMB: snapshot.physicalMemoryMB
        )

        let estimatedNeededMB = breakdown.totalEstimatedEnvelopeMB
        let availableMB = snapshot.availableProcMemoryMB

        // 1. Hard Gate: Critical thermal condition ALWAYS blocks inference (even if prior calibration passed).
        if snapshot.isCriticallyHot {
            return AIModelSafetyAssessment(
                isSafeToLoad: false,
                isRecommendedForSustainedUse: false,
                estimatedTotalMB: estimatedNeededMB,
                availableBudgetMB: availableMB,
                breakdown: breakdown,
                reason: "Device thermal state is Critical. Let your iPhone cool down before running local AI."
            )
        }

        // 2. Hard Gate: Available process memory check against estimated envelope + reserve (P6-02).
        // On 6 GB iOS devices, count realistic page working set (55% of mmap'd weights unless already accounted) + active KV/compute + reserve.
        let requiredRuntimePlusReserve = breakdown.runtimeActiveMB + breakdown.appAndOSReserveMB
        let physicalProcessEstimateMB: Int
        if snapshot.physicalMemoryMB <= 7000 {
            physicalProcessEstimateMB = Int(Double(breakdown.weightsMappedMB) * 0.55) + requiredRuntimePlusReserve
        } else {
            physicalProcessEstimateMB = estimatedNeededMB + breakdown.appAndOSReserveMB
        }

        #if !targetEnvironment(simulator)
        if availableMB > 0 && physicalProcessEstimateMB > availableMB {
            return AIModelSafetyAssessment(
                isSafeToLoad: false,
                isRecommendedForSustainedUse: false,
                estimatedTotalMB: max(estimatedNeededMB, physicalProcessEstimateMB),
                availableBudgetMB: availableMB,
                breakdown: breakdown,
                reason: "Estimated active + mapped memory footprint (~\(physicalProcessEstimateMB) MB including PocketTrack reserve) exceeds current iOS available budget (~\(availableMB) MB). Lower context size, switch cache to Q8/Q4, or select Qwen 3.5 2B."
            )
        }
        #else
        // Even in Simulator tests, enforce an explicit low availableProcMemoryMB threshold when injected cleanly.
        if availableMB > 0 && availableMB < requiredRuntimePlusReserve {
            return AIModelSafetyAssessment(
                isSafeToLoad: false,
                isRecommendedForSustainedUse: false,
                estimatedTotalMB: estimatedNeededMB,
                availableBudgetMB: availableMB,
                breakdown: breakdown,
                reason: "Available process headroom (~\(availableMB) MB) is below active context + PocketTrack reserve (~\(requiredRuntimePlusReserve) MB)."
            )
        }
        #endif

        // 3. Prior Failed Calibration Policy (never bypasses hard gates; restricts unsafe re-attempts).
        if let calibration, !calibration.passedSafetyThreshold,
           calibration.useMetal == useMetal, calibration.kvCachePrecision == cachePrecision {
            let sameOrLargerAttempt = contextLength >= calibration.contextLength
            if sameOrLargerAttempt {
                return AIModelSafetyAssessment(
                    isSafeToLoad: false,
                    isRecommendedForSustainedUse: false,
                    estimatedTotalMB: max(estimatedNeededMB, calibration.peakFootprintMB),
                    availableBudgetMB: availableMB,
                    breakdown: breakdown,
                    reason: "Previous calibration failed at \(calibration.contextLength) context for this backend and cache. Let the device cool, then explicitly recalibrate, or choose a smaller configuration."
                )
            }
            return AIModelSafetyAssessment(
                isSafeToLoad: true,
                isRecommendedForSustainedUse: false,
                estimatedTotalMB: max(estimatedNeededMB, calibration.peakFootprintMB),
                availableBudgetMB: availableMB,
                breakdown: breakdown,
                reason: "Previous calibration failed at a larger configuration; running under conservative reduced context."
            )
        }

        let sustainedOK = snapshot.physicalMemoryMB > 7000 || physicalProcessEstimateMB <= 2450
        let note: String
        if sustainedOK {
            note = "Estimated runtime ~\(estimatedNeededMB) MB (KV \(breakdown.attentionKVCacheMB) MB, scratch \(breakdown.computeAndScratchMB) MB) within operating headroom."
        } else {
            note = "Estimated footprint ~\(estimatedNeededMB) MB is tight for 6 GB devices; thermal/memory guards will pause generation if pressure rises."
        }

        return AIModelSafetyAssessment(
            isSafeToLoad: true,
            isRecommendedForSustainedUse: sustainedOK,
            estimatedTotalMB: estimatedNeededMB,
            availableBudgetMB: availableMB,
            breakdown: breakdown,
            reason: note
        )
    }

    nonisolated static var currentDeviceIdentifier: String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { ptr in
                String(cString: ptr)
            }
        }
    }
}
