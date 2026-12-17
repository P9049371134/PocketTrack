//
//  VoiceCaptureView.swift
//  PocketTrack
//
//  Phase 8.7 Intelligent Voice Capture & Multi-Transaction Batch Review:
//  - Preserves Emerald Core live audio responsiveness and dark-first / warm porcelain surfaces
//  - Enforces on-device speech recognition with honest locale offline readiness status
//  - Highlights recognized spoken numbers inside the preserved original transcript
//  - Displays debounced live preliminary transaction detections while listening
//  - Transitions into individually editable, atomically confirmed batch review for multi-transaction speech
//

import SwiftData
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct VoiceCaptureView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
    @Query(sort: \Friend.name) private var allFriends: [Friend]

    @Bindable private var appLockController = AppLockController.shared
    @State private var viewModel = VoiceCaptureViewModel()
    @State private var hasDispatchedAction = false
    @State private var expandedDraftID: UUID?
    @State private var isBatchTranscriptExpanded = false
    @State private var batchSuccessTrigger = 0
    @State private var batchErrorTrigger = 0
    @FocusState private var isTranscriptFocused: Bool

    let onProceedDirect: (SmartAddConfirmedDraft) -> Void
    let onProceedToSmartReview: (String) -> Void

    init(
        initialDemoTranscript: String? = nil,
        onProceedDirect: @escaping (SmartAddConfirmedDraft) -> Void,
        onProceedToSmartReview: @escaping (String) -> Void
    ) {
        self.onProceedDirect = onProceedDirect
        self.onProceedToSmartReview = onProceedToSmartReview
        if let initialDemoTranscript {
            let vm = VoiceCaptureViewModel()
            vm.transcript = initialDemoTranscript
            vm.phase = .readyToReview
            _viewModel = State(initialValue: vm)
        }
    }

    private var hasTranscript: Bool {
        !viewModel.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isListening: Bool {
        if case .listening = viewModel.phase { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    headerCoreSection

                    if isListening || viewModel.phase == .requestingPermissions {
                        waveformSection
                    }

                    if case .permissionDenied(let message) = viewModel.phase {
                        permissionNoticeCard(message: message, showSettingsButton: true)
                    } else if case .unavailableOffline(let message) = viewModel.phase {
                        permissionNoticeCard(message: message, showSettingsButton: true)
                    } else if case .error(let message) = viewModel.phase {
                        permissionNoticeCard(message: message, showSettingsButton: false)
                    }

                    if viewModel.phase == .readyToReview && viewModel.shouldShowBatchReview {
                        batchReviewTranscriptDisclosure
                        batchReviewSection
                    } else {
                        transcriptEditorSection
                        Divider().overlay(AppTheme.separator)

                        if isListening || viewModel.phase == .processing {
                            livePreviewSection
                        } else {
                            singleExtractedPreviewSection
                        }
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.gutter)
                .padding(.top, AppTheme.Spacing.sm)
                .padding(.bottom, AppTheme.Spacing.xxl)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.phase)
                .animation(AppMotion.snappy(reduceMotion), value: expandedDraftID)
            }
            .background(AppTheme.canvas)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Voice Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        viewModel.cancelListening()
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    speechLanguageMenu
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomActionBar
            }
            .onAppear {
                hasDispatchedAction = false
                viewModel.refreshLocaleOptions()
            }
            .task {
                if hasTranscript {
                    viewModel.reparseTranscript(in: modelContext)
                } else if viewModel.phase == .idle {
                    await viewModel.startListening(in: modelContext)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background {
                    viewModel.cancelListening()
                }
            }
            .onChange(of: appLockController.isLocked) { _, isLocked in
                if isLocked {
                    viewModel.cancelListening()
                }
            }
            .onDisappear {
                viewModel.cancelListening()
            }
            .sensoryFeedback(.success, trigger: batchSuccessTrigger) { _, _ in
                AppAppearanceSettings.shared.hapticsEnabled
            }
            .sensoryFeedback(.error, trigger: batchErrorTrigger) { _, _ in
                AppAppearanceSettings.shared.hapticsEnabled
            }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - Language Menu (Honest Offline Asset Reporting)

    private var speechLanguageMenu: some View {
        let offlineReadyOptions = viewModel.localeOptions.filter(\.isOfflineAvailable)
        let unavailableOptions = viewModel.localeOptions.filter { !$0.isOfflineAvailable }

        return Menu {
            if !offlineReadyOptions.isEmpty {
                Section("Available Offline (On-Device)") {
                    ForEach(offlineReadyOptions) { option in
                        Button {
                            selectLocale(option.id)
                        } label: {
                            if viewModel.selectedLocaleIdentifier == option.id {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
            }

            if !unavailableOptions.isEmpty {
                Section("Requires iOS Dictation Download") {
                    ForEach(unavailableOptions) { option in
                        Button {
                            selectLocale(option.id)
                        } label: {
                            Text("\(option.label) — Not downloaded")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe")
                if let activeLabel = viewModel.localeOptions.first(where: { $0.id == viewModel.selectedLocaleIdentifier }) {
                    Text(shortLocaleCode(activeLabel.id))
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .accessibilityLabel("Speech recognition language")
    }

    private func shortLocaleCode(_ id: String) -> String {
        switch id {
        case "en-IN": return "EN-IN"
        case "en-US": return "EN-US"
        case "hi-IN": return "HI"
        case "mr-IN": return "MR"
        default: return id
        }
    }

    private func selectLocale(_ id: String) {
        viewModel.selectedLocaleIdentifier = id
        if isListening {
            Task {
                await viewModel.startListening(in: modelContext)
            }
        }
    }

    // MARK: - 1. Centered Emerald Plasma Listening Hero

    private var headerCoreSection: some View {
        let compactSize: CGFloat = (viewModel.phase == .readyToReview && viewModel.shouldShowBatchReview) ? 88 : 126

        return VStack(spacing: AppTheme.Spacing.md) {
            EmeraldCoreView(
                state: viewModel.phase.coreState,
                size: compactSize,
                audioLevel: viewModel.normalizedAudioLevel,
                isVisible: scenePhase == .active
            )

            VStack(spacing: 4) {
                Text(viewModel.phase.statusLabel)
                    .font(AppTheme.Typography.editorialSection)
                    .foregroundStyle(AppTheme.textPrimary)

                Text("100% on-device · Nothing sent to cloud")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .multilineTextAlignment(.center)

            HStack(spacing: AppTheme.Spacing.sm) {
                if case .listening = viewModel.phase {
                    Button {
                        Task {
                            await viewModel.finishListeningGracefully(in: modelContext)
                        }
                    } label: {
                        Label("Stop Listening", systemImage: "stop.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.negative)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(AppTheme.negative.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                } else {
                    let isRequesting = (viewModel.phase == .requestingPermissions)
                    Button {
                        Task {
                            await viewModel.startListening(in: modelContext)
                        }
                    } label: {
                        Label(hasTranscript ? "Speak Again" : "Speak", systemImage: "mic.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isRequesting ? AppTheme.textSecondary : AppTheme.brandEmerald)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .disabled(isRequesting)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 2. Real Microphone-Driven Waveform

    private var waveformSection: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(Array(viewModel.waveformSamples.enumerated()), id: \.offset) { idx, level in
                let isAccent = idx % 2 == 0
                Capsule()
                    .fill(
                        isAccent
                            ? AppTheme.brandEmerald
                            : AppTheme.brandEmerald.opacity(0.55)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: max(6, level * 50))
                    .animation(AppMotion.snappy(reduceMotion, duration: 0.12), value: level)
            }
        }
        .frame(height: 54)
        .padding(.vertical, AppTheme.Spacing.xs)
        .accessibilityHidden(true)
    }

    // MARK: - 3. Permission / Offline Availability Card

    private func permissionNoticeCard(message: String, showSettingsButton: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            InlineNoticeView(message: message, tone: .warning)

            if showSettingsButton {
                #if canImport(UIKit)
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.brandEmerald)
                .frame(minHeight: 44)
                #endif
            }
        }
    }

    // MARK: - 4. Highlighted & Editable Transcript

    private var transcriptEditorSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack {
                Text(isListening ? "Live transcript" : "Transcript (editable)")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Spacer()
                if isTranscriptFocused {
                    Button("Done") {
                        isTranscriptFocused = false
                        viewModel.reparseTranscript(in: modelContext)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
                }
            }

            if hasTranscript && !isTranscriptFocused {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text(highlightedTranscriptAttributedString)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if !viewModel.highlightedNumberSpans.isEmpty {
                        detectedAmountBadgesRow
                    }
                }
                .padding(AppTheme.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(AppTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .strokeBorder(AppTheme.separator, lineWidth: 0.65)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !isListening else { return }
                    isTranscriptFocused = true
                }
                .accessibilityHint(isListening ? "" : "Double tap to edit transcript")
            }

            if isTranscriptFocused || !hasTranscript {
                TextField(
                    "“I spent hundred on breakfast and fifty on petrol.”",
                    text: $viewModel.transcript,
                    axis: .vertical
                )
                .focused($isTranscriptFocused)
                .font(.body)
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(2...6)
                .padding(AppTheme.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(AppTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .strokeBorder(AppTheme.separator, lineWidth: 0.65)
                )
                .onChange(of: viewModel.transcript) { _, _ in
                    if !isListening {
                        viewModel.reparseTranscript(in: modelContext)
                    }
                }
            }
        }
    }

    private var highlightedTranscriptAttributedString: AttributedString {
        let source = viewModel.transcript
        var attributed = AttributedString(source)
        attributed.foregroundColor = AppTheme.textPrimary

        let ns = source as NSString
        for span in viewModel.highlightedNumberSpans {
            guard span.validationError == nil,
                  !span.isUnsupportedForeignCurrency,
                  span.originalRange.location != NSNotFound,
                  span.originalRange.location + span.originalRange.length <= ns.length,
                  let swiftRange = Range(span.originalRange, in: source),
                  let attrRange = Range(swiftRange, in: attributed) else {
                continue
            }
            attributed[attrRange].foregroundColor = span.isAmbiguous ? AppTheme.warning : AppTheme.brandEmerald
            attributed[attrRange].font = .body.weight(.semibold)
            attributed[attrRange].backgroundColor = (span.isAmbiguous ? AppTheme.warning : AppTheme.brandEmerald).opacity(0.14)
        }
        return attributed
    }

    private var detectedAmountBadgesRow: some View {
        let validSpans = viewModel.highlightedNumberSpans.filter { $0.validationError == nil && $0.amount != nil }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.Spacing.xs) {
                ForEach(validSpans) { span in
                    if let amount = span.amount {
                        HStack(spacing: 4) {
                            Text(INRFormatter.string(from: amount))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                            if span.isAmbiguous {
                                Image(systemName: "questionmark.circle.fill")
                                    .font(.caption2)
                            }
                        }
                        .foregroundStyle(span.isAmbiguous ? AppTheme.warning : AppTheme.brandEmerald)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill((span.isAmbiguous ? AppTheme.warning : AppTheme.brandEmerald).opacity(0.12))
                        )
                    }
                }
            }
        }
    }

    // MARK: - 5a. Live Preliminary Preview (While Listening)

    private var livePreviewSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                Text(liveDetectionHeadline)
                    .font(AppTheme.Typography.editorialSection)
                    .foregroundStyle(AppTheme.textPrimary)
                Spacer()
                if viewModel.detectedTransactionCount > 0 {
                    Text("\(viewModel.detectedTransactionCount)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(AppTheme.brandEmerald)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.14)))
                }
            }

            if viewModel.editableDrafts.isEmpty {
                Text("Speak naturally — e.g. “I spent hundred on breakfast and fifty on petrol.”")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.editableDrafts.enumerated()), id: \.element.id) { index, item in
                        livePreliminaryRow(item: item)
                        if index < viewModel.editableDrafts.count - 1 {
                            Divider().overlay(AppTheme.separator)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.xs)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                        .fill(AppTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                        .strokeBorder(AppTheme.separator, lineWidth: 0.65)
                )

                totalsSummaryRows
            }
        }
    }

    private var liveDetectionHeadline: String {
        switch viewModel.detectedTransactionCount {
        case 0: return "Listening for transactions…"
        case 1: return "1 transaction detected"
        default: return "\(viewModel.detectedTransactionCount) transactions detected"
        }
    }

    private func livePreliminaryRow(item: VoiceDraftItem) -> some View {
        let titleLabel = resolvedPrimaryLabel(for: item)
        let subtitleParts = [
            dateLabel(for: item.date, isMissing: item.dateStatus == .missing),
            item.paymentMethod?.displayName
        ].compactMap { $0 }

        return HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(titleLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)

                Text(subtitleParts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            if let amount = item.parsedAmount {
                HStack(spacing: 4) {
                    if item.amountStatus == .ambiguous {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(AppTheme.warning)
                    }
                    AmountText(
                        amount: amount,
                        colorOverride: item.operation == .income ? AppTheme.positive : AppTheme.textPrimary,
                        font: .subheadline.weight(.bold)
                    )
                }
            } else {
                Text("Amount ?")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)
            }
        }
        .padding(.vertical, 10)
    }

    // MARK: - 5b. Batch Review Transcript Disclosure & Section (Multi-Transaction)

    private var batchReviewTranscriptDisclosure: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Button {
                withAnimation(AppMotion.snappy(reduceMotion)) {
                    isBatchTranscriptExpanded.toggle()
                }
            } label: {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "quote.bubble")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                    Text(viewModel.transcript)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .lineLimit(isBatchTranscriptExpanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: isBatchTranscriptExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .padding(AppTheme.Spacing.md)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(AppTheme.surface)
                )
            }
            .buttonStyle(.plain)

            if isBatchTranscriptExpanded {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    TextField(
                        "Edit transcript",
                        text: $viewModel.transcript,
                        axis: .vertical
                    )
                    .focused($isTranscriptFocused)
                    .font(.subheadline)
                    .lineLimit(2...6)
                    .padding(AppTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.small, style: .continuous)
                            .fill(AppTheme.elevatedSurface)
                    )

                    HStack {
                        Button {
                            isTranscriptFocused = false
                            viewModel.reparseTranscript(in: modelContext)
                        } label: {
                            Label("Reparse Transcript", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.brandEmerald)

                        Spacer()

                        if viewModel.canOfferOptionalLLMRefine {
                            Button {
                                isTranscriptFocused = false
                                Task {
                                    await viewModel.refineWithOptionalLLM(in: modelContext)
                                }
                            } label: {
                                if viewModel.isRefiningWithLLM {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Label("Assist with AI", systemImage: "sparkles")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(viewModel.isRefiningWithLLM)
                        }
                    }
                }
            }
        }
    }

    private var batchReviewSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review transactions")
                        .font(AppTheme.Typography.editorialSection)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("\(viewModel.editableDrafts.count) transactions detected")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                Spacer()

                Button {
                    viewModel.addBlankDraft(in: modelContext)
                    expandedDraftID = viewModel.editableDrafts.last?.id
                } label: {
                    Label("Add", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }

            if viewModel.missingPaymentItemCount > 0 {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text("Missing payment on \(viewModel.missingPaymentItemCount):")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    Button("Set UPI") {
                        viewModel.applyPaymentMethodToMissing(.upi)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(AppTheme.brandEmerald)

                    Button("Set Cash") {
                        viewModel.applyPaymentMethodToMissing(.cash)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(AppTheme.brandEmerald)
                }
            }

            if let globalWarnings = viewModel.batchExtraction?.globalWarnings, !globalWarnings.isEmpty {
                InlineNoticeView(message: globalWarnings.joined(separator: " "), tone: .warning)
            }

            if let batchError = viewModel.batchGlobalError {
                InlineNoticeView(message: batchError, tone: .error)
            }

            VStack(spacing: AppTheme.Spacing.md) {
                ForEach($viewModel.editableDrafts) { $draft in
                    batchDraftCard(draft: $draft)
                }
            }

            totalsSummaryRows
        }
    }

    private func batchDraftCard(draft: Binding<VoiceDraftItem>) -> some View {
        let item = draft.wrappedValue
        let isExpanded = expandedDraftID == item.id
        let itemError = viewModel.batchValidationErrors[item.id]
        let hasUncertainWarning = item.amountStatus == .ambiguous
            || item.dateStatus == .ambiguous
            || item.paymentMethod == nil
            || (item.operation?.isPersonalTransaction == true && item.categoryID == nil)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                Button {
                    withAnimation(AppMotion.snappy(reduceMotion)) {
                        expandedDraftID = isExpanded ? nil : item.id
                    }
                } label: {
                    HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(resolvedPrimaryLabel(for: item))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.textPrimary)
                                .lineLimit(1)

                            HStack(spacing: 6) {
                                Text(dateLabel(for: item.date, isMissing: item.dateStatus == .missing))
                                Text("·")
                                Text(item.paymentMethod?.displayName ?? "Select Payment")
                                    .foregroundStyle(item.paymentMethod == nil ? AppTheme.warning : AppTheme.textSecondary)
                                if !item.note.isEmpty {
                                    Text("·")
                                    Text(item.note)
                                        .lineLimit(1)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        }

                        Spacer(minLength: AppTheme.Spacing.xs)

                        if let parsed = item.parsedAmount {
                            AmountText(
                                amount: parsed,
                                colorOverride: item.operation == .income ? AppTheme.positive : AppTheme.textPrimary,
                                font: .headline.weight(.bold)
                            )
                        } else {
                            Text("Enter ₹")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.warning)
                        }

                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)

                if viewModel.editableDrafts.count > 1 {
                    Button(role: .destructive) {
                        viewModel.removeDraft(id: item.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.negative)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove transaction")
                }
            }

            if let correction = item.correctionSummary {
                Label(correction, systemImage: "arrow.uturn.left.circle.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.brandEmerald)
            }

            if let uncertainty = item.amountUncertaintyReason {
                Label(uncertainty, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.warning)
            } else if hasUncertainWarning && !isExpanded {
                Text("Tap to review highlighted details before saving.")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.warning)
            }

            if let itemError {
                InlineNoticeView(message: itemError, tone: .error)
            }

            if isExpanded {
                Divider().overlay(AppTheme.separator)
                inlineDraftEditor(draft: draft)
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .strokeBorder(itemError != nil ? AppTheme.negative.opacity(0.6) : AppTheme.separator, lineWidth: 0.75)
        )
    }

    private func inlineDraftEditor(draft: Binding<VoiceDraftItem>) -> some View {
        let item = draft.wrappedValue
        let eligibleCats = eligibleCategories(for: item.operation)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    ForEach([SmartTransactionOperation.expense, .income, .friendReceivable, .friendPayable, .friendRepaymentFromFriend, .friendRepaymentToFriend], id: \.id) { op in
                        let selected = item.operation == op
                        Button {
                            draft.wrappedValue.operation = op
                            draft.wrappedValue.operationStatus = .detected
                            viewModel.clearBatchValidationError(for: item.id)
                        } label: {
                            Text(op.displayName)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .frame(minHeight: 36)
                                .background(
                                    Capsule()
                                        .fill(selected ? AppTheme.brandEmerald.opacity(0.16) : AppTheme.elevatedSurface)
                                )
                                .foregroundStyle(selected ? AppTheme.brandEmerald : AppTheme.textPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: 6) {
                    Text("₹")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.brandEmerald)
                    TextField(
                        "Amount",
                        text: Binding(
                            get: { draft.wrappedValue.amountText },
                            set: { newValue in
                                draft.wrappedValue.amountText = DecimalAmountParser.sanitizeInput(newValue)
                                draft.wrappedValue.amountStatus = .detected
                                draft.wrappedValue.amountUncertaintyReason = nil
                                viewModel.clearBatchValidationError(for: item.id)
                            }
                        )
                    )
                    .keyboardType(.decimalPad)
                    .font(.title3.weight(.bold).monospacedDigit())
                }
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.small, style: .continuous)
                        .fill(AppTheme.elevatedSurface)
                )

                if item.amountCandidates.count > 1 {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        ForEach(item.amountCandidates) { cand in
                            Button(INRFormatter.string(from: cand.amount)) {
                                draft.wrappedValue.amountText = DecimalAmountParser.editableString(from: cand.amount)
                                draft.wrappedValue.amountStatus = .detected
                                draft.wrappedValue.amountUncertaintyReason = nil
                                viewModel.clearBatchValidationError(for: item.id)
                            }
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .buttonStyle(.bordered)
                            .tint(AppTheme.brandEmerald)
                        }
                    }
                }
            }

            if item.operation?.isPersonalTransaction != false {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Category")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    Picker(
                        "Category",
                        selection: Binding(
                            get: { draft.wrappedValue.categoryID },
                            set: { newID in
                                draft.wrappedValue.categoryID = newID
                                draft.wrappedValue.categoryStatus = .detected
                                viewModel.clearBatchValidationError(for: item.id)
                            }
                        )
                    ) {
                        Text("Uncategorized").tag(UUID?.none)
                        ForEach(eligibleCats) { category in
                            Text(category.name).tag(UUID?.some(category.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 38)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Friend")
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    Picker(
                        "Friend",
                        selection: Binding(
                            get: { draft.wrappedValue.friendID },
                            set: { newID in
                                draft.wrappedValue.friendID = newID
                                viewModel.clearBatchValidationError(for: item.id)
                            }
                        )
                    ) {
                        Text("Select Friend").tag(UUID?.none)
                        ForEach(allFriends) { friend in
                            Text(friend.name).tag(UUID?.some(friend.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 38)

                    if item.operation == .friendRepaymentFromFriend || item.operation == .friendRepaymentToFriend {
                        Toggle("Allow repayment exceeding current balance as advance", isOn: draft.allowExcessAsAdvance)
                            .font(.caption)
                    }
                }
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                Text("Payment")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                Spacer()
                ForEach([PaymentMethod.upi, .cash], id: \.rawValue) { method in
                    let isSelected = item.paymentMethod == method
                    Button {
                        draft.wrappedValue.paymentMethod = method
                        draft.wrappedValue.paymentStatus = .detected
                        viewModel.clearBatchValidationError(for: item.id)
                    } label: {
                        Text(method.displayName)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(
                                Capsule()
                                    .fill(isSelected ? AppTheme.brandEmerald.opacity(0.18) : AppTheme.elevatedSurface)
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(isSelected ? AppTheme.brandEmerald : Color.clear, lineWidth: 1)
                            )
                            .foregroundStyle(isSelected ? AppTheme.brandEmerald : AppTheme.textPrimary)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                DatePicker(
                    "Date",
                    selection: Binding(
                        get: { draft.wrappedValue.date },
                        set: { newDate in
                            draft.wrappedValue.date = newDate
                            draft.wrappedValue.dateStatus = .detected
                            draft.wrappedValue.isFutureDate = newDate > Calendar.current.startOfDay(for: .now).addingTimeInterval(86400)
                        }
                    ),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(.caption)

                if item.dateStatus == .ambiguous && !item.dateCandidates.isEmpty {
                    HStack(spacing: AppTheme.Spacing.xs) {
                        ForEach(item.dateCandidates) { cand in
                            Button(cand.label) {
                                draft.wrappedValue.date = cand.date
                                draft.wrappedValue.dateStatus = .detected
                                draft.wrappedValue.isFutureDate = Calendar.current.startOfDay(for: cand.date) > Calendar.current.startOfDay(for: .now)
                            }
                            .font(.caption2.weight(.semibold))
                            .buttonStyle(.bordered)
                            .tint(AppTheme.brandEmerald)
                        }
                    }
                }
            }

            TextField(
                "Note / description",
                text: draft.note
            )
            .font(.subheadline)
            .padding(AppTheme.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.small, style: .continuous)
                    .fill(AppTheme.elevatedSurface)
            )
        }
    }

    // MARK: - 5c. Single Transaction Preview

    private var singleExtractedPreviewSection: some View {
        let singleItem = viewModel.editableDrafts.first
        let result = viewModel.parseResult
        let op = singleItem?.operation ?? result?.operation.value
        let amount = singleItem?.parsedAmount ?? result?.amount.value
        let categoryName: String = {
            if let item = singleItem {
                return resolvedPrimaryLabel(for: item)
            }
            guard let result else { return "Not detected" }
            if let op, !op.isPersonalTransaction {
                return result.friendResolution.matchedFriend?.name ?? result.friendResolution.rawExtractedName ?? "Friend not matched"
            }
            if let catID = result.categorySuggestions.primary?.categoryID,
               let match = allCategories.first(where: { $0.id == catID }) {
                return match.name
            }
            return "Not detected"
        }()
        let paymentLabel = result?.payment.method?.displayName ?? result?.payment.unsupportedMethodName ?? "Not specified"
        let resolvedDate = singleItem?.date ?? result?.date.value
        let isDateMissing = singleItem.map { $0.dateStatus == .missing } ?? (result?.date.status == .missing)
        let noteLabel = (singleItem?.note ?? result?.purposeNote.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(op == .income ? "Income amount" : "Expense amount")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)

                    if let amount, amount > .zero {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            AmountText(
                                amount: amount,
                                colorOverride: op == .income ? AppTheme.positive : AppTheme.textPrimary,
                                font: .system(.largeTitle, design: .rounded, weight: .bold)
                            )
                            if result?.amount.status == .ambiguous || singleItem?.amountStatus == .ambiguous {
                                Text("Confirm")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.warning)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(AppTheme.warning.opacity(0.14)))
                            }
                        }
                    } else {
                        Text("Not detected")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }

                Spacer()

                if hasTranscript {
                    Button {
                        if viewModel.editableDrafts.isEmpty {
                            viewModel.reparseTranscript(in: modelContext)
                        }
                        viewModel.addBlankDraft(in: modelContext)
                        expandedDraftID = viewModel.editableDrafts.last?.id
                    } label: {
                        Label("Add Another", systemImage: "plus.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let correction = singleItem?.correctionSummary {
                Label(correction, systemImage: "arrow.uturn.left.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.brandEmerald)
            }

            VStack(spacing: 12) {
                previewRow(
                    label: (op?.isPersonalTransaction == false) ? "Friend" : "Category",
                    value: categoryName,
                    isMissing: categoryName == "Not detected" || categoryName == "Friend not matched" || categoryName == "Uncategorized"
                )
                previewRow(
                    label: "Payment",
                    value: paymentLabel,
                    isMissing: result?.payment.method == nil
                )
                previewRow(
                    label: "Date",
                    value: isDateMissing || resolvedDate == nil ? "Not specified" : dateLabel(for: resolvedDate!, isMissing: false),
                    isMissing: isDateMissing || resolvedDate == nil
                )
                previewRow(
                    label: "Note",
                    value: !noteLabel.isEmpty ? noteLabel : "None",
                    isMissing: noteLabel.isEmpty
                )
            }

            if let warnings = result?.warnings, !warnings.isEmpty {
                InlineNoticeView(message: warnings.joined(separator: " "), tone: .warning)
            }
        }
    }

    private func previewRow(label: String, value: String, isMissing: Bool) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isMissing ? AppTheme.textSecondary : AppTheme.textPrimary)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Totals Summary (Never Blends Mixed Income & Expenses)

    private var totalsSummaryRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            if viewModel.previewExpensesTotal > .zero {
                HStack {
                    Text("Total expenses")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    AmountText(
                        amount: viewModel.previewExpensesTotal,
                        colorOverride: AppTheme.textPrimary,
                        font: .subheadline.weight(.bold)
                    )
                }
            }
            if viewModel.previewIncomeTotal > .zero {
                HStack {
                    Text("Total income")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    AmountText(
                        amount: viewModel.previewIncomeTotal,
                        colorOverride: AppTheme.positive,
                        font: .subheadline.weight(.bold)
                    )
                }
            }
            if viewModel.previewFriendTotal > .zero {
                HStack {
                    Text("Friend ledger entries")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    AmountText(
                        amount: viewModel.previewFriendTotal,
                        colorOverride: AppTheme.brandEmerald,
                        font: .subheadline.weight(.bold)
                    )
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xs)
    }

    // MARK: - Bottom Confirmation Bar

    @ViewBuilder
    private var bottomActionBar: some View {
        if viewModel.phase == .readyToReview && viewModel.shouldShowBatchReview {
            let count = viewModel.editableDrafts.count
            let subtitle: String = {
                if viewModel.hasMixedPersonalTypes {
                    return "Expenses \(INRFormatter.string(from: viewModel.previewExpensesTotal)) · Income \(INRFormatter.string(from: viewModel.previewIncomeTotal))"
                }
                if viewModel.previewExpensesTotal > .zero {
                    return "Total expenses \(INRFormatter.string(from: viewModel.previewExpensesTotal))"
                }
                if viewModel.previewIncomeTotal > .zero {
                    return "Total income \(INRFormatter.string(from: viewModel.previewIncomeTotal))"
                }
                return "All items save together after confirmation"
            }()

            StickyActionBar(
                title: "Confirm \(count) Transactions",
                subtitle: subtitle,
                tint: AppTheme.brandEmerald,
                isDisabled: count == 0 || viewModel.isCommittingBatch || viewModel.hasCommittedCurrentBatch || hasDispatchedAction
            ) {
                isTranscriptFocused = false
                if viewModel.commitBatch(in: modelContext) != nil {
                    hasDispatchedAction = true
                    batchSuccessTrigger += 1
                    viewModel.cancelListening()
                    dismiss()
                } else {
                    batchErrorTrigger += 1
                }
            }
        } else {
            let directDraft = viewModel.buildDirectConfirmedDraftIfComplete()
            let ctaTitle: String = {
                if isListening {
                    return "Stop & Review"
                }
                if directDraft != nil {
                    return viewModel.parseResult?.operation.value == .income
                        ? "Review & Save Income"
                        : "Review & Save Expense"
                }
                return "Continue to Smart Review"
            }()

            StickyActionBar(
                title: ctaTitle,
                subtitle: directDraft == nil && hasTranscript
                    ? "Complete any missing field before saving"
                    : "Requires explicit confirmation before saving",
                tint: AppTheme.brandEmerald,
                isDisabled: !hasTranscript || hasDispatchedAction
            ) {
                if isListening {
                    isTranscriptFocused = false
                    Task {
                        await viewModel.finishListeningGracefully(in: modelContext)
                    }
                } else if !hasDispatchedAction {
                    hasDispatchedAction = true
                    isTranscriptFocused = false
                    viewModel.cancelListening()
                    if let directDraft {
                        dismiss()
                        onProceedDirect(directDraft)
                    } else {
                        let text = VoiceTransactionExtractor.sanitizeTranscript(viewModel.transcript)
                        dismiss()
                        onProceedToSmartReview(text)
                    }
                }
            }
        }
    }

    // MARK: - Formatting Helpers

    private func resolvedPrimaryLabel(for item: VoiceDraftItem) -> String {
        if let op = item.operation, !op.isPersonalTransaction {
            return allFriends.first(where: { $0.id == item.friendID })?.name
                ?? item.friendResolution.matchedFriend?.name
                ?? item.friendResolution.rawExtractedName
                ?? "Select Friend"
        }
        if let catID = item.categoryID,
           let match = allCategories.first(where: { $0.id == catID }) {
            return match.name
        }
        if let sugName = item.categorySuggestions.primary?.categoryName {
            return sugName
        }
        return item.note.isEmpty ? "Uncategorized" : item.note
    }

    private func eligibleCategories(for operation: SmartTransactionOperation?) -> [Category] {
        let targetKind: CategoryKind = (operation == .income) ? .income : .expense
        return allCategories
            .filter { !$0.isArchived && ($0.kind == targetKind || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private func dateLabel(for date: Date, isMissing: Bool) -> String {
        if isMissing { return "Choose date" }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
