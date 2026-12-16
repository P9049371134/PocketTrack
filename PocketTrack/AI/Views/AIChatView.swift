//
//  AIChatView.swift
//  PocketTrack
//
//  Primary PocketTrack AI assistant interface featuring mode selection,
//  model status header, starter prompts, live streaming bubbles, tool verification,
//  charts, planning cards, and explicit confirmation drafts.
//

import SwiftData
import SwiftUI

struct AIChatView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var viewModel = PocketTrackAIViewModel()
    @State private var isExportingChat = false
    @State private var isPresentingHistory = false
    @State private var isPresentingModelSetup = false
    @State private var isPresentingSettings = false
    @State private var isPresentingContextInspector = false
    @FocusState private var isComposerFocused: Bool

    @Bindable private var modelManager = LocalModelManager.shared
    @Bindable private var chatStorage = AIChatStorageService.shared

    private let starterPrompts: [(title: String, prompt: String)] = [
        ("This Month Summary", "Show my spending and income summary for this month with a category breakdown chart."),
        ("Spend Anomaly Check", "Analyze my last 6 months of spending for trends, anomalies, and potential recurring bills."),
        ("Build Savings Plan", "Help me save ₹50,000 in 6 months based on my recent expenses and compare scenarios."),
        ("Forecast Next 3 Months", "Forecast my personal expenses for the next 3 months with a chart."),
        ("Friend Ledger Check", "Summarize who owes me money and whom I owe on the friend ledger."),
        ("General Finance Q&A", "What is an emergency fund and how many months of essential expenses should it cover in India?")
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topStatusStrip

                if let actionFeedback = viewModel.actionFeedbackMessage {
                    InlineNoticeView(message: actionFeedback, tone: .info)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.top, 6)
                }

                if let err = viewModel.errorMessage ?? viewModel.dictationErrorMessage {
                    InlineNoticeView(message: err, tone: .error)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.top, 6)
                }

                if modelManager.activeModel == nil {
                    setupBanner
                        .padding(AppTheme.Spacing.md)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            if viewModel.currentConversation.messages.isEmpty {
                                starterPromptSection
                            } else {
                                ForEach(viewModel.currentConversation.messages) { msg in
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
                                        }
                                    )
                                    .id(msg.id)
                                }
                            }

                            if viewModel.isGenerating {
                                streamingProgressCard
                                    .id("streaming-anchor")
                            }
                        }
                        .padding(AppTheme.Spacing.md)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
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
                    .onChange(of: viewModel.currentConversation.messages.count) { _, _ in
                        scrollToLatest(proxy: proxy)
                    }
                    .onChange(of: viewModel.streamingAssistantText) { _, newValue in
                        if !newValue.isEmpty {
                            scrollToLatest(proxy: proxy)
                        }
                    }
                }
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("PocketTrack AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        viewModel.startNewConversation()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New conversation")

                    Menu {
                        Button {
                            isPresentingHistory = true
                        } label: {
                            Label("History & Saved Goals", systemImage: "clock.arrow.circlepath")
                        }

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
                        Image(systemName: "ellipsis.circle")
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
            .onChange(of: chatStorage.deletionEpoch) { _, _ in
                isExportingChat = false
                viewModel.syncExternalStateChanges()
            }
            .onChange(of: chatStorage.authorizationRevision) { _, _ in
                isExportingChat = false
                viewModel.syncExternalStateChanges()
            }
        }
    }

    private var topStatusStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    isPresentingModelSetup = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(modelManager.activeModel == nil ? AppTheme.warning : AppTheme.positive)
                            .frame(width: 7, height: 7)
                        Text(modelManager.activeModel?.displayName ?? "No Offline Model")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(AppTheme.cardBackground))
                    .overlay(Capsule().strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75))
                }
                .buttonStyle(.plain)

                ForEach(AIExecutionMode.allCases) { mode in
                    let isSelected = viewModel.currentConversation.mode == mode
                    Button {
                        viewModel.setExecutionMode(mode)
                    } label: {
                        Text(mode.shortLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(isSelected ? AppTheme.brandEmerald : AppTheme.cardBackground))
                            .overlay(Capsule().strokeBorder(AppTheme.subtleBorder, lineWidth: isSelected ? 0 : 0.75))
                    }
                    .buttonStyle(.plain)
                }

                if let usage = viewModel.latestContextUsage {
                    Button {
                        isPresentingContextInspector = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gauge.medium")
                                .font(.caption2)
                            Text("\(usage.currentPromptTokens)/\(usage.allocatedContextTokens)")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(usage.utilizationFraction > 0.85 ? AppTheme.warning : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(AppTheme.cardBackground))
                        .overlay(Capsule().strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Inspect active model context and memory")
                }

                if viewModel.currentConversation.isEphemeral {
                    Label("Ephemeral", systemImage: "eye.slash.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.warning)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(AppTheme.warning.opacity(0.12)))
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private var setupBanner: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(AppTheme.brandEmerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Install an Offline AI Model")
                            .font(.headline)
                        Text("Download Qwen 3.5 2B (1.28 GB) or import your own .gguf file to run 100% locally on your iPhone.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Open Offline Model Setup") {
                    isPresentingModelSetup = true
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.brandEmerald)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var starterPromptSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask anything about your finances or general money concepts — all processed offline on-device.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(starterPrompts, id: \.title) { item in
                    Button {
                        isComposerFocused = false
                        viewModel.sendPrompt(item.prompt, in: modelContext)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.primary)
                            Text(item.prompt)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                                .fill(AppTheme.cardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                                .strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(TactileButtonStyle())
                    .disabled(modelManager.activeModel == nil || viewModel.isGenerating)
                }
            }
        }
    }

    private var streamingProgressCard: some View {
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(AppTheme.cardBackground)
                    )
            }
        }
    }

    private func scrollToLatest(proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if viewModel.isGenerating {
                proxy.scrollTo("streaming-anchor", anchor: .bottom)
            } else if let lastID = viewModel.currentConversation.messages.last?.id {
                proxy.scrollTo(lastID, anchor: .bottom)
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
        .background(AppTheme.screenBackground)
        .navigationTitle("Context & Memory")
        .navigationBarTitleDisplayMode(.inline)
    }
}
