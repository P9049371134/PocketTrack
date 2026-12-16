//
//  AICommittedActionRecord.swift
//  PocketTrack
//
//  Durable SwiftData idempotency marker committed inside the exact same
//  SQLite transaction as confirmed AI financial mutations (P7.1-21).
//

import Foundation
import SwiftData

@Model
final class AICommittedActionRecord {
    @Attribute(.unique) var draftID: UUID
    var actionKind: String
    var targetRecordID: UUID?
    var committedAt: Date

    init(
        draftID: UUID,
        actionKind: String,
        targetRecordID: UUID? = nil,
        committedAt: Date = .now
    ) {
        self.draftID = draftID
        self.actionKind = actionKind
        self.targetRecordID = targetRecordID
        self.committedAt = committedAt
    }
}
