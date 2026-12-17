//
//  AIModelDiagnosticsView.swift
//  PocketTrack
//
//  Live runtime diagnostics for llama.cpp backend, requested vs actual configuration,
//  fallback/downgrade reasons, prefix cache reuse, per-turn timing breakdown,
//  bounded sanitized events, and calibration history.
//

import SwiftUI
import UIKit

struct AIModelDiagnosticsView: View {
    @Bindable var modelManager = LocalModelManager.shared
    @Bindable var runtimeMonitor = AIRuntimeMonitor.shared
    @Bindable var chatStorage = AIChatStorageService.shared

    @State private var diagnostics: LLMEngineDiagnostics?
    @State private var copiedFeedback = false

    var body: some View {
        List {
            Section("Requested vs Actual Configuration") {
                LabeledContent("Backend", value: diagnostics?.backendName ?? "llama.cpp")
                LabeledContent("Lifecycle State", value: (diagnostics?.lifecycleState.rawValue ?? "unloaded").capitalized)
                LabeledContent("Loaded Model", value: diagnostics?.loadedModelID ?? "Unloaded (Idle)")

                let reqBackend = (diagnostics?.requestedMetal ?? !modelManager.preferCPUBackend) ? "Metal" : "CPU"
                let actBackend = (diagnostics?.usingMetal ?? false) ? "Metal" : ((diagnostics?.isLoaded ?? false) ? "CPU" : "Standby")
                LabeledContent("Backend (Requested → Actual)", value: "\(reqBackend) → \(actBackend)")

                let reqCtx = diagnostics?.requestedContextLength ?? modelManager.resourceProfile.targetContextLength(for: modelManager.activeModel?.family ?? .qwen35)
                let actCtx = diagnostics?.activeContextLength ?? 0
                LabeledContent("Context (Requested → Actual)", value: actCtx > 0 ? "\(reqCtx) → \(actCtx) tok" : "\(reqCtx) → Standby")

                LabeledContent("Profile (Selected → Effective)", value: "\(modelManager.resourceProfile.displayName) → \(modelManager.effectiveProfile.displayName)")
                LabeledContent("KV Cache Precision", value: diagnostics?.effectiveCachePrecision.shortLabel ?? modelManager.preferredCachePrecision.shortLabel)
                LabeledContent("Fallback Reason", value: (diagnostics?.backendFallbackReason ?? runtimeMonitor.latestBackendFallbackReason).displayTitle)
                LabeledContent("Downgrade Reason", value: (diagnostics?.contextDowngradeReason ?? runtimeMonitor.latestContextDowngradeReason).displayTitle)
                LabeledContent("Model Reloads / Rebuilds", value: "\(diagnostics?.modelReloadCount ?? 0) / \(diagnostics?.contextRebuildCount ?? 0)")
                LabeledContent("Reused Prefix Tokens", value: "\(diagnostics?.cachedPrefixTokenCount ?? 0)")
                LabeledContent("mmap Weight Mapping", value: (diagnostics?.supportsMmap ?? true) ? "Enabled (OS Page Cache)" : "Disabled")

                if let note = diagnostics?.cacheFallbackNote {
                    InlineNoticeView(message: note, tone: .warning)
                }
                if let adaptNote = modelManager.activeAllocationNote {
                    InlineNoticeView(message: adaptNote, tone: .info)
                }
            }

            if let turn = runtimeMonitor.latestTurnTelemetry {
                Section("Latest Turn Telemetry") {
                    LabeledContent("Finish Reason", value: turn.finishReasonDisplay)
                    LabeledContent("LLM Passes / Tools Executed / Reused", value: "\(turn.llmPassCount) / \(turn.executedToolCount) / \(turn.reusedToolCount)")
                    LabeledContent("Prompt / Generated Tokens", value: "\(turn.promptTokensUsed) / \(turn.generatedTokens)")
                    LabeledContent("Decode Speed", value: String(format: "%.1f tok/s", turn.decodeTokensPerSecond))
                    LabeledContent("Prefill / TTFT", value: "\(turn.prefillDurationMs) ms / \(turn.timeToFirstTokenMs) ms")
                    LabeledContent("Synthesis / Total Duration", value: "\(turn.synthesisDurationMs) ms / \(turn.totalDurationMs) ms")
                    LabeledContent("Peak Footprint / Min Avail RAM", value: "\(turn.sampledPeakFootprintMB) MB / \(turn.minAvailableMemoryMB) MB")
                }
            }

            if let activeModel = modelManager.activeModel {
                let targetCtx = diagnostics?.activeContextLength ?? modelManager.effectiveProfile.targetContextLength(for: activeModel.family)
                let est = AIRuntimeMonitor.estimateMemoryBreakdown(
                    fileSizeBytes: activeModel.fileSizeBytes,
                    contextLength: max(2048, targetCtx),
                    useMetal: diagnostics?.usingMetal ?? modelManager.resourceProfile.useMetalByDefault,
                    architecture: activeModel.architecture,
                    architectureSpec: activeModel.resolvedArchitectureSpec,
                    cachePrecision: diagnostics?.effectiveCachePrecision ?? modelManager.preferredCachePrecision
                )

                Section {
                    LabeledContent("Architecture", value: est.architectureLabel)
                    LabeledContent("File-Backed Weights (mmap)", value: "\(est.weightsMappedMB) MB")
                    LabeledContent("Est. Attention KV Cache", value: "~\(est.attentionKVCacheMB) MB (\(est.cachePrecision.shortLabel))")
                    if est.recurrentStateMB > 0 {
                        LabeledContent("Est. DeltaNet State (O(1))", value: "~\(est.recurrentStateMB) MB")
                    }
                    LabeledContent("Est. Compute / Metal Scratch", value: "~\(est.computeAndScratchMB) MB")
                    LabeledContent("Reserved App Headroom", value: "~\(est.appAndOSReserveMB) MB")
                } header: {
                    Text("Architecture Memory Estimate (\(max(2048, targetCtx)) ctx)")
                } footer: {
                    Text("Estimated cache sizes are architecture formulas—not guaranteed device RAM ceilings. File-backed mapped weights are demand-paged by iOS.")
                }
            }

            Section("Device Telemetry & Storage") {
                let snap = runtimeMonitor.latestSnapshot
                LabeledContent("App Physical Footprint", value: "\(snap.footprintMB) MB")
                LabeledContent("Available Process RAM", value: "~\(snap.availableProcMemoryMB) MB")
                LabeledContent("Thermal State", value: snap.thermalStateDescription)
                LabeledContent("Low Power Mode", value: snap.isLowPowerModeEnabled ? "On" : "Off")
                LabeledContent("Memory Warnings", value: "\(runtimeMonitor.memoryWarningCount)")
                LabeledContent("Thermal Escalations", value: "\(runtimeMonitor.thermalEscalationCount)")
                LabeledContent("Stored Conversations", value: "\(chatStorage.conversations.count)")

                Button {
                    UIPasteboard.general.string = runtimeMonitor.formattedSanitizedDiagnosticReport(
                        activeModelName: modelManager.activeModel?.displayName,
                        diagnostics: diagnostics,
                        requestedProfile: modelManager.resourceProfile,
                        effectiveProfile: modelManager.effectiveProfile
                    )
                    copiedFeedback = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedFeedback = false
                    }
                } label: {
                    Label(copiedFeedback ? "Copied Sanitized Report" : "Copy Sanitized Diagnostic Report", systemImage: copiedFeedback ? "checkmark.circle.fill" : "doc.on.doc")
                }

                Button("Unload Loaded Model from RAM", role: .destructive) {
                    Task {
                        await modelManager.unloadCurrentModel()
                        await refresh()
                    }
                }
                .disabled(!(diagnostics?.isLoaded ?? false))
            }

            if !runtimeMonitor.diagnosticEvents.isEmpty {
                Section("Recent Runtime Events (Sanitized)") {
                    ForEach(runtimeMonitor.diagnosticEvents.suffix(12).reversed()) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(event.kind.displayTitle)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text(event.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(event.summary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if !modelManager.calibrations.isEmpty {
                Section("Device Calibrations") {
                    ForEach(modelManager.calibrations) { cal in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(cal.modelID)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(cal.passedSafetyThreshold ? "Passed" : "Caution")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(cal.passedSafetyThreshold ? AppTheme.positive : AppTheme.warning)
                            }
                            Text("\(cal.contextLength) ctx • \(cal.kvCachePrecision.shortLabel) • \(cal.useMetal ? "Metal" : "CPU") • Load \(cal.loadDurationSeconds)s")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Prompt \(cal.promptEvalTokensPerSecond) tok/s • Gen \(cal.decodeTokensPerSecond) tok/s • Peak \(cal.peakFootprintMB) MB • Min Free \(cal.minAvailableMemoryMB) MB")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let logs = diagnostics?.recentEngineLogs, !logs.isEmpty {
                Section("Technical Engine Warnings") {
                    ForEach(logs.suffix(8), id: \.self) { line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("AI Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh") {
                    Task { await refresh() }
                }
            }
        }
        .task {
            await refresh()
        }
    }

    private func refresh() async {
        runtimeMonitor.refreshSnapshot()
        diagnostics = await modelManager.engine.diagnostics()
    }
}
