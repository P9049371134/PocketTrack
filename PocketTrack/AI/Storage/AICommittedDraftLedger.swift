//
//  AICommittedDraftLedger.swift
//  PocketTrack
//
//  Durable atomic confirmation idempotency ledger preventing replay of
//  already-committed AI action drafts across retries, retained draft copies,
//  or crashes between database commits and chat history persistence (P6-04).
//

import Foundation

nonisolated struct AICommittedDraftReceipt: Codable, Equatable, Sendable {
    let draftID: UUID
    let actionKind: String
    let targetRecordID: UUID?
    let committedAt: Date
}

@MainActor
final class AICommittedDraftLedger {
    static let shared = AICommittedDraftLedger()

    private let ledgerFileURL: URL
    private var receiptsByDraftID: [UUID: AICommittedDraftReceipt] = [:]

    init(directoryURL: URL? = nil) {
        let baseDir = directoryURL ?? LocalModelManager.defaultBaseDirectoryURL()
            .appendingPathComponent("CommittedActions", isDirectory: true)
        self.ledgerFileURL = baseDir.appendingPathComponent("committed_drafts.json")
        ensureDirectory(baseDir)
        loadFromDisk()
    }

    func hasCommitted(_ draftID: UUID) -> Bool {
        receiptsByDraftID[draftID] != nil
    }

    func receipt(for draftID: UUID) -> AICommittedDraftReceipt? {
        receiptsByDraftID[draftID]
    }

    func recordCommitted(
        draftID: UUID,
        actionKind: String,
        targetRecordID: UUID?,
        excludeFromBackup: Bool = true
    ) throws {
        let receipt = AICommittedDraftReceipt(
            draftID: draftID,
            actionKind: actionKind,
            targetRecordID: targetRecordID,
            committedAt: .now
        )
        var next = receiptsByDraftID
        next[draftID] = receipt

        // Keep ledger bounded to the most recent 2,000 confirmed actions without dropping recent IDs.
        if next.count > 2000 {
            let sortedIDs = next.values
                .sorted { $0.committedAt > $1.committedAt }
                .prefix(2000)
                .map(\.draftID)
            let keep = Set(sortedIDs)
            next = next.filter { keep.contains($0.key) }
        }

        let dir = ledgerFileURL.deletingLastPathComponent()
        ensureDirectory(dir)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Array(next.values))
        try data.write(to: ledgerFileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        applyBackupExclusion(excludeFromBackup, to: [dir, ledgerFileURL])
        receiptsByDraftID = next
    }

    func clearAll() throws {
        receiptsByDraftID.removeAll()
        if FileManager.default.fileExists(atPath: ledgerFileURL.path) {
            try FileManager.default.removeItem(at: ledgerFileURL)
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: ledgerFileURL),
              let decoded = try? JSONDecoder().decode([AICommittedDraftReceipt].self, from: data) else {
            return
        }
        receiptsByDraftID = Dictionary(uniqueKeysWithValues: decoded.map { ($0.draftID, $0) })
    }

    private func ensureDirectory(_ dir: URL) {
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func applyBackupExclusion(_ exclude: Bool, to urls: [URL]) {
        for url in urls {
            var mutable = url
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = exclude
            try? mutable.setResourceValues(rv)
        }
    }
}
