//
//  AIChatView.swift
//  PocketTrack
//
//  PocketTrack Intelligence (Stage B Redesign):
//  - Empty state: Emerald Core reflecting real runtime state, editorial New York serif
//    headline, truthful Private · On-device indicator, 3 numbered conversation starters
//    plus accessible overflow starters, compact mode/model controls, and pill composer.
//  - Active conversation: smoothly transitions large Emerald Core into a compact status
//    header, presenting open editorial assistant responses, charts, and draft confirmations.
//

import SwiftData
import SwiftUI

struct AIChatView: View {
    let isEmbeddedInTab: Bool
    private let previewConversation: AIConversation?

    @State private var viewModel: PocketTrackAIViewModel?

    init(isEmbeddedInTab: Bool = false, previewConversation: AIConversation? = nil) {
        self.isEmbeddedInTab = isEmbeddedInTab
        self.previewConversation = previewConversation
    }

    var body: some View {
        Group {
            if let viewModel {
                AIChatLoadedContentView(
                    isEmbeddedInTab: isEmbeddedInTab,
                    viewModel: viewModel
                )
            } else {
                NavigationStack {
                    Color.clear
                        .background(AppTheme.canvas.ignoresSafeArea())
                        .navigationTitle("Intelligence")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .onAppear {
            if viewModel == nil {
                let vm = PocketTrackAIViewModel()
                if let previewConversation {
                    vm.currentConversation = previewConversation
                }
                viewModel = vm
            }
        }
    }
}

private struct AIChatLoadedContentView: View {
    let isEmbeddedInTab: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Bindable var viewModel: PocketTrackAIViewModel
    @State private var isExportingChat = false
    @State private var isPresentingHistory = false
    @State private var isPresentingModelSetup = false
    @State private var isPresentingSettings = false
    @State private var isPresentingContextInspector = false
    @FocusState private var isComposerFocused: Bool

    @Bindable private var modelManager = LocalModelManager.shared
    @Bindable private var chatStorage = AIChatStorageService.shared
    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @Bindable private var appLockController = AppLockController.shared

    private let primaryStarters: [(number: String, title: String, subtitle: String, prompt: String)] = [
        ("01", "Understand my spending", "Discover where your money goes", "Show my spending and income summary for this month with a category breakdown chart."),
        ("02", "Plan my savings", "Create a realistic financial goal", "Help me save ₹50,000 in 6 months based on my recent expenses and compare scenarios."),
        ("03", "Explore my spending habits", "Find patterns in your transactions", "Analyze my last 6 months of spending for trends, anomalies, and potential recurring bills.")
    ]

    private let extraStarters: [(title: String, prompt: String)] = [
        ("Forecast Next 3 Months", "Forecast my personal expenses for the next 3 months with a chart."),
        ("Friend Ledger Check", "Summarize who owes me money and whom I owe on the friend ledger."),
        ("General Finance Q&A", "What is an emergency fund and how many months of essential expenses should it cover in India?")
    ]

    private var coreState: EmeraldCoreState {
        if viewModel.isDictating {
            return .listening
        }
        if case .downloading = modelManager.downloadState {
            return .loadingModel
        }
        if case .verifying = modelManager.downloadState {
            return .loadingModel
        }
        if viewModel.isGenerating {
            switch viewModel.progressStage {
            case .loadingModel:
                return .loadingModel
            case .writingResponse:
                return .generating
            case .preparingContext, .analyzing, .runningTools, .preparingChart:
                return .processing
            case .idle, .cancelled, .failed:
                return .processing
            }
        }
        if viewModel.errorMessage != nil || viewModel.dictationErrorMessage != nil || viewModel.progressStage == .failed {
            return .error
        }
        if viewModel.currentConversation.messages.last?.turnStatus == .completed {
            return .completed
        }
        return .ready
    }

    private var isActiveConversation: Bool {
        !viewModel.currentConversation.messages.isEmpty || viewModel.isGenerating
    }

    private struct MessageRowEntry: Identifiable {
        let message: AIChatMessage
        let retryPrompt: String?
        var id: UUID { message.id }
    }

    private var safeMessageRows: [MessageRowEntry] {
        let raw = AIChatStorageService.deduplicatedMessages(viewModel.currentConversation.messages)
        var entries: [MessageRowEntry] = []
        entries.reserveCapacity(raw.count)
        var previousUserPrompt: String?
        for message in raw {
            let retryPrompt = message.role == .user ? nil : previousUserPrompt
            entries.append(MessageRowEntry(message: message, retryPrompt: retryPrompt))
            if message.role == .user {
                previousUserPrompt = message.content
            } else if message.role == .assistant {
                previousUserPrompt = nil
            }
        }
        return entries
    }

    private var isViewVisible: Bool {
        !isEmbeddedInTab || deepLinkRouter.requestedTab == .ai
    }

    private func applyPendingReportsAIContextIfNeeded() {
        guard let context = deepLinkRouter.consumePendingReportsAIContext() else {
            return
        }
        let locked = appLockController.isAppLockEnabled && appLockController.isLocked
        viewModel.applyReportsContext(context, isAppLocked: locked)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isActiveConversation {
                    compactActiveHeader
                }

                if let actionFeedback = viewModel.actionFeedbackMessage {
                    InlineNoticeView(message: actionFeedback, tone: .info)
                        .padding(.horizontal, AppTheme.Spacing.gutter)
                        .padding(.top, 6)
                }

                if let err = viewModel.errorMessage ?? viewModel.dictationErrorMessage {
                    InlineNoticeView(message: err, tone: .error)
                        .padding(.horizontal, AppTheme.Spacing.gutter)
                        .padding(.top, 6)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        if !isActiveConversation {
                            emptyIntelligenceStage
                        } else {
                            LazyVStack(spacing: 18) {
                                ForEach(safeMessageRows) { entry in
                                    let msg = entry.message
                                    AIMessageBubble(
                                        message: msg,
                                        savedPlanIDs: Set(chatStorage.savedPlans.map(\.id)),
                                        onConfirmDraft: { draftID in
                                            viewModel.confirmActionDraft(messageID: msg.id, draftID: draftID, in: modelContext)
                                        },
                                        onDismissDraft: { draftID in
                                            viewModel.dismissActionDraft(messageID: msg.id, draftID: draftID)
                                        },
                                        onSavePlan: { plan in
                                            viewModel.savePlanGoal(plan)
                                        },
                                        onTogglePlanStep: { planID, stepID in
                                            viewModel.togglePlanStep(messageID: msg.id, planID: planID, stepID: stepID)
                                        },
                                        onRetry: entry.retryPrompt.map { promptText in
                                            { viewModel.sendPrompt(promptText, in: modelContext) }
                                        }
                                    )
                                    .id(msg.id)
                                }

                                if viewModel.isGenerating {
                                    AIStreamingProgressSection(
                                        viewModel: viewModel,
                                        onTextGrew: { scrollToLatest(proxy: proxy) }
                                    )
                                    .id("streaming-anchor")
                                }
                            }
                            .id(viewModel.currentConversation.id)
                            .padding(.horizontal, AppTheme.Spacing.gutter)
                            .padding(.vertical, AppTheme.Spacing.md)
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 6) {
                            if let reportsContext = viewModel.activeReportsContext {
                                reportsContextPill(reportsContext)
                            }

                            modeAndModelControlBar

                            AIChatComposer(
                                text: $viewModel.draftInput,
                                isFocused: $isComposerFocused,
                                isGenerating: viewModel.isGenerating,
                                isDictating: viewModel.isDictating,
                                hasInstalledModel: modelManager.activeModel != nil,
                                onSend: {
                                    if chatStorage.privacySettings.dismissKeyboardOnSend {
                                        isComposerFocused = false
                                    }
                                    viewModel.sendCurrentDraft(in: modelContext)
                                },
                                onStop: {
                                    viewModel.stopGeneration()
                                },
                                onToggleDictation: {
                                    if isComposerFocused {
                                        isComposerFocused = false
                                    }
                                    viewModel.toggleDictation()
                                }
                            )
                        }
                        .background(
                            LinearGradient(
                                colors: [AppTheme.canvas.opacity(0.0), AppTheme.canvas.opacity(0.92), AppTheme.canvas],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                    .onChange(of: viewModel.currentConversation.messages.count) { _, _ in
                        scrollToLatest(proxy: proxy)
                    }
                }
            }
            .animation(AppMotion.smooth(reduceMotion), value: isActiveConversation)
            .background(
                Group {
                    if !isActiveConversation {
                        EmeraldSilkView(
                            isVisible: isViewVisible,
                            isInferring: viewModel.isGenerating
                        )
                    } else {
                        AppTheme.canvas.ignoresSafeArea()
                    }
                }
            )
            .navigationTitle("Intelligence")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        isPresentingHistory = true
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }

                    Button {
                        isComposerFocused = false
                        isExportingChat = false
                        viewModel.startNewConversation()
                    } label: {
                        Label("New Conversation", systemImage: "square.and.pencil")
                    }

                    Menu {
                        Button {
                            isComposerFocused = false
                            isExportingChat = true
                        } label: {
                            Label("Export Chat…", systemImage: "square.and.arrow.up")
                        }
                        .disabled(viewModel.currentConversation.messages.isEmpty || viewModel.isGenerating)

                        Button {
                            viewModel.toggleEphemeralMode()
                        } label: {
                            Label(
                                viewModel.currentConversation.isEphemeral ? "Disable Ephemeral Mode" : "Enable Ephemeral Mode",
                                systemImage: viewModel.currentConversation.isEphemeral ? "eye.slash.fill" : "eye.slash"
                            )
                        }

                        Button {
                            isPresentingModelSetup = true
                        } label: {
                            Label("Offline Models", systemImage: "cpu")
                        }

                        Button {
                            isPresentingSettings = true
                        } label: {
                            Label("AI Privacy & Performance", systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $isExportingChat) {
                AIChatExportView(conversation: viewModel.currentConversation, storage: chatStorage)
            }
            .sheet(isPresented: $isPresentingHistory) {
                AIConversationHistoryView { selected in
                    viewModel.selectConversation(selected)
                }
            }
            .sheet(isPresented: $isPresentingModelSetup) {
                NavigationStack {
                    AIModelSetupView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { isPresentingModelSetup = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $isPresentingSettings) {
                NavigationStack {
                    AISettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { isPresentingSettings = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $isPresentingContextInspector) {
                NavigationStack {
                    AIContextInspectorSheet(
                        conversation: viewModel.currentConversation,
                        usage: viewModel.latestContextUsage,
                        activeModel: modelManager.activeModel
                    )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isPresentingContextInspector = false }
                        }
                    }
                }
            }
            .task(id: deepLinkRouter.pendingReportsAIContext?.id) {
                guard deepLinkRouter.pendingReportsAIContext != nil else { return }
                await Task.yield()
                applyPendingReportsAIContextIfNeeded()
            }
            .onDisappear {
                if viewModel.isDictating {
                    viewModel.stopDictation()
                }
            }
            .onChange(of: deepLinkRouter.requestedTab) { _, newTab in
                if isEmbeddedInTab && newTab != .ai && viewModel.isDictating {
                    viewModel.stopDictation()
                }
            }
            .onChange(of: viewModel.isGenerating) { _, generating in
                if generating && viewModel.isDictating {
                    viewModel.stopDictation()
                }
            }
            .onChange(of: chatStorage.deletionEpoch) { _, _ in
                Task { @MainActor in
                    isExportingChat = false
                    isComposerFocused = false
                    viewModel.syncExternalStateChanges()
                }
            }
            .onChange(of: chatStorage.authorizationRevision) { _, _ in
                Task { @MainActor in
                    isExportingChat = false
                    viewModel.syncExternalStateChanges()
                }
            }
        }
    }

    // MARK: - Empty Conversation Experience

    private var emptyIntelligenceStage: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            EmeraldCoreView(
                state: coreState,
                size: 124,
                audioLevel: viewModel.dictationAudioLevel,
                isVisible: isViewVisible
            )
            .padding(.top, AppTheme.Spacing.xs)

            VStack(spacing: AppTheme.Spacing.sm) {
                Text("Make sense of\nyour money.")
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)

                Text("Your personal financial intelligence.")
                    .font(AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.textSecondary)
                    .multilineTextAlignment(.center)

                runtimeStatusPill
                    .padding(.top, 2)
            }

            VStack(spacing: 10) {
                ForEach(primaryStarters, id: \.number) { starter in
                    Button {
                        isComposerFocused = false
                        viewModel.sendPrompt(starter.prompt, in: modelContext)
                    } label: {
                        HStack(spacing: AppTheme.Spacing.md) {
                            Text(starter.number)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(AppTheme.brandEmerald)
                                .frame(width: 24, alignment: .leading)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(starter.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textPrimary)
                                Text(starter.subtitle)
                                    .font(AppTheme.Typography.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }

                            Spacer()

                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textTertiary)
                        }
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.vertical, 12)
                        .frame(minHeight: 52)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                                .strokeBorder(AppTheme.separator, lineWidth: 0.65)
                        )
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
                    .disabled(modelManager.activeModel == nil || viewModel.isGenerating)
                }

                Menu {
                    ForEach(extraStarters, id: \.title) { item in
                        Button(item.title) {
                            isComposerFocused = false
                            viewModel.sendPrompt(item.prompt, in: modelContext)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("More prompts")
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
                    .frame(minHeight: 44)
                }
                .disabled(modelManager.activeModel == nil || viewModel.isGenerating)
            }
            .padding(.top, AppTheme.Spacing.xs)
        }
        .padding(.horizontal, AppTheme.Spacing.gutter)
        .padding(.bottom, AppTheme.Spacing.lg)
    }

    @ViewBuilder
    private var runtimeStatusPill: some View {
        if modelManager.activeModel == nil {
            Button {
                isPresentingModelSetup = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(AppTheme.warning)
                        .frame(width: 7, height: 7)
                    Text("No offline model installed · Tap to set up")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.warning)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Capsule().fill(AppTheme.warning.opacity(0.12)))
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 6) {
                Circle()
                    .fill(coreState == .error ? AppTheme.warning : AppTheme.positive)
                    .frame(width: 7, height: 7)
                Text("Private · On-device · \(coreState.label)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    // MARK: - Compact Transitioned Active Header

    private func reportsContextPill(_ context: DeepLinkRouter.ReportsAIContext) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "chart.bar.xaxis")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.brandEmerald)

            Text("Reports · \(context.badgeSummary)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                viewModel.clearReportsContext()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear Reports period context")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(AppTheme.atmosphericSurface)
        )
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.brandEmerald.opacity(0.28), lineWidth: 0.7)
        )
        .padding(.horizontal, AppTheme.Spacing.gutter)
    }

    private var compactActiveHeader: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            EmeraldCoreView(
                state: coreState,
                size: 30,
                audioLevel: viewModel.dictationAudioLevel,
                isVisible: isViewVisible
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.isGenerating ? viewModel.progressStage.label : "Private · On-device")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)

                if viewModel.currentConversation.isEphemeral {
                    Text("Ephemeral session")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.warning)
                }
            }

            Spacer()

            if let usage = viewModel.latestContextUsage {
                Button {
                    isPresentingContextInspector = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gauge.medium")
                            .font(.caption2)
                        Text("\(usage.currentPromptTokens)/\(usage.allocatedContextTokens)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                    .foregroundStyle(usage.utilizationFraction > 0.85 ? AppTheme.warning : AppTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 32)
                    .background(Capsule().fill(AppTheme.surface))
                    .overlay(Capsule().strokeBorder(AppTheme.separator, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Inspect active model context and memory")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.gutter)
        .padding(.vertical, 8)
        .background(AppTheme.canvas)
        .overlay(alignment: .bottom) {
            Divider().overlay(AppTheme.separator)
        }
    }

    // MARK: - Compact Mode & Model Controls Above Composer

    private var modeAndModelControlBar: some View {
        HStack {
            Menu {
                ForEach(AIExecutionMode.allCases) { mode in
                    Button {
                        viewModel.setExecutionMode(mode)
                    } label: {
                        if viewModel.currentConversation.mode == mode {
                            Label(mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(viewModel.currentConversation.mode.shortLabel)
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(AppTheme.textSecondary)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("AI execution mode, \(viewModel.currentConversation.mode.displayName)")

            Spacer()

            Button {
                isPresentingModelSetup = true
            } label: {
                Text(modelManager.activeModel?.displayName ?? "Setup Offline Model")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(modelManager.activeModel == nil ? AppTheme.warning : AppTheme.textSecondary)
                    .lineLimit(1)
                    .frame(minHeight: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select offline AI model")
        }
        .padding(.horizontal, AppTheme.Spacing.gutter)
    }

    private func scrollToLatest(proxy: ScrollViewProxy) {
        let isGen = viewModel.isGenerating
        let lastID = safeMessageRows.last?.id
        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
            if isGen {
                proxy.scrollTo("streaming-anchor", anchor: .bottom)
            } else if let lastID {
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
    }
}

private struct AIStreamingProgressSection: View {
    @Bindable var viewModel: PocketTrackAIViewModel
    let onTextGrew: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(viewModel.progressStage.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
                Spacer()
            }

            if !viewModel.streamingAssistantText.isEmpty {
                Text(viewModel.streamingAssistantText)
                    .font(.body)
                    .lineSpacing(3)
                    .foregroundStyle(AppTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
        }
        .onChange(of: viewModel.streamingAssistantText) { _, newValue in
            if !newValue.isEmpty {
                onTextGrew()
            }
        }
    }
}

private struct AIContextInspectorSheet: View {
    let conversation: AIConversation
    let usage: AIContextUsageSnapshot?
    let activeModel: InstalledModelRecord?

    var body: some View {
        List {
            Section("Active Working Context vs History") {
                if let usage {
                    LabeledContent("Allocated Native Context", value: "\(usage.allocatedContextTokens) tok")
                    LabeledContent("Current Prompt Used", value: "\(usage.currentPromptTokens) tok")
                    LabeledContent("Reserved Output Space", value: "\(usage.reservedResponseTokens) tok")
                    LabeledContent("Remaining Context Margin", value: "\(usage.remainingContextTokens) tok")
                    LabeledContent("Recent History Tokens", value: "\(usage.recentHistoryTokens) tok")
                    LabeledContent("Retrieved Memory Tokens", value: "\(usage.retrievedMemoryTokens) tok")
                    LabeledContent("Tool Result Tokens", value: "\(usage.toolResultTokens) tok")
                    LabeledContent("Est. KV / State Cache", value: "~\(usage.estimatedCacheMB) MB")
                } else {
                    Text("Send a message to measure live token allocation for the current context window.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Stored Conversation Archive") {
                LabeledContent("Total Stored Messages", value: "\(conversation.messages.count)")
                if let model = activeModel {
                    LabeledContent("Model Training Limit", value: "\(model.contextTrainLength) tok (theoretical)")
                } else if let usage {
                    LabeledContent("Model Training Limit", value: "\(usage.modelTrainContextLimit) tok (theoretical)")
                }
                if let note = usage?.compactionExplanation {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Older turns stay encrypted on disk in protected conversation files and are recalled selectively via local keyword and assumption matching without keeping every historical message in active RAM.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .navigationTitle("Context & Memory")
        .navigationBarTitleDisplayMode(.inline)
    }
}
