//
//  CategoryFormView.swift
//  PocketTrack
//
//  Reusable sheet for creating and editing categories with live preview,
//  type-change safety, searchable curated SF Symbols, curated + custom colors,
//  and safe archive/delete actions.
//

import SwiftData
import SwiftUI

struct CategoryFormView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]

    @State private var viewModel: CategoryFormViewModel
    @State private var showDiscardConfirmation = false
    @State private var showDeleteConfirmation = false
    @State private var deleteBlockedMessage: String?
    @FocusState private var isNameFocused: Bool

    init(category: Category? = nil, defaultKind: CategoryKind = .expense) {
        _viewModel = State(initialValue: CategoryFormViewModel(category: category, defaultKind: defaultKind))
    }

    private var activeValidationMessage: String? {
        viewModel.validationMessage ?? viewModel.duplicateErrorMessage(in: allCategories)
    }

    private var canSubmit: Bool {
        viewModel.canSubmit(in: allCategories)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: AppTheme.sectionSpacing) {
                    livePreviewCard
                    nameSectionCard
                    typeSectionCard
                    colorPickerCard
                    iconPickerCard

                    if let saveError = viewModel.saveErrorMessage {
                        InlineNoticeView(message: saveError, tone: .error)
                    }

                    if let existing = viewModel.editingCategory {
                        managementActionsCard(for: existing)
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.top, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.xl)
                .animation(AppMotion.snappy(reduceMotion), value: activeValidationMessage)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedKind)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedColorHex)
                .animation(AppMotion.snappy(reduceMotion), value: viewModel.selectedIconName)
            }
            .scrollContentBackground(.hidden)
            .background(EmeraldFlowBackdrop())
            .hidesFloatingEmeraldOrb()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(viewModel.hasUnsavedChanges)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        handleCancelTapped()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                StickyActionBar(
                    title: viewModel.saveButtonTitle,
                    tint: AppTheme.accessibleCategoryTint(hex: viewModel.previewColorHex, colorScheme: colorScheme),
                    isDisabled: !canSubmit
                ) {
                    isNameFocused = false
                    if viewModel.save(in: modelContext) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                if !viewModel.isEditing {
                    isNameFocused = true
                }
            }
            .confirmationDialog(
                "Discard unsaved changes?",
                isPresented: $showDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) {
                    dismiss()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your category edits have not been saved yet.")
            }
            .confirmationDialog(
                "Delete \"\(viewModel.editingCategory?.name ?? "Category")\"?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete Permanently", role: .destructive) {
                    if viewModel.delete(in: modelContext) {
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This custom category has no transactions or budgets and will be permanently removed.")
            }
            .alert(
                "Cannot Delete Category",
                isPresented: Binding(
                    get: { deleteBlockedMessage != nil },
                    set: { if !$0 { deleteBlockedMessage = nil } }
                )
            ) {
                if let existing = viewModel.editingCategory, !existing.isArchived {
                    Button("Archive Instead") {
                        if viewModel.toggleArchive(in: modelContext) {
                            deleteBlockedMessage = nil
                            dismiss()
                        }
                    }
                }
                Button("OK", role: .cancel) {
                    deleteBlockedMessage = nil
                }
            } message: {
                Text(deleteBlockedMessage ?? "")
            }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: - Live Preview

    private var livePreviewCard: some View {
        let tint = AppTheme.accessibleCategoryTint(hex: viewModel.previewColorHex, colorScheme: colorScheme)

        return SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Text("Live Preview")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                            .frame(width: 52, height: 52)
                        Image(systemName: viewModel.previewIconName)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(tint)
                    }
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.previewName)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(viewModel.trimmedName.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        HStack(spacing: 6) {
                            Text(viewModel.selectedKind.displayName)
                                .font(AppTheme.Typography.badge)
                                .foregroundStyle(tint)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(tint.opacity(0.14)))

                            if viewModel.editingCategory?.isDefault == true {
                                Text("Default")
                                    .font(AppTheme.Typography.badge)
                                    .foregroundStyle(AppTheme.brandEmerald)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(AppTheme.brandEmerald.opacity(0.14)))
                            }

                            if viewModel.editingCategory?.isArchived == true {
                                Text("Archived")
                                    .font(AppTheme.Typography.badge)
                                    .foregroundStyle(AppTheme.warning)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(AppTheme.warning.opacity(0.14)))
                            }
                        }
                    }

                    Spacer()
                }
            }
        }
    }

    // MARK: - Name

    private var nameSectionCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Category Name")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(viewModel.nameCharacterCountLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(
                            viewModel.trimmedName.count > CategoryService.maxNameLength
                                ? AppTheme.negative
                                : .secondary
                        )
                }

                TextField("e.g., Coffee, Mutual Funds, Fuel", text: $viewModel.name)
                    .focused($isNameFocused)
                    .textInputAutocapitalization(.words)
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                            .fill(AppTheme.controlBackground)
                    )
                    .onChange(of: viewModel.name) { _, _ in
                        viewModel.markNameEdited()
                    }

                if let error = activeValidationMessage {
                    InlineNoticeView(message: error, tone: .error)
                }
            }
        }
    }

    // MARK: - Category Type

    private var typeSectionCard: some View {
        let selectedCheck = viewModel.typeChangeCheck(for: viewModel.selectedKind)
        let blockedReasons = CategoryKind.allCases.compactMap { kind -> String? in
            let check = viewModel.typeChangeCheck(for: kind)
            return check.isAllowed ? nil : "\(kind.displayName): \(check.reason ?? "")"
        }

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Category Type")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    ForEach(CategoryKind.allCases) { kind in
                        typeOptionButton(for: kind)
                    }
                }

                if !selectedCheck.isAllowed, let reason = selectedCheck.reason {
                    InlineNoticeView(message: reason, tone: .warning)
                } else if let firstBlocked = blockedReasons.first {
                    InlineNoticeView(message: firstBlocked, tone: .info)
                }
            }
        }
    }

    private func typeOptionButton(for kind: CategoryKind) -> some View {
        let isSelected = viewModel.selectedKind == kind
        let check = viewModel.typeChangeCheck(for: kind)
        let labelColor: Color = check.isAllowed ? (isSelected ? AppTheme.brandEmerald : .primary) : .secondary
        let fillColor: Color = isSelected ? AppTheme.brandEmerald.opacity(0.16) : AppTheme.controlBackground
        let borderColor: Color = isSelected ? AppTheme.brandEmerald : .clear

        return Button {
            guard check.isAllowed else { return }
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                viewModel.selectedKind = kind
            }
        } label: {
            Text(kind.displayName)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(fillColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1.5)
                )
                .foregroundStyle(labelColor)
                .opacity(check.isAllowed ? 1.0 : 0.45)
        }
        .buttonStyle(TactileButtonStyle())
        .disabled(!check.isAllowed)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(check.reason ?? "Applies category to \(kind.displayName) transactions")
    }

    // MARK: - Color Picker

    private var colorPickerCard: some View {
        let swatchColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 8)

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Category Color")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(viewModel.previewColorHex)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }

                LazyVGrid(columns: swatchColumns, spacing: 10) {
                    ForEach(CategoryCatalog.curatedColors) { option in
                        let isSelected = viewModel.previewColorHex.caseInsensitiveCompare(option.hex) == .orderedSame
                        let swatchColor = Color(hex: option.hex)

                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                                viewModel.selectedColorHex = option.hex
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(swatchColor)
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
                                    )

                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .shadow(color: .black.opacity(0.45), radius: 1, x: 0, y: 1)
                                }
                            }
                            .frame(minWidth: 36, minHeight: 36)
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityLabel("\(option.name) color")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }

                Divider()

                ColorPicker("Custom Color", selection: $viewModel.selectedColor, supportsOpacity: false)
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    // MARK: - Icon Picker

    private var iconPickerCard: some View {
        let iconColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)
        let activeTint = AppTheme.accessibleCategoryTint(hex: viewModel.previewColorHex, colorScheme: colorScheme)
        let icons = viewModel.filteredIcons

        return SummaryCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Category Icon")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(icons.count) icons")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                    TextField("Search icons (e.g., food, fuel, college, sip)", text: $viewModel.iconSearchText)
                        .font(.subheadline)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !viewModel.iconSearchText.isEmpty {
                        Button {
                            viewModel.iconSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear icon search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                        .fill(AppTheme.controlBackground)
                )

                if icons.isEmpty {
                    ContentUnavailableView(
                        "No Matching Icons",
                        systemImage: "magnifyingglass",
                        description: Text("Try keywords like dining, travel, rent, health, or salary.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: iconColumns, spacing: 10) {
                        ForEach(icons) { option in
                            let isSelected = viewModel.selectedIconName == option.symbolName

                            Button {
                                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                                    viewModel.selectedIconName = option.symbolName
                                }
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                        .fill(
                                            isSelected
                                                ? activeTint.opacity(colorScheme == .dark ? 0.24 : 0.16)
                                                : AppTheme.controlBackground.opacity(0.75)
                                        )
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                        .strokeBorder(isSelected ? activeTint : Color.clear, lineWidth: 1.5)

                                    Image(systemName: option.symbolName)
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(isSelected ? activeTint : .primary)
                                }
                                .frame(height: 50)
                            }
                            .buttonStyle(TactileButtonStyle())
                            .accessibilityLabel(option.label)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }

    // MARK: - Edit Mode Management Actions

    private func managementActionsCard(for category: Category) -> some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Category Status")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                Button {
                    if viewModel.toggleArchive(in: modelContext) {
                        dismiss()
                    }
                } label: {
                    Label(
                        category.isArchived ? "Restore Category" : "Archive Category",
                        systemImage: category.isArchived ? "arrow.uturn.backward.circle" : "archivebox"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(category.isArchived ? AppTheme.brandEmerald : AppTheme.warning)
                .disabled(viewModel.isSaving)

                Button(role: .destructive) {
                    if let error = CategoryService.canDeleteCategory(category) {
                        deleteBlockedMessage = error.localizedDescription
                    } else {
                        showDeleteConfirmation = true
                    }
                } label: {
                    Label("Delete Permanently", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.negative)
                .disabled(viewModel.isSaving)

                Text(
                    category.isArchived
                        ? "Restoring makes this category selectable again in new transactions and budgets."
                        : "Archiving hides this category from new entries while keeping all historical transactions, budgets, and reports intact."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func handleCancelTapped() {
        if viewModel.hasUnsavedChanges {
            showDiscardConfirmation = true
        } else {
            dismiss()
        }
    }
}

#Preview("New Category") {
    CategoryFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
