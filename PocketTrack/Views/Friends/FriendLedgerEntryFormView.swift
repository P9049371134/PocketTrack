//
//  FriendLedgerEntryFormView.swift
//  PocketTrack
//
//  Unified Emerald Intelligence friend split, loan, and repayment form
//  with duplicate-save prevention and settlement callback reporting.
//

import SwiftData
import SwiftUI

struct FriendLedgerEntryFormView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Friend.name) private var friends: [Friend]

    let lockFriendSelection: Bool
    let onCommitted: ((FriendLedgerEntryFormViewModel.CommitOutcome) -> Void)?

    @State private var viewModel: FriendLedgerEntryFormViewModel
    @State private var showDeleteConfirmation = false
    @FocusState private var isAmountFocused: Bool

    init(
        preselectedFriend: Friend? = nil,
        defaultKind: FriendLedgerEntryKind = .receivable,
        editingEntry: FriendLedgerEntry? = nil,
        smartDraft: SmartFriendLedgerDraft? = nil,
        lockFriendSelection: Bool = false,
        onCommitted: ((FriendLedgerEntryFormViewModel.CommitOutcome) -> Void)? = nil
    ) {
        self.lockFriendSelection = lockFriendSelection
        self.onCommitted = onCommitted
        _viewModel = State(
            initialValue: FriendLedgerEntryFormViewModel(
                preselectedFriend: preselectedFriend,
                defaultKind: defaultKind,
                editingEntry: editingEntry,
                smartDraft: smartDraft
            )
        )
    }

    private var amountAccent: Color {
        switch viewModel.selectedKind {
        case .receivable, .repaymentFromFriend, .repaymentToFriend:
            return AppTheme.brandEmerald
        case .payable:
            return AppTheme.negative
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                        HeroAmountCaptureHeader(
                            label: viewModel.selectedKind.displayName,
                            amountText: $viewModel.amountText,
                            accentColor: amountAccent,
                            isFocused: $isAmountFocused,
                            subtitle: kindExplanationText
                        )

                        if let outstanding = viewModel.applicableOutstandingDebt, outstanding > .zero {
                            Button {
                                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                    viewModel.fillOutstandingDebt()
                                }
                            } label: {
                                Label(
                                    "Fill Full Balance · \(INRFormatter.string(from: outstanding))",
                                    systemImage: "sparkles"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.brandEmerald)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 38)
                                .background(
                                    Capsule()
                                        .fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.10))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(AppTheme.brandEmerald.opacity(0.35), lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(TactileButtonStyle())
                        }

                        if let validation = viewModel.validationMessage {
                            InlineNoticeView(message: validation, tone: .error)
                        }

                        if let saveError = viewModel.saveErrorMessage {
                            InlineNoticeView(message: saveError, tone: .error)
                        }

                        kindSelectorCard

                        friendSelectorCard

                        PaymentMethodSelectorCard(selection: $viewModel.selectedPaymentMethod)

                        if viewModel.isRepaymentExceedingDebt {
                            excessRepaymentCard
                        }

                        detailsAndDateCard

                        if viewModel.isEditing {
                            Button(role: .destructive) {
                                showDeleteConfirmation = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Label("Delete Ledger Entry", systemImage: "trash")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                }
                                .frame(minHeight: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                        .fill(AppTheme.negative.opacity(colorScheme == .dark ? 0.14 : 0.08))
                                )
                            }
                            .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
                            .disabled(viewModel.isSaving)
                        }
                    }
                    .padding(.horizontal, AppTheme.Spacing.gutter)
                    .padding(.vertical, AppTheme.Spacing.lg)
                }
                .scrollDismissesKeyboard(.interactively)

                StickyActionBar(
                    title: viewModel.isSaving ? "Saving…" : viewModel.saveButtonTitle,
                    tint: amountAccent,
                    isDisabled: viewModel.isSaving || viewModel.hasSaved || friends.isEmpty
                ) {
                    commitSave()
                }
            }
            .background(EmeraldFlowBackdrop())
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(viewModel.isEditing ? "Save" : "Record") {
                        commitSave()
                    }
                    .fontWeight(.semibold)
                    .disabled(viewModel.isSaving || viewModel.hasSaved || friends.isEmpty)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isAmountFocused = false }
                }
            }
            .confirmationDialog(
                "Delete Ledger Entry?",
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
                Text("This also removes its linked transaction and recalculates the friend's balance.")
            }
            .onAppear {
                viewModel.syncDefaultFriendIfNeeded(from: friends)
                if !viewModel.isEditing && viewModel.amountText.isEmpty {
                    isAmountFocused = true
                }
            }
            .onChange(of: friends.count) { _, _ in
                viewModel.syncDefaultFriendIfNeeded(from: friends)
            }
        }
    }

    // MARK: - Subsections

    private var kindSelectorCard: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Entry Direction")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(AppTheme.textSecondary)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
                        GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
                    ],
                    spacing: AppTheme.Spacing.sm
                ) {
                    ForEach(FriendLedgerEntryKind.allCases) { kind in
                        let isSelected = viewModel.selectedKind == kind
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                viewModel.selectedKind = kind
                            }
                        } label: {
                            Text(kind.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? AppTheme.onBrandEmerald : AppTheme.textPrimary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .padding(.horizontal, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                        .fill(isSelected ? AppTheme.brandEmerald : AppTheme.controlBackground)
                                )
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var friendSelectorCard: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Friend")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(AppTheme.textSecondary)

                if friends.isEmpty {
                    Text("No friends yet. Add a friend first to record balances.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                } else if lockFriendSelection, let selected = viewModel.selectedFriend {
                    HStack(spacing: AppTheme.Spacing.md) {
                        FriendAvatarView(
                            name: selected.name,
                            photoFilename: selected.profilePhotoFilename,
                            accentColor: AppTheme.brandEmerald,
                            size: 36
                        )
                        Text(selected.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            ForEach(friends) { friend in
                                let isSelected = viewModel.selectedFriend?.id == friend.id
                                Button {
                                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                                        viewModel.selectedFriend = friend
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        FriendAvatarView(
                                            name: friend.name,
                                            photoFilename: friend.profilePhotoFilename,
                                            accentColor: AppTheme.brandEmerald,
                                            size: 26
                                        )
                                        Text(friend.name)
                                            .font(.caption.weight(isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? AppTheme.onBrandEmerald : AppTheme.textPrimary)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 40)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? AppTheme.brandEmerald : AppTheme.controlBackground)
                                    )
                                }
                                .buttonStyle(TactileButtonStyle())
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                    }
                }
            }
        }
    }

    private var excessRepaymentCard: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            Toggle(isOn: $viewModel.allowExcessAsAdvance) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record Excess as Advance")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Amount exceeds the current outstanding balance. Allow the remainder to flip the balance.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .tint(AppTheme.brandEmerald)
        }
    }

    private var detailsAndDateCard: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Note")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(AppTheme.textSecondary)

                    TextField("Dinner split, cab share, UPI settlement…", text: $viewModel.note, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.body)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                .fill(AppTheme.controlBackground)
                        )
                }

                Divider()

                DatePicker("Date & Time", selection: $viewModel.date)
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    private var kindExplanationText: String {
        switch viewModel.selectedKind {
        case .receivable:
            return "Increases what your friend owes you"
        case .payable:
            return "Increases what you owe your friend"
        case .repaymentFromFriend:
            return "Reduces what your friend owes you"
        case .repaymentToFriend:
            return "Reduces what you owe your friend"
        }
    }

    private func commitSave() {
        isAmountFocused = false
        if viewModel.save(in: modelContext) {
            if let outcome = viewModel.lastCommitOutcome {
                onCommitted?(outcome)
            }
            dismiss()
        }
    }
}

#Preview {
    FriendLedgerEntryFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
