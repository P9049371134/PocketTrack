//
//  QuickAddView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

/// Dedicated one-handed Quick Add screen supporting Expense, Income, Friend Payment,
/// and Friend Repayment with explicit confirmation before committing to SwiftData.
struct QuickAddView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
    @Query(sort: \Friend.name) private var friends: [Friend]

    @State private var viewModel: QuickAddViewModel
    @State private var isPresentingReceiptScanner = false
    @State private var isPresentingSmartAdd = false
    @State private var stagedReceiptDraft: ReceiptExpenseDraft?
    @State private var activeReceiptDraft: ReceiptExpenseDraft?
    @State private var pendingSmartOverwriteDraft: SmartAddConfirmedDraft?
    @FocusState private var isAmountFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var currencySymbolSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var amountInputSize: CGFloat = 40

    init(draft: QuickAddDraft = QuickAddDraft()) {
        _viewModel = State(initialValue: QuickAddViewModel(draft: draft))
    }

    private var semanticAccentColor: Color {
        switch viewModel.selectedType {
        case .income:
            return AppTheme.positive
        case .expense:
            return AppTheme.negative
        case .friendPayment, .friendRepayment:
            return viewModel.selectedLedgerKind.balanceSign > 0 ? AppTheme.positive : AppTheme.negative
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !viewModel.incomingWarnings.isEmpty {
                        warningsBanner
                    }

                    typeSelectorCard
                    amountInputCard
                    paymentMethodCard

                    if viewModel.isPersonalTransaction {
                        categorySelectorCard
                    } else {
                        friendSelectorCard
                        friendDirectionCard
                    }

                    detailsCard

                    if let saveError = viewModel.saveErrorMessage {
                        InlineNoticeView(message: saveError, tone: .error)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedType)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.isRepaymentExceedingDebt)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
            }
            .background(AppTheme.screenBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Quick Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        isAmountFocused = false
                        isPresentingSmartAdd = true
                    } label: {
                        Label("Smart Add", systemImage: "sparkles")
                    }
                    .accessibilityLabel("Smart Add")

                    Button {
                        isAmountFocused = false
                        isPresentingReceiptScanner = true
                    } label: {
                        Label("Scan Receipt", systemImage: "doc.viewfinder")
                    }
                    .accessibilityLabel("Scan Receipt")
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        isAmountFocused = false
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                confirmBottomBar
            }
            .onAppear {
                viewModel.applyDraftLookups(categories: allCategories, friends: friends)
                if viewModel.amountText.isEmpty {
                    isAmountFocused = true
                }
                DeepLinkRouter.shared.hasUnsavedEntryDraft = viewModel.hasUserEnteredValues
            }
            .onChange(of: viewModel.hasUserEnteredValues) { _, hasEdits in
                DeepLinkRouter.shared.hasUnsavedEntryDraft = hasEdits
            }
            .onDisappear {
                DeepLinkRouter.shared.hasUnsavedEntryDraft = false
            }
            .onChange(of: viewModel.selectedType) { _, _ in
                viewModel.handleSelectedTypeDidChange(categories: allCategories, friends: friends)
            }
            .sheet(isPresented: $isPresentingSmartAdd) {
                SmartAddView(
                    initialText: viewModel.note,
                    actionButtonTitle: "Use in Quick Add"
                ) { confirmed in
                    if viewModel.hasUserEnteredValues {
                        pendingSmartOverwriteDraft = confirmed
                    } else {
                        viewModel.applySmartDraft(confirmed, categories: allCategories, friends: friends)
                    }
                }
            }
            .confirmationDialog(
                "Replace existing Quick Add details?",
                isPresented: Binding(
                    get: { pendingSmartOverwriteDraft != nil },
                    set: { if !$0 { pendingSmartOverwriteDraft = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let confirmed = pendingSmartOverwriteDraft {
                    Button("Replace with Smart Add") {
                        viewModel.applySmartDraft(confirmed, categories: allCategories, friends: friends)
                        pendingSmartOverwriteDraft = nil
                    }
                }
                Button("Keep Current Details", role: .cancel) {
                    pendingSmartOverwriteDraft = nil
                }
            } message: {
                Text("You already entered Quick Add values. Replace them with the Smart Add details?")
            }
            .sheet(
                isPresented: $isPresentingReceiptScanner,
                onDismiss: {
                    if let draft = stagedReceiptDraft {
                        activeReceiptDraft = draft
                        stagedReceiptDraft = nil
                    }
                }
            ) {
                ReceiptScannerView { draft in
                    stagedReceiptDraft = draft
                }
            }
            .sheet(item: $activeReceiptDraft) { draft in
                TransactionFormView(receiptDraft: draft) {
                    dismiss()
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var warningsBanner: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 6) {
                Label("Shortcut Input Notice", systemImage: "info.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)

                ForEach(viewModel.incomingWarnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var typeSelectorCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Transaction Type")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ],
                    spacing: 8
                ) {
                    ForEach(TransactionType.allCases) { type in
                        let isSelected = viewModel.selectedType == type
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                viewModel.selectedType = type
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: type.systemImage)
                                    .font(.caption.weight(.semibold))
                                Text(type.displayName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.horizontal, 8)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.16) : AppTheme.controlBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var amountInputCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Amount (INR)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let outstanding = viewModel.applicableOutstandingDebt, outstanding > .zero {
                        Button("Settle \(INRFormatter.string(from: outstanding))") {
                            viewModel.fillOutstandingDebt()
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("₹")
                        .font(.system(size: currencySymbolSize, weight: .bold, design: .rounded))
                        .foregroundStyle(semanticAccentColor)

                    TextField("0", text: $viewModel.amountText)
                        .keyboardType(.decimalPad)
                        .focused($isAmountFocused)
                        .font(.system(size: amountInputSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }

                if viewModel.isRepaymentExceedingDebt {
                    Toggle(isOn: $viewModel.allowExcessAsAdvance) {
                        Text("Record excess amount as a new loan/advance")
                            .font(.caption.weight(.medium))
                    }
                    .tint(Color.accentColor)
                }

                if let validationMessage = viewModel.validationMessage {
                    InlineNoticeView(message: validationMessage, tone: .error)
                }
            }
        }
    }

    private var paymentMethodCard: some View {
        PaymentMethodSelectorCard(selection: $viewModel.selectedPaymentMethod)
    }

    private var categorySelectorCard: some View {
        CategorySelectorGrid(
            categories: viewModel.availableCategories(from: allCategories),
            selectedCategory: $viewModel.selectedCategory
        )
    }

    private var friendSelectorCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Friend")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                if friends.isEmpty {
                    Text("No friends added yet. Add a friend in the Friends tab first.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Menu {
                        ForEach(friends) { friend in
                            Button {
                                viewModel.selectedFriend = friend
                            } label: {
                                Text("\(friend.name) (\(INRFormatter.string(from: friend.balance, signed: friend.balance != .zero)))")
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            if let friend = viewModel.selectedFriend {
                                FriendAvatarView(
                                    name: friend.name,
                                    photoFilename: friend.profilePhotoFilename,
                                    accentColor: AppTheme.balanceColor(for: friend.balance),
                                    size: 32
                                )
                            }
                            Text(viewModel.selectedFriend?.name ?? "Select Friend")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            if let friend = viewModel.selectedFriend {
                                AmountText(
                                    amount: friend.balance,
                                    signed: friend.balance != .zero,
                                    font: .subheadline.weight(.semibold)
                                )
                            }
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 40)
                    }
                }
            }
        }
    }

    private var friendDirectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ledger Direction")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                VStack(spacing: 8) {
                    ForEach(viewModel.availableLedgerKinds) { kind in
                        let isSelected = viewModel.selectedLedgerKind == kind
                        let tint = kind.balanceSign > 0 ? AppTheme.positive : AppTheme.negative

                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                viewModel.selectedLedgerKind = kind
                                viewModel.allowExcessAsAdvance = false
                            }
                        } label: {
                            HStack {
                                Text(kind.balanceSign > 0 ? "+" : "−")
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(isSelected ? .white : tint)
                                    .frame(width: 28, height: 28)
                                    .background(Circle().fill(isSelected ? tint : tint.opacity(0.14)))

                                Text(kind.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)

                                Spacer()

                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(tint)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .fill(isSelected ? tint.opacity(0.10) : AppTheme.controlBackground.opacity(0.5))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(isSelected ? tint : Color.clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var detailsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                DatePicker(
                    "Date & Time",
                    selection: $viewModel.date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(.subheadline.weight(.medium))

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Note")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField("Add a note (optional)", text: $viewModel.note, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.subheadline)
                }
            }
        }
    }

    private var confirmBottomBar: some View {
        StickyActionBar(
            title: viewModel.confirmButtonTitle,
            subtitle: viewModel.confirmationSummary,
            tint: semanticAccentColor,
            isDisabled: viewModel.isSaving || viewModel.hasSaved
        ) {
            isAmountFocused = false
            if viewModel.confirmAndSave(in: modelContext) {
                dismiss()
            }
        }
    }
}

#Preview {
    QuickAddView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
