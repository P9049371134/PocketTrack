//
//  ReceiptScannerView.swift
//  PocketTrack
//
//  Unified offline receipt capture, photo import, multi-page selection,
//  Vision OCR progress, error fallback, and review flow.
//

import PhotosUI
import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ReceiptScannerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]

    let existingAttachmentData: Data?
    let confirmActionTitle: String
    let onDraftReady: (ReceiptExpenseDraft) -> Void

    @State private var viewModel = ReceiptScannerViewModel()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isShowingPhotosPicker = false
    @State private var isShowingDocumentCamera = false
    @State private var isShowingFallbackCamera = false
    @State private var cameraAlertMessage: String?
    @State private var didAutoStartExisting = false

    init(
        existingAttachmentData: Data? = nil,
        confirmActionTitle: String = "Review & Confirm Expense",
        onDraftReady: @escaping (ReceiptExpenseDraft) -> Void
    ) {
        self.existingAttachmentData = existingAttachmentData
        self.confirmActionTitle = confirmActionTitle
        self.onDraftReady = onDraftReady
    }

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.isShowingReview {
                    VStack(spacing: 0) {
                        if viewModel.pageImagesData.count > 1 {
                            multiPageSelectorBar
                        }
                        ReceiptReviewView(
                            viewModel: viewModel,
                            categories: allCategories,
                            actionButtonTitle: confirmActionTitle,
                            onReplaceWithDocumentCamera: { launchDocumentScanner() },
                            onReplaceWithCamera: { launchFallbackCamera() },
                            onPickNewPhoto: { isShowingPhotosPicker = true },
                            onConfirmDraft: { draft in
                                onDraftReady(draft)
                                dismiss()
                            }
                        )
                    }
                } else {
                    scannerLandingBody
                }
            }
            .background(EmeraldFlowBackdrop())
            .navigationTitle("Scan Receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        viewModel.cancelProcessing()
                        dismiss()
                    }
                }

                if viewModel.isShowingReview {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New Scan") {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.resetForNewScan()
                            }
                        }
                    }
                }
            }
            .photosPicker(
                isPresented: $isShowingPhotosPicker,
                selection: $selectedPhotoItem,
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        viewModel.startScan(
                            pages: [data],
                            source: .photoLibrary,
                            categories: allCategories,
                            in: modelContext
                        )
                    } else {
                        viewModel.errorMessage = "The selected photo could not be loaded."
                    }
                    selectedPhotoItem = nil
                }
            }
            #if canImport(VisionKit) && canImport(UIKit)
            .fullScreenCover(isPresented: $isShowingDocumentCamera) {
                DocumentCameraView(
                    onPagesScanned: { pages in
                        viewModel.startScan(
                            pages: pages,
                            source: .documentCamera,
                            categories: allCategories,
                            in: modelContext
                        )
                    },
                    onError: { message in
                        viewModel.errorMessage = message
                    }
                )
                .ignoresSafeArea()
            }
            #endif
            #if canImport(UIKit)
            .fullScreenCover(isPresented: $isShowingFallbackCamera) {
                CameraPickerView { capturedData in
                    viewModel.startScan(
                        pages: [capturedData],
                        source: .camera,
                        categories: allCategories,
                        in: modelContext
                    )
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
            .onAppear {
                if !didAutoStartExisting, let existingAttachmentData {
                    didAutoStartExisting = true
                    viewModel.startScan(
                        pages: [existingAttachmentData],
                        source: .existingAttachment,
                        categories: allCategories,
                        in: modelContext
                    )
                }
            }
            .onDisappear {
                viewModel.cancelProcessing()
            }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - Scanner Landing & Processing UI

    private var scannerLandingBody: some View {
        ScrollView {
            VStack(spacing: AppTheme.sectionSpacing) {
                privacyNoticeCard

                if viewModel.processingStage.isProcessing {
                    processingCard
                } else {
                    inputOptionsCard
                }

                if let error = viewModel.errorMessage {
                    errorAndFallbackCard(error)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .animation(AppMotion.snappy(reduceMotion), value: viewModel.processingStage)
        }
    }

    private var privacyNoticeCard: some View {
        SummaryCardView {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.brandEmerald)

                VStack(alignment: .leading, spacing: 4) {
                    Text("100% On-Device Processing")
                        .font(.subheadline.weight(.semibold))
                    Text("PocketTrack scans bills and UPI screenshots locally on your iPhone using Apple Vision. Receipts are never uploaded and nothing is saved until you confirm.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var processingCard: some View {
        SummaryCardView {
            VStack(spacing: 16) {
                #if canImport(UIKit)
                if let data = viewModel.currentReceiptData, let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 200)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous))
                }
                #endif

                ProgressView()
                    .controlSize(.large)

                Text(viewModel.processingStage.statusMessage ?? "Reading receipt...")
                    .font(.subheadline.weight(.semibold))

                Button("Cancel Scan", role: .cancel) {
                    viewModel.cancelProcessing()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private var inputOptionsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose Receipt Source")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                if DocumentCameraAccessHelper.isSupported {
                    Button {
                        launchDocumentScanner()
                    } label: {
                        Label("Scan Physical Receipt", systemImage: "doc.viewfinder.fill")
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                } else if CameraAccessHelper.isCameraHardwareAvailable {
                    Button {
                        launchFallbackCamera()
                    } label: {
                        Label("Take Receipt Photo", systemImage: "camera.fill")
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                }

                Button {
                    isShowingPhotosPicker = true
                } label: {
                    Label("Upload Receipt or UPI Screenshot", systemImage: "photo.on.rectangle.angled")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                if let existingAttachmentData {
                    Button {
                        viewModel.startScan(
                            pages: [existingAttachmentData],
                            source: .existingAttachment,
                            categories: allCategories,
                            in: modelContext
                        )
                    } label: {
                        Label("Scan Attached Receipt Photo", systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                }

                if !DocumentCameraAccessHelper.isSupported {
                    Text("Document edge scanning is unavailable on this device/simulator. You can still upload a receipt photo or screenshot from Photos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func errorAndFallbackCard(_ message: String) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                InlineNoticeView(message: message, tone: .error)

                if viewModel.hasPages {
                    HStack(spacing: 10) {
                        Button {
                            viewModel.retryCurrentPage(categories: allCategories, in: modelContext)
                        } label: {
                            Label("Retry OCR", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            viewModel.enterManualFallback(categories: allCategories)
                        } label: {
                            Label("Enter Manually", systemImage: "square.and.pencil")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.brandEmerald)
                    }
                }
            }
        }
    }

    private var multiPageSelectorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(viewModel.pageImagesData.enumerated()), id: \.offset) { index, _ in
                    let isSelected = viewModel.selectedPageIndex == index
                    Button {
                        viewModel.selectPage(at: index, categories: allCategories, in: modelContext)
                    } label: {
                        Text("Page \(index + 1)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(isSelected ? AppTheme.brandEmerald : AppTheme.controlBackground)
                            )
                            .foregroundStyle(isSelected ? AppTheme.onBrandEmerald : .primary)
                    }
                    .buttonStyle(TactileButtonStyle())
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    // MARK: - Hardware Launchers

    private func launchDocumentScanner() {
        Task {
            switch await DocumentCameraAccessHelper.requestAccessIfNeeded() {
            case .success:
                isShowingDocumentCamera = true
            case .failure(let error):
                cameraAlertMessage = error.localizedDescription
            }
        }
    }

    private func launchFallbackCamera() {
        Task {
            switch await CameraAccessHelper.requestCameraAccessIfNeeded() {
            case .success:
                isShowingFallbackCamera = true
            case .failure(let error):
                cameraAlertMessage = error.localizedDescription
            }
        }
    }
}
