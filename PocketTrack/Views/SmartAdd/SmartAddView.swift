//
//  SmartAddView.swift
//  PocketTrack
//
//  Natural-language transaction entry screen supporting offline parsing,
//  system keyboard dictation, quick example chips, editable review, and explicit confirmation.
//

import SwiftData
import SwiftUI

struct SmartAddView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
    @Query(sort: \Friend.name) private var friends: [Friend]

    @State private var viewModel: SmartAddViewModel
    @State private var isShowingAddFriend = false
    @State private var didAutoAnalyzeInitialText = false
    @FocusState private var isInputFocused: Bool

    let actionButtonTitle: String
    let onDraftConfirmed: (SmartAddConfirmedDraft) -> Void

    init(
        initialText: String = "",
        launchWarningMessage: String? = nil,
        restrictToPersonalTransactions: Bool = false,
        actionButtonTitle: String = "Review & Continue",
        onDraftConfirmed: @escaping (SmartAddConfirmedDraft) -> Void
    ) {
        _viewModel = State(
            initialValue: SmartAddViewModel(
                initialText: initialText,
                launchWarningMessage: launchWarningMessage,
                restrictToPersonalTransactions: restrictToPersonalTransactions
            )
        )
        self.actionButtonTitle = actionButtonTitle
        self.onDraftConfirmed = onDraftConfirmed
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: AppTheme.sectionSpacing) {
                    headerCard

                    if let launchWarning = viewModel.launchWarningMessage {
                        InlineNoticeView(message: launchWarning, tone: .warning)
                    }

                    inputCard
                    examplesSection

                    analyzeButton

                    if let errorMessage = viewModel.errorMessage {
                        InlineNoticeView(message: errorMessage, tone: .error)
                    }

                    if let parseResult = viewModel.parseResult {
                        if viewModel.needsReanalysis {
                            InlineNoticeView(
                                message: "Description changed. Tap Analyze Transaction to refresh extracted fields.",
                                tone: .info
                            )
                        }

                        SmartAddReviewView(
                            viewModel: viewModel,
                            parseResult: parseResult,
                            allCategories: allCategories,
                            friends: friends,
                            actionButtonTitle: actionButtonTitle,
                            onAddFriendRequested: viewModel.restrictToPersonalTransactions ? nil : {
                                isShowingAddFriend = true
                            },
                            onConfirmDraft: { draft in
                                onDraftConfirmed(draft)
                                dismiss()
                            }
                        )
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.lg)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.parseResult != nil)
            }
            .background(AppTheme.screenBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Smart Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                if !viewModel.inputText.isEmpty || viewModel.parseResult != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Clear") {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.clearAll()
                            }
                        }
                    }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        isInputFocused = false
                    }
                }
            }
            .onAppear {
                if !didAutoAnalyzeInitialText && !viewModel.trimmedInput.isEmpty {
                    didAutoAnalyzeInitialText = true
                    viewModel.analyze(in: modelContext)
                } else if viewModel.trimmedInput.isEmpty {
                    isInputFocused = true
                }
            }
            .sheet(isPresented: $isShowingAddFriend) {
                FriendFormView()
            }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - Header

    private var headerCard: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                Image(systemName: "sparkles")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                            .fill(AppTheme.brandEmerald.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text("Describe your transaction in your own words")
                        .font(.subheadline.weight(.semibold))
                    Text("Parsed completely offline in English, Hinglish, or Marathi. Nothing is saved until you confirm.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Input Editor

    private var inputCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text("Transaction Description")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !viewModel.inputText.isEmpty {
                        Button {
                            viewModel.inputText = ""
                        } label: {
                            Label("Clear text", systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear description")
                    }
                }

                ZStack(alignment: .topLeading) {
                    if viewModel.inputText.isEmpty {
                        Text("Spent 250 on lunch using UPI")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $viewModel.inputText)
                        .font(.body)
                        .frame(minHeight: 92, maxHeight: 140)
                        .scrollContentBackground(.hidden)
                        .focused($isInputFocused)
                        .accessibilityLabel("Describe transaction")
                        .accessibilityHint("Supports typing or iOS keyboard microphone dictation.")
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(AppTheme.controlBackground)
                )

                HStack {
                    Label("Use keyboard mic for dictation", systemImage: "mic")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(viewModel.characterCount)/\(NaturalLanguageDraftParser.maxInputLength)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(viewModel.characterCount >= NaturalLanguageDraftParser.maxInputLength ? AppTheme.warning : .secondary)
                }
            }
        }
    }

    // MARK: - Quick Examples

    private var examplesSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("Try an example")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(displayedExamples) { example in
                        Button {
                            viewModel.selectExample(example.prompt)
                            isInputFocused = false
                        } label: {
                            Text(example.label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(AppTheme.cardBackground)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(TactileButtonStyle())
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var displayedExamples: [TransactionLanguageLexicon.QuickExample] {
        if viewModel.restrictToPersonalTransactions {
            return TransactionLanguageLexicon.quickExamples.filter {
                $0.label != "Lend money" && $0.label != "Friend repayment"
            }
        }
        return TransactionLanguageLexicon.quickExamples
    }

    // MARK: - Analyze Button

    private var analyzeButton: some View {
        Button {
            isInputFocused = false
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                viewModel.analyze(in: modelContext, force: true)
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "sparkles")
                Text("Analyze Transaction")
            }
            .font(.headline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppTheme.brandNavy)
        .disabled(!viewModel.canAnalyze)
    }
}

#Preview {
    SmartAddView { _ in }
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
