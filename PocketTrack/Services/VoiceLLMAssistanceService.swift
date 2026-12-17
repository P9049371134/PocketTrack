//
//  VoiceLLMAssistanceService.swift
//  PocketTrack
//
//  Strictly optional on-device LLM extraction fallback for Voice Capture.
//  Never auto-loads Qwen3.5-2B or any model, never invents amounts/dates/merchants,
//  never saves directly, and validates every candidate field against the spoken transcript.
//

import Foundation

protocol VoiceLLMAssisting: Sendable {
    @MainActor func isReadyWithoutLoading() async -> Bool
    @MainActor func refineComplexTranscript(
        transcript: String,
        categories: [CategorySuggestionSnapshot],
        referenceDate: Date,
        calendar: Calendar
    ) async -> VoiceBatchExtractionResult?
}

@MainActor
final class LiveVoiceLLMAssistanceService: VoiceLLMAssisting {
    static let shared = LiveVoiceLLMAssistanceService()

    private let modelManager: LocalModelManager
    private let chatStorage: AIChatStorageService
    private let appLockController: AppLockController

    init(
        modelManager: LocalModelManager? = nil,
        chatStorage: AIChatStorageService? = nil,
        appLockController: AppLockController? = nil
    ) {
        self.modelManager = modelManager ?? .shared
        self.chatStorage = chatStorage ?? .shared
        self.appLockController = appLockController ?? .shared
    }

    /// Returns `true` ONLY when a local model is already resident in memory AND privacy settings permit drafting.
    func isReadyWithoutLoading() async -> Bool {
        let privacy = chatStorage.privacySettings
        guard privacy.allowFinancialDataAccess,
              privacy.allowDraftPreparation else {
            return false
        }
        if privacy.requireAppUnlockForAI && appLockController.isAppLockEnabled && appLockController.isLocked {
            return false
        }
        return await modelManager.engine.loadedModelID() != nil
    }

    func refineComplexTranscript(
        transcript: String,
        categories: [CategorySuggestionSnapshot],
        referenceDate: Date,
        calendar: Calendar
    ) async -> VoiceBatchExtractionResult? {
        guard await isReadyWithoutLoading() else { return nil }
        let cleaned = VoiceTransactionExtractor.sanitizeTranscript(transcript)
        guard !cleaned.isEmpty else { return nil }

        let normalization = SpokenNumberNormalizer.normalize(
            cleaned,
            excludedRanges: NaturalLanguageDraftParser.protectedNoiseRanges(in: cleaned)
        )
        let allowedAmounts = Set(normalization.spans.compactMap(\.amount))
        guard !allowedAmounts.isEmpty else { return nil }

        let categoryList = categories
            .filter { !$0.isArchived }
            .map { "\($0.name) (\($0.kind.rawValue))" }
            .joined(separator: ", ")

        let systemPrompt = """
        Extract personal transactions from the transcript as strict JSON array objects ONLY.
        Each object must have keys: "segment", "type" ("expense" or "income"), "amount" (number strictly present in transcript), "category" (best match from available categories or empty string), "payment" ("UPI", "Cash", or ""), "note", "date_offset_days" (0 for today, -1 for yesterday, or null).
        Never invent amounts not spoken in the transcript. Available categories: \(categoryList).
        """

        let messages = [
            LLMChatMessage(role: .system, content: systemPrompt),
            LLMChatMessage(role: .user, content: "Transcript: \(cleaned)\nNormalized numbers: \(normalization.normalizedText)")
        ]
        let config = LLMGenerationConfig(
            maxTokens: 320,
            sampling: .toolPlanning,
            enableQwenThinking: false
        )

        guard let output = try? await modelManager.engine.generate(messages: messages, config: config, onToken: nil),
              let validated = Self.validateJSONResponse(
                  output.text,
                  againstTranscript: cleaned,
                  normalization: normalization,
                  categories: categories,
                  referenceDate: referenceDate,
                  calendar: calendar
              ),
              !validated.items.isEmpty else {
            return nil
        }

        return validated
    }

    // MARK: - Grounded Validation Against Spoken Transcript

    private struct LLMRawItem: Decodable {
        let segment: String?
        let type: String?
        let amount: Decimal?
        let category: String?
        let payment: String?
        let note: String?
        let date_offset_days: Int?
    }

