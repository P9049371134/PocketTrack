//
//  BackupRestoreViewModel.swift
//  PocketTrack
//
//  Manages async off-main-actor backup export/import, incomplete attachment export
//  confirmations (F06), password-encrypted backups, progress/cancellation, and CSV exports.
//

import Foundation
import Observation
import SwiftData
import UniformTypeIdentifiers

@Observable
@MainActor
final class BackupRestoreViewModel {
    private static let lastBackupKey = "pockettrack_last_backup_timestamp"

    enum ExportDestination: Sendable {
        case files
        case shareSheet
    }

    struct PendingIncompleteExport: Identifiable {
        let id = UUID()
        let missingAttachments: [BackupMissingAttachment]
        let destination: ExportDestination
        let password: String?
    }

    struct PendingEncryptedImport: Identifiable {
        let id = UUID()
        let encryptedData: Data
        let filename: String
    }

    struct FileExportPayload: Identifiable {
        let id = UUID()
        let document: DataExportDocument
        let contentType: UTType
        let defaultFilename: String
        let isFullBackup: Bool
    }

    struct SharePayload: Identifiable {
        let id = UUID()
        let fileURL: URL
        let isFullBackup: Bool
    }

    var exportPayload: FileExportPayload?
    var sharePayload: SharePayload?
    var restorePreview: BackupRestorePreview?
    var pendingRestoreJSONData: Data?
    var pendingEncryptedImport: PendingEncryptedImport?
    var pendingIncompleteExport: PendingIncompleteExport?
    var restoreSummary: BackupRestoreSummary?
    var errorMessage: String?

    var isBusy = false
    var progressMessage: String?
    var encryptedExportSuccessBanner: String?

    private var activeTask: Task<Void, Never>?

