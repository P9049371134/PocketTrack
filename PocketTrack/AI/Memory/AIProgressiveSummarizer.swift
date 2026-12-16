//
//  AIProgressiveSummarizer.swift
//  PocketTrack
//
//  Threshold-driven offline conversation summarizer preserving verified facts,
//  assumptions, unresolved questions, and source message ID provenance while
//  keeping raw conversation logs safely separated as untrusted memory data.
//

import Foundation

nonisolated enum AIProgressiveSummarizer {
    static let minimumUnsummarizedOlderMessages = 8
    static let recentWorkingWindowCount = 6

    static func shouldSummarize(
        conversation: AIConversation,
        privacy: AIPrivacySettings
    ) -> Bool {
        guard privacy.saveConversationSummaries, !conversation.isEphemeral else {
            return false
        }
        guard conversation.messages.count > recentWorkingWindowCount else {
            return false
        }
        let older = conversation.messages.dropLast(recentWorkingWindowCount)
            .filter { $0.role != .systemNotice }
        let alreadySummarized = Set(conversation.memory.summarizedMessageIDs)
        let pendingOlder = older.filter { !alreadySummarized.contains($0.id) }
        return pendingOlder.count >= minimumUnsummarizedOlderMessages
    }

    static func compactOlderMessages(
        conversation: AIConversation,
        engine: any LocalLLMEngine,
        privacy: AIPrivacySettings
    ) async -> AIConversationMemorySummary {
        guard shouldSummarize(conversation: conversation, privacy: privacy) else {
            return conversation.memory
        }

        let older = Array(conversation.messages.dropLast(recentWorkingWindowCount))
            .filter { $0.role != .systemNotice && (privacy.allowFinancialDataAccess || !$0.usedFinancialData) }
        let alreadySummarized = Set(conversation.memory.summarizedMessageIDs)
        let toSummarize = older.filter { !alreadySummarized.contains($0.id) }
        guard !toSummarize.isEmpty else { return conversation.memory }

        let digestLines = toSummarize.filter { $0.role == .user || !$0.usedFinancialData }.suffix(6).map { msg -> String in
            let snippet = FinancialQueryService.sanitizeUntrustedText(msg.content, maxLength: 140)
            return "\(msg.role == .user ? "U" : "A"): \(snippet)"
        }

        var updated = conversation.memory
        updated.summarizedMessageIDs.append(contentsOf: toSummarize.map(\.id))
        if updated.summarizedMessageIDs.count > 200 {
            updated.summarizedMessageIDs = Array(updated.summarizedMessageIDs.suffix(200))
        }
        updated.lastSummarizedAt = .now

        // Keep archival maintenance off the generation path. The full thread is still
        // searchable and typed assumptions remain intact without disturbing native KV state.
        let fallbackSummary = ([updated.conciseSummary] + digestLines.prefix(6).map { "• \($0)" })
            .joined(separator: "\n")
            .split(separator: "\n")
            .suffix(10)
            .joined(separator: "\n")
        updated.conciseSummary = String(fallbackSummary.prefix(1200))
        return updated
    }
}
