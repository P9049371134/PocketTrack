//
//  TransactionFormView.swift
//  PocketTrack
//

import PhotosUI
import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One-handed Add / Edit Transaction sheet supporting INR Decimal entry,
/// Expense/Income toggle, category chips, UPI/Cash payment rail selection, date/time,
/// note, and optional bill/receipt photo attachment immediately before Save.
struct TransactionFormView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]

    @State private var viewModel: TransactionFormViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isShowingCamera = false
    @State private var isShowingReceiptScanner = false
    @State private var isShowingSmartAdd = false
    @State private var scannerSeedData: Data?
    @State private var pendingOverwriteDraft: ReceiptExpenseDraft?
    @State private var pendingSmartOverwriteDraft: SmartPersonalTransactionDraft?
    @State private var isShowingFullPreview = false
    @State private var cameraAlertMessage: String?
    @State private var showDeleteConfirmation = false
    @State private var showDiscardChangesConfirmation = false
    @FocusState private var isAmountFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var currencySymbolSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var amountInputSize: CGFloat = 40

    private let onSaveCompleted: (() -> Void)?

    init(
        transaction: Transaction? = nil,
        receiptDraft: ReceiptExpenseDraft? = nil,
        smartDraft: SmartPersonalTransactionDraft? = nil,
        onSaveCompleted: (() -> Void)? = nil
    ) {
        _viewModel = State(
            initialValue: TransactionFormViewModel(
                transaction: transaction,
                receiptDraft: receiptDraft,
                smartDraft: smartDraft
            )
        )
        self.onSaveCompleted = onSaveCompleted
    }

    private var matchingCategories: [Category] {
        viewModel.availableCategories(from: allCategories)
    }

    private var accentSemanticColor: Color {
        viewModel.selectedType == .income ? AppTheme.positive : AppTheme.negative
    }

    var body: some View {
        NavigationStack {
            applySecondaryModals(
                to: applyLifecycleModifiers(to: formScrollContent)
            )
        }
        .presentationDragIndicator(.visible)
    }

    private var formScrollContent: some View {
        ScrollView {
                VStack(spacing: 16) {
                    typeSelectorCard

                    if !viewModel.isEditing {
                        quickAssistBannerCard
                    }

                    amountInputCard
                    categorySelectorCard
                    paymentMethodCard
                    detailsCard

                    if viewModel.selectedType == .expense {
                        billPhotoCard
                    }

                    if let saveError = viewModel.saveErrorMessage {
                        VStack(alignment: .leading, spacing: 8) {
                            InlineNoticeView(message: saveError, tone: .error)
                            HStack(spacing: 12) {
                                Button("Retry") {
                                    isAmountFocused = false
                                    if viewModel.save(in: modelContext) {
                                        onSaveCompleted?()
                                        dismiss()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(accentSemanticColor)
                                .disabled(viewModel.isSaving)

                                Button("Cancel", role: .cancel) {
                                    dismiss()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    if viewModel.isEditing {
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            Label("Delete Transaction", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.negative)
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedType)
                .animation(AppMotion.smooth(reduceMotion), value: viewModel.hasDisplayedReceipt)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
            }
    }

    @ViewBuilder
    private func applyLifecycleModifiers<Content: View>(to content: Content) -> some View {
        content
            .background(AppTheme.screenBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(viewModel.hasUserEnteredValues)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if viewModel.hasUserEnteredValues {
                            isAmountFocused = false
                            showDiscardChangesConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        isAmountFocused = false
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                saveBottomBar
            }
            .onAppear {
                viewModel.syncDefaultCategoryIfNeeded(from: allCategories)
                DeepLinkRouter.shared.hasUnsavedEntryDraft = viewModel.hasUserEnteredValues
                if !viewModel.isEditing && !viewModel.isFromReceiptScan && !viewModel.isFromSmartAdd {
                    isAmountFocused = true
                }
            }
            .onChange(of: viewModel.hasUserEnteredValues) { _, hasEdits in
                DeepLinkRouter.shared.hasUnsavedEntryDraft = hasEdits
            }
            .onDisappear {
                DeepLinkRouter.shared.hasUnsavedEntryDraft = false
            }
            .onChange(of: viewModel.selectedType) { _, _ in
                viewModel.syncDefaultCategoryIfNeeded(from: allCategories)
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        viewModel.setReceiptPhotoData(data)
                    } else {
                        viewModel.photoErrorMessage = AttachmentStorageService.StorageError.invalidImageData.localizedDescription
                    }
                    selectedPhotoItem = nil
                }
            }
    }

    @ViewBuilder
    private func applySecondaryModals<Content: View>(to content: Content) -> some View {
        content
            .sheet(isPresented: $isShowingFullPreview) {
                if let receiptData = viewModel.displayedReceiptData {
                    ReceiptViewerSheet(imageData: receiptData, title: "Bill Photo")
                }
            }
            .sheet(isPresented: $isShowingReceiptScanner) {
                ReceiptScannerView(
                    existingAttachmentData: scannerSeedData,
                    confirmActionTitle: "Use Extracted Details"
                ) { draft in
                    if viewModel.hasUserEnteredValues {
                        pendingOverwriteDraft = draft
                    } else {
                        viewModel.applyReceiptDraft(draft, categories: allCategories)
                    }
                }
            }
            .sheet(isPresented: $isShowingSmartAdd) {
                SmartAddView(
                    restrictToPersonalTransactions: true,
                    actionButtonTitle: "Use Details"
                ) { confirmed in
                    if case .personal(let draft) = confirmed {
                        if viewModel.hasUserEnteredValues {
                            pendingSmartOverwriteDraft = draft
                        } else {
                            viewModel.applySmartDraft(draft, categories: allCategories)
                        }
                    }
                }
            }
            .confirmationDialog(
                "Discard unsaved changes?",
                isPresented: $showDiscardChangesConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) {
                    dismiss()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your entered transaction changes have not been saved.")
            }
            .confirmationDialog(
                "Replace existing transaction details?",
                isPresented: Binding(
                    get: { pendingSmartOverwriteDraft != nil },
                    set: { if !$0 { pendingSmartOverwriteDraft = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let draft = pendingSmartOverwriteDraft {
                    Button("Replace with Smart Add") {
                        viewModel.applySmartDraft(draft, categories: allCategories)
                        pendingSmartOverwriteDraft = nil
                    }
                }
                Button("Keep Current Details", role: .cancel) {
                    pendingSmartOverwriteDraft = nil
                }
            } message: {
                Text("You already entered transaction details. Replace them with the Smart Add details?")
            }
            .confirmationDialog(
                "Replace existing transaction details?",
                isPresented: Binding(
                    get: { pendingOverwriteDraft != nil },
                    set: { if !$0 { pendingOverwriteDraft = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let draft = pendingOverwriteDraft {
                    Button("Replace with Scanned Receipt") {
                        viewModel.applyReceiptDraft(draft, categories: allCategories)
                        pendingOverwriteDraft = nil
                    }
                }
                Button("Keep Current Details", role: .cancel) {
                    pendingOverwriteDraft = nil
                }
            } message: {
                Text("You already entered transaction details. Replace them with the extracted receipt values?")
            }
            .alert(
                viewModel.selectedType == .income ? "Possible Duplicate Income" : "Possible Duplicate Expense",
                isPresented: Binding(
                    get: { !viewModel.duplicateMatches.isEmpty },
                    set: { if !$0 { viewModel.duplicateMatches = [] } }
                )
            ) {
                Button("Save Anyway") {
                    if viewModel.saveIgnoringDuplicates(in: modelContext) {
                        onSaveCompleted?()
                        dismiss()
                    }
                }
                Button("Review", role: .cancel) {
                    viewModel.duplicateMatches = []
                }
            } message: {
                let kindWord = viewModel.selectedType == .income ? "income" : "expense"
                if let first = viewModel.duplicateMatches.first {
                    let noteLabel = first.note.isEmpty ? viewModel.selectedType.displayName : first.note
                    Text("A similar \(kindWord) already exists. Do you want to continue?\n\nExisting: \(INRFormatter.string(from: first.amount)) • \(noteLabel) • \(first.date.formatted(.dateTime.day().month(.abbreviated).year()))")
                } else {
                    Text("A similar \(kindWord) already exists. Do you want to continue?")
                }
            }
            #if canImport(UIKit)
            .fullScreenCover(isPresented: $isShowingCamera) {
                CameraPickerView { capturedData in
                    viewModel.setReceiptPhotoData(capturedData)
                }
                .ignoresSafeArea()
            }
            #endif
            .alert(
                "Camera Unavailable",
                isPresented: Binding(
                    get: { cameraAlertMessage != nil },
                    set: { if !$0 { cameraAlertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    cameraAlertMessage = nil
                }
            } message: {
                Text(cameraAlertMessage ?? "")
            }
            .confirmationDialog(
                "Delete this transaction?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Transaction", role: .destructive) {
                    if viewModel.delete(in: modelContext) {
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This action permanently removes the transaction from local storage.")
            }
    }

    private var typeSelectorCard: some View {
        Picker("Transaction Type", selection: $viewModel.selectedType) {
            ForEach(TransactionFormViewModel.supportedTypes) { type in
                Text(type.displayName).tag(type)
            }
        }
        .pickerStyle(.segmented)
    }

    private var quickAssistBannerCard: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            SummaryCardView(padding: AppTheme.Spacing.md) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.title3)
                        .foregroundStyle(AppTheme.brandEmerald)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Describe Transaction")
                            .font(.subheadline.weight(.semibold))
                        Text("Auto-fill from plain English, Hinglish, or Marathi offline")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Smart Add") {
                        isAmountFocused = false
                        isShowingSmartAdd = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandNavy)
                }
            }

            if viewModel.selectedType == .expense {
                scanReceiptBannerCard
            }
        }
    }

    private var scanReceiptBannerCard: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            HStack(spacing: 12) {
                Image(systemName: "doc.viewfinder.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.brandEmerald)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-fill from Receipt")
                        .font(.subheadline.weight(.semibold))
                    Text("Scan bill or UPI screenshot offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let existingData = viewModel.displayedReceiptData {
                    Button("Scan Photo") {
                        scannerSeedData = existingData
                        isShowingReceiptScanner = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                } else {
                    Button("Scan Receipt") {
                        scannerSeedData = nil
                        isShowingReceiptScanner = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                }
            }
        }
    }

    // 1. Amount
    private var amountInputCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Amount (INR)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(viewModel.selectedType.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accentSemanticColor)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("₹")
                        .font(.system(size: currencySymbolSize, weight: .bold, design: .rounded))
                        .foregroundStyle(accentSemanticColor)

                    TextField("0", text: $viewModel.amountText)
                        .keyboardType(.decimalPad)
                        .focused($isAmountFocused)
                        .font(.system(size: amountInputSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .submitLabel(.done)
                }

                if let validationMessage = viewModel.validationMessage {
                    InlineNoticeView(message: validationMessage, tone: .error)
                } else if let validAmount = viewModel.parsedAmount {
                    Text("Formatted: \(INRFormatter.string(from: validAmount))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // 2. Category
    private var categorySelectorCard: some View {
        CategorySelectorGrid(
            categories: matchingCategories,
            selectedCategory: $viewModel.selectedCategory
        )
    }

    // 3. Payment Method
    private var paymentMethodCard: some View {
        PaymentMethodSelectorCard(selection: $viewModel.selectedPaymentMethod)
    }

    // 4. Date and Time + 5. Note
    private var detailsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                DatePicker(
                    "Date & Time",
                    selection: $viewModel.date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(.subheadline.weight(.medium))

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Note")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField("Add a note (optional)", text: $viewModel.note, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.subheadline)
                }
            }
        }
    }

    // 6. Bill Photo (Optional) — immediately AFTER Note and BEFORE Save button
    private var billPhotoCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Bill Photo (Optional)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if viewModel.hasDisplayedReceipt {
                        Button(role: .destructive) {
                            viewModel.removeReceiptPhoto()
                        } label: {
                            Label("Remove Photo", systemImage: "trash")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                #if canImport(UIKit)
                if let receiptData = viewModel.displayedReceiptData,
                   let uiImage = UIImage(data: receiptData) {
                    Button {
                        isShowingFullPreview = true
                    } label: {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .frame(height: 170)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75)
                            )
                            .overlay(alignment: .bottomTrailing) {
                                Label("Tap to Preview", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .padding(8)
                            }
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
                    .accessibilityLabel("Attached bill photo preview")
                    .accessibilityHint("Opens full-screen receipt preview")
                }
                #endif

                HStack(spacing: 10) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label(
                            viewModel.hasDisplayedReceipt ? "Change Photo" : "Add Bill Photo",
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
                                    cameraAlertMessage = error.localizedDescription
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

                if let photoError = viewModel.photoErrorMessage {
                    InlineNoticeView(message: photoError, tone: .error)
                }
            }
        }
    }

    // 7. Save button
    private var saveBottomBar: some View {
        StickyActionBar(
            title: viewModel.saveButtonTitle,
            tint: accentSemanticColor,
            isDisabled: viewModel.isSaving
        ) {
            isAmountFocused = false
            if viewModel.save(in: modelContext) {
                onSaveCompleted?()
                dismiss()
            }
        }
    }
}

#Preview("Add Transaction") {
    TransactionFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
