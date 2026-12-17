//
//  FriendFormView.swift
//  PocketTrack
//
//  Editorial Emerald Intelligence Add / Edit Friend form with avatar photo picker
//  and duplicate-save protection.
//

import PhotosUI
import SwiftData
import SwiftUI

struct FriendFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var viewModel: FriendFormViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    @FocusState private var focusedField: Field?

    private enum Field {
        case name
        case phone
        case note
    }

    init(friend: Friend? = nil) {
        _viewModel = State(initialValue: FriendFormViewModel(friend: friend))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                        avatarHeroSection

                        if let validation = viewModel.validationMessage {
                            InlineNoticeView(message: validation, tone: .error)
                        }

                        if let photoError = viewModel.photoErrorMessage {
                            InlineNoticeView(message: photoError, tone: .error)
                        }

                        if let saveError = viewModel.saveErrorMessage {
                            InlineNoticeView(message: saveError, tone: .error)
                        }

                        SummaryCardView {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Name")
                                        .font(AppTheme.Typography.fieldLabel)
                                        .foregroundStyle(AppTheme.textSecondary)

                                    TextField("Friend's name", text: $viewModel.name)
                                        .focused($focusedField, equals: .name)
                                        .textContentType(.name)
                                        .submitLabel(.next)
                                        .onSubmit { focusedField = .phone }
                                        .font(.body)
                                        .padding(.horizontal, AppTheme.Spacing.md)
                                        .frame(minHeight: 44)
                                        .background(
                                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                                .fill(AppTheme.controlBackground)
                                        )
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Phone (Optional)")
                                        .font(AppTheme.Typography.fieldLabel)
                                        .foregroundStyle(AppTheme.textSecondary)

                                    TextField("Phone number", text: $viewModel.phoneNumber)
                                        .focused($focusedField, equals: .phone)
                                        .keyboardType(.phonePad)
                                        .textContentType(.telephoneNumber)
                                        .font(.body)
                                        .padding(.horizontal, AppTheme.Spacing.md)
                                        .frame(minHeight: 44)
                                        .background(
                                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                                .fill(AppTheme.controlBackground)
                                        )
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Note (Optional)")
                                        .font(AppTheme.Typography.fieldLabel)
                                        .foregroundStyle(AppTheme.textSecondary)

                                    TextField("Shared flat, roommate, trip…", text: $viewModel.note, axis: .vertical)
                                        .focused($focusedField, equals: .note)
                                        .lineLimit(2...4)
                                        .font(.body)
                                        .padding(.horizontal, AppTheme.Spacing.md)
                                        .padding(.vertical, 10)
                                        .background(
                                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                                .fill(AppTheme.controlBackground)
                                        )
                                }
                            }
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
                    if viewModel.save(in: modelContext) {
                        dismiss()
                    }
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
                    Button(viewModel.isEditing ? "Save" : "Add") {
                        if viewModel.save(in: modelContext) {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(viewModel.isSaving || viewModel.hasSaved)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        viewModel.setPhotoData(data)
                    } else {
                        viewModel.photoErrorMessage = AttachmentStorageService.StorageError.invalidImageData.localizedDescription
                    }
                    selectedPhotoItem = nil
                }
            }
        }
    }

    private var avatarHeroSection: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            FriendAvatarView(
                name: viewModel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Friend" : viewModel.name,
                photoFilename: viewModel.activePhotoFilenameForDisplay,
                accentColor: AppTheme.brandEmerald,
                size: 84,
                previewImageData: viewModel.pendingPhotoData
            )

            HStack(spacing: AppTheme.Spacing.sm) {
                PhotosPicker(
                    selection: $selectedPhotoItem,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Label(
                        viewModel.hasDisplayedPhoto ? "Change Photo" : "Add Photo",
                        systemImage: "photo.on.rectangle"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 38)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.brandEmerald)

                if viewModel.hasDisplayedPhoto {
                    Button("Remove", role: .destructive) {
                        viewModel.removePhoto()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .frame(minHeight: 38)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppTheme.Spacing.xs)
    }
}

#Preview {
    FriendFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
