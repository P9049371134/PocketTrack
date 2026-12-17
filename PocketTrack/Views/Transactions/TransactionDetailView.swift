//
//  TransactionDetailView.swift
//  PocketTrack
//
//  Open Emerald Intelligence transaction detail view with editorial amount hero,
//  structured metadata rows, pinch-to-zoom receipt viewer access, and safe recovery alerts.
//

import PhotosUI
import SwiftData
import SwiftUI

struct TransactionDetailView: View {
    private enum FailedDetailOperation {
        case removeReceipt
        case replaceReceipt(Data)
        case deleteTransaction
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false

    let transaction: Transaction

    @State private var isPresentingEditSheet = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isShowingCamera = false
    @State private var isShowingFullReceipt = false
    @State private var showRemoveReceiptConfirmation = false
    @State private var showDeleteTransactionConfirmation = false
    @State private var isProcessingMutation = false
    @State private var pendingFailedOperation: FailedDetailOperation?
    @State private var attachmentErrorMessage: String?
    @State private var previewReceiptImage: UIImage?
    @State private var fullReceiptData: Data?
    @State private var loadedReceiptFilename: String?
    @ScaledMetric(relativeTo: .largeTitle) private var heroAmountSize: CGFloat = 38

    private var isExpense: Bool {
        transaction.type == .expense
    }

    private var isLinkedToFriend: Bool {
        transaction.ledgerEntry != nil || transaction.friend != nil
    }

    private var signedAmount: Decimal {
        isExpense ? -transaction.amount : transaction.amount
    }

    private var amountTint: Color {
        isExpense ? AppTheme.negative : AppTheme.positive
    }

    private var hasAttachedReceipt: Bool {
        previewReceiptImage != nil || fullReceiptData != nil
    }

    private var categoryTint: Color {
        AppTheme.accessibleCategoryTint(hex: transaction.category?.colorHex ?? "#34D399", colorScheme: colorScheme)
    }

