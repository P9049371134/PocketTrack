//
//  BudgetFormView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct BudgetFormView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]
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
        NavigationStack {
            Form {
                Section("Period") {
                    LabeledContent("Month") {
                        Text(viewModel.monthDate, format: .dateTime.month(.wide).year())
                            .fontWeight(.medium)
                    }
                    LabeledContent("Budget Type", value: viewModel.kind.displayName)
                }

                if viewModel.kind == .category {
                    Section("Category") {
                        let eligible = viewModel.expenseCategories(from: allCategories)
                        if viewModel.isEditing {
                            LabeledContent("Category", value: viewModel.selectedCategory?.name ?? "Category")
                        } else if eligible.isEmpty {
                            Text("No expense categories available.")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Category", selection: $viewModel.selectedCategory) {
                                ForEach(eligible) { category in
                                    Label(category.name, systemImage: category.iconName)
                                        .tag(Optional(category))
                                }
                            }
                        }
                    }
                }

                Section("Monthly Limit (INR)") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("₹")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.secondary)

                        TextField("0", text: $viewModel.amountText)
                            .keyboardType(.decimalPad)
                            .focused($isAmountFocused)
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                    }

                    if let validationMessage = viewModel.validationMessage {
                        InlineNoticeView(message: validationMessage, tone: .error)
                    }
                }

                if let saveError = viewModel.saveErrorMessage {
                    Section {
                        InlineNoticeView(message: saveError, tone: .error)
                    }
                }

                if viewModel.editingBudget != nil {
                    Section {
                        Button("Delete Budget", role: .destructive) {
                            showDeleteConfirmation = true
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .confirmationDialog(
                        "Delete this budget?",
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
                        Text("Transactions are never deleted when removing a budget.")
                    }
                }
            }
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(viewModel.saveButtonTitle) {
                        if viewModel.save(transactions: transactions, in: modelContext) {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(viewModel.isSaving)
                }
            }
            .onAppear {
                viewModel.syncDefaultCategoryIfNeeded(from: allCategories)
                isAmountFocused = true
            }
        }
        .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
        .presentationDragIndicator(.visible)
    }
}

#Preview {
    BudgetFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
