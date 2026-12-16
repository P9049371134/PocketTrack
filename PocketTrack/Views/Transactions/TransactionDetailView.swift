//
//  TransactionDetailView.swift
//  PocketTrack
//

import PhotosUI
import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Detail view for saved personal transactions displaying metadata, optional bill/receipt photo
/// with full-screen inspection, replace/remove photo controls, and Edit/Delete actions.
struct TransactionDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Bindable var transaction: Transaction

    private enum FailedDetailOperation {
        case removeReceipt
        case replaceReceipt(Data)
        case deleteTransaction
    }

    @State private var isPresentingEditSheet = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isShowingCamera = false
    @State private var isShowingFullReceipt = false
    @State private var showRemoveReceiptConfirmation = false
    @State private var showDeleteTransactionConfirmation = false
    @State private var isProcessingMutation = false
    @State private var pendingFailedOperation: FailedDetailOperation?
    @State private var attachmentErrorMessage: String?
    @ScaledMetric(relativeTo: .largeTitle) private var heroAmountSize: CGFloat = 32

    private var isExpense: Bool {
        transaction.type == .expense
    }

    private var signedAmount: Decimal {
        switch transaction.type {
        case .income, .friendRepayment:
            return transaction.amount
        case .expense, .friendPayment:
            return -transaction.amount
        }
    }

    private var receiptImageData: Data? {
        guard isExpense else { return nil }
        return AttachmentStorageService.shared.loadImageData(filename: transaction.receiptPhotoFilename)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                amountHeroCard
                detailsCard

                if isExpense {
                    receiptSectionCard
                }

                Button(role: .destructive) {
                    showDeleteTransactionConfirmation = true
                } label: {
                    Label("Delete Transaction", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.negative)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(AppTheme.screenBackground)
        .navigationTitle(transaction.type.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") {
                    isPresentingEditSheet = true
                }
            }
        }
        .sheet(isPresented: $isPresentingEditSheet) {
            TransactionFormView(transaction: transaction)
        }
        .sheet(isPresented: $isShowingFullReceipt) {
            if let data = receiptImageData {
                ReceiptViewerSheet(
                    imageData: data,
                    title: transaction.category?.name ?? "Receipt"
                )
            }
        }
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $isShowingCamera) {
            CameraPickerView { capturedData in
                replaceReceipt(with: capturedData)
            }
            .ignoresSafeArea()
        }
        #endif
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
            "Remove bill photo?",
            isPresented: $showRemoveReceiptConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove Photo", role: .destructive) {
                removeReceipt()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The transaction amount and details will remain saved.")
        }
        .confirmationDialog(
            "Delete this transaction?",
            isPresented: $showDeleteTransactionConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Transaction", role: .destructive) {
                deleteTransaction()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This action permanently removes the transaction from local storage.")
        }
        .alert(
            pendingFailedOperation == nil ? "Attachment Notice" : "Action Could Not Be Completed",
            isPresented: Binding(
                get: { attachmentErrorMessage != nil },
                set: {
                    if !$0 {
                        attachmentErrorMessage = nil
                        pendingFailedOperation = nil
                    }
                }
            )
        ) {
            if let failedOp = pendingFailedOperation {
                Button("Retry") {
                    attachmentErrorMessage = nil
                    pendingFailedOperation = nil
                    retryFailedOperation(failedOp)
                }
                Button("Cancel", role: .cancel) {
                    attachmentErrorMessage = nil
                    pendingFailedOperation = nil
                }
            } else {
                Button("OK", role: .cancel) {
                    attachmentErrorMessage = nil
                }
            }
        } message: {
            Text(attachmentErrorMessage ?? "")
        }
    }

    private var amountHeroCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(transaction.type.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.balanceColor(for: signedAmount))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(AppTheme.balanceColor(for: signedAmount).opacity(0.12))
                        )
                    Spacer()
                    PaymentMethodBadge(paymentMethod: transaction.paymentMethod)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                AmountText(
                    amount: signedAmount,
                    signed: true,
                    font: .system(size: heroAmountSize, weight: .bold, design: .rounded)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                Text(transaction.date, format: .dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var detailsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Category") {
                    if let category = transaction.category {
                        Label(
                            category.isArchived ? "\(category.name) (Archived)" : category.name,
                            systemImage: CategoryCatalog.safeSymbolName(category.iconName)
                        )
                        .foregroundStyle(AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme))
                    } else {
                        Text("Uncategorized")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)

                Divider()

                LabeledContent("Payment Method", value: transaction.paymentMethod.displayName)
                    .font(.subheadline)

                if !transaction.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Note")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(transaction.note)
                            .font(.subheadline)
                    }
                }
            }
        }
    }

    private var receiptSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Bill / Receipt Photo")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if receiptImageData != nil || transaction.receiptPhotoFilename != nil {
                        Button(role: .destructive) {
                            showRemoveReceiptConfirmation = true
                        } label: {
                            Label("Remove", systemImage: "trash")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                #if canImport(UIKit)
                receiptPhotoContent
                    .animation(AppMotion.smooth(reduceMotion), value: transaction.receiptPhotoFilename)
                #else
                receiptPlaceholder
                #endif

                HStack(spacing: 10) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label(
                            receiptImageData == nil ? "Choose Photo" : "Replace Photo",
                            systemImage: "photo.on.rectangle"
                        )
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)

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
                            Label("Take Photo", systemImage: "camera")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    #if canImport(UIKit)
    @ViewBuilder
    private var receiptPhotoContent: some View {
        if let data = receiptImageData, let uiImage = UIImage(data: data) {
            Button {
                isShowingFullReceipt = true
            } label: {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                            .strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        Label("Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(10)
                    }
            }
            .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
            .transition(.opacity)
            .accessibilityLabel("Attached bill receipt photo")
            .accessibilityHint("Opens full-screen zoomable receipt viewer")
        } else {
            receiptPlaceholder
                .transition(.opacity)
        }
    }
    #endif

    private var receiptPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: transaction.receiptPhotoFilename == nil ? "doc.text.image" : "photo.badge.exclamationmark")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(
                transaction.receiptPhotoFilename == nil
                    ? "No Receipt Attached"
                    : "Receipt File Unavailable"
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            Text(
                transaction.receiptPhotoFilename == nil
                    ? "Attach a bill photo from your gallery or camera for offline reference."
                    : "The stored receipt image could not be found on disk. You can attach a replacement photo."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                .fill(AppTheme.controlBackground.opacity(0.6))
        )
    }

    private func replaceReceipt(with rawData: Data) {
        guard isExpense, !isProcessingMutation else { return }
        isProcessingMutation = true
        defer { isProcessingMutation = false }

        do {
            try PersistenceRecovery.replaceReceipt(
                on: transaction,
                with: rawData,
                in: modelContext,
                attachmentStorage: .shared,
                onPostCommit: { WidgetSnapshotService.scheduleRefresh(in: $0) }
            )
        } catch let storageError as AttachmentStorageService.StorageError {
            pendingFailedOperation = nil
            attachmentErrorMessage = storageError.localizedDescription
        } catch {
            pendingFailedOperation = .replaceReceipt(rawData)
            attachmentErrorMessage = "The receipt could not be replaced."
        }
    }

    private func removeReceipt() {
        guard !isProcessingMutation else { return }
        isProcessingMutation = true
        defer { isProcessingMutation = false }

        do {
            try PersistenceRecovery.removeReceipt(
                from: transaction,
                in: modelContext,
                attachmentStorage: .shared,
                onPostCommit: { WidgetSnapshotService.scheduleRefresh(in: $0) }
            )
        } catch {
            pendingFailedOperation = .removeReceipt
            attachmentErrorMessage = "The receipt could not be removed. Your original receipt is still available."
        }
    }

    private func deleteTransaction() {
        guard !isProcessingMutation else { return }
        isProcessingMutation = true
        defer { isProcessingMutation = false }

        let receiptFile = transaction.receiptPhotoFilename
        do {
            try PersistenceRecovery.deleteTransaction(transaction, in: modelContext)
            AttachmentStorageService.shared.deleteFileIfUnreferenced(receiptFile, in: modelContext)
            WidgetSnapshotService.scheduleRefresh(in: modelContext)
            BudgetService.scheduleAlertEvaluationIfNeeded(in: modelContext)
            dismiss()
        } catch {
            pendingFailedOperation = .deleteTransaction
            attachmentErrorMessage = "The transaction could not be deleted."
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
}

#Preview {
    NavigationStack {
        TransactionDetailView(
            transaction: Transaction(amount: Decimal(450), type: .expense, paymentMethod: .upi, note: "Coffee")
        )
    }
    .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
