//
//  TransactionFormView.swift
//  PocketTrack
//
//  Speed-focused Add / Edit Transaction sheet following the Quiet Financial Instrument
//  design system: immediate Hero Amount entry, toolbar OCR / Smart Add triggers,
//  inline decimal-pad dismissal, sensory feedback, and zero card clutter.
//

import PhotosUI
import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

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
    @State private var saveSuccessTrigger = 0
    @State private var saveErrorTrigger = 0
    @FocusState private var isAmountFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var currencySymbolSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var amountInputSize: CGFloat = 42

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
        AppTheme.brandEmerald
    }

    private var typeBadgeColor: Color {
        viewModel.selectedType == .income ? AppTheme.positive : AppTheme.textSecondary
    }

    var body: some View {
        NavigationStack {
            applySecondaryModals(
                to: applyLifecycleModifiers(to: formScrollContent)
            )
        }
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.success, trigger: saveSuccessTrigger) { _, _ in
            AppAppearanceSettings.shared.hapticsEnabled
        }
        .sensoryFeedback(.error, trigger: saveErrorTrigger) { _, _ in
            AppAppearanceSettings.shared.hapticsEnabled
        }
        .sensoryFeedback(.selection, trigger: viewModel.selectedType) { _, _ in
            AppAppearanceSettings.shared.hapticsEnabled
        }
    }

    private var formScrollContent: some View {
        ScrollView {
            VStack(spacing: AppTheme.Spacing.lg) {
                typeSelectorCard
                amountHeroCard
                categorySelectorCard
                paymentMethodCard
                detailsCard

                if viewModel.selectedType == .expense {
                    billPhotoCard
                }

                if let saveError = viewModel.saveErrorMessage {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        InlineNoticeView(message: saveError, tone: .error)
                        HStack(spacing: AppTheme.Spacing.md) {
                            Button("Retry") {
                                attemptSave()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(accentSemanticColor)
                            .disabled(viewModel.isSaving || viewModel.hasSaved)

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
                            .padding(.vertical, AppTheme.Spacing.md)
                    }
                    .buttonStyle(.bordered)
                    .tint(AppTheme.negative)
                    .padding(.top, AppTheme.Spacing.xs)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.gutter)
            .padding(.top, AppTheme.Spacing.md)
            .padding(.bottom, AppTheme.Spacing.xl)
            .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedType)
            .animation(AppMotion.smooth(reduceMotion), value: viewModel.hasDisplayedReceipt)
            .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
        }
    }

    @ViewBuilder
    private func applyLifecycleModifiers<Content: View>(to content: Content) -> some View {
        content
            .background(EmeraldFlowBackdrop())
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

                if !viewModel.isEditing {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button {
                            isAmountFocused = false
                            isShowingSmartAdd = true
                        } label: {
                            Label("Smart Add", systemImage: "sparkles")
                        }
                        .accessibilityLabel("Describe transaction with Smart Add")

                        if viewModel.selectedType == .expense {
                            Button {
                                isAmountFocused = false
                                scannerSeedData = viewModel.displayedReceiptData
                                isShowingReceiptScanner = true
                            } label: {
                                Label("Scan Receipt", systemImage: "doc.viewfinder")
                            }
                            .accessibilityLabel("Scan Receipt")
                        }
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
                        saveSuccessTrigger += 1
                        onSaveCompleted?()
                        dismiss()
                    } else {
                        saveErrorTrigger += 1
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

    // 1. Hero Amount Entry (first and fastest focus)
    private var amountHeroCard: some View {
        HeroSurfaceView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text("Amount (INR)")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(AppTheme.textSecondary)

                    Spacer()

                    if isAmountFocused {
                        Button("Done") {
                            isAmountFocused = false
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                    } else {
                        Text(viewModel.selectedType.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(typeBadgeColor)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                    Text("₹")
                        .font(.system(size: currencySymbolSize, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.textPrimary)

                    TextField("0", text: $viewModel.amountText)
                        .keyboardType(.decimalPad)
                        .focused($isAmountFocused)
                        .tint(AppTheme.brandEmerald)
                        .font(.system(size: amountInputSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.textPrimary)
                        .submitLabel(.done)
                }

                if let validationMessage = viewModel.validationMessage {
                    InlineNoticeView(message: validationMessage, tone: .error)
                } else if let validAmount = viewModel.parsedAmount {
                    Text("Formatted: \(INRFormatter.string(from: validAmount))")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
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

    // 4. Date & Note
    private var detailsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                DatePicker(
                    "Date & Time",
                    selection: $viewModel.date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(AppTheme.Typography.rowTitle)

                Divider()
                    .overlay(AppTheme.separator)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Note")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(AppTheme.textSecondary)

                    TextField("Merchant or description (optional)", text: $viewModel.note, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.subheadline)
                }
            }
        }
    }

    // 5. Bill Photo (Optional)
    private var billPhotoCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("Bill Photo (Optional)")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    if viewModel.hasDisplayedReceipt {
                        Button(role: .destructive) {
                            viewModel.removeReceiptPhoto()
                        } label: {
                            Label("Remove", systemImage: "trash")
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
                            .frame(height: 164)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(AppTheme.separator, lineWidth: 0.75)
                            )
                            .overlay(alignment: .bottomTrailing) {
                                Label("Preview", systemImage: "arrow.up.left.and.arrow.down.right")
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

                HStack(spacing: AppTheme.Spacing.md) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label(
                            viewModel.hasDisplayedReceipt ? "Change Photo" : "Add Photo",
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

    // 6. Save button
    private var saveBottomBar: some View {
        StickyActionBar(
            title: viewModel.isSaving ? "Saving…" : viewModel.saveButtonTitle,
            tint: AppTheme.brandEmerald,
            isDisabled: !viewModel.isAmountValid || viewModel.isSaving || viewModel.hasSaved
        ) {
            attemptSave()
        }
    }

    private func attemptSave() {
        isAmountFocused = false
        if viewModel.save(in: modelContext) {
            saveSuccessTrigger += 1
            onSaveCompleted?()
            dismiss()
        } else if viewModel.duplicateMatches.isEmpty {
            saveErrorTrigger += 1
        }
    }
}

#Preview("Add Transaction") {
    TransactionFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