    nonisolated static func validateJSONResponse(
        _ rawOutput: String,
        againstTranscript transcript: String,
        normalization: SpokenNumberNormalizationResult,
        categories: [CategorySuggestionSnapshot],
        referenceDate: Date,
        calendar: Calendar
    ) -> VoiceBatchExtractionResult? {
        guard let start = rawOutput.firstIndex(of: "["),
              let end = rawOutput.lastIndex(of: "]"),
              start <= end else {
            return nil
        }
        let jsonSlice = String(rawOutput[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([LLMRawItem].self, from: data) else {
            return nil
        }

        let groundedAmounts = Set(normalization.spans.compactMap(\.amount))
        let lowerTranscript = normalization.semanticText.lowercased()
        let activeCategories = categories.filter { !$0.isArchived }

        var validatedItems: [VoiceDraftItem] = []

        for raw in decoded {
            // Amount MUST be positive, valid INR Decimal, AND strictly grounded in spoken numbers/digits from transcript!
            guard let candidateAmount = raw.amount,
                  case .success(let checkedAmount) = DecimalAmountParser.parse(DecimalAmountParser.editableString(from: candidateAmount)),
                  groundedAmounts.contains(checkedAmount) else {
                continue
            }

            let op: SmartTransactionOperation?
            switch raw.type?.lowercased() {
            case "expense": op = .expense
            case "income": op = .income
            default: op = nil
            }

            let matchedCategory: CategorySuggestionSnapshot? = {
                guard let op, let personalType = op.personalTransactionType,
                      let rawCat = raw.category?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawCat.isEmpty else {
                    return nil
                }
                let targetKind: CategoryKind = personalType == .income ? .income : .expense
                let eligible = activeCategories.filter { $0.kind == targetKind || $0.kind == .both }
                return eligible.first { $0.name.caseInsensitiveCompare(rawCat) == .orderedSame }
                    ?? eligible.first { $0.name.localizedCaseInsensitiveContains(rawCat) }
            }()

            let resolvedPayment: PaymentMethod? = {
                guard let p = raw.payment?.lowercased() else { return nil }
                if p.contains("upi") && TransactionLanguageLexicon.upiKeywords.contains(where: { lowerTranscript.contains($0) }) {
                    return .upi
                }
                if p.contains("cash") && TransactionLanguageLexicon.cashKeywords.contains(where: { lowerTranscript.contains($0) }) {
                    return .cash
                }
                return nil
            }()

            let resolvedDate: Date = {
                if let offset = raw.date_offset_days, (-31...0).contains(offset),
                   let shifted = calendar.date(byAdding: .day, value: offset, to: referenceDate) {
                    return shifted
                }
                return referenceDate
            }()

            let safeNote = QuickAddURLParser.sanitizeNote(raw.note ?? "")
            let safeSegment = raw.segment?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? raw.segment!
                : transcript

            validatedItems.append(VoiceDraftItem(
                id: UUID(),
                sourceSegment: safeSegment,
                normalizedSegment: normalization.normalizedText,
                operation: op,
                operationStatus: op != nil ? .suggested : .missing,
                ambiguousOperationOptions: [],
                amountText: DecimalAmountParser.editableString(from: checkedAmount),
                amountStatus: .suggested,
                amountCandidates: [],
                amountUncertaintyReason: nil,
                categoryID: matchedCategory?.id,
                categoryStatus: matchedCategory != nil ? .suggested : .missing,
                categorySuggestions: CategorySuggestionResult(primary: nil, alternatives: []),
                paymentMethod: resolvedPayment,
                paymentStatus: resolvedPayment != nil ? .suggested : .missing,
                unsupportedPaymentName: nil,
                date: resolvedDate,
                dateStatus: raw.date_offset_days != nil ? .suggested : .defaulted,
                dateCandidates: [],
                hasExplicitTime: false,
                isFutureDate: false,
                note: safeNote,
                friendID: nil,
                friendResolution: SmartFriendResolution(status: .detected, matchedFriend: nil, candidates: [], rawExtractedName: nil),
                allowExcessAsAdvance: false,
                warnings: [],
                correctionSummary: "Suggested by on-device AI — please verify before saving."
            ))
        }

        guard !validatedItems.isEmpty else { return nil }
        return VoiceBatchExtractionResult(
            originalTranscript: transcript,
            normalizedTranscript: normalization.normalizedText,
            numberSpans: normalization.spans,
            items: validatedItems,
            globalWarnings: [],
            usedLLMAssistance: true
        )
    }
}
