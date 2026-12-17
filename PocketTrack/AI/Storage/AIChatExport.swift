import Foundation

/// An explicit export of the open thread, separate from app-wide diagnostic events.
/// Never load additional records, other threads, memory summaries or model context.
nonisolated struct AIChatExport: Encodable, Sendable {
    nonisolated struct SanitizedTurnDiagnostics: Encodable, Sendable {
        let role: AIChatMessage.Role
        let turnStatus: AITurnStatus?
        let turnMode: AIExecutionMode?
        let failureClassification: AIFailureClassification?
        let diagnosticsSummary: String?
        let validationWarningCount: Int
        let telemetry: AITurnDiagnosticsTelemetry?
        let failedPassSummaries: [AIInferencePass]?
    }

    let format = "PocketTrack chat v2"
    let latestTurnStatus: AITurnStatus
    let latestFailureClassification: AIFailureClassification?
    let exportedAt = Date()
    let title: String
    let createdAt: Date
    let ephemeral: Bool
    let sanitizedDiagnostics: [SanitizedTurnDiagnostics]
    let messages: [AIChatMessage]

    init(_ conversation: AIConversation) {
        latestTurnStatus = conversation.messages.last?.turnStatus ??
            (conversation.messages.last?.role == .assistant ? .completed : .unknown)
        latestFailureClassification = conversation.messages.reversed().compactMap {
            $0.failureClassification ?? $0.turnTelemetry?.failureClassification
        }.first
        title = conversation.title
        createdAt = conversation.createdAt
        ephemeral = conversation.isEphemeral
        sanitizedDiagnostics = conversation.messages.compactMap { msg in
            let classification = msg.failureClassification ?? msg.turnTelemetry?.failureClassification
            guard classification != nil || msg.turnTelemetry != nil || msg.failedPasses != nil || msg.diagnosticsSummary != nil else {
                return nil
            }
            return SanitizedTurnDiagnostics(
                role: msg.role,
                turnStatus: msg.turnStatus,
                turnMode: msg.turnMode,
                failureClassification: classification,
                diagnosticsSummary: msg.diagnosticsSummary,
                validationWarningCount: msg.validationWarnings.count,
                telemetry: msg.turnTelemetry,
                failedPassSummaries: msg.failedPasses
            )
        }
        messages = conversation.messages
    }

    /// Exports only sanitized structural diagnostics without raw prompts, financial records, or private notes.
    nonisolated static func sanitizedDiagnosticExportData(for conversation: AIConversation) throws -> Data {
        struct DiagnosticsOnlyPayload: Encodable, Sendable {
            let format = "PocketTrack sanitized diagnostics v1"
            let exportedAt = Date()
            let latestTurnStatus: AITurnStatus
            let latestFailureClassification: AIFailureClassification?
            let messageCount: Int
            let diagnostics: [SanitizedTurnDiagnostics]
        }
        let full = AIChatExport(conversation)
        let payload = DiagnosticsOnlyPayload(
            latestTurnStatus: full.latestTurnStatus,
            latestFailureClassification: full.latestFailureClassification,
            messageCount: full.messages.count,
            diagnostics: full.sanitizedDiagnostics
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
