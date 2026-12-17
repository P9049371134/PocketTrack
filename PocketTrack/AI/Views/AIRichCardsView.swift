//
//  AIRichCardsView.swift
//  PocketTrack
//
//  Rich interactive cards rendered inside AI responses: verified INR summary
//  cards, financial plans with selectable scenarios, and confirmation-gated
//  transaction/budget draft review cards.
//

import SwiftUI

struct AIFinancialSummaryCardView: View {
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    let card: AIFinancialSummaryCardData

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(card.title)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(card.periodLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.12)))
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                    ForEach(card.metrics) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(isPrivacyMasked ? "••••" : item.valueText)
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(isPrivacyMasked ? AppTheme.textSecondary : color(for: item.tone))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .accessibilityLabel(isPrivacyMasked ? "\(item.label) hidden" : "\(item.label) \(item.valueText)")
                        }
                    }
                }

                if let footnote = card.footnote {
                    Text(footnote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func color(for tone: AIMetricItem.Tone) -> Color {
        switch tone {
        case .neutral: return .primary
        case .positive: return AppTheme.positive
        case .negative: return AppTheme.negative
        case .warning: return AppTheme.warning
        }
    }
}

struct AIPlanningCardView: View {
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    let plan: AIPlanGoal
    let isSaved: Bool
    let onSavePlan: () -> Void
    let onToggleStep: (UUID) -> Void

    @State private var selectedScenarioIndex: Int = 0

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plan.title)
                            .font(.subheadline.weight(.bold))
                        Text(
                            isPrivacyMasked
                                ? "Amounts hidden in Privacy Mode"
                                : (plan.monthlyRequest != nil
                                    ? "Spending limit \(INRFormatter.string(from: plan.targetAmount)) • 1 month"
                                    : "Target \(INRFormatter.string(from: plan.targetAmount)) • \(plan.horizonMonths) months")
                        )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(isSaved ? "Saved Goal" : "Save Goal", action: onSavePlan)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(isSaved ? AppTheme.positive : AppTheme.brandEmerald)
                        .disabled(isSaved)
                }

                if plan.monthlyRequest != nil {
                    Text(plan.assumptions.dropFirst(1).joined(separator: "\n"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 12) {
                        baselinePill(label: "Essential/mo", value: isPrivacyMasked ? "••••" : INRFormatter.string(from: plan.essentialMonthlyEstimate))
                        baselinePill(label: "Discretionary/mo", value: isPrivacyMasked ? "••••" : INRFormatter.string(from: plan.discretionaryMonthlyEstimate))
                        baselinePill(label: "Unclassified/mo", value: isPrivacyMasked ? "••••" : INRFormatter.string(from: plan.unclassifiedMonthlyEstimate))
                    }
                }

                if !plan.scenarios.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Compare Scenarios")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Picker("Scenario", selection: $selectedScenarioIndex) {
                            ForEach(Array(plan.scenarios.enumerated()), id: \.offset) { idx, sc in
                                Text(sc.title.components(separatedBy: " (").first ?? sc.title).tag(idx)
                            }
                        }
                        .pickerStyle(.segmented)

                        let selected = plan.scenarios[min(selectedScenarioIndex, plan.scenarios.count - 1)]
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(selected.title)
                                    .font(.caption.weight(.bold))
                                Spacer()
                                Text(selected.feasibilityLabel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.brandEmerald)
                            }
                            Text(selected.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(selected.tradeOffs, id: \.self) { note in
                                Text("• \(note)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.controlBackground))
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.monthlyRequest == nil ? "Action Checklist" : "Suggested category limits")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(plan.steps) { step in
                        Button {
                            onToggleStep(step.id)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: step.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(step.isCompleted ? AppTheme.positive : .secondary)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(step.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(step.detail)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !plan.risks.isEmpty {
                    InlineNoticeView(message: plan.risks.joined(separator: " "), tone: .warning)
                }
            }
        }
    }

    private func baselinePill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AIActionConfirmationCardView: View {
    let draft: AIPendingActionDraft
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    @State private var isConfirming = false

    private var isDestructive: Bool {
        if case .deleteTransaction = draft.payload { return true }
        return false
    }

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: isDestructive ? "trash.circle.fill" : "checkmark.shield.fill")
                        .foregroundStyle(isDestructive ? AppTheme.negative : AppTheme.brandEmerald)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.title)
                            .font(.subheadline.weight(.bold))
                        Text(draft.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let warning = draft.warningMessage {
                    InlineNoticeView(message: warning, tone: isDestructive ? .error : .warning)
                }

                switch draft.status {
                case .awaitingConfirmation:
                    HStack(spacing: 10) {
                        Button("Dismiss", role: .cancel, action: onDismiss)
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                            .disabled(isConfirming)

                        Button(isDestructive ? "Confirm Delete" : "Confirm & Save", role: isDestructive ? .destructive : nil) {
                            guard !isConfirming else { return }
                            isConfirming = true
                            onConfirm()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isDestructive ? AppTheme.negative : AppTheme.brandEmerald)
                        .frame(maxWidth: .infinity)
                        .disabled(isConfirming)
                    }
                case .confirmed:
                    Label("Confirmed & saved to PocketTrack", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.positive)
                case .dismissed:
                    Label("Draft dismissed without saving", systemImage: "xmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .staleConflict:
                    Label("Record changed elsewhere; draft invalidated", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.warning)
                }
            }
        }
    }
}

struct AITransactionListCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    let card: AITransactionListCardData

    @State private var isExpanded = false

    private var visibleItems: [AITransactionSnippet] {
        if isExpanded || card.items.count <= 8 {
            return card.items
        }
        return Array(card.items.prefix(8))
    }

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recorded Transactions")
                            .font(.subheadline.weight(.semibold))
                        Text("\(card.periodLabel) • \(card.totalMatchingCount) matching record\(card.totalMatchingCount == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Recorded Actual")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.12)))
                }

                HStack(spacing: 12) {
                    summaryChip(label: "Expenses", value: isPrivacyMasked ? "••••" : card.totalExpensesFormatted, tone: AppTheme.negative)
                    summaryChip(label: "Income", value: isPrivacyMasked ? "••••" : card.totalIncomeFormatted, tone: AppTheme.positive)
                }

                if card.items.isEmpty {
                    Text("No matching recorded transactions found in this period.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(visibleItems) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.categoryName)
                                            .font(.caption.weight(.semibold))
                                        Text("\(item.dateISO) • \(item.paymentMethod)\(item.sanitizedNote.isEmpty ? "" : " • \(item.sanitizedNote)")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Text(isPrivacyMasked ? "••••" : (item.type == "income" ? "+\(item.amountFormatted)" : item.amountFormatted))
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(isPrivacyMasked ? AppTheme.textSecondary : (item.type == "income" ? AppTheme.positive : .primary))
                                        .accessibilityLabel(isPrivacyMasked ? "Amount hidden" : item.amountFormatted)
                                }
                                if item.id != visibleItems.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 260)

                    if card.items.count > 8 {
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                isExpanded.toggle()
                            }
                        } label: {
                            Text(isExpanded ? "Show Fewer" : "Show All \(card.items.count) Loaded Transactions")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.brandEmerald)
                        }
                        .buttonStyle(.plain)
                    }

                    if card.totalMatchingCount > card.items.count {
                        Text("Showing top \(card.items.count) of \(card.totalMatchingCount) matching records (ask for next page or filter to narrow further).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func summaryChip(label: String, value: String, tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tone)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppTheme.controlBackground))
    }
}
