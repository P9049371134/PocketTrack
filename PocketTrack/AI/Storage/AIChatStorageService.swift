//
//  AIChatStorageService.swift
//  PocketTrack
//
//  Protected per-conversation JSON storage (`FileProtectionType.completeUnlessOpen`),
//  lightweight metadata index for multi-turn scalability (20-50+ turns), strict
//  retroactive ephemeral/deletion semantics (P6-12), authorization revision tracking (P6-03),
//  and explicit storage error propagation.
//

import Foundation
import Observation

nonisolated struct AIConversationIndexEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var mode: AIExecutionMode
    var messageCount: Int
    var updatedAt: Date
}

nonisolated enum AIChatStorageError: LocalizedError, Equatable, Sendable {
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .persistenceFailed(let detail):
            return "Could not save AI conversation state: \(detail)"
        }
    }
}

@Observable
@MainActor
final class AIChatStorageService {
    static let shared = AIChatStorageService()

    private(set) var conversations: [AIConversation] = []
    private(set) var savedPlans: [AIPlanGoal] = []
    private(set) var privacySettings: AIPrivacySettings = .default
    private(set) var authorizationRevision: Int = 1
    private(set) var lastDeletedConversationID: UUID?
    private(set) var deletionEpoch: Int = 0
    private(set) var lastStorageErrorMessage: String?

    private var explicitlyDeletedIDs = Set<UUID>()
    private let rootDirectoryURL: URL
    private let threadsDirectoryURL: URL
    private let interactiveDefaultDraftDisabled: Bool

    static var isRunningAutomatedTests: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    init(
        rootDirectoryURL: URL? = nil,
        interactiveDefaultDraftDisabled: Bool? = nil
    ) {
        let base = rootDirectoryURL ?? LocalModelManager.defaultBaseDirectoryURL().appendingPathComponent("Conversations", isDirectory: true)
        self.rootDirectoryURL = base
        self.threadsDirectoryURL = base.appendingPathComponent("Threads", isDirectory: true)
        self.interactiveDefaultDraftDisabled = interactiveDefaultDraftDisabled ?? !Self.isRunningAutomatedTests
        ensureDirectories()
        loadAll()
    }

    private var legacyConversationsFileURL: URL {
        rootDirectoryURL.appendingPathComponent("conversations.json")
    }

    private var indexFileURL: URL {
        rootDirectoryURL.appendingPathComponent("conversations_index.json")
    }

    private var plansFileURL: URL {
        rootDirectoryURL.appendingPathComponent("saved_plans.json")
    }

    private var privacyFileURL: URL {
        rootDirectoryURL.appendingPathComponent("privacy_settings.json")
    }

    private func threadFileURL(for id: UUID) -> URL {
        threadsDirectoryURL.appendingPathComponent("\(id.uuidString).json")
    }

    func bumpAuthorizationRevision() {
        authorizationRevision += 1
    }

