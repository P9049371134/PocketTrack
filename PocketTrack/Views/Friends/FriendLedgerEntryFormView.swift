//
//  FriendLedgerEntryFormView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct FriendLedgerEntryFormView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Friend.name) private var friends: [Friend]

    @State private var viewModel: FriendLedgerEntryFormViewModel
    @State private var showDeleteConfirmation = false
    @FocusState private var isAmountFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var currencySymbolSize: CGFloat = 30
    @ScaledMetric(relativeTo: .largeTitle) private var amountInputSize: CGFloat = 38

    init(
        preselectedFriend: Friend? = nil,
        defaultKind: FriendLedgerEntryKind = .receivable,
        editingEntry: FriendLedgerEntry? = nil,
        smartDraft: SmartFriendLedgerDraft? = nil,
        lockFriendSelection: Bool = false
    ) {
        _viewModel = State(
            initialValue: FriendLedgerEntryFormViewModel(
                preselectedFriend: preselectedFriend,
                defaultKind: defaultKind,
                editingEntry: editingEntry,
                smartDraft: smartDraft,
                lockFriendSelection: lockFriendSelection
            )
        )
    }

    private var semanticAccentColor: Color {
        viewModel.selectedKind.balanceSign > 0 ? AppTheme.positive : AppTheme.negative
    }

    private var operationTitle: (FriendLedgerEntryKind) -> String {
        { kind in
            switch kind {
            case .receivable:
                return "I Paid for Friend"
            case .repaymentFromFriend:
                return "Friend Returned Money"
            case .payable:
                return "I Borrowed / Owe Friend"
            case .repaymentToFriend:
                return "I Returned Money"
            }
        }
    }

    private var operationSubtitle: (FriendLedgerEntryKind) -> String {
        { kind in
            switch kind {
            case .receivable:
                return "Increases what friend owes you"
            case .repaymentFromFriend:
                return "Decreases what friend owes you"
            case .payable:
                return "Increases what you owe friend"
            case .repaymentToFriend:
                return "Decreases what you owe friend"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    friendSelectorCard
                    operationSelectorCard
                    amountInputCard
                    paymentMethodCard
                    detailsCard

                    if let saveError = viewModel.saveErrorMessage {
                        InlineNoticeView(message: saveError, tone: .error)
                    }

                    if viewModel.isEditing {
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            Label("Delete Ledger Entry", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.negative)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedKind)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.isRepaymentExceedingDebt)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
            }
            .background(AppTheme.screenBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        isAmountFocused = false
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                saveBottomBar
            }
            .onAppear {
                viewModel.syncDefaultFriendIfNeeded(from: friends)
                if !viewModel.isEditing {
                    isAmountFocused = true
                }
            }
            .onChange(of: viewModel.selectedKind) { _, _ in
                viewModel.allowExcessAsAdvance = false
            }
            .confirmationDialog(
                "Delete this ledger entry?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Entry", role: .destructive) {
                    if viewModel.delete(in: modelContext) {
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the ledger entry and its linked transaction, and recalculates the friend's balance.")
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var friendSelectorCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Friend")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                if friends.isEmpty {
                    Text("Add a friend first to record ledger entries.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if viewModel.isFriendLocked, let friend = viewModel.selectedFriend {
                    HStack(spacing: 10) {
                        FriendAvatarView(
                            name: friend.name,
                            photoFilename: friend.profilePhotoFilename,
                            accentColor: AppTheme.balanceColor(for: viewModel.baselineBalance),
                            size: 32
                        )
                        Text(friend.name)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        AmountText(
                            amount: viewModel.baselineBalance,
                            signed: viewModel.baselineBalance != .zero,
                            font: .subheadline.weight(.semibold)
                        )
                    }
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

    private var operationSelectorCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ledger Action")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                VStack(spacing: 8) {
                    ForEach(FriendLedgerEntryKind.allCases) { kind in
                        let isSelected = viewModel.selectedKind == kind
                        let tint = kind.balanceSign > 0 ? AppTheme.positive : AppTheme.negative
                        let signBadge = kind.balanceSign > 0 ? "+" : "−"

                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                viewModel.selectedKind = kind
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Text(signBadge)
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(isSelected ? .white : tint)
                                    .frame(width: 28, height: 28)
                                    .background(Circle().fill(isSelected ? tint : tint.opacity(0.14)))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(operationTitle(kind))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(operationSubtitle(kind))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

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
                    Text(viewModel.selectedKind.balanceSign > 0 ? "+₹" : "−₹")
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
                    Text("Description / Note")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    TextField("e.g., Dinner split, Cab fare (optional)", text: $viewModel.note, axis: .vertical)
                        .lineLimit(1...3)
                        .font(.subheadline)
                }
            }
        }
    }

    private var saveBottomBar: some View {
        StickyActionBar(
            title: viewModel.saveButtonTitle,
            tint: semanticAccentColor,
            isDisabled: viewModel.isSaving || viewModel.selectedFriend == nil
        ) {
            isAmountFocused = false
            if viewModel.save(in: modelContext) {
                dismiss()
            }
        }
    }
}

#Preview {
    FriendLedgerEntryFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
