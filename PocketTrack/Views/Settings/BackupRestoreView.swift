//
//  BackupRestoreView.swift
//  PocketTrack
//
//  Offline backup export (Standard Unencrypted JSON or AES-256-GCM Password-Encrypted JSON),
//  incomplete attachment disclosure (F06), validated merge-based restore preview, and CSV export.
//

import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct BackupRestoreView: View {
    @Environment(\.modelContext) private var modelContext

    @Query private var transactions: [Transaction]
    @Query private var friends: [Friend]
    @Query private var ledgerEntries: [FriendLedgerEntry]
    @Query private var budgets: [Budget]
    @Query private var categories: [Category]

    @State private var viewModel = BackupRestoreViewModel()
    @State private var isShowingRestorePicker = false
    @State private var showExportBackupDialog = false
    @State private var encryptedExportDestination: BackupRestoreViewModel.ExportDestination?
    @State private var showEncryptedDestinationDialog = false
    @State private var showPersonalCSVDialog = false
    @State private var showFriendsCSVDialog = false

    private var personalTransactionCount: Int {
        transactions.filter { $0.isPersonalCashflow }.count
    }

    var body: some View {
        Form {
            backupStatusSection
            backupFileInfoSection
            backupAndRestoreActionsSection
            csvExportSection
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Backup & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if viewModel.isBusy {
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()

                    SummaryCardView {
                        VStack(spacing: 14) {
                            ProgressView()
                                .controlSize(.large)
                            Text(viewModel.progressMessage ?? "Working...")
                                .font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.center)
                            Button("Cancel", role: .cancel) {
                                viewModel.cancelActiveOperation()
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(8)
                        .frame(maxWidth: 260)
                    }
                    .padding(24)
                }
            }
        }
        .onAppear {
            viewModel.cleanupStaleTemporaryExports()
        }
        .onDisappear {
            viewModel.cleanupStaleTemporaryExports()
        }
        .confirmationDialog(
            "Export Encrypted Backup (AES-256)",
            isPresented: $showEncryptedDestinationDialog,
            titleVisibility: .visible
        ) {
            Button("Save to Files") {
                encryptedExportDestination = .files
            }
            Button("Share via Share Sheet") {
                encryptedExportDestination = .shareSheet
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Encrypts all transactions, friends, budgets, and photos with a password using AES-256-GCM + PBKDF2-HMAC-SHA256.")
        }
        .confirmationDialog(
            "Export Unencrypted JSON Backup",
            isPresented: $showExportBackupDialog,
            titleVisibility: .visible
        ) {
            Button("Save to Files") {
                viewModel.startBackupExport(from: modelContext, destination: .files)
            }
            Button("Share via Share Sheet") {
                viewModel.startBackupExport(from: modelContext, destination: .shareSheet)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates an unencrypted plaintext JSON backup readable on disk. For sensitive storage, prefer Export Encrypted Backup.")
        }
        .confirmationDialog(
            "Export Personal Transactions CSV",
            isPresented: $showPersonalCSVDialog,
            titleVisibility: .visible
        ) {
            Button("Save to Files") {
                viewModel.preparePersonalCSVForFiles(from: modelContext)
            }
            Button("Share via Share Sheet") {
                viewModel.preparePersonalCSVForShareSheet(from: modelContext)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Exports \(personalTransactionCount) unencrypted personal expense and income records (excludes friend ledger).")
        }
        .confirmationDialog(
            "Export Friends Ledger CSV",
            isPresented: $showFriendsCSVDialog,
            titleVisibility: .visible
        ) {
            Button("Save to Files") {
                viewModel.prepareFriendsCSVForFiles(from: modelContext)
            }
            Button("Share via Share Sheet") {
                viewModel.prepareFriendsCSVForShareSheet(from: modelContext)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Exports \(ledgerEntries.count) unencrypted friend ledger entries for Excel.")
        }
        .sheet(
            isPresented: Binding(
                get: { encryptedExportDestination != nil },
                set: { if !$0 { encryptedExportDestination = nil } }
            )
        ) {
            if let destination = encryptedExportDestination {
                EncryptedExportPasswordSheet { password in
                    encryptedExportDestination = nil
                    viewModel.startBackupExport(
                        from: modelContext,
                        destination: destination,
                        password: password
                    )
                } onCancel: {
                    encryptedExportDestination = nil
                }
            }
        }
        .sheet(item: $viewModel.pendingEncryptedImport) { pending in
            EncryptedImportPasswordSheet(filename: pending.filename) { password in
                viewModel.submitEncryptedBackupPassword(password, context: modelContext)
            } onCancel: {
                viewModel.cancelEncryptedImportPrompt()
            }
        }
        .alert(
            "Missing Photo Attachments",
            isPresented: Binding(
                get: { viewModel.pendingIncompleteExport != nil },
                set: { if !$0 { viewModel.cancelIncompleteExport() } }
            )
        ) {
            Button("Export Without Missing Photos (Incomplete)", role: .destructive) {
                viewModel.confirmIncompleteExport(from: modelContext)
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelIncompleteExport()
            }
        } message: {
            if let pending = viewModel.pendingIncompleteExport {
                let sample = pending.missingAttachments
                    .prefix(3)
                    .map(\.ownerDescription)
                    .joined(separator: ", ")
                Text("\(pending.missingAttachments.count) local photo(s) could not be loaded (\(sample)). Exporting now will mark this file as an incomplete backup missing those images.")
            }
        }
        .fileExporter(
            isPresented: Binding(
                get: { viewModel.exportPayload != nil },
                set: { if !$0 { viewModel.exportPayload = nil } }
            ),
            document: viewModel.exportPayload?.document,
            contentType: viewModel.exportPayload?.contentType ?? .json,
            defaultFilename: viewModel.exportPayload?.defaultFilename
        ) { result in
            let wasCompleteBackup = viewModel.exportPayload?.isFullBackup ?? false
            viewModel.exportPayload = nil

            switch result {
            case .success:
                if wasCompleteBackup {
                    viewModel.recordSuccessfulBackup()
                }
            case .failure:
                viewModel.errorMessage = "Could not save the exported file."
            }
        }
        .sheet(item: $viewModel.sharePayload) { payload in
            ActivityShareSheet(activityItems: [payload.fileURL]) { completed in
                if completed && payload.isFullBackup {
                    viewModel.recordSuccessfulBackup()
                }
                viewModel.cleanupTemporaryFile(at: payload.fileURL)
            }
        }
        .fileImporter(
            isPresented: $isShowingRestorePicker,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let firstURL = urls.first {
                    viewModel.handleImportedFileURL(firstURL, context: modelContext)
                }
            case .failure:
                viewModel.errorMessage = "Unable to open the selected file."
            }
        }
        .sheet(item: $viewModel.restorePreview) { preview in
            RestorePreviewSheet(
                preview: preview,
                onConfirm: {
                    viewModel.confirmRestore(into: modelContext)
                },
                onCancel: {
                    viewModel.cancelRestorePreview()
                }
            )
        }
        .alert(
            "Restore Complete",
            isPresented: Binding(
                get: { viewModel.restoreSummary != nil },
                set: { if !$0 { viewModel.restoreSummary = nil } }
            )
        ) {
            Button("Done", role: .cancel) {
                viewModel.restoreSummary = nil
            }
        } message: {
            if let summary = viewModel.restoreSummary {
                Text(
                    "Merged \(summary.insertedTransactions) transactions, \(summary.insertedFriends) friends, \(summary.insertedLedgerEntries) ledger entries, \(summary.insertedBudgets) budgets, \(summary.insertedCategories) categories, and \(summary.restoredAttachments) photo attachments. Skipped \(summary.totalSkipped) existing duplicate records."
                )
            }
        }
        .alert(
            "Backup & Restore Error",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var backupStatusSection: some View {
        Section("Backup Status") {
            LabeledContent("Last Complete Backup") {
                if let lastDate = viewModel.lastBackupDate {
                    Text(lastDate, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                        .foregroundStyle(.primary)
                } else {
                    Text("Never")
                        .foregroundStyle(.secondary)
                }
            }

            LabeledContent("Storage Policy", value: "Offline Only (No Cloud)")
        }
    }

    private var backupFileInfoSection: some View {
        Section("Backup File Information") {
            LabeledContent("Format", value: "PocketTrack JSON v\(PocketTrackBackup.currentVersion)")
            LabeledContent("Personal Transactions", value: "\(personalTransactionCount)")
            LabeledContent("Categories", value: "\(categories.count)")
            LabeledContent("Friends", value: "\(friends.count)")
            LabeledContent("Friend Ledger Entries", value: "\(ledgerEntries.count)")
            LabeledContent("Budgets", value: "\(budgets.count)")
        }
    }

    private var backupAndRestoreActionsSection: some View {
        Section {
            Button {
                showEncryptedDestinationDialog = true
            } label: {
                Label("Export Encrypted Backup", systemImage: "lock.doc.fill")
            }

            Button {
                showExportBackupDialog = true
            } label: {
                Label("Export Unencrypted JSON Backup", systemImage: "square.and.arrow.up.on.square")
            }

            Button {
                isShowingRestorePicker = true
            } label: {
                Label("Restore Backup (JSON or Encrypted)", systemImage: "square.and.arrow.down.on.square")
            }
        } header: {
            Text("Backup & Restore")
        } footer: {
            Text("Restore merges new records safely into your existing data without overwriting records you already have.")
        }
    }

    private var csvExportSection: some View {
        Section {
            Button {
                showPersonalCSVDialog = true
            } label: {
                Label("Export Personal Transactions CSV", systemImage: "tablecells")
            }

            Button {
                showFriendsCSVDialog = true
            } label: {
                Label("Export Friends Ledger CSV", systemImage: "person.2.crop.square.stack")
            }
        } header: {
            Text("Unencrypted Excel-Compatible CSV")
        } footer: {
            Text("CSV exports are unencrypted UTF-8 BOM spreadsheets separating personal cashflow from Friends Ledger entries.")
        }
    }
}

/// Password setup sheet for password-encrypted AES-GCM backup exports.
private struct EncryptedExportPasswordSheet: View {
    let onEncrypt: (String) -> Void
    let onCancel: () -> Void

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var validationMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Encryption Password") {
                    SecureField("Enter password", text: $password)
                        .textContentType(.newPassword)
                    SecureField("Confirm password", text: $confirmPassword)
                        .textContentType(.newPassword)

                    if let validationMessage {
                        InlineNoticeView(message: validationMessage, tone: .error)
                    }
                }

                Section {
                    InlineNoticeView(
                        message: "If you forget this password, the encrypted backup cannot be recovered. This password is separate from Face ID and is never stored.",
                        tone: .warning,
                        systemImage: "key.slash.fill"
                    )
                }
            }
            .navigationTitle("Encrypted Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        password = ""
                        confirmPassword = ""
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") {
                        guard !password.isEmpty else {
                            validationMessage = EncryptedBackupService.EncryptionError.emptyPassword.localizedDescription
                            return
                        }
                        guard password == confirmPassword else {
                            validationMessage = EncryptedBackupService.EncryptionError.passwordsDoNotMatch.localizedDescription
                            return
                        }
                        let captured = password
                        password = ""
                        confirmPassword = ""
                        onEncrypt(captured)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

/// Password entry sheet for decrypting an imported encrypted backup file.
private struct EncryptedImportPasswordSheet: View {
    let filename: String
    let onUnlock: (String) -> Void
    let onCancel: () -> Void

    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Encrypted Backup File") {
                    LabeledContent("File", value: filename)
                    SecureField("Enter backup password", text: $password)
                        .textContentType(.password)
                }

                Section {
                    Text("Enter the password used when this backup was created. If the password is forgotten, the encrypted data cannot be recovered.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Unlock Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        password = ""
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Decrypt") {
                        let captured = password
                        password = ""
                        onUnlock(captured)
                    }
                    .fontWeight(.semibold)
                    .disabled(password.isEmpty)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

/// Pre-restore validation summary requiring explicit confirmation before touching SwiftData.
private struct RestorePreviewSheet: View {
    let preview: BackupRestorePreview
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @State private var showFinalConfirmation = false

    var body: some View {
        NavigationStack {
            List {
                if preview.isIncompleteBackup {
                    Section {
                        InlineNoticeView(
                            message: "This backup was marked incomplete during export. Missing photo attachments are omitted.",
                            tone: .warning,
                            systemImage: "photo.badge.exclamationmark"
                        )
                    }
                }

                Section("Backup Metadata") {
                    LabeledContent("Application", value: preview.backup.applicationName)
                    LabeledContent("Version", value: "v\(preview.backup.backupVersion)")
                    LabeledContent("Exported") {
                        Text(preview.backup.exportedAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                    }
                }

                Section("Merge Preview (Records to Restore)") {
                    previewRow(title: "Categories", newCount: preview.newCategories, duplicateCount: preview.duplicateCategories)
                    previewRow(title: "Friends", newCount: preview.newFriends, duplicateCount: preview.duplicateFriends)
                    previewRow(title: "Transactions", newCount: preview.newTransactions, duplicateCount: preview.duplicateTransactions)
                    previewRow(title: "Friend Ledger Entries", newCount: preview.newLedgerEntries, duplicateCount: preview.duplicateLedgerEntries)
                    previewRow(title: "Budgets", newCount: preview.newBudgets, duplicateCount: preview.duplicateBudgets)
                    previewRow(title: "Photo Attachments", newCount: preview.newAttachments, duplicateCount: preview.duplicateAttachments)
                }

                Section {
                    Text("Merge Restore: Existing records are preserved untouched. Duplicates matching existing IDs, category names, or monthly budgets are skipped safely.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Restore Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            .safeAreaInset(edge: .bottom) {
                StickyActionBar(
                    title: (preview.totalNewRecords + preview.newAttachments) == 0
                        ? "All Records Already Present"
                        : "Confirm Merge Restore (\(preview.totalNewRecords) New)",
                    tint: AppTheme.brandEmerald,
                    isDisabled: (preview.totalNewRecords + preview.newAttachments) == 0
                ) {
                    showFinalConfirmation = true
                }
            }
            .confirmationDialog(
                "Merge \(preview.totalNewRecords) new records into PocketTrack?",
                isPresented: $showFinalConfirmation,
                titleVisibility: .visible
            ) {
                Button("Restore Backup") {
                    onConfirm()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will merge \(preview.totalNewRecords) new records into your current offline database and skip \(preview.totalDuplicateRecords) duplicates.")
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func previewRow(title: String, newCount: Int, duplicateCount: Int) -> some View {
        HStack {
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 8)
            if duplicateCount > 0 {
                Text("\(newCount) new • \(duplicateCount) skipped")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text("\(newCount) new")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(newCount > 0 ? AppTheme.positive : .secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

#Preview {
    NavigationStack {
        BackupRestoreView()
    }
    .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
