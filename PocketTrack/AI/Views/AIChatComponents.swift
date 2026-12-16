//
//  AIChatComponents.swift
//  PocketTrack
//
//  Message bubbles, streaming indicator, tool-trace pills, and multiline composer.
//

import SwiftUI
import UIKit

struct AIMessageBubble: View {
    let message: AIChatMessage
    let savedPlanIDs: Set<UUID>
    let onConfirmDraft: (UUID) -> Void
    let onDismissDraft: (UUID) -> Void
    let onSavePlan: (AIPlanGoal) -> Void
    let onTogglePlanStep: (UUID, UUID) -> Void

    @State private var showToolDetails = false
    @State private var copiedFeedback = false

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 8) {
            if message.role == .user {
                Text(message.content)
                    .font(.body)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(LinearGradient(colors: [AppTheme.brandNavy, AppTheme.brandEmerald], startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .frame(maxWidth: 320, alignment: .trailing)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if !message.toolCalls.isEmpty {
                        DisclosureGroup(isExpanded: $showToolDetails) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(message.toolCalls) { call in
                                    HStack(alignment: .top, spacing: 6) {
                                        Image(systemName: call.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(call.succeeded ? AppTheme.positive : AppTheme.warning)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(call.toolName) (\(call.durationMs) ms)")
                                                .font(.caption2.weight(.semibold))
                                            Text(call.summaryText)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Label(
                                "Verified via \(message.toolCalls.count) PocketTrack tool call\(message.toolCalls.count == 1 ? "" : "s")",
                                systemImage: "cpu"
                            )
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.controlBackground))
                    }

                    ForEach(message.summaryCards) { card in
                        AIFinancialSummaryCardView(card: card)
                    }

                    ForEach(message.charts) { chart in
                        AIChartView(spec: chart)
                    }

                    ForEach(message.transactionLists) { listCard in
                        AITransactionListCardView(card: listCard)
                    }

                    ForEach(message.plans) { plan in
                        AIPlanningCardView(
                            plan: plan,
                            isSaved: savedPlanIDs.contains(plan.id),
                            onSavePlan: { onSavePlan(plan) },
                            onToggleStep: { stepID in onTogglePlanStep(plan.id, stepID) }
                        )
                    }

                    ForEach(message.actionDrafts) { draft in
                        AIActionConfirmationCardView(
                            draft: draft,
                            onConfirm: { onConfirmDraft(draft.id) },
                            onDismiss: { onDismissDraft(draft.id) }
                        )
                    }

                    if !message.validationWarnings.isEmpty {
                        InlineNoticeView(message: message.validationWarnings.joined(separator: " "), tone: .warning)
                    }

                    markdownText(message.content)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(AppTheme.cardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(AppTheme.subtleBorder, lineWidth: 0.75)
                        )

                    HStack {
                        if let diag = message.diagnosticsSummary {
                            Text(diag)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            UIPasteboard.general.string = message.content
                            copiedFeedback = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedFeedback = false
                            }
                        } label: {
                            Label(copiedFeedback ? "Copied" : "Copy", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
    }

    private func markdownText(_ string: String) -> Text {
        if let attr = try? AttributedString(markdown: string, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(string)
    }
}

struct AIChatComposer: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let isGenerating: Bool
    let isDictating: Bool
    let hasInstalledModel: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    let onToggleDictation: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: onToggleDictation) {
                    Image(systemName: isDictating ? "waveform.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(isDictating ? AppTheme.negative : .secondary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .disabled(isGenerating || !hasInstalledModel)
                .accessibilityLabel(isDictating ? "Stop voice dictation" : "Start offline voice dictation")

                TextField(
                    hasInstalledModel ? "Ask PocketTrack AI anything…" : "Install an offline model first…",
                    text: $text,
                    axis: .vertical
                )
                .focused(isFocused)
                .lineLimit(1...5)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.return)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(AppTheme.controlBackground)
                )
                .disabled(!hasInstalledModel && !isGenerating)

                if isFocused.wrappedValue {
                    Button {
                        isFocused.wrappedValue = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss keyboard")
                }

                if isGenerating {
                    Button(action: onStop) {
                        Image(systemName: "stop.circle.fill")
                            .font(.title2)
                            .foregroundStyle(AppTheme.negative)
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop generation")
                } else {
                    Button(action: onSend) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(canSend ? AppTheme.brandEmerald : .secondary.opacity(0.5))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send message")
                }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private var canSend: Bool {
        hasInstalledModel && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
