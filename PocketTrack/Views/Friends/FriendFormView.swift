//
//  FriendFormView.swift
//  PocketTrack
//

import PhotosUI
import SwiftData
import SwiftUI

struct FriendFormView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: FriendFormViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    @FocusState private var isNameFocused: Bool

    init(friend: Friend? = nil) {
        _viewModel = State(initialValue: FriendFormViewModel(friend: friend))
    }

    var body: some View {
        NavigationStack {
            Form {
                profilePhotoSection

                Section("Friend Details") {
                    TextField("Name", text: $viewModel.name)
                        .focused($isNameFocused)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)

                    if let validationMessage = viewModel.validationMessage {
                        InlineNoticeView(message: validationMessage, tone: .error)
                    }

                    TextField("Phone Number (optional)", text: $viewModel.phoneNumber)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)

                    TextField("Note (optional)", text: $viewModel.note, axis: .vertical)
                        .lineLimit(1...3)
                }

                if let existing = viewModel.editingFriend {
                    Section("Record Info") {
                        LabeledContent("Added") {
                            Text(existing.createdAt, format: .dateTime.day().month(.abbreviated).year())
                        }
                        LabeledContent("Ledger Entries", value: "\(existing.ledgerEntries.count)")
                    }
                }

                if let saveError = viewModel.saveErrorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            InlineNoticeView(message: saveError, tone: .error)
                            HStack(spacing: 12) {
                                Button("Retry") {
                                    if viewModel.save(in: modelContext) {
                                        dismiss()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(viewModel.isSaving)

                                Button("Cancel", role: .cancel) {
                                    dismiss()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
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
                        if viewModel.save(in: modelContext) {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(viewModel.isSaving)
                }
            }
            .onAppear {
                if !viewModel.isEditing {
                    isNameFocused = true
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
        .animation(AppMotion.smooth(reduceMotion), value: viewModel.hasDisplayedPhoto)
        .animation(AppMotion.snappy(reduceMotion), value: viewModel.validationMessage)
        .presentationDragIndicator(.visible)
    }

    private var profilePhotoSection: some View {
        Section("Profile Photo") {
            VStack(spacing: 12) {
                FriendAvatarView(
                    name: viewModel.name.isEmpty ? "F" : viewModel.name,
                    photoFilename: viewModel.activePhotoFilenameForDisplay,
                    accentColor: Color.accentColor,
                    size: 84,
                    previewImageData: viewModel.pendingPhotoData
                )

                HStack(spacing: 12) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label(
                            viewModel.hasDisplayedPhoto ? "Change Photo" : "Add Profile Photo",
                            systemImage: "photo.on.rectangle"
                        )
                        .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)

                    if viewModel.hasDisplayedPhoto {
                        Button(role: .destructive) {
                            viewModel.removePhoto()
                        } label: {
                            Label("Remove Photo", systemImage: "trash")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Text("Choose a photo from your gallery (stored offline on device).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let photoError = viewModel.photoErrorMessage {
                    InlineNoticeView(message: photoError, tone: .error)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
    }
}

#Preview {
    FriendFormView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self], inMemory: true)
}
