import Foundation

/// An explicit export of the open thread, separate from app-wide diagnostic events.
/// Never load additional records, other threads, memory summaries or model context.
nonisolated struct AIChatExport: Encodable, Sendable {
    let format = "PocketTrack chat v2"
    let latestTurnStatus: AITurnStatus
    let exportedAt = Date()
    let title: String
    let createdAt: Date
    let ephemeral: Bool
    let messages: [AIChatMessage]

    init(_ conversation: AIConversation) {
        latestTurnStatus = conversation.messages.last?.turnStatus ??
            (conversation.messages.last?.role == .assistant ? .completed : .unknown)
        title = conversation.title
        createdAt = conversation.createdAt
        ephemeral = conversation.isEphemeral
        messages = conversation.messages
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
