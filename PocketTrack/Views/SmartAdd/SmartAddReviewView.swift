//
//  SmartAddReviewView.swift
//  PocketTrack
//
//  Editable review section for Smart Add parsed fields with clear status badges
//  (Detected, Suggested, Default, Missing, Ambiguous, Unsupported), candidate chips,
//  category/friend pickers, duplicate awareness, and form handoff confirmation.
//

import SwiftData
import SwiftUI

struct SmartAddReviewView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext

    @Bindable var viewModel: SmartAddViewModel
    let parseResult: SmartParseResult
    let allCategories: [Category]
    let friends: [Friend]
    let actionButtonTitle: String
    let onAddFriendRequested: (() -> Void)?
    let onConfirmDraft: (SmartAddConfirmedDraft) -> Void

    @FocusState private var isAmountFocused: Bool
    @State private var hasCommittedDraft = false
    @ScaledMetric(relativeTo: .title2) private var amountFontSize: CGFloat = 30

    private var eligibleCategories: [Category] {
        viewModel.activeCompatibleCategories(from: allCategories)
    }

    var body: some View {
        VStack(spacing: AppTheme.sectionSpacing) {
            if !parseResult.warnings.isEmpty {
                warningsSection
            }

            if !viewModel.potentialDuplicates.isEmpty, let first = viewModel.potentialDuplicates.first {
                InlineNoticeView(
                    message: "Similar transaction already exists: \(INRFormatter.string(from: first.amount)) • \(first.note.isEmpty ? "Entry" : first.note) • \(first.date.formatted(.dateTime.day().month(.abbreviated))). Saving later will ask for duplicate confirmation.",
                    tone: .warning
                )
            }

            operationSectionCard
            amountSectionCard

            if let op = viewModel.selectedOperation, op.isPersonalTransaction {
                categorySectionCard
            } else if viewModel.selectedOperation != nil || !parseResult.friendResolution.rawExtractedName.isNilOrEmpty {
                friendSectionCard
            }

            paymentMethodSectionCard
            dateSectionCard
            noteSectionCard

            if let validation = viewModel.validationMessage {
                InlineNoticeView(message: validation, tone: .error)
            }

            confirmButtonSection
        }
        .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedOperation)
        .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    isAmountFocused = false
                }
            }
        }
    }

    // MARK: - Warnings

    private var warningsSection: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Label("Review Needed", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)

                ForEach(parseResult.warnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Transaction Type / Operation

    private var operationSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("Transaction Type")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusBadge(effectiveOperationStatus)
                }

                if parseResult.operation.status == .ambiguous && !parseResult.ambiguousOperationOptions.isEmpty {
                    Text("Select how you want to record this transaction:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
                        GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
                    ],
                    spacing: AppTheme.Spacing.sm
                ) {
                    ForEach(displayedOperations) { operation in
                        let isSelected = viewModel.selectedOperation == operation
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                                viewModel.updateOperation(operation, in: modelContext)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: operation.systemImage)
                                    .font(.caption.weight(.semibold))
                                Text(operation.displayName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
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
                    }
                }
            }
        }
    }

    private var displayedOperations: [SmartTransactionOperation] {
        if parseResult.operation.status == .ambiguous && !parseResult.ambiguousOperationOptions.isEmpty && !viewModel.restrictToPersonalTransactions {
            var list = parseResult.ambiguousOperationOptions
            for op in viewModel.availableOperations where !list.contains(op) {
                list.append(op)
            }
            return list
        }
        return viewModel.availableOperations
    }

    private var effectiveOperationStatus: SmartFieldStatus {
        if viewModel.selectedOperation == nil {
            return parseResult.operation.status == .ambiguous ? .ambiguous : .missing
        }
        if viewModel.selectedOperation == parseResult.operation.value {
            return parseResult.operation.status
        }
        return .detected
    }

    // MARK: - Amount

    private var amountSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("Amount (INR)")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusBadge(effectiveAmountStatus)
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("₹")
                        .font(.system(size: amountFontSize, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.brandEmerald)

                    TextField("0", text: $viewModel.amountText)
                        .font(.system(size: amountFontSize, weight: .bold, design: .rounded).monospacedDigit())
                        .keyboardType(.decimalPad)
                        .focused($isAmountFocused)
                        .accessibilityLabel("Transaction amount in rupees")
                        .onChange(of: viewModel.amountText) { _, _ in
                            viewModel.refreshPotentialDuplicates(in: modelContext)
                        }
                }
                .padding(.vertical, 4)

                if parseResult.amountCandidates.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Detected Amount Candidates")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                ForEach(parseResult.amountCandidates) { candidate in
                                    let isChosen = viewModel.parsedAmount == candidate.amount
                                    Button {
                                        viewModel.amountText = DecimalAmountParser.editableString(from: candidate.amount)
                                        viewModel.refreshPotentialDuplicates(in: modelContext)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(INRFormatter.string(from: candidate.amount))
                                                .font(.caption.weight(.semibold).monospacedDigit())
                                            Text(candidate.rawText)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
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
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var effectiveAmountStatus: SmartFieldStatus {
        if viewModel.parsedAmount == nil {
            return parseResult.amount.status == .unsupported || parseResult.amount.status == .ambiguous
                ? parseResult.amount.status
                : .missing
        }
        if viewModel.parsedAmount == parseResult.amount.value {
            return parseResult.amount.status
        }
        return .detected
    }

    // MARK: - Category (Personal Transactions)

    private var categorySectionCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            let suggestedAlts = viewModel.suggestedAlternativeCategories(from: allCategories)
            if !suggestedAlts.isEmpty {
                SummaryCardView(padding: AppTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        HStack {
                            Text("Suggested Categories")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            statusBadge(parseResult.categoryStatus)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                ForEach(suggestedAlts) { category in
                                    let isSelected = viewModel.selectedCategory?.id == category.id
                                    let tint = AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme)
                                    Button {
                                        viewModel.selectedCategory = category
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: CategoryCatalog.safeSymbolName(category.iconName))
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(tint)
                                            Text(category.name)
                                                .font(.caption.weight(.semibold))
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule()
                                                .fill(isSelected ? tint.opacity(0.16) : AppTheme.controlBackground)
                                        )
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(isSelected ? tint : Color.clear, lineWidth: 1.2)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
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

    // MARK: - Friend Selector (Friend Ledger Transactions)

    private var friendSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("Friend")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusBadge(viewModel.selectedFriend != nil ? .detected : parseResult.friendResolution.status)
                }

                if parseResult.friendResolution.status == .ambiguous && !matchingCandidateFriends.isEmpty {
                    Text("Multiple matches found—select the intended friend:")
                        .font(.caption)
                        .foregroundStyle(AppTheme.warning)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            ForEach(matchingCandidateFriends) { realFriend in
                                friendCandidatePill(realFriend)
                            }
                        }
                    }
                }

                if friends.isEmpty {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        Text("No friends saved yet. Add a friend before recording friend loans or repayments.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let onAddFriendRequested {
                            Button {
                                onAddFriendRequested()
                            } label: {
                                Label("Add Friend", systemImage: "person.badge.plus")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.brandEmerald)
                        }
                    }
                } else {
                    HStack {
                        Menu {
                            ForEach(friends) { friend in
                                Button {
                                    viewModel.selectedFriend = friend
                                } label: {
                                    Label(friend.name, systemImage: viewModel.selectedFriend?.id == friend.id ? "checkmark" : "person")
                                }
                            }
                        } label: {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                if let selected = viewModel.selectedFriend {
                                    FriendAvatarView(
                                        name: selected.name,
                                        photoFilename: selected.profilePhotoFilename,
                                        accentColor: AppTheme.brandEmerald,
                                        size: 28
                                    )
                                    Text(selected.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                } else {
                                    Image(systemName: "person.crop.circle.badge.questionmark")
                                        .font(.title3)
                                        .foregroundStyle(AppTheme.warning)
                                    Text("Select Friend")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                }
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, AppTheme.Spacing.md)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .fill(AppTheme.controlBackground)
                            )
                        }

                        if viewModel.selectedFriend == nil, let onAddFriendRequested {
                            Button {
                                onAddFriendRequested()
                            } label: {
                                Image(systemName: "person.badge.plus")
                                    .font(.body.weight(.semibold))
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Add New Friend")
                        }
                    }

                    if let rawName = parseResult.friendResolution.rawExtractedName,
                       viewModel.selectedFriend == nil {
                        Text("Mentioned friend \"\(rawName)\" was not matched automatically.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.warning)
                    }
                }

                if viewModel.isRepaymentExceedingDebt {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("This repayment exceeds the outstanding balance for \(viewModel.selectedFriend?.name ?? "this friend").")
                            .font(.caption)
                            .foregroundStyle(AppTheme.warning)
                        Toggle("Record excess amount as loan / advance", isOn: $viewModel.allowExcessAsAdvance)
                            .font(.caption.weight(.medium))
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private var matchingCandidateFriends: [Friend] {
        parseResult.friendResolution.candidates.compactMap { candidate in
            friends.first(where: { $0.id == candidate.id })
        }
    }

    private func friendCandidatePill(_ realFriend: Friend) -> some View {
        let isSelected = viewModel.selectedFriend?.id == realFriend.id
        return Button {
            viewModel.selectedFriend = realFriend
        } label: {
            HStack(spacing: 6) {
                FriendAvatarView(
                    name: realFriend.name,
                    photoFilename: realFriend.profilePhotoFilename,
                    accentColor: AppTheme.brandEmerald,
                    size: 22
                )
                Text(realFriend.name)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? AppTheme.brandEmerald.opacity(0.16) : AppTheme.controlBackground)
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? AppTheme.brandEmerald : Color.clear, lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Payment Method

    private var paymentMethodSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("Payment Method")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusBadge(effectivePaymentStatus)
                }

                if let unsupported = parseResult.payment.unsupportedMethodName, viewModel.selectedPaymentMethod == nil {
                    Text("\"\(unsupported)\" is not supported yet. Choose UPI or Cash.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.warning)
                } else if viewModel.selectedPaymentMethod == nil {
                    Text("Payment method was not specified. Select UPI or Cash:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: AppTheme.Spacing.md) {
                    ForEach(PaymentMethod.allCases) { method in
                        let isSelected = viewModel.selectedPaymentMethod == method
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                                viewModel.selectedPaymentMethod = method
                            }
                        } label: {
                            HStack(spacing: AppTheme.Spacing.sm) {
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
                    }
                }
            }
        }
    }

    private var effectivePaymentStatus: SmartFieldStatus {
        if let method = viewModel.selectedPaymentMethod {
            return method == parseResult.payment.method ? parseResult.payment.status : .detected
        }
        return parseResult.payment.status
    }

    // MARK: - Date & Time

    private var dateSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text("Date & Time")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusBadge(parseResult.date.status)
                }

                DatePicker(
                    "Transaction Date",
                    selection: $viewModel.date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
                .onChange(of: viewModel.date) { _, _ in
                    viewModel.refreshPotentialDuplicates(in: modelContext)
                }

                if !parseResult.dateCandidates.isEmpty {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ForEach(parseResult.dateCandidates) { candidate in
                            Button(candidate.label) {
                                viewModel.date = candidate.date
                                viewModel.refreshPotentialDuplicates(in: modelContext)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .tint(AppTheme.brandEmerald)
                        }
                    }
                }

                if let reason = parseResult.date.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Note

    private var noteSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text("Purpose / Note")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusBadge(viewModel.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .missing : parseResult.purposeNote.status)
                }

                TextField("Optional note (e.g., Lunch, Petrol, Salary)", text: $viewModel.note)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: viewModel.note) { _, newValue in
                        if newValue.count > 200 {
                            viewModel.note = String(newValue.prefix(200))
                        }
                        viewModel.refreshPotentialDuplicates(in: modelContext)
                    }
            }
        }
    }

    // MARK: - Confirmation Action

    private var confirmButtonSection: some View {
        Button {
            guard !hasCommittedDraft else { return }
            isAmountFocused = false
            if let draft = viewModel.confirmAndBuildDraft(in: modelContext) {
                hasCommittedDraft = true
                onConfirmDraft(draft)
            }
        } label: {
            Label(actionButtonTitle, systemImage: "checkmark.circle.fill")
                .font(.headline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppTheme.brandEmerald)
        .disabled(hasCommittedDraft)
        .padding(.top, AppTheme.Spacing.xs)
        .onChange(of: viewModel.inputText) { _, _ in
            hasCommittedDraft = false
        }
    }

    // MARK: - Badge Helper

    private func statusBadge(_ status: SmartFieldStatus) -> some View {
        let tint: Color
        switch status {
        case .detected: tint = AppTheme.brandEmerald
        case .suggested, .defaulted: tint = AppTheme.neutral
        case .missing, .ambiguous: tint = AppTheme.warning
        case .unsupported: tint = AppTheme.negative
        }

        return Text(status.badgeTitle)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(tint.opacity(0.14))
            )
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        guard let self else { return true }
        return self.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
