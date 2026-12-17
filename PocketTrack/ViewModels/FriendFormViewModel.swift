//
//  FriendFormViewModel.swift
//  PocketTrack
//

import Foundation
import Observation
import SwiftData

@Observable
final class FriendFormViewModel {
    let editingFriend: Friend?
    private let attachmentStorage: AttachmentStorageService
    private let persistenceOperations: PersistenceContextOperations

    var name: String = "" {
        didSet {
            if hasAttemptedSave {
                validateName()
            } else {
                validationMessage = nil
            }
        }
    }

    var phoneNumber: String = ""
    var note: String = ""

    private(set) var existingPhotoFilename: String?
    private(set) var pendingPhotoData: Data?
    private(set) var didRemovePhoto = false

    var validationMessage: String?
    var photoErrorMessage: String?
    var saveErrorMessage: String?
    private(set) var isSaving = false
    private(set) var hasSaved = false
    private var hasAttemptedSave = false

    var isEditing: Bool {
        editingFriend != nil
    }

    var navigationTitle: String {
        isEditing ? "Edit Friend" : "Add Friend"
    }

    var saveButtonTitle: String {
        isEditing ? "Save Changes" : "Add Friend"
    }

    var hasDisplayedPhoto: Bool {
        if pendingPhotoData != nil {
            return true
        }
        guard !didRemovePhoto, let existingPhotoFilename else {
            return false
        }
        return attachmentStorage.fileExists(filename: existingPhotoFilename)
    }

    var activePhotoFilenameForDisplay: String? {
        didRemovePhoto ? nil : existingPhotoFilename
    }

    init(
        friend: Friend? = nil,
        attachmentStorage: AttachmentStorageService = .shared,
        persistenceOperations: PersistenceContextOperations = .live
    ) {
        self.editingFriend = friend
        self.attachmentStorage = attachmentStorage
        self.persistenceOperations = persistenceOperations
        if let friend {
            self.name = friend.name
            self.phoneNumber = friend.phoneNumber ?? ""
            self.note = friend.note
            self.existingPhotoFilename = friend.profilePhotoFilename
        }
    }

    func setPhotoData(_ rawData: Data) {
        photoErrorMessage = nil
        guard AttachmentStorageService.isValidImageData(rawData) else {
            photoErrorMessage = AttachmentStorageService.StorageError.invalidImageData.localizedDescription
            return
        }
        pendingPhotoData = rawData
        didRemovePhoto = false
    }

    func removePhoto() {
        photoErrorMessage = nil
        pendingPhotoData = nil
        didRemovePhoto = true
    }

    @discardableResult
    private func validateName() -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            validationMessage = "Enter your friend's name."
            return nil
        }
        validationMessage = nil
        return trimmed
    }

    func save(in modelContext: ModelContext) -> Bool {
        guard !isSaving, !hasSaved else { return false }
        hasAttemptedSave = true
        saveErrorMessage = nil
        photoErrorMessage = nil

        guard let cleanName = validateName() else {
            return false
        }

        isSaving = true
        defer { isSaving = false }

        let cleanPhone = phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPhone = cleanPhone.isEmpty ? nil : cleanPhone
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        let oldFilename = editingFriend?.profilePhotoFilename
        var newlyWrittenFilename: String?
        var targetFilename = existingPhotoFilename

        if let pendingPhotoData {
            do {
                let savedFilename = try attachmentStorage.saveImageData(pendingPhotoData, kind: .friendProfile)
                newlyWrittenFilename = savedFilename
                targetFilename = savedFilename
            } catch {
                photoErrorMessage = error.localizedDescription
                return false
            }
        } else if didRemovePhoto {
            targetFilename = nil
        }

        if let existing = editingFriend {
            let snapshot = FriendMutationSnapshot(friend: existing)
            existing.name = cleanName
            existing.phoneNumber = normalizedPhone
            existing.note = cleanNote
            existing.profilePhotoFilename = targetFilename

            do {
                try persistenceOperations.save(modelContext)
                hasSaved = true
                if (newlyWrittenFilename != nil || didRemovePhoto), let oldFilename, oldFilename != targetFilename {
                    attachmentStorage.deleteFileIfUnreferenced(
                        oldFilename,
                        in: modelContext,
                        operations: persistenceOperations
                    )
                }
                return true
            } catch {
                snapshot.restore(onto: existing)
                if let newlyWrittenFilename {
                    attachmentStorage.deleteFileIfUnreferenced(
                        newlyWrittenFilename,
                        in: modelContext,
                        operations: persistenceOperations
                    )
                }
                saveErrorMessage = "Your friend details could not be saved."
                return false
            }
        } else {
            let newFriend = Friend(
                name: cleanName,
                phoneNumber: normalizedPhone,
                note: cleanNote,
                createdAt: .now,
                profilePhotoFilename: targetFilename
            )
            modelContext.insert(newFriend)

            do {
                try persistenceOperations.save(modelContext)
                hasSaved = true
                return true
            } catch {
                PersistenceRecovery.discardPendingInsert(newFriend, from: modelContext)
                if let newlyWrittenFilename {
                    attachmentStorage.deleteFileIfUnreferenced(
                        newlyWrittenFilename,
                        in: modelContext,
                        operations: persistenceOperations
                    )
                }
                saveErrorMessage = "Your friend details could not be saved."
                return false
            }
        }
    }
}
