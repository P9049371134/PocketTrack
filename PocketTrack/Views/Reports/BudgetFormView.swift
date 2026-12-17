//
//  BudgetFormView.swift
//  PocketTrack
//
//  Emerald Intelligence Create / Edit Monthly Budget form with
//  duplicate-save protection and clear category selection.
//

import SwiftData
import SwiftUI

struct BudgetFormView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @Query(sort: \Transaction.date, order: .reverse) private var transactions: [Transaction]

    @State private var viewModel: BudgetFormViewModel
    @State private var showDeleteConfirmation = false
    @FocusState private var isAmountFocused: Bool

    init(
        kind: BudgetKind = .overall,
        monthDate: Date = .now,
        editingBudget: Budget? = nil
    ) {
        _viewModel = State(
            initialValue: BudgetFormViewModel(
                kind: kind,
                monthDate: monthDate,
                editingBudget: editingBudget
            )
        )
    }

    var body: some View {
        let selectableCategories = viewModel.expenseCategories(from: categories)

        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                        HeroAmountCaptureHeader(
                            label: viewModel.kind == .overall ? "Overall Monthly Cap" : "Category Monthly Cap",
                            amountText: $viewModel.amountText,
                            accentColor: AppTheme.brandEmerald,
                            isFocused: $isAmountFocused,
                            subtitle: "For \(viewModel.monthDate.formatted(.dateTime.month(.wide).year())) · personal expenses only"
                        )

                        if let validation = viewModel.validationMessage {
                            InlineNoticeView(message: validation, tone: .error)
                        }

                        if let saveError = viewModel.saveErrorMessage {
                            InlineNoticeView(message: saveError, tone: .error)
                        }

                        if viewModel.kind == .category {
                            if viewModel.isEditing, let category = viewModel.selectedCategory {
                                let tint = AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme)
                                SummaryCardView(padding: AppTheme.Spacing.md) {
                                    HStack(spacing: AppTheme.Spacing.md) {
                                        Image(systemName: CategoryCatalog.safeSymbolName(category.iconName))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(tint)
                                            .frame(width: 34, height: 34)
                                            .background(Circle().fill(tint.opacity(0.15)))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Category")
                                                .font(AppTheme.Typography.caption)
                                                .foregroundStyle(AppTheme.textSecondary)
                                            Text(category.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(AppTheme.textPrimary)
                                        }

                                        Spacer()
                                    }
                                }
                            } else {
                                CategorySelectorGrid(
                                    categories: selectableCategories,
                                    selectedCategory: $viewModel.selectedCategory
                                )
                            }
                        }

                        if viewModel.isEditing {
                            Button(role: .destructive) {
                                showDeleteConfirmation = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Label("Delete Budget", systemImage: "trash")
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
                    isDisabled: viewModel.isSaving || viewModel.hasSaved
                ) {
                    commitSave()
                }
            }
            .background(EmeraldFlowBackdrop())
            .hidesFloatingEmeraldOrb()
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(viewModel.isEditing ? "Save" : "Set") {
                        commitSave()
                    }
                    .fontWeight(.semibold)
                    .disabled(viewModel.isSaving || viewModel.hasSaved)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isAmountFocused = false }
                }
            }
            .confirmationDialog(
                "Delete Budget?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Budget", role: .destructive) {
                    if viewModel.delete(in: modelContext) {
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the budget limit for this month without changing transactions.")
            }
            .onAppear {
                viewModel.syncDefaultCategoryIfNeeded(from: categories)
                if !viewModel.isEditing && viewModel.amountText.isEmpty {
                    isAmountFocused = true
                }
            }
            .onChange(of: categories.count) { _, _ in
                viewModel.syncDefaultCategoryIfNeeded(from: categories)
            }
        }
    }

    private func commitSave() {
        isAmountFocused = false
        if viewModel.save(transactions: transactions, in: modelContext) {
            dismiss()
        }
    }
}

#Preview {
    BudgetFormView()
        .modelContainer(for: [Transaction.self, Category.self, Budget.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
