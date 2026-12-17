//
//  AIModelSetupView.swift
//  PocketTrack
//
//  On-device offline LLM catalog, Files app GGUF import, user-initiated download
//  with SHA-256 verification, active model switching, safe unload/delete, and
//  device calibration runner.
//

import SwiftUI
import UniformTypeIdentifiers

struct AIModelSetupView: View {
    @Bindable var modelManager = LocalModelManager.shared
    @Bindable var runtimeMonitor = AIRuntimeMonitor.shared

    @State private var isImportingGGUF = false
    @State private var isCalibratingModelID: String?
    @State private var statusBanner: String?
    @State private var errorBanner: String?

    private static let ggufContentTypes: [UTType] = [
        UTType(filenameExtension: "gguf") ?? .data,
        .data
    ]

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "cpu.fill")
                            .font(.title2)
                            .foregroundStyle(AppTheme.brandEmerald)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("100% Offline Local AI")
                                .font(.headline)
                            Text("Models run directly on your device via llama.cpp. Zero cloud servers, API keys, or data uploads.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 14) {
                        statBadge(title: "Device RAM", value: "\(runtimeMonitor.latestSnapshot.physicalMemoryMB) MB")
                        statBadge(title: "Free Budget", value: "~\(runtimeMonitor.latestSnapshot.availableProcMemoryMB) MB")
                        statBadge(title: "Free Disk", value: "\(modelManager.freeDiskSpaceMB()) MB")
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 4)
            }

            if let errorBanner {
                Section {
                    InlineNoticeView(message: errorBanner, tone: .error)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            } else if let statusBanner {
                Section {
                    InlineNoticeView(message: statusBanner, tone: .info)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            if !modelManager.installedModels.isEmpty {
                Section("Installed Offline Models") {
                    ForEach(modelManager.installedModels) { record in
                        installedModelRow(record)
                    }
                }
            }

            Section {
                ForEach(AIModelCatalog.curatedModels) { descriptor in
                    catalogModelRow(descriptor)
                }
            } header: {
                Text("Recommended Open-Weight Models")
            } footer: {
                Text("No model downloads automatically. Tap Download on Wi-Fi or import a verified .gguf file from the Files app.")
            }

            Section("Manual Import (Zero Network)") {
                Button {
                    isImportingGGUF = true
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Import .gguf from Files App")
                            Text("AirDrop, iCloud Drive, or USB-transferred GGUF")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "folder.badge.plus")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Offline AI Models")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            runtimeMonitor.refreshSnapshot()
        }
        .fileImporter(
            isPresented: $isImportingGGUF,
            allowedContentTypes: Self.ggufContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleImportResult(result)
        }
    }

    private func installedModelRow(_ record: InstalledModelRecord) -> some View {
        let isActive = modelManager.activeModel?.id == record.id
        let calibration = modelManager.latestCalibration(for: record.descriptorID ?? record.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(record.displayName)
                            .font(.subheadline.weight(.semibold))
                        if isActive {
                            Text("Active")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AppTheme.brandEmerald)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.14)))
                        }
                    }
                    Text("\(record.formattedFileSize) • \(record.quantizationSummary) • \(record.resolvedArchitectureSpec.architecture)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(record.provenanceStatusText)
                        .font(.caption2)
                        .foregroundStyle(record.sha256VerifiedAgainstCatalog ? AppTheme.positive : AppTheme.warning)
                }
                Spacer()
            }

            if let calibration {
                Text("Latest completed calibration: \(calibration.contextLength) ctx (\(calibration.kvCachePrecision.shortLabel), \(calibration.useMetal ? "Metal" : "CPU")) • \(calibration.decodeTokensPerSecond) tok/s • Peak \(calibration.peakFootprintMB) MB • \(calibration.passedSafetyThreshold ? "Passed" : "Failed safety threshold")")
                    .font(.caption2)
                    .foregroundStyle(calibration.passedSafetyThreshold ? AppTheme.positive : AppTheme.warning)
            }

            HStack(spacing: 10) {
                if !isActive {
                    Button("Set Active") {
                        Task {
                            await modelManager.selectActiveModel(record.id)
                            statusBanner = "Active model set to \(record.displayName)."
                        }
                    }
                    .buttonStyle(.bordered)
                    .font(.caption.weight(.semibold))
                }

                Menu {
                    Button("Progressive Auto (2K → 8K)") {
                        Task {
                            let targets: [Int32] = record.family == .qwen35 ? [2048, 4096, 8192] : [2048, 4096]
                            await runCalibration(modelID: record.id, useMetal: nil, contexts: targets)
                        }
                    }
                    Button("Safe Baseline (2K CPU)") {
                        Task {
                            await runCalibration(modelID: record.id, useMetal: false, contexts: [2048])
                        }
                    }
                    Button("Compare Metal 4K") {
                        Task {
                            await runCalibration(modelID: record.id, useMetal: true, contexts: [2048, 4096])
                        }
                    }
                    if record.family == .qwen35 {
                        Button("Test Extended 16K (Experimental)") {
                            Task {
                                await runCalibration(modelID: record.id, useMetal: nil, contexts: [4096, 8192, 16384])
                            }
                        }
                    }
                } label: {
                    if isCalibratingModelID == record.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(calibration == nil ? "Calibrate Device" : "Re-Calibrate")
                    }
                }
                .buttonStyle(.bordered)
                .font(.caption.weight(.semibold))
                .disabled(isCalibratingModelID != nil)

                Spacer()

                Button(role: .destructive) {
                    Task {
                        try? await modelManager.deleteModel(record.id)
                        statusBanner = "Removed \(record.displayName) from local storage."
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private func catalogModelRow(_ descriptor: AIModelDescriptor) -> some View {
        let installed = modelManager.installedRecord(forDescriptorID: descriptor.id)
        let suitability = modelManager.suitability(for: descriptor)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text("\(descriptor.parameterSummary) • \(descriptor.quantization) • \(descriptor.formattedWeightSize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(suitability.badgeText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(suitability == .calibratedSafe || suitability == .recommended ? AppTheme.brandEmerald : AppTheme.warning)
                    .multilineTextAlignment(.trailing)
            }

            Text(descriptor.guidanceNotes)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Est. runtime RAM: ~\(descriptor.estimatedPeakRAMMB) MB • License: \(descriptor.family.licenseSummary)")
                .font(.caption2)
                .foregroundStyle(.secondary)

            switch modelManager.downloadState {
            case let .downloading(activeID, fraction, received, total) where activeID == descriptor.id:
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: fraction)
                        .tint(AppTheme.brandEmerald)
                    HStack {
                        Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel", role: .cancel) {
                            modelManager.cancelActiveDownload()
                        }
                        .font(.caption2.weight(.semibold))
                    }
                }
            case .verifying(let activeID) where activeID == descriptor.id:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verifying GGUF header & SHA-256…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            default:
                if installed != nil {
                    Label("Installed on device", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.positive)
                } else {
                    HStack {
                        Button("Download Model") {
                            Task {
                                errorBanner = nil
                                statusBanner = nil
                                do {
                                    try await modelManager.downloadModel(descriptor)
                                    statusBanner = "\(descriptor.displayName) installed and verified offline."
                                } catch {
                                    errorBanner = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.brandEmerald)
                        .font(.caption.weight(.semibold))
                        .disabled(modelManager.downloadState.activeModelID != nil)
                        Spacer()
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func runCalibration(
        modelID: String,
        useMetal: Bool? = nil,
        contexts: [Int32]? = nil
    ) async {
        isCalibratingModelID = modelID
        errorBanner = nil
        statusBanner = nil
        defer { isCalibratingModelID = nil }
        do {
            let result = try await modelManager.runDeviceCalibration(
                for: modelID,
                useMetalOverride: useMetal,
                targetContexts: contexts
            )
            statusBanner = "Calibration result: \(result.contextLength) ctx (\(result.kvCachePrecision.shortLabel), \(result.useMetal ? "Metal" : "CPU")): \(result.decodeTokensPerSecond) tok/s, peak \(result.peakFootprintMB) MB (\(result.passedSafetyThreshold ? "Passed" : "Caution"))."
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func handleImportResult(_ result: Result<[URL], Error>) {
        errorBanner = nil
        statusBanner = nil
        switch result {
        case .failure(let err):
            errorBanner = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let record = try await modelManager.importModel(from: url)
                    statusBanner = "Imported \(record.displayName) (\(record.formattedFileSize)) successfully."
                } catch {
                    errorBanner = error.localizedDescription
                }
            }
        }
    }

    private func statBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.bold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppTheme.controlBackground))
    }
}
