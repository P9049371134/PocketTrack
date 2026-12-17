//
//  AIChatComponents.swift
//  PocketTrack
//
//  PocketTrack Intelligence conversation UI:
//  - Adaptive user bubbles without fixed point widths
//  - Open, editorial assistant responses with native Markdown, charts & confirmation cards
//  - Accessible Copy & Retry controls
//  - Native pill bottom composer with 44pt minimum touch targets
//

import SwiftUI
import UIKit

struct AIMessageBubble: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let message: AIChatMessage
    let savedPlanIDs: Set<UUID>
    let onConfirmDraft: (UUID) -> Void
    let onDismissDraft: (UUID) -> Void
    let onSavePlan: (AIPlanGoal) -> Void
    let onTogglePlanStep: (UUID, UUID) -> Void
    var onRetry: (() -> Void)? = nil

    @State private var showToolDetails = false
    @State private var copiedFeedback = false

    private var userBubbleBackground: Color {
        colorScheme == .dark ? AppTheme.atmosphericSurface : Color(hex: "#E4EFE9")
    }

    private var userBubbleStroke: Color {
        colorScheme == .dark ? AppTheme.brandEmerald.opacity(0.24) : AppTheme.brandEmerald.opacity(0.18)
    }

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                Text(message.content)
                    .font(.body)
                    .foregroundStyle(AppTheme.textPrimary)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(userBubbleBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(userBubbleStroke, lineWidth: 0.75)
                    )
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !message.toolCalls.isEmpty {
                    DisclosureGroup(isExpanded: $showToolDetails) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(message.toolCalls) { call in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: call.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(call.succeeded ? AppTheme.positive : AppTheme.warning)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(call.toolName) (\(call.durationMs) ms)")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                        Text(call.summaryText)
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Label(
                            "Verified via \(message.toolCalls.count) PocketTrack tool call\(message.toolCalls.count == 1 ? "" : "s")",
                            systemImage: "checkmark.shield"
                        )
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AppTheme.separator, lineWidth: 0.6))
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

                // Open editorial assistant text
                markdownText(message.content)
                    .font(.body)
                    .lineSpacing(3)
                    .foregroundStyle(message.role == .systemNotice ? AppTheme.textSecondary : AppTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)

                HStack(spacing: AppTheme.Spacing.md) {
                    if let diag = message.diagnosticsSummary {
                        Text(diag)
                            .font(.caption2)
                            .foregroundStyle(AppTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if let onRetry, message.turnStatus == .failed || message.turnStatus == .cancelled || message.role == .systemNotice {
                        Button(action: onRetry) {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.brandEmerald)
                                .frame(minHeight: 36)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        UIPasteboard.general.string = message.content
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            copiedFeedback = true
                        }
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                copiedFeedback = false
                            }
                        }
                    } label: {
                        Label(copiedFeedback ? "Copied" : "Copy", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(copiedFeedback ? AppTheme.brandEmerald : AppTheme.textSecondary)
                            .frame(minHeight: 36)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func markdownText(_ string: String) -> Text {
        if let attr = try? AttributedString(markdown: string, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(string)
    }
}

struct AIChatComposer: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let isGenerating: Bool
    let isDictating: Bool
    let hasInstalledModel: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    let onToggleDictation: () -> Void

    private var canSend: Bool {
        hasInstalledModel && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Button(action: onToggleDictation) {
                Image(systemName: isDictating ? "waveform.circle.fill" : "mic.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isDictating ? AppTheme.negative : AppTheme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(TactileButtonStyle(pressedScale: 0.94))
            .disabled(isGenerating || !hasInstalledModel)
            .accessibilityLabel(isDictating ? "Stop voice dictation" : "Start offline voice dictation")

            TextField(
                hasInstalledModel ? "Ask about your finances…" : "Review or edit your question…",
                text: $text,
                axis: .vertical
            )
            .focused(isFocused)
            .lineLimit(1...5)
            .textInputAutocapitalization(.sentences)
            .submitLabel(.return)
            .font(.subheadline)
            .padding(.vertical, 11)
            .disabled(isGenerating)

            if isFocused.wrappedValue {
                Button {
                    isFocused.wrappedValue = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.body)
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss keyboard")
            }

            if isGenerating {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(AppTheme.negative))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.94))
                .accessibilityLabel("Stop generation")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(canSend ? AppTheme.onBrandEmerald : AppTheme.textTertiary)
                        .frame(width: 36, height: 36)
                        .background(
                            Circle()
                                .fill(canSend ? AppTheme.brandEmerald : AppTheme.secondarySurface)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.94))
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(colorScheme == .dark ? AppTheme.surface : Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(AppTheme.separator, lineWidth: 0.8)
        )
        .padding(.horizontal, AppTheme.Spacing.gutter)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}