    var lastBackupDate: Date? {
        let timestamp = AppRuntimeIdentity.userDefaults.double(forKey: Self.lastBackupKey)
        guard timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    func recordSuccessfulBackup(at date: Date = .now) {
        AppRuntimeIdentity.userDefaults.set(date.timeIntervalSince1970, forKey: Self.lastBackupKey)
    }

    func cancelActiveOperation() {
        activeTask?.cancel()
        activeTask = nil
        isBusy = false
        progressMessage = nil
    }

    // MARK: - JSON & Encrypted Backup Export

    func startBackupExport(
        from context: ModelContext,
        destination: ExportDestination,
        password: String? = nil,
        allowIncompleteAttachments: Bool = false
    ) {
        guard !isBusy else { return }
        if let password, password.isEmpty {
            errorMessage = EncryptedBackupService.EncryptionError.emptyPassword.localizedDescription
            return
        }

        isBusy = true
        progressMessage = password != nil
            ? "Preparing and encrypting offline backup..."
            : "Preparing offline JSON backup..."
        encryptedExportSuccessBanner = nil

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.progressMessage = nil
                self.activeTask = nil
            }

            do {
                let (data, isIncomplete) = try await BackupService.exportBackupDataAsync(
                    from: context,
                    allowIncompleteAttachments: allowIncompleteAttachments,
                    password: password
                )
                try Task.checkCancellation()

                let basePrefix = password != nil ? "PocketTrack-Encrypted-Backup" : "PocketTrack-Backup"
                let suffix = isIncomplete ? "-Incomplete" : ""
                let filename = "\(basePrefix)\(suffix)-\(Self.formattedExportDate()).json"

                switch destination {
                case .files:
                    self.exportPayload = FileExportPayload(
                        document: DataExportDocument(data: data),
                        contentType: .json,
                        defaultFilename: filename,
                        isFullBackup: !isIncomplete
                    )
                case .shareSheet:
                    let url = try self.writeTemporaryExportFile(data: data, filename: filename)
                    self.sharePayload = SharePayload(fileURL: url, isFullBackup: !isIncomplete)
                }
            } catch is CancellationError {
                return
            } catch BackupService.BackupError.missingLocalAttachments(let missing) {
                self.pendingIncompleteExport = PendingIncompleteExport(
                    missingAttachments: missing,
                    destination: destination,
                    password: password
                )
            } catch let cryptoError as EncryptedBackupService.EncryptionError {
                self.errorMessage = cryptoError.localizedDescription
            } catch let backupError as BackupService.BackupError {
                self.errorMessage = backupError.localizedDescription
            } catch {
                self.errorMessage = "Unable to generate backup file."
            }
        }
    }

    func confirmIncompleteExport(from context: ModelContext) {
        guard let pending = pendingIncompleteExport else { return }
        pendingIncompleteExport = nil
        startBackupExport(
            from: context,
            destination: pending.destination,
            password: pending.password,
            allowIncompleteAttachments: true
        )
    }

    func cancelIncompleteExport() {
        pendingIncompleteExport = nil
    }

    // MARK: - CSV Exports

    func preparePersonalCSVForFiles(from context: ModelContext) {
        do {
            let csv = try CSVExportService.exportPersonalTransactionsCSV(from: context)
            guard let data = csv.data(using: .utf8) else {
                errorMessage = "Unable to encode Personal Transactions CSV."
                return
            }
            exportPayload = FileExportPayload(
                document: DataExportDocument(data: data),
                contentType: .commaSeparatedText,
                defaultFilename: datedFilename(prefix: "PocketTrack-Personal-Transactions", ext: "csv"),
                isFullBackup: false
            )
        } catch {
            errorMessage = "Unable to export Personal Transactions CSV."
        }
    }

    func preparePersonalCSVForShareSheet(from context: ModelContext) {
        do {
            let csv = try CSVExportService.exportPersonalTransactionsCSV(from: context)
            guard let data = csv.data(using: .utf8) else {
                errorMessage = "Unable to encode Personal Transactions CSV."
                return
            }
            let url = try writeTemporaryExportFile(
                data: data,
                filename: datedFilename(prefix: "PocketTrack-Personal-Transactions", ext: "csv")
            )
            sharePayload = SharePayload(fileURL: url, isFullBackup: false)
        } catch {
            errorMessage = "Unable to share Personal Transactions CSV."
        }
    }

    func prepareFriendsCSVForFiles(from context: ModelContext) {
        do {
            let csv = try CSVExportService.exportFriendsLedgerCSV(from: context)
            guard let data = csv.data(using: .utf8) else {
                errorMessage = "Unable to encode Friends Ledger CSV."
                return
            }
            exportPayload = FileExportPayload(
                document: DataExportDocument(data: data),
                contentType: .commaSeparatedText,
                defaultFilename: datedFilename(prefix: "PocketTrack-Friends-Ledger", ext: "csv"),
                isFullBackup: false
            )
        } catch {
            errorMessage = "Unable to export Friends Ledger CSV."
        }
    }

    func prepareFriendsCSVForShareSheet(from context: ModelContext) {
        do {
            let csv = try CSVExportService.exportFriendsLedgerCSV(from: context)
            guard let data = csv.data(using: .utf8) else {
                errorMessage = "Unable to encode Friends Ledger CSV."
                return
            }
            let url = try writeTemporaryExportFile(
                data: data,
                filename: datedFilename(prefix: "PocketTrack-Friends-Ledger", ext: "csv")
            )
            sharePayload = SharePayload(fileURL: url, isFullBackup: false)
        } catch {
            errorMessage = "Unable to share Friends Ledger CSV."
        }
    }

    // MARK: - JSON & Encrypted Restore

    func handleImportedFileURL(_ url: URL, context: ModelContext) {
        guard !isBusy else { return }

        let didStartAccessing = url.startAccessingSecurityScopedResource()
        let fileData: Data
        do {
            if let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               fileSize > EncryptedBackupService.maxEncryptedFileBytes {
                if didStartAccessing { url.stopAccessingSecurityScopedResource() }
                errorMessage = BackupService.BackupError.fileTooLarge(
                    maxMB: BackupServiceLimits.maxImportFileBytes / (1024 * 1024)
                ).localizedDescription
                return
            }
            fileData = try Data(contentsOf: url)
            if didStartAccessing { url.stopAccessingSecurityScopedResource() }
        } catch {
            if didStartAccessing { url.stopAccessingSecurityScopedResource() }
            errorMessage = "Unable to open the selected backup file."
            return
        }

        if EncryptedBackupService.isEncryptedEnvelope(fileData) {
            pendingEncryptedImport = PendingEncryptedImport(
                encryptedData: fileData,
                filename: url.lastPathComponent
            )
            return
        }

        guard fileData.count <= BackupServiceLimits.maxImportFileBytes else {
            errorMessage = BackupService.BackupError.fileTooLarge(
                maxMB: BackupServiceLimits.maxImportFileBytes / (1024 * 1024)
            ).localizedDescription
            return
        }

        runPreviewValidation(fileData: fileData, password: nil, context: context)
    }

    func submitEncryptedBackupPassword(_ password: String, context: ModelContext) {
        guard let pending = pendingEncryptedImport else { return }
        pendingEncryptedImport = nil
        runPreviewValidation(fileData: pending.encryptedData, password: password, context: context)
    }

    func cancelEncryptedImportPrompt() {
        pendingEncryptedImport = nil
    }

    private func runPreviewValidation(fileData: Data, password: String?, context: ModelContext) {
        isBusy = true
        progressMessage = password != nil
            ? "Decrypting and verifying backup integrity..."
            : "Validating backup relationships and attachments..."

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.progressMessage = nil
                self.activeTask = nil
            }

            do {
                let (preview, resolvedJSON) = try await BackupService.prepareRestorePreviewAsync(
                    from: fileData,
                    password: password,
                    against: context
                )
                try Task.checkCancellation()
                self.pendingRestoreJSONData = resolvedJSON
                self.restorePreview = preview
            } catch is CancellationError {
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
            } catch let cryptoError as EncryptedBackupService.EncryptionError {
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
                self.errorMessage = cryptoError.localizedDescription
            } catch let backupError as BackupService.BackupError {
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
                self.errorMessage = backupError.localizedDescription
            } catch {
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
                self.errorMessage = "Unable to validate the selected backup file."
            }
        }
    }

    func confirmRestore(into context: ModelContext) {
        guard !isBusy, let jsonData = pendingRestoreJSONData else { return }

        isBusy = true
        progressMessage = "Restoring records safely into local storage..."

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.progressMessage = nil
                self.activeTask = nil
            }

            do {
                let summary = try await BackupService.restoreAsync(from: jsonData, into: context)
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
                self.restoreSummary = summary
            } catch is CancellationError {
                // Canceled before commit: restorePreview remains clean for retry/cancel
                return
            } catch let backupError as BackupService.BackupError {
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
                self.errorMessage = backupError.localizedDescription
            } catch {
                self.pendingRestoreJSONData = nil
                self.restorePreview = nil
                self.errorMessage = "Restore failed safely without modifying existing data."
            }
        }
    }

    func cancelRestorePreview() {
        pendingRestoreJSONData = nil
        restorePreview = nil
    }

    func cleanupTemporaryFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    func cleanupStaleTemporaryExports() {
        let tempDir = FileManager.default.temporaryDirectory
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix("PocketTrack-") && (name.hasSuffix(".json") || name.hasSuffix(".csv")) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Helpers

    private static func formattedExportDate() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: .now)
    }

    private func datedFilename(prefix: String, ext: String) -> String {
        "\(prefix)-\(Self.formattedExportDate()).\(ext)"
    }

    private func writeTemporaryExportFile(data: Data, filename: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }
}
