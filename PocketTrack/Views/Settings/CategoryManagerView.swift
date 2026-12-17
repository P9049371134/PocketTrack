//
//  CategoryManagerView.swift
//  PocketTrack
//
//  Manage active and archived income/expense categories, including
//  search, filter chips, drag-and-drop reordering, archiving, restoration,
//  and relationship-safe deletion.
//

import SwiftData
import SwiftUI

struct CategoryManagerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Category.sortOrder) private var categories: [Category]

    @State private var viewModel = CategoryManagerViewModel()
    @State private var editMode: EditMode = .inactive
    @State private var isPresentingAddSheet = false
    @State private var editingCategory: Category?
    @State private var categoryPendingDelete: Category?
    @State private var deleteBlockedTarget: DeleteBlockedTarget?

    private struct DeleteBlockedTarget: Identifiable {
        let id = UUID()
        let category: Category
        let reason: String
    }

    var body: some View {
        let displayed = viewModel.filteredCategories(from: categories)
        let canReorder = viewModel.canReorder(in: categories)

        List {
            filterSection(canReorder: canReorder)

            if displayed.isEmpty {
                Section {
                    emptyStateView
                }
            } else {
                Section {
                    ForEach(displayed) { category in
                        categoryRowButton(category)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                trailingSwipeActions(for: category)
                            }
                    }
                    .onMove(perform: canReorder ? { source, destination in
                        viewModel.moveActiveCategories(
                            from: source,
                            to: destination,
                            allCategories: categories,
                            in: modelContext
                        )
                    } : nil)
                } header: {
                    Text(sectionHeaderText(count: displayed.count))
                } footer: {
                    if canReorder && editMode == .active {
                        Text("Drag handles on the right to reorder how categories appear in Expense, Income, and Quick Add forms.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .environment(\.editMode, $editMode)
        .navigationTitle("Categories")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $viewModel.searchText, prompt: "Search categories by name")
        .animation(AppMotion.snappy(reduceMotion), value: displayed.count)
        .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedFilter)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if canReorder {
                    Button {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            editMode = (editMode == .active) ? .inactive : .active
                        }
                    } label: {
                        Text(editMode == .active ? "Done" : "Reorder")
                    }
                    .accessibilityLabel(editMode == .active ? "Finish reordering categories" : "Reorder categories")
                }

                Button {
                    editMode = .inactive
                    isPresentingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Category")
            }
        }
        .onChange(of: viewModel.selectedFilter) { _, _ in
            if !viewModel.canReorder(in: categories) {
                editMode = .inactive
            }
        }
        .onChange(of: viewModel.searchText) { _, _ in
            if !viewModel.canReorder(in: categories) {
                editMode = .inactive
            }
        }
        .sheet(isPresented: $isPresentingAddSheet) {
            CategoryFormView(defaultKind: defaultKindForCurrentFilter)
        }
        .sheet(item: $editingCategory) { category in
            CategoryFormView(category: category)
        }
        .confirmationDialog(
            "Delete \"\(categoryPendingDelete?.name ?? "Category")\"?",
            isPresented: Binding(
                get: { categoryPendingDelete != nil },
                set: { if !$0 { categoryPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = categoryPendingDelete {
                Button("Delete Permanently", role: .destructive) {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        _ = viewModel.delete(target, in: modelContext)
                        categoryPendingDelete = nil
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                categoryPendingDelete = nil
            }
        } message: {
            Text("This custom category has no transactions or budgets and will be permanently removed.")
        }
        .alert(
            "Cannot Delete Category",
            isPresented: Binding(
                get: { deleteBlockedTarget != nil },
                set: { if !$0 { deleteBlockedTarget = nil } }
            )
        ) {
            if let blocked = deleteBlockedTarget, !blocked.category.isArchived {
                Button("Archive Instead") {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        _ = viewModel.archive(blocked.category, in: modelContext)
                        deleteBlockedTarget = nil
                    }
                }
            }
            Button("OK", role: .cancel) {
                deleteBlockedTarget = nil
            }
        } message: {
            Text(deleteBlockedTarget?.reason ?? "")
        }
        .alert(
            "Category Error",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var defaultKindForCurrentFilter: CategoryKind {
        switch viewModel.selectedFilter {
        case .income: return .income
        case .all, .expense, .archived: return .expense
        }
    }

    private func filterSection(canReorder: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Category Filter", selection: $viewModel.selectedFilter) {
                    ForEach(CategoryManagerViewModel.Filter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("\(viewModel.activeCount(in: categories)) active • \(viewModel.archivedCount(in: categories)) archived")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !canReorder && viewModel.selectedFilter != .archived && viewModel.activeCount(in: categories) > 1 {
                        Text("Switch to All to reorder")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func categoryRowButton(_ category: Category) -> some View {
        let tint = AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme)
        let symbol = CategoryCatalog.safeSymbolName(category.iconName)
        let txCount = category.transactions.count

        return Button {
            editingCategory = category
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tint)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(category.name)
                            .font(AppTheme.Typography.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if category.isDefault {
                            statusBadge("Default", tint: AppTheme.brandEmerald)
                        }
                        if category.isArchived {
                            statusBadge("Archived", tint: AppTheme.warning)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(category.kind.displayName)
                        Text("•")
                        Text("\(txCount) \(txCount == 1 ? "transaction" : "transactions")")
                    }
                    .font(AppTheme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Tap to edit \(category.name)")
    }

    private func statusBadge(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(AppTheme.Typography.badge)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func trailingSwipeActions(for category: Category) -> some View {
        if category.isArchived {
            Button {
                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                    _ = viewModel.restore(category, in: modelContext)
                }
            } label: {
                Label("Restore", systemImage: "arrow.uturn.backward")
            }
            .tint(AppTheme.brandEmerald)

            Button(role: .destructive) {
                requestDelete(category)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        } else {
            Button {
                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                    _ = viewModel.archive(category, in: modelContext)
                }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(AppTheme.warning)

            if viewModel.canPermanentlyDelete(category) {
                Button(role: .destructive) {
                    requestDelete(category)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func requestDelete(_ category: Category) {
        if let reason = viewModel.deleteRestrictionMessage(for: category) {
            deleteBlockedTarget = DeleteBlockedTarget(category: category, reason: reason)
        } else {
            categoryPendingDelete = category
        }
    }

    private func sectionHeaderText(count: Int) -> String {
        switch viewModel.selectedFilter {
        case .all:
            return "\(count) Active \(count == 1 ? "Category" : "Categories")"
        case .expense:
            return "\(count) Expense \(count == 1 ? "Category" : "Categories")"
        case .income:
            return "\(count) Income \(count == 1 ? "Category" : "Categories")"
        case .archived:
            return "\(count) Archived \(count == 1 ? "Category" : "Categories")"
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.hasActiveSearch {
            ContentUnavailableView.search(text: viewModel.trimmedSearch)
        } else {
            switch viewModel.selectedFilter {
            case .all:
                ContentUnavailableView {
                    Label("No Active Categories", systemImage: "tag")
                } description: {
                    Text("Create a custom category or restore an archived one.")
                } actions: {
                    Button("Add Category") {
                        isPresentingAddSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .expense:
                ContentUnavailableView {
                    Label("No Expense Categories", systemImage: "arrow.up.right.circle")
                } description: {
                    Text("Add an expense category to organize your spending.")
                } actions: {
                    Button("Add Expense Category") {
                        isPresentingAddSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .income:
                ContentUnavailableView {
                    Label("No Income Categories", systemImage: "arrow.down.left.circle")
                } description: {
                    Text("Add an income category to organize your earnings.")
                } actions: {
                    Button("Add Income Category") {
                        isPresentingAddSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .archived:
                ContentUnavailableView(
                    "No Archived Categories",
                    systemImage: "archivebox",
                    description: Text("Archived categories stay hidden from new transactions while preserving your historical reports and budgets.")
                )
            }
        }
    }
}

#Preview {
    NavigationStack {
        CategoryManagerView()
    }
    .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