    func updatePrivacySettings(_ settings: AIPrivacySettings) {
        let accessNarrowed = (!settings.allowFinancialDataAccess && privacySettings.allowFinancialDataAccess)
            || (!settings.allowDraftPreparation && privacySettings.allowDraftPreparation)
            || (settings.requireAppUnlockForAI && !privacySettings.requireAppUnlockForAI)

        privacySettings = settings
        authorizationRevision += 1

        if accessNarrowed && self === AIChatStorageService.shared {
            Task { @MainActor in
                await LocalModelManager.shared.handlePrivacyOrLockRevocation()
            }
        }

        do {
            try ensureDirectoriesThrowing()
            try persistJSON(settings, to: privacyFileURL)
            applyBackupExclusionPolicy()
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func saveConversation(_ conversation: AIConversation) -> Bool {
        guard !conversation.isEphemeral,
              !explicitlyDeletedIDs.contains(conversation.id) else {
            return true
        }

        var copy = conversation
        copy.messages = Self.deduplicatedMessages(copy.messages)
        copy.updatedAt = .now

        do {
            try ensureDirectoriesThrowing()
            try persistJSON(copy, to: threadFileURL(for: copy.id))

            if let idx = conversations.firstIndex(where: { $0.id == copy.id }) {
                conversations[idx] = copy
            } else {
                conversations.insert(copy, at: 0)
            }
            conversations.sort { $0.updatedAt > $1.updatedAt }
            if conversations.count > 60 {
                let evicted = Array(conversations.dropFirst(60))
                conversations = Array(conversations.prefix(60))
                for stale in evicted {
                    try? FileManager.default.removeItem(at: threadFileURL(for: stale.id))
                }
            }

            try persistIndex()
            applyBackupExclusionPolicy()
            lastStorageErrorMessage = nil
            return true
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
            return false
        }
    }

    /// Ensures converting an existing conversation to ephemeral retroactively removes any saved disk copy (P6-12).
    func removePersistedCopyForEphemeral(id: UUID) {
        conversations.removeAll { $0.id == id }
        do {
            let url = threadFileURL(for: id)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try persistIndex()
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func deleteConversation(id: UUID) {
        let alreadyGone = explicitlyDeletedIDs.contains(id) && !conversations.contains(where: { $0.id == id })
        guard !alreadyGone else { return }

        explicitlyDeletedIDs.insert(id)
        lastDeletedConversationID = id
        deletionEpoch += 1
        conversations.removeAll { $0.id == id }

        do {
            let url = threadFileURL(for: id)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            if FileManager.default.fileExists(atPath: legacyConversationsFileURL.path) {
                try persistLegacyMirroredEmptyOrTrimmed()
            }
            try persistIndex()
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func deleteAllConversationsAndMemory() {
        for conv in conversations {
            explicitlyDeletedIDs.insert(conv.id)
        }
        lastDeletedConversationID = nil
        deletionEpoch += 1
        conversations.removeAll()

        do {
            if FileManager.default.fileExists(atPath: threadsDirectoryURL.path) {
                let files = try FileManager.default.contentsOfDirectory(at: threadsDirectoryURL, includingPropertiesForKeys: nil)
                for file in files {
                    try FileManager.default.removeItem(at: file)
                }
            }
            if FileManager.default.fileExists(atPath: legacyConversationsFileURL.path) {
                try FileManager.default.removeItem(at: legacyConversationsFileURL)
            }
            try persistIndex()
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func savePlan(_ plan: AIPlanGoal) {
        var copy = plan
        copy.updatedAt = .now
        if let idx = savedPlans.firstIndex(where: { $0.id == copy.id }) {
            savedPlans[idx] = copy
        } else {
            savedPlans.insert(copy, at: 0)
        }
        savedPlans.sort { $0.updatedAt > $1.updatedAt }
        do {
            try ensureDirectoriesThrowing()
            try persistJSON(savedPlans, to: plansFileURL)
            applyBackupExclusionPolicy()
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func togglePlanStep(planID: UUID, stepID: UUID) {
        guard let pIdx = savedPlans.firstIndex(where: { $0.id == planID }),
              let sIdx = savedPlans[pIdx].steps.firstIndex(where: { $0.id == stepID }) else {
            return
        }
        var updated = savedPlans[pIdx]
        updated.steps[sIdx].isCompleted.toggle()
        updated.updatedAt = .now
        savedPlans[pIdx] = updated
        do {
            try ensureDirectoriesThrowing()
            try persistJSON(savedPlans, to: plansFileURL)
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func deletePlan(id: UUID) {
        savedPlans.removeAll { $0.id == id }
        do {
            try persistJSON(savedPlans, to: plansFileURL)
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func deleteAllPlans() {
        savedPlans.removeAll()
        do {
            try persistJSON(savedPlans, to: plansFileURL)
            lastStorageErrorMessage = nil
        } catch {
            lastStorageErrorMessage = AIChatStorageError.persistenceFailed(error.localizedDescription).localizedDescription
        }
    }

    func clearDeletionTracking(for conversationID: UUID) {
        explicitlyDeletedIDs.remove(conversationID)
    }

    func isConversationDeleted(_ id: UUID) -> Bool {
        explicitlyDeletedIDs.contains(id)
    }

    func preferredFallbackConversation(excluding excludedID: UUID? = nil) -> AIConversation {
        if !privacySettings.defaultEphemeralMode,
           let next = conversations.first(where: { $0.id != excludedID && !explicitlyDeletedIDs.contains($0.id) }) {
            return next
        }
        return AIConversation(isEphemeral: privacySettings.defaultEphemeralMode)
    }

    nonisolated static func deduplicatedMessages(_ messages: [AIChatMessage]) -> [AIChatMessage] {
        var seenIDs = Set<UUID>()
        seenIDs.reserveCapacity(messages.count)
        return messages.filter { seenIDs.insert($0.id).inserted }
    }

    nonisolated static func deduplicatedConversations(_ items: [AIConversation]) -> [AIConversation] {
        var byID: [UUID: AIConversation] = [:]
        for item in items where !item.isEphemeral {
            var sanitized = item
            sanitized.messages = deduplicatedMessages(item.messages)
            if let existing = byID[sanitized.id] {
                if sanitized.updatedAt > existing.updatedAt || sanitized.messages.count > existing.messages.count {
                    byID[sanitized.id] = sanitized
                }
            } else {
                byID[sanitized.id] = sanitized
            }
        }
        return byID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Loading & Migration

    private func loadAll() {
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: privacyFileURL),
           let decoded = try? decoder.decode(AIPrivacySettings.self, from: data) {
            self.privacySettings = decoded
        } else if interactiveDefaultDraftDisabled {
            var safeDefaults = AIPrivacySettings.default
            safeDefaults.allowDraftPreparation = false
            self.privacySettings = safeDefaults
        }

        // Migrate legacy monolithic conversations.json once into Threads/<id>.json if needed.
        if FileManager.default.fileExists(atPath: legacyConversationsFileURL.path),
           let data = try? Data(contentsOf: legacyConversationsFileURL),
           let legacy = try? decoder.decode([AIConversation].self, from: data) {
            var migrated: [AIConversation] = []
            for item in legacy where !item.isEphemeral {
                let url = threadFileURL(for: item.id)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try? persistJSON(item, to: url)
                }
                migrated.append(item)
            }
            if !migrated.isEmpty {
                self.conversations = Self.deduplicatedConversations(migrated)
                try? persistIndex()
            }
            try? FileManager.default.removeItem(at: legacyConversationsFileURL)
        }

        if let threadFiles = try? FileManager.default.contentsOfDirectory(at: threadsDirectoryURL, includingPropertiesForKeys: nil) {
            var loaded: [AIConversation] = []
            for file in threadFiles where file.pathExtension.lowercased() == "json" {
                if let data = try? Data(contentsOf: file),
                   var conv = try? decoder.decode(AIConversation.self, from: data),
                   !conv.isEphemeral {
                    conv.messages = Self.deduplicatedMessages(conv.messages)
                    // A persisted pending turn cannot still be running after process restart.
                    if let last = conv.messages.last, last.role == .user, last.turnStatus == .inProgress {
                        conv.messages[conv.messages.count - 1].turnStatus = .failed
                        var notice = AIChatMessage(role: .systemNotice,
                            content: "The previous response was interrupted. Please retry.",
                            diagnosticsSummary: "Interrupted before a final response was saved")
                        notice.turnStatus = .failed
                        notice.failureClassification = .conversationLifecycleConflict
                        conv.messages.append(notice)
                        try? persistJSON(conv, to: file)
                    }
                    loaded.append(conv)
                }
            }
            self.conversations = Self.deduplicatedConversations(loaded)
        }

        if let data = try? Data(contentsOf: plansFileURL),
           let decoded = try? decoder.decode([AIPlanGoal].self, from: data) {
            self.savedPlans = decoded.sorted { $0.updatedAt > $1.updatedAt }
        }
        applyBackupExclusionPolicy()
    }

    private func persistIndex() throws {
        let entries = conversations.map {
            AIConversationIndexEntry(
                id: $0.id,
                title: $0.title,
                mode: $0.mode,
                messageCount: $0.messages.count,
                updatedAt: $0.updatedAt
            )
        }
        try persistJSON(entries, to: indexFileURL)
    }

    private func persistLegacyMirroredEmptyOrTrimmed() throws {
        try FileManager.default.removeItem(at: legacyConversationsFileURL)
    }

    private func ensureDirectories() {
        try? ensureDirectoriesThrowing()
        applyBackupExclusionPolicy()
    }

    private func ensureDirectoriesThrowing() throws {
        try FileManager.default.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: threadsDirectoryURL, withIntermediateDirectories: true)
    }

    private func applyBackupExclusionPolicy() {
        let exclude = privacySettings.excludeAIChatsFromCloudBackup
        var urls = [rootDirectoryURL, threadsDirectoryURL, indexFileURL, plansFileURL, privacyFileURL]
        urls.append(contentsOf: conversations.map { threadFileURL(for: $0.id) })
        for url in urls {
            var mutable = url
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = exclude
            try? mutable.setResourceValues(rv)
        }
    }

    private func persistJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