    private var categorySymbol: String {
        CategoryCatalog.safeSymbolName(transaction.category?.iconName ?? "questionmark.circle")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                if let attachmentError = attachmentErrorMessage {
                    InlineNoticeView(message: attachmentError, tone: .error)
                }

                amountHeroSection

                EmeraldSectionDivider()

                detailsSection

                EmeraldSectionDivider()

                receiptSection

                EmeraldSectionDivider()

                deleteSection
            }
            .padding(.horizontal, AppTheme.Spacing.gutter)
            .padding(.top, AppTheme.Spacing.md)
            .padding(.bottom, AppTheme.Spacing.xl)
        }
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        isPrivacyMasked.toggle()
                    }
                } label: {
                    Image(systemName: isPrivacyMasked ? "eye.slash" : "eye")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(isPrivacyMasked ? "Show financial amounts" : "Hide financial amounts")

                Button("Edit") {
                    isPresentingEditSheet = true
                }
            }
        }
        .sheet(isPresented: $isPresentingEditSheet) {
            if let ledgerEntry = transaction.ledgerEntry {
                FriendLedgerEntryFormView(
                    preselectedFriend: ledgerEntry.friend,
                    defaultKind: ledgerEntry.kind,
                    editingEntry: ledgerEntry
                )
            } else {
                TransactionFormView(transaction: transaction)
            }
        }
        .sheet(isPresented: $isShowingFullReceipt) {
            if let data = fullReceiptData ?? AttachmentStorageService.shared.loadImageData(filename: transaction.receiptPhotoFilename) {
                ReceiptViewerSheet(
                    imageData: data,
                    title: transaction.category?.name ?? "Receipt"
                )
            }
        }
        .task(id: transaction.receiptPhotoFilename) {
            await loadCachedReceiptPreview()
        }
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPickerView { capturedData in
                replaceReceipt(with: capturedData)
            }
            .ignoresSafeArea()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    replaceReceipt(with: data)
                } else {
                    attachmentErrorMessage = AttachmentStorageService.StorageError.invalidImageData.localizedDescription
                }
                selectedPhotoItem = nil
            }
        }
        .confirmationDialog(
            "Remove Receipt Photo?",
            isPresented: $showRemoveReceiptConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove Photo", role: .destructive) {
                removeReceipt()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The transaction entry itself will stay intact.")
        }
        .confirmationDialog(
            "Delete Transaction?",
            isPresented: $showDeleteTransactionConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Transaction", role: .destructive) {
                deleteTransaction()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if isLinkedToFriend {
                Text("This transaction is linked to \(transaction.friend?.name ?? "a friend")'s ledger. Deleting it also removes that friend ledger entry and updates the balance.")
            } else {
                Text("This permanently removes the transaction record and any unreferenced receipt photo.")
            }
        }
        .alert(
            "Operation Failed",
            isPresented: Binding(
                get: { pendingFailedOperation != nil },
                set: { if !$0 { pendingFailedOperation = nil } }
            )
        ) {
            Button("Retry") {
                if let failedOp = pendingFailedOperation {
                    pendingFailedOperation = nil
                    retryFailedOperation(failedOp)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingFailedOperation = nil
            }
        } message: {
            Text("PocketTrack could not save your change to disk. Try again.")
        }
    }

    // MARK: - Editorial Hero

    private var amountHeroSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: categorySymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(categoryTint)
                    .frame(width: 48, height: 48)
                    .background(
                        Circle()
                            .fill(categoryTint.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(transaction.category?.name ?? "Uncategorized")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)

                    HStack(spacing: 6) {
                        Text(transaction.type.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(amountTint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(amountTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))

                        if let friend = transaction.friend {
                            Text("Friend: \(friend.name)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.brandEmerald)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.18 : 0.10)))
                        }
                    }
                }
            }

            PrivacyMaskedAmountText(
                amount: signedAmount,
                signed: true,
                colorOverride: amountTint,
                font: .system(size: heroAmountSize, weight: .bold, design: .rounded).monospacedDigit(),
                isPrivacyMasked: isPrivacyMasked
            )
            .minimumScaleFactor(0.7)
            .lineLimit(1)

            if !transaction.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(transaction.note)
                    .font(.body)
                    .foregroundStyle(AppTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(transaction.date.formatted(date: .complete, time: .shortened))
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .padding(.vertical, AppTheme.Spacing.xs)
    }

    // MARK: - Details Rows

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            EditorialSectionHeader("Record Metadata")

            VStack(spacing: 0) {
                metadataRow(
                    title: "Type",
                    value: transaction.type.displayName
                )
                EmeraldSectionDivider()

                metadataRow(
                    title: "Category",
                    value: transaction.category?.isArchived == true
                        ? "\(transaction.category?.name ?? "Category") (Archived)"
                        : (transaction.category?.name ?? "Uncategorized")
                )
                EmeraldSectionDivider()

                metadataRow(
                    title: "Payment Method",
                    value: transaction.paymentMethod.displayName
                )
                EmeraldSectionDivider()

                metadataRow(
                    title: "Recorded",
                    value: transaction.date.formatted(date: .abbreviated, time: .shortened)
                )

                if let friend = transaction.friend {
                    EmeraldSectionDivider()
                    metadataRow(
                        title: "Friend Ledger",
                        value: friend.name,
                        valueTint: AppTheme.brandEmerald
                    )
                }
            }
        }
    }

    private func metadataRow(
        title: String,
        value: String,
        valueTint: Color = AppTheme.textPrimary
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)

            Spacer(minLength: 12)

            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(valueTint)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, AppTheme.Spacing.sm + 2)
    }

    // MARK: - Receipt Section

    private var receiptSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            EditorialSectionHeader("Bill / Receipt Photo") {
                if hasAttachedReceipt {
                    Button("Remove", role: .destructive) {
                        showRemoveReceiptConfirmation = true
                    }
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 36)
                }
            }

            if hasAttachedReceipt {
                receiptPhotoContent
            } else {
                receiptPlaceholder
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                PhotosPicker(
                    selection: $selectedPhotoItem,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Label(
                        hasAttachedReceipt ? "Replace Photo" : "Attach Photo",
                        systemImage: "photo.on.rectangle"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.brandEmerald)
                .disabled(isProcessingMutation)

                if CameraAccessHelper.isCameraHardwareAvailable {
                    Button {
                        Task {
                            switch await CameraAccessHelper.requestCameraAccessIfNeeded() {
                            case .success:
                                isShowingCamera = true
                            case .failure(let error):
                                attachmentErrorMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        Label("Camera", systemImage: "camera")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(AppTheme.brandEmerald)
                    .disabled(isProcessingMutation)
                }
            }
        }
    }

    @ViewBuilder
    private var receiptPhotoContent: some View {
        if let image = previewReceiptImage {
            Button {
                isShowingFullReceipt = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                                .strokeBorder(AppTheme.separator.opacity(0.65), lineWidth: 0.75)
                        )

                    Label("Pinch to Zoom", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.black.opacity(0.62)))
                        .padding(AppTheme.Spacing.sm)
                }
            }
            .buttonStyle(TactileButtonStyle(pressedScale: 0.99))
            .accessibilityLabel("View full receipt photo")
        }
    }

    private var receiptPlaceholder: some View {
        let label = transaction.receiptPhotoFilename == nil
            ? "No Receipt Attached"
            : "Receipt File Unavailable"

        return HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "doc.text.image")
                .font(.title3)
                .foregroundStyle(AppTheme.textSecondary)

            Text(label)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)

            Spacer()
        }
        .padding(.vertical, AppTheme.Spacing.md)
        .padding(.horizontal, AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                .fill(AppTheme.surface.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                .strokeBorder(AppTheme.separator.opacity(0.55), lineWidth: 0.6)
        )
    }

    // MARK: - Delete Action

    private var deleteSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Button(role: .destructive) {
                showDeleteTransactionConfirmation = true
            } label: {
                HStack {
                    Spacer()
                    Label("Delete Transaction", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .frame(minHeight: 48)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                        .fill(AppTheme.negative.opacity(colorScheme == .dark ? 0.14 : 0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                        .strokeBorder(AppTheme.negative.opacity(0.35), lineWidth: 0.75)
                )
            }
            .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
            .disabled(isProcessingMutation)

            if isLinkedToFriend {
                Text("Linked to \(transaction.friend?.name ?? "a friend")'s ledger — deleting also removes the matching friend ledger entry.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    // MARK: - Safe Mutations

    private func replaceReceipt(with rawData: Data) {
        guard !isProcessingMutation else { return }
        isProcessingMutation = true
        attachmentErrorMessage = nil
        defer { isProcessingMutation = false }

        do {
            try PersistenceRecovery.replaceReceipt(
                on: transaction,
                with: rawData,
                in: modelContext
            )
            pendingFailedOperation = nil
            fullReceiptData = rawData
            previewReceiptImage = UIImage(data: rawData)
            loadedReceiptFilename = transaction.receiptPhotoFilename
        } catch let storageError as AttachmentStorageService.StorageError {
            attachmentErrorMessage = storageError.localizedDescription
        } catch {
            attachmentErrorMessage = "The receipt photo could not be saved."
            pendingFailedOperation = .replaceReceipt(rawData)
        }
    }

    private func removeReceipt() {
        guard !isProcessingMutation else { return }
        isProcessingMutation = true
        attachmentErrorMessage = nil
        defer { isProcessingMutation = false }

        do {
            try PersistenceRecovery.removeReceipt(
                from: transaction,
                in: modelContext
            )
            pendingFailedOperation = nil
            fullReceiptData = nil
            previewReceiptImage = nil
            loadedReceiptFilename = nil
        } catch {
            attachmentErrorMessage = "The receipt photo could not be removed."
            pendingFailedOperation = .removeReceipt
        }
    }

    private func deleteTransaction() {
        guard !isProcessingMutation else { return }
        isProcessingMutation = true
        defer { isProcessingMutation = false }

        do {
            if let linkedLedgerEntry = transaction.ledgerEntry {
                try FriendLedgerService.deleteEntry(
                    linkedLedgerEntry,
                    in: modelContext
                )
            } else {
                let receiptFile = transaction.receiptPhotoFilename
                try PersistenceRecovery.deleteTransaction(transaction, in: modelContext)
                AttachmentStorageService.shared.deleteFileIfUnreferenced(receiptFile, in: modelContext)
            }
            pendingFailedOperation = nil
            dismiss()
        } catch {
            pendingFailedOperation = .deleteTransaction
        }
    }

    private func retryFailedOperation(_ operation: FailedDetailOperation) {
        switch operation {
        case .removeReceipt:
            removeReceipt()
        case .replaceReceipt(let data):
            replaceReceipt(with: data)
        case .deleteTransaction:
            deleteTransaction()
        }
    }

    private func loadCachedReceiptPreview() async {
        let filename = transaction.receiptPhotoFilename
        guard let filename else {
            previewReceiptImage = nil
            fullReceiptData = nil
            loadedReceiptFilename = nil
            return
        }
        if loadedReceiptFilename == filename, previewReceiptImage != nil {
            return
        }
        if let cached = AttachmentStorageService.shared.cachedThumbnailImage(
            for: filename,
            maxPixelDimension: 1200
        ) {
            previewReceiptImage = cached
        }
        let thumb = await AttachmentStorageService.shared.loadThumbnailImage(
            for: filename,
            maxPixelDimension: 1200
        )
        let data = await Task.detached(priority: .utility) {
            AttachmentStorageService.shared.loadImageData(filename: filename)
        }.value
        guard !Task.isCancelled, transaction.receiptPhotoFilename == filename else { return }
        loadedReceiptFilename = filename
        previewReceiptImage = thumb ?? data.flatMap { UIImage(data: $0) }
        fullReceiptData = data
    }
}
