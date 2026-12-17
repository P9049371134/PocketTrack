//
//  ReceiptReviewView.swift
//  PocketTrack
//
//  Editable review screen for OCR-extracted receipt fields, reliability badges,
//  candidate selection, active Phase 1 categories, and recognized text inspection.
//

import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ReceiptReviewView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @Bindable var viewModel: ReceiptScannerViewModel
    let categories: [Category]
    let actionButtonTitle: String
    let onReplaceWithDocumentCamera: () -> Void
    let onReplaceWithCamera: () -> Void
    let onPickNewPhoto: () -> Void
    let onConfirmDraft: (ReceiptExpenseDraft) -> Void

    @State private var isShowingFullReceipt = false
    @State private var isShowingRecognizedText = false
    @State private var hasConfirmedDraft = false
    @FocusState private var isAmountFocused: Bool

    private var eligibleCategories: [Category] {
        viewModel.activeExpenseCategories(from: categories)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: AppTheme.sectionSpacing) {
                if !viewModel.allReviewWarnings.isEmpty {
                    warningsSection
                }

                if viewModel.isBlockedPaymentStatus {
                    blockedPaymentAcknowledgementCard
                }

                receiptPreviewCard
                amountCard
                merchantAndNoteCard
                dateCard
                paymentMethodCard
                categoryCard

                if let ocr = viewModel.ocrOutput {
                    recognizedTextDisclosure(ocr)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
            .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedPaymentMethod)
        }
        .background(EmeraldFlowBackdrop())
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            StickyActionBar(
                title: actionButtonTitle,
                subtitle: confirmationSubtitle,
                tint: AppTheme.brandEmerald,
                isDisabled: hasConfirmedDraft
            ) {
                guard !hasConfirmedDraft else { return }
                isAmountFocused = false
                if let draft = viewModel.confirmAndBuildDraft() {
                    hasConfirmedDraft = true
                    onConfirmDraft(draft)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    isAmountFocused = false
                }
            }
        }
        .sheet(isPresented: $isShowingFullReceipt) {
            if let data = viewModel.currentReceiptData {
                ReceiptViewerSheet(
                    imageData: data,
                    title: viewModel.merchant.isEmpty ? "Scanned Receipt" : viewModel.merchant
                )
            }
        }
    }

    private var confirmationSubtitle: String {
        let amountDisplay = viewModel.parsedAmount.map { INRFormatter.string(from: $0) } ?? "Enter amount"
        let methodDisplay = viewModel.selectedPaymentMethod?.displayName ?? "Select UPI/Cash"
        let categoryDisplay = viewModel.selectedCategory?.name ?? "Uncategorized"
        return "\(amountDisplay) • \(methodDisplay) • \(categoryDisplay)"
    }

    // MARK: - Sections

    private var warningsSection: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 8) {
                Label("Review Notices", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)

                ForEach(viewModel.allReviewWarnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var blockedPaymentAcknowledgementCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 8) {
                Label("Payment Not Confirmed as Expense", systemImage: "hand.raised.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.negative)

                Toggle(isOn: $viewModel.hasAcknowledgedBlockedStatus) {
                    Text("I verified this payment completed and want to log it as an expense")
                        .font(.caption.weight(.medium))
                }
                .tint(AppTheme.brandEmerald)
            }
        }
    }

    private var receiptPreviewCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Receipt Image")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let source = viewModel.inputSource {
                        Text(source.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                #if canImport(UIKit)
                if let data = viewModel.currentReceiptData, let uiImage = UIImage(data: data) {
                    Button {
                        isShowingFullReceipt = true
                    } label: {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .frame(height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75)
                            )
                            .overlay(alignment: .bottomTrailing) {
                                Label("Inspect", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .padding(8)
                            }
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
                    .accessibilityLabel("Scanned receipt thumbnail")
                    .accessibilityHint("Opens full-screen zoomable receipt")
                }
                #endif

                HStack(spacing: 10) {
                    if DocumentCameraAccessHelper.isSupported {
                        Button(action: onReplaceWithDocumentCamera) {
                            Label("Rescan", systemImage: "doc.viewfinder")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                    } else if CameraAccessHelper.isCameraHardwareAvailable {
                        Button(action: onReplaceWithCamera) {
                            Label("Retake", systemImage: "camera")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button(action: onPickNewPhoto) {
                        Label("Replace Photo", systemImage: "photo.on.rectangle")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var amountCard: some View {
        let reliability = viewModel.parseResult?.amount.reliability ?? .missing

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Total Amount (INR)")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    reliabilityBadge(reliability)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("₹")
                        .font(.title.weight(.bold))
                        .foregroundStyle(AppTheme.negative)

                    TextField("0", text: $viewModel.amountText)
                        .keyboardType(.decimalPad)
                        .focused($isAmountFocused)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }

                if let candidates = viewModel.parseResult?.amountCandidates, candidates.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Detected Amount Candidates")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(candidates) { candidate in
                                    let isChosen = viewModel.parsedAmount == candidate.amount
                                    Button {
                                        viewModel.applyAmountCandidate(candidate)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(INRFormatter.string(from: candidate.amount))
                                                .font(.caption.weight(.bold))
                                            if let label = candidate.label {
                                                Text(label)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: AppTheme.Radius.small, style: .continuous)
                                                .fill(isChosen ? AppTheme.brandEmerald.opacity(0.16) : AppTheme.controlBackground)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AppTheme.Radius.small, style: .continuous)
                                                .strokeBorder(isChosen ? AppTheme.brandEmerald : Color.clear, lineWidth: 1.2)
                                        )
                                    }
                                    .buttonStyle(TactileButtonStyle())
                                }
                            }
                        }
                    }
                }

                if let validationError = viewModel.validationMessage {
                    InlineNoticeView(message: validationError, tone: .error)
                }
            }
        }
    }

    private var merchantAndNoteCard: some View {
        let reliability = viewModel.parseResult?.merchant.reliability ?? .missing

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Merchant / Shop Name")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    reliabilityBadge(reliability)
                }

                TextField("e.g., DMart, Swiggy, Indian Oil", text: $viewModel.merchant)
                    .font(.body.weight(.medium))
                    .textInputAutocapitalization(.words)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                            .fill(AppTheme.controlBackground)
                    )

                if let invoiceNumber = viewModel.parseResult?.invoiceNumber {
                    LabeledContent("Invoice / Bill Ref") {
                        Text(invoiceNumber)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Additional Note (Optional)")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)

                    TextField("Add context (combined into transaction note)", text: $viewModel.additionalNote, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.subheadline)
                }
            }
        }
    }

    private var dateCard: some View {
        let reliability = viewModel.parseResult?.date.reliability ?? .missing

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Date & Time")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if viewModel.hasDetectedReceiptDate {
                        reliabilityBadge(reliability)
                    } else {
                        Text("Default (Today)")
                            .font(AppTheme.Typography.badge)
                            .foregroundStyle(AppTheme.warning)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.warning.opacity(0.14)))
                    }
                }

                DatePicker(
                    "Transaction Date",
                    selection: $viewModel.date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(.subheadline.weight(.medium))

                if let candidates = viewModel.parseResult?.dateCandidates, candidates.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(candidates) { candidate in
                                Button(candidate.sourceText) {
                                    viewModel.applyDateCandidate(candidate)
                                }
                                .font(.caption2.weight(.semibold))
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
        }
    }

    private var paymentMethodCard: some View {
        let indicator = viewModel.parseResult?.paymentIndicator ?? .unknown
        let reliability: ExtractionReliability = switch indicator {
        case .supported: .high
        case .unsupported: .low
        case .unknown: .missing
        }

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Payment Method")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    reliabilityBadge(reliability)
                }

                if case .unsupported(let label, _) = indicator {
                    InlineNoticeView(
                        message: "Detected \(label), which is not supported. Select UPI or Cash below, or cancel.",
                        tone: .warning
                    )
                } else if viewModel.selectedPaymentMethod == nil {
                    InlineNoticeView(
                        message: "Payment method was not explicitly found on this receipt. Select UPI or Cash.",
                        tone: .info
                    )
                }

                HStack(spacing: AppTheme.Spacing.md) {
                    ForEach(PaymentMethod.allCases) { method in
                        let isSelected = viewModel.selectedPaymentMethod == method
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                                viewModel.selectedPaymentMethod = method
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: method.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                Text(method.displayName)
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .fill(isSelected ? AppTheme.brandEmerald.opacity(0.16) : AppTheme.controlBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(isSelected ? AppTheme.brandEmerald : Color.clear, lineWidth: 1.5)
                            )
                            .foregroundStyle(isSelected ? AppTheme.brandEmerald : .primary)
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var categoryCard: some View {
        let suggestions = [viewModel.categorySuggestion?.primary].compactMap { $0 }
            + (viewModel.categorySuggestion?.alternatives ?? [])

        return VStack(spacing: 12) {
            if !suggestions.isEmpty {
                SummaryCardView {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Suggested Categories")
                                .font(AppTheme.Typography.fieldLabel)
                                .foregroundStyle(.secondary)
                            Spacer()
                            reliabilityBadge(.medium)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(suggestions) { suggestion in
                                    let isSelected = viewModel.selectedCategory?.id == suggestion.categoryID
                                    let tint = AppTheme.accessibleCategoryTint(hex: suggestion.colorHex, colorScheme: colorScheme)

                                    Button {
                                        viewModel.applyCategorySuggestion(suggestion, from: categories)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: suggestion.iconName)
                                                .font(.caption.weight(.semibold))
                                            Text(suggestion.categoryName)
                                                .font(.caption.weight(.semibold))
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(
                                            Capsule().fill(isSelected ? tint.opacity(0.20) : AppTheme.controlBackground)
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(isSelected ? tint : Color.clear, lineWidth: 1.2)
                                        )
                                        .foregroundStyle(isSelected ? tint : .primary)
                                    }
                                    .buttonStyle(TactileButtonStyle())
                                }
                            }
                        }

                        if let primary = viewModel.categorySuggestion?.primary {
                            Text("Suggestion basis: \(primary.reason)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            CategorySelectorGrid(
                categories: eligibleCategories,
                selectedCategory: $viewModel.selectedCategory
            )
        }
    }

    private func recognizedTextDisclosure(_ ocr: OCRRecognitionOutput) -> some View {
        SummaryCardView {
            DisclosureGroup(isExpanded: $isShowingRecognizedText) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("OCR Duration: \(String(format: "%.2fs", ocr.durationSeconds)) • Avg Vision Confidence: \(Int((ocr.averageConfidence * 100).rounded()))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(ocr.fullText)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.small, style: .continuous)
                                .fill(AppTheme.controlBackground)
                        )
                }
                .padding(.top, 8)
            } label: {
                Label("View Recognized Text", systemImage: "doc.plaintext")
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    private func reliabilityBadge(_ reliability: ExtractionReliability) -> some View {
        let tint: Color = switch reliability {
        case .high: AppTheme.positive
        case .medium: AppTheme.brandEmerald
        case .low, .ambiguous: AppTheme.warning
        case .missing: .secondary
        }

        return Text(reliability.badgeTitle)
            .font(AppTheme.Typography.badge)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}
