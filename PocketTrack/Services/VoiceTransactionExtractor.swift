//
//  VoiceTransactionExtractor.swift
//  PocketTrack
//
//  Structured multi-transaction extraction engine for Voice Capture.
//  Handles spoken-number normalization, non-destructive clause segmentation,
//  self-correction resolution ("sorry", "actually"), shared-scope modifiers
//  ("both through UPI"), context-aware operation/date/payment propagation,
//  and per-clause independent field/category/friend extraction.
//

import Foundation
import SwiftData

nonisolated enum VoiceTransactionExtractor {
    static let maxTranscriptLength = 2000

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let sharedQuantifierRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:both|all|donhi|sagle|sab|sabhi)\b"#
    )
    private static let correctionMarkerRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:no\s+wait|wait\s+no|sorry|actually|i\s+mean|make\s+that|change\s+(?:that\s+)?to|matlab|nahi)\b"#
    )

    // MARK: - Convenience ModelContext Entry Point

    @MainActor
    static func extract(
        _ rawTranscript: String,
        in context: ModelContext,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> VoiceBatchExtractionResult {
        let categories = (try? context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let friends = (try? context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))) ?? []
        let recentPersonal = ReceiptCategorySuggestionService.fetchRecentPersonalTransactions(in: context, limit: 150)

        let categorySnapshots = categories.map {
            CategorySuggestionSnapshot(
                id: $0.id,
                name: $0.name,
                iconName: $0.iconName,
                colorHex: $0.colorHex,
                kind: $0.kind,
                sortOrder: $0.sortOrder,
                isArchived: $0.isArchived
            )
        }
        let friendSnapshots = friends.map {
            SmartFriendCandidateInput(id: $0.id, name: $0.name, balance: $0.balance)
        }
        let historicalHints: [HistoricalCategoryHint] = recentPersonal.compactMap { tx in
            guard tx.type.isPersonalTransaction,
                  let cat = tx.category,
                  !cat.isArchived else {
                return nil
            }
            return HistoricalCategoryHint(type: tx.type, note: tx.note, categoryID: cat.id)
        }

        return extract(
            rawTranscript,
            categories: categorySnapshots,
            friends: friendSnapshots,
            historicalHints: historicalHints,
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    // MARK: - Pure Core Entry Point

    static func sanitizeTranscript(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar == " " || scalar == "\n"
        }
        let collapsed = String(String.UnicodeScalarView(filtered))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(maxTranscriptLength))
    }

    static func extract(
        _ rawTranscript: String,
        categories: [CategorySuggestionSnapshot] = [],
        friends: [SmartFriendCandidateInput] = [],
        historicalHints: [HistoricalCategoryHint] = [],
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> VoiceBatchExtractionResult {
        let cleaned = sanitizeTranscript(rawTranscript)
        guard !cleaned.isEmpty else {
            return VoiceBatchExtractionResult(
                originalTranscript: cleaned,
                normalizedTranscript: cleaned,
                numberSpans: [],
                items: [],
                globalWarnings: [],
                usedLLMAssistance: false
            )
        }

        let protectedRanges = NaturalLanguageDraftParser.protectedNoiseRanges(in: cleaned)
        let fullNormalization = SpokenNumberNormalizer.normalize(cleaned, excludedRanges: protectedRanges)

        var globalWarnings: [String] = []
        let activeCategoryMap = Dictionary(
            uniqueKeysWithValues: categories.filter { !$0.isArchived }.map { ($0.id, $0) }
        )

        // Segment raw transcript into clause candidates while never splitting protected compound numbers/dates.
        let resolution = segmentAndResolveClauses(
            raw: cleaned,
            fullNormalization: fullNormalization,
            protectedRanges: protectedRanges,
            globalWarnings: &globalWarnings
        )

        guard !resolution.clauses.isEmpty else {
            // Fall back to a single draft so warnings/errors surface cleanly for editing
            let parsed = NaturalLanguageDraftParser.parse(
                cleaned,
                categories: categories,
                friends: friends,
                historicalHints: historicalHints,
                referenceDate: referenceDate,
                calendar: calendar
            )
            let fallbackItem = draftItem(
                from: parsed,
                sourceSegment: cleaned,
                normalizedSegment: fullNormalization.normalizedText,
                correctionSummary: resolution.firstCorrectionNote,
                categoriesByID: activeCategoryMap
            )
            return VoiceBatchExtractionResult(
                originalTranscript: cleaned,
                normalizedTranscript: fullNormalization.normalizedText,
                numberSpans: fullNormalization.spans,
                items: [fallbackItem],
                globalWarnings: deduplicatePreservingOrder(globalWarnings + fullNormalization.warnings),
                usedLLMAssistance: false
            )
        }

        // Detect optional sentence-initial shared date frame (e.g. "Yesterday I spent 100 on lunch and 50 on tea")
        // vs clause-internal date (e.g. "I spent 100 on lunch yesterday and 50 on tea").
        let sharedInitialFrameDate = detectLeadingSharedFrameDate(
            inFirstClause: resolution.clauses[0],
            totalClauses: resolution.clauses.count,
            referenceDate: referenceDate,
            calendar: calendar
        )

        var extractedItems: [VoiceDraftItem] = []
        var inheritedPersonalOperation: SmartTransactionOperation?

        for (index, clause) in resolution.clauses.enumerated() {
            var workingText = clause.text
            if let sharedPayment = resolution.sharedPaymentPhrase {
                workingText = "\(workingText) \(sharedPayment)"
            }
            if let sharedDate = resolution.sharedDatePhrase {
                workingText = "\(workingText) \(sharedDate)"
            }

            let clauseParse = NaturalLanguageDraftParser.parse(
                workingText,
                categories: categories,
                friends: friends,
                historicalHints: historicalHints,
                referenceDate: referenceDate,
                calendar: calendar
            )

            var item = draftItem(
                from: clauseParse,
                sourceSegment: clause.text,
                normalizedSegment: clauseParse.normalizedInput,
                correctionSummary: clause.correctionNote,
                categoriesByID: activeCategoryMap
            )

            // Apply explicit inherited verb context ONLY when appropriate:
            // - Clause has no explicit verb/friend operation
            // - Clause did not match a friend
            // - Prior lead clause established a personal operation (.expense / .income)
            if index == 0 {
                if let leadOp = clauseParse.operation.value,
                   leadOp.isPersonalTransaction,
                   clauseParse.operation.status == .detected {
                    inheritedPersonalOperation = leadOp
                }
            } else {
                let semanticClauseLower = SpokenNumberNormalizer.buildSemanticText(from: workingText).lowercased()
                let hasOwnFriend = item.friendID != nil
                    || item.friendResolution.rawExtractedName != nil
                    || !item.friendResolution.candidates.isEmpty
                let hasOwnIncomeCue = containsAnyWord(
                    TransactionLanguageLexicon.englishIncomePhrases
                        + TransactionLanguageLexicon.hindiIncomePhrases
                        + TransactionLanguageLexicon.marathiIncomePhrases,
                    in: semanticClauseLower
                )
                let hasOwnExpenseCue = containsAnyWord(TransactionLanguageLexicon.allExpenseVerbs, in: semanticClauseLower)
                    || hasExpenseItemKeyword(in: semanticClauseLower)

                if let leadOp = clauseParse.operation.value,
                   leadOp.isPersonalTransaction,
                   clauseParse.operation.status == .detected {
                    // Explicit new personal verb in this clause (e.g. "and spent 5000 on rent" after salary)
                    inheritedPersonalOperation = leadOp
                } else if !hasOwnFriend && !hasOwnIncomeCue && item.operation == nil,
                          let inherited = inheritedPersonalOperation {
                    if inherited == .income && hasExpenseItemKeyword(in: semanticClauseLower) {
                        item.operation = .expense
                        item.operationStatus = .suggested
                    } else {
                        item.operation = inherited
                        item.operationStatus = .suggested
                    }
                    // Refresh category suggestion now that operation type is settled
                    if let resolvedOp = item.operation, let personalType = resolvedOp.personalTransactionType {
                        let catSug = ReceiptCategorySuggestionService.suggestCategories(
                            for: personalType,
                            purposeOrMerchant: item.note,
                            corpusText: [clause.text, item.normalizedSegment].joined(separator: " "),
                            categories: categories,
                            historicalHints: historicalHints
                        )
                        item.categorySuggestions = catSug
                        if let primaryID = catSug.primary?.categoryID, activeCategoryMap[primaryID] != nil {
                            item.categoryID = primaryID
                            item.categoryStatus = .suggested
                        }
                    }
                } else if !hasOwnFriend && hasOwnExpenseCue && item.operation == .income {
                    item.operation = .expense
                    item.operationStatus = .suggested
                } else if hasOwnFriend {
                    // Do not inherit personal expense/income into subsequent non-friend clauses unintentionally
                    inheritedPersonalOperation = nil
                }

                // Apply sentence-initial shared date ONLY when clause 2 has no explicit date/verb of its own
                if item.dateStatus == .defaulted,
                   let sharedInitialFrameDate,
                   !clause.hasExplicitOwnVerb,
                   resolution.sharedDatePhrase == nil {
                    item.date = sharedInitialFrameDate.date
                    item.dateStatus = sharedInitialFrameDate.status
                }
            }

            // Clean missing-operation warning if operation was successfully inherited
            if item.operation != nil {
                item.warnings.removeAll { $0.contains("Could not determine whether this is an expense") }
            }

            extractedItems.append(item)
        }

        // Remove redundant multi-transaction warning on single-clause outputs
        if extractedItems.count > 1 {
            for idx in extractedItems.indices {
                extractedItems[idx].warnings.removeAll {
                    $0.contains("Multiple transactions or amounts detected")
                        || $0.contains("Multiple amounts detected in your text")
                }
            }
        }

        return VoiceBatchExtractionResult(
            originalTranscript: cleaned,
            normalizedTranscript: fullNormalization.normalizedText,
            numberSpans: fullNormalization.spans,
            items: extractedItems,
            globalWarnings: deduplicatePreservingOrder(globalWarnings),
            usedLLMAssistance: false
        )
    }

    // MARK: - Clause Segmentation & Self-Correction Resolution

    private struct RawPiece {
        let range: NSRange
        let text: String
        let separatorAfter: String
        let isHardSeparatorBefore: Bool
    }

    private struct ResolvedClause {
        var text: String
        var spanCount: Int
        var hasExplicitOwnVerb: Bool
        var correctionNote: String?
    }

    private struct SegmentationResolution {
        var clauses: [ResolvedClause]
        var sharedPaymentPhrase: String?
        var sharedDatePhrase: String?
        var firstCorrectionNote: String?
    }

    private static func segmentAndResolveClauses(
        raw: String,
        fullNormalization: SpokenNumberNormalizationResult,
        protectedRanges: [NSRange],
        globalWarnings: inout [String]
    ) -> SegmentationResolution {
        let protectedNumberRanges = fullNormalization.spans.map(\.originalRange) + protectedRanges
        let rawPieces = splitOutsideProtectedRanges(raw, protectedRanges: protectedNumberRanges)

        guard !rawPieces.isEmpty else {
            return SegmentationResolution(clauses: [], sharedPaymentPhrase: nil, sharedDatePhrase: nil, firstCorrectionNote: nil)
        }

        // Merge standalone correction word fragments ("sorry" followed by "50 on tea") forward cleanly
        var coalescedPieces: [RawPiece] = []
        var i = 0
        while i < rawPieces.count {
            let current = rawPieces[i]
            let spansInCurrent = spansInside(current.range, allSpans: fullNormalization.spans)
            if spansInCurrent.isEmpty && isStandaloneCorrectionMarker(current.text) && i + 1 < rawPieces.count {
                let next = rawPieces[i + 1]
                let mergedRange = NSRange(
                    location: current.range.location,
                    length: (next.range.location + next.range.length) - current.range.location
                )
                let mergedText = (raw as NSString).substring(with: mergedRange).trimmingCharacters(in: .whitespacesAndNewlines)
                coalescedPieces.append(RawPiece(
                    range: mergedRange,
                    text: mergedText,
                    separatorAfter: next.separatorAfter,
                    isHardSeparatorBefore: current.isHardSeparatorBefore
                ))
                i += 2
            } else {
                coalescedPieces.append(current)
                i += 1
            }
        }

        // Process pieces: handle shared trailing modifiers ("both through UPI"), compound item merging ("tea and snacks"),
        // leading setup fragments ("Yesterday,"), and self-corrections ("sorry 50", "actually it was 450").
        var workingClauses: [(range: NSRange, text: String, spans: [NormalizedNumberSpan], correctionNote: String?, isHardBreakBefore: Bool)] = []
        var sharedPaymentPhrase: String?
        var sharedDatePhrase: String?
        var deferredLeadingPrefix: (range: NSRange, text: String)?

        for piece in coalescedPieces {
            let trimmed = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let pieceSpans = spansInside(piece.range, allSpans: fullNormalization.spans)
            let validPieceSpans = pieceSpans.filter { $0.validationError == nil && !$0.isUnsupportedForeignCurrency }
            let semanticPieceLower = SpokenNumberNormalizer.buildSemanticText(from: trimmed).lowercased()

            // A. Shared group modifier: e.g. "both through UPI", "all in cash", "both yesterday"
            if validPieceSpans.isEmpty && containsRegex(sharedQuantifierRegex, in: semanticPieceLower) {
                var matchedModifier = false
                if let payKeyword = matchingPaymentKeyword(in: semanticPieceLower) {
                    sharedPaymentPhrase = payKeyword
                    matchedModifier = true
                }
                if let dateWord = matchingSharedDateWord(in: semanticPieceLower) {
                    sharedDatePhrase = dateWord
                    matchedModifier = true
                }
                if matchedModifier {
                    continue
                }
            }

            // B. Self-correction clause: e.g. "sorry, 50 on tea", "actually it was 450"
            if !workingClauses.isEmpty && startsOrActsAsCorrection(semanticPieceLower) {
                if !validPieceSpans.isEmpty {
                    let cleanCorrectionText = stripCorrectionMarkers(from: trimmed)
                    let correctionSemantic = SpokenNumberNormalizer.buildSemanticText(from: cleanCorrectionText).lowercased()

                    // Decide target clause
                    let targetIdx: Int?
                    if workingClauses.count == 1 {
                        targetIdx = 0
                    } else {
                        let contentTokens = meaningfulTopicWords(in: correctionSemantic)
                        let matchingIndices = workingClauses.indices.filter { idx in
                            let candidateTokens = meaningfulTopicWords(
                                in: SpokenNumberNormalizer.buildSemanticText(from: workingClauses[idx].text).lowercased()
                            )
                            return !contentTokens.isEmpty && !contentTokens.isDisjoint(with: candidateTokens)
                        }
                        targetIdx = matchingIndices.count == 1 ? matchingIndices[0] : nil
                    }

                    if let targetIdx, let newSpan = validPieceSpans.first, let newAmount = newSpan.amount {
                        let existing = workingClauses[targetIdx]
                        let amountStr = DecimalAmountParser.editableString(from: newAmount)

                        if existing.spans.count == 1, let oldSpan = existing.spans.first {
                            // Replace old amount inside existing clause with new amount + optional updated item
                            let nsExisting = existing.text as NSString
                            let relLoc = oldSpan.originalRange.location - existing.range.location
                            if relLoc >= 0 && relLoc + oldSpan.originalRange.length <= nsExisting.length {
                                let replacementText: String
                                let correctionTopicWords = meaningfulTopicWords(in: correctionSemantic)
                                let existingTopicWords = meaningfulTopicWords(
                                    in: SpokenNumberNormalizer.buildSemanticText(from: existing.text).lowercased()
                                )
                                if !correctionTopicWords.isEmpty && correctionTopicWords != existingTopicWords {
                                    // Correction also changed the item (e.g. "sorry 50 on coffee")
                                    replacementText = cleanCorrectionText.isEmpty ? amountStr : cleanCorrectionText
                                } else {
                                    replacementText = nsExisting.replacingCharacters(
                                        in: NSRange(location: relLoc, length: oldSpan.originalRange.length),
                                        with: "\(newSpan.originalText)"
                                    )
                                }
                                let correctedNote = "Corrected from \"\(oldSpan.originalText)\" to ₹\(amountStr)"
                                workingClauses[targetIdx].text = replacementText
                                workingClauses[targetIdx].spans = [newSpan]
                                workingClauses[targetIdx].correctionNote = correctedNote
                                continue
                            }
                        }
                    } else {
                        // Ambiguous correction across multiple earlier clauses
                        globalWarnings.append("Clarify which transaction \"\(trimmed)\" corrects before confirming.")
                        continue
                    }
                }
            }

            // C. Fragment WITHOUT any monetary amount:
            if pieceSpans.isEmpty {
                // Lead-in setup (e.g. "Yesterday," before "I spent 100")
                if workingClauses.isEmpty {
                    if let prev = deferredLeadingPrefix {
                        let mergedRange = NSRange(location: prev.range.location, length: (piece.range.location + piece.range.length) - prev.range.location)
                        deferredLeadingPrefix = (mergedRange, (raw as NSString).substring(with: mergedRange))
                    } else {
                        deferredLeadingPrefix = (piece.range, trimmed)
                    }
                    continue
                }

                // Trailing modifier or compound noun on previous clause ("snacks" in "100 on tea and snacks",
                // or "using UPI" / "in cash" after comma) unless it explicitly starts a brand-new missing-amount transaction!
                let startsExplicitIncompleteTx = !piece.isHardSeparatorBefore
                    ? containsAnyWord(TransactionLanguageLexicon.allExpenseVerbs + TransactionLanguageLexicon.englishIncomePhrases, in: semanticPieceLower)
                    : (containsAnyWord(TransactionLanguageLexicon.allExpenseVerbs + TransactionLanguageLexicon.englishIncomePhrases, in: semanticPieceLower)
                        || !meaningfulTopicWords(in: semanticPieceLower).isEmpty)

                if !startsExplicitIncompleteTx {
                    let prev = workingClauses[workingClauses.count - 1]
                    let mergedRange = NSRange(location: prev.range.location, length: (piece.range.location + piece.range.length) - prev.range.location)
                    let mergedText = (raw as NSString).substring(with: mergedRange).trimmingCharacters(in: .whitespacesAndNewlines)
                    workingClauses[workingClauses.count - 1].range = mergedRange
                    workingClauses[workingClauses.count - 1].text = mergedText
                    continue
                }
            }

            // D. Attach deferred leading prefix if any
            var finalRange = piece.range
            var finalText = trimmed
            if let lead = deferredLeadingPrefix {
                finalRange = NSRange(location: lead.range.location, length: (piece.range.location + piece.range.length) - lead.range.location)
                finalText = (raw as NSString).substring(with: finalRange).trimmingCharacters(in: .whitespacesAndNewlines)
                deferredLeadingPrefix = nil
            }

            workingClauses.append((finalRange, finalText, validPieceSpans, nil, piece.isHardSeparatorBefore))
        }

        // Handle unpunctuated multi-amount clauses cleanly ("Tea twenty petrol hundred")
        var finalClauses: [ResolvedClause] = []
        for entry in workingClauses {
            if entry.spans.count >= 2 {
                let subSegments = splitAdjacentAmountSubclauses(
                    clauseText: entry.text,
                    clauseRange: entry.range,
                    spans: entry.spans
                )
                for sub in subSegments {
                    let sem = SpokenNumberNormalizer.buildSemanticText(from: sub).lowercased()
                    finalClauses.append(ResolvedClause(
                        text: sub,
                        spanCount: 1,
                        hasExplicitOwnVerb: hasExplicitTransactionVerb(in: sem),
                        correctionNote: entry.correctionNote
                    ))
                }
            } else {
                let sem = SpokenNumberNormalizer.buildSemanticText(from: entry.text).lowercased()
                finalClauses.append(ResolvedClause(
                    text: entry.text,
                    spanCount: entry.spans.count,
                    hasExplicitOwnVerb: hasExplicitTransactionVerb(in: sem),
                    correctionNote: entry.correctionNote
                ))
            }
        }

        return SegmentationResolution(
            clauses: finalClauses,
            sharedPaymentPhrase: sharedPaymentPhrase,
            sharedDatePhrase: sharedDatePhrase,
            firstCorrectionNote: finalClauses.first?.correctionNote
        )
    }

    private static func splitOutsideProtectedRanges(_ text: String, protectedRanges: [NSRange]) -> [RawPiece] {
        // Separator patterns outside numbers/dates:
        // - newlines / semicolons / question/exclamation marks
        // - periods followed by whitespace or end of string (skip decimal dots & "Rs.")
        // - commas (outside protected numeric ranges like 1,25,000)
        // - coordinating conjunctions ("and", "then", "plus", "aur", "ani", "va", "&")
        let pattern = #"(?:\n+|[;!?]+|\.(?=\s|$)|,|(?i)\b(?:and|then|plus|aur|ani|va)\b|&)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [RawPiece(range: NSRange(location: 0, length: (text as NSString).length), text: text, separatorAfter: "", isHardSeparatorBefore: false)]
        }

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var pieces: [RawPiece] = []
        var cursor = 0
        var nextIsHard = false

        for m in matches {
            let r = m.range
            if overlaps(r, with: protectedRanges) {
                continue
            }
            let sepText = ns.substring(with: r)
            // Skip "Rs." / "Dr." / "Mr." dot abbreviations
            if sepText == "." && r.location >= 2 {
                let prefixStart = max(0, r.location - 3)
                let tailPrefix = ns.substring(with: NSRange(location: prefixStart, length: r.location - prefixStart)).lowercased()
                if tailPrefix.hasSuffix("rs") || tailPrefix.hasSuffix("mr") || tailPrefix.hasSuffix("dr") || tailPrefix.hasSuffix("no") {
                    continue
                }
            }

            if r.location > cursor {
                let segRange = NSRange(location: cursor, length: r.location - cursor)
                let trimmed = trimRange(segRange, in: ns)
                if let trimmed {
                    pieces.append(RawPiece(
                        range: trimmed,
                        text: ns.substring(with: trimmed),
                        separatorAfter: sepText,
                        isHardSeparatorBefore: nextIsHard
                    ))
                }
            }

            let lowerSep = sepText.lowercased()
            nextIsHard = sepText.contains("\n") || sepText.contains(";") || sepText.contains(".") || sepText.contains("!") || sepText.contains("?") || lowerSep == "then"
            cursor = r.location + r.length
        }

        if cursor < ns.length {
            let tailRange = NSRange(location: cursor, length: ns.length - cursor)
            if let trimmed = trimRange(tailRange, in: ns) {
                pieces.append(RawPiece(
                    range: trimmed,
                    text: ns.substring(with: trimmed),
                    separatorAfter: "",
                    isHardSeparatorBefore: nextIsHard
                ))
            }
        }

        return pieces
    }

    private static func splitAdjacentAmountSubclauses(
        clauseText: String,
        clauseRange: NSRange,
        spans: [NormalizedNumberSpan]
    ) -> [String] {
        guard spans.count >= 2 else { return [clauseText] }
        let sorted = spans.sorted { $0.originalRange.location < $1.originalRange.location }
        let ns = clauseText as NSString
        var result: [String] = []
        var segmentStart = 0

        for idx in 0..<(sorted.count - 1) {
            let leftSpan = sorted[idx]
            let rightSpan = sorted[idx + 1]
            let leftEnd = max(0, (leftSpan.originalRange.location + leftSpan.originalRange.length) - clauseRange.location)
            let rightStart = max(leftEnd, rightSpan.originalRange.location - clauseRange.location)
            guard leftEnd <= rightStart && rightStart <= ns.length else { continue }

            let middle = ns.substring(with: NSRange(location: leftEnd, length: rightStart - leftEnd))
            let middleWords = middle
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }

            let splitIndexInClause: Int
            if middleWords.count <= 1 {
                // e.g. "Tea 20 | petrol 100" -> middle is "petrol"; keep "petrol" with rightSpan
                splitIndexInClause = leftEnd
            } else {
                let firstMid = SpokenNumberNormalizer.buildSemanticText(from: middleWords[0]).lowercased()
                let isPostPreposition = ["on", "for", "pe", "var", "in", "via", "using"].contains(firstMid)
                if isPostPreposition {
                    // e.g. "spent 100 on tea | 50 on petrol" -> keep first phrase ("on tea") with leftSpan,
                    // unless an explicit verb ("bought") sits near end of middle directly before rightSpan!
                    let nsMid = middle as NSString
                    var splitOffsetInMid = middle.count
                    // Look for verb right before rightSpan (e.g. "on tea spent 50")
                    if let verbMatch = firstExplicitVerbLocation(in: middle) {
                        splitOffsetInMid = verbMatch
                    } else if middleWords.count >= 4 {
                        // Last word in middle before rightSpan might be rightSpan's item ("tea ... petrol 100")
                        let lastWord = middleWords.last ?? ""
                        if let lastRange = nsMid.range(of: lastWord, options: .backwards).toOptional() {
                            let semLast = SpokenNumberNormalizer.buildSemanticText(from: lastWord).lowercased()
                            if !["on", "for", "spent", "paid", "bought"].contains(semLast) {
                                splitOffsetInMid = lastRange.location
                            }
                        }
                    }
                    splitIndexInClause = leftEnd + splitOffsetInMid
                } else {
                    splitIndexInClause = leftEnd
                }
            }

            let clampedSplit = max(segmentStart, min(ns.length, splitIndexInClause))
            let sub = ns.substring(with: NSRange(location: segmentStart, length: clampedSplit - segmentStart))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !sub.isEmpty {
                result.append(sub)
            }
            segmentStart = clampedSplit
        }

        if segmentStart < ns.length {
            let tail = ns.substring(from: segmentStart).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                result.append(tail)
            }
        }
        return result.isEmpty ? [clauseText] : result
    }

    // MARK: - Mapping Helpers

    private static func draftItem(
        from parse: SmartParseResult,
        sourceSegment: String,
        normalizedSegment: String,
        correctionSummary: String?,
        categoriesByID: [UUID: CategorySuggestionSnapshot]
    ) -> VoiceDraftItem {
        let amountText: String
        if let value = parse.amount.value {
            amountText = DecimalAmountParser.editableString(from: value)
        } else {
            amountText = ""
        }

        let resolvedCategoryID: UUID?
        if let op = parse.operation.value, op.isPersonalTransaction,
           let suggestedID = parse.categorySuggestions.primary?.categoryID,
           categoriesByID[suggestedID] != nil {
            resolvedCategoryID = suggestedID
        } else {
            resolvedCategoryID = nil
        }

        return VoiceDraftItem(
            id: UUID(),
            sourceSegment: sourceSegment,
            normalizedSegment: normalizedSegment,
            operation: parse.operation.value,
            operationStatus: parse.operation.status,
            ambiguousOperationOptions: parse.ambiguousOperationOptions,
            amountText: amountText,
            amountStatus: parse.amount.status,
            amountCandidates: parse.amountCandidates,
            amountUncertaintyReason: parse.amount.status == .ambiguous ? parse.amount.reason : nil,
            categoryID: resolvedCategoryID,
            categoryStatus: resolvedCategoryID != nil ? parse.categoryStatus : .missing,
            categorySuggestions: parse.categorySuggestions,
            paymentMethod: parse.payment.method,
            paymentStatus: parse.payment.status,
            unsupportedPaymentName: parse.payment.unsupportedMethodName,
            date: parse.date.value ?? .now,
            dateStatus: parse.date.status,
            dateCandidates: parse.dateCandidates,
            hasExplicitTime: parse.hasExplicitTime,
            isFutureDate: parse.isFutureDate,
            note: parse.purposeNote.value ?? "",
            friendID: parse.friendResolution.matchedFriend?.id,
            friendResolution: parse.friendResolution,
            allowExcessAsAdvance: false,
            warnings: parse.warnings,
            correctionSummary: correctionSummary
        )
    }

    private struct SharedDateFrame {
        let date: Date
        let status: SmartFieldStatus
    }

    private static func detectLeadingSharedFrameDate(
        inFirstClause clause: ResolvedClause,
        totalClauses: Int,
        referenceDate: Date,
        calendar: Calendar
    ) -> SharedDateFrame? {
        guard totalClauses > 1 else { return nil }
        let lower = SpokenNumberNormalizer.buildSemanticText(from: clause.text).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Sentence-initial frame: date phrase appears cleanly at the very beginning before main spend/receive verb
        let leadingYesterday = lower.hasPrefix("yesterday ") || lower.hasPrefix("kal ")
        let leadingToday = lower.hasPrefix("today ") || lower.hasPrefix("aaj ")
        guard leadingYesterday || leadingToday else { return nil }

        // Ensure first clause has an explicit verb right after (e.g. "Yesterday I spent ...") so clause 2 shares the frame
        guard hasExplicitTransactionVerb(in: lower) else { return nil }

        if leadingYesterday, let date = calendar.date(byAdding: .day, value: -1, to: referenceDate) {
            return SharedDateFrame(date: date, status: .detected)
        }
        if leadingToday {
            return SharedDateFrame(date: referenceDate, status: .detected)
        }
        return nil
    }

    // MARK: - Low-Level Text Helpers

    private static func spansInside(_ range: NSRange, allSpans: [NormalizedNumberSpan]) -> [NormalizedNumberSpan] {
        allSpans.filter { span in
            span.originalRange.location >= range.location
                && (span.originalRange.location + span.originalRange.length) <= (range.location + range.length)
        }
    }

    private static func trimRange(_ range: NSRange, in ns: NSString) -> NSRange? {
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        var start = range.location
        var end = range.location + range.length
        let trimSet = CharacterSet.whitespacesAndNewlines

        while start < end {
            let code = ns.character(at: start)
            if let scalar = UnicodeScalar(code), trimSet.contains(scalar) {
                start += 1
            } else {
                break
            }
        }
        while end > start {
            let code = ns.character(at: end - 1)
            if let scalar = UnicodeScalar(code), trimSet.contains(scalar) {
                end -= 1
            } else {
                break
            }
        }
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private static func isStandaloneCorrectionMarker(_ text: String) -> Bool {
        let stripped = text
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            .lowercased()
        let standalone: Set<String> = ["sorry", "actually", "wait", "no wait", "wait no", "i mean", "matlab", "nahi"]
        return standalone.contains(stripped)
    }

    private static func startsOrActsAsCorrection(_ semanticLower: String) -> Bool {
        containsRegex(correctionMarkerRegex, in: semanticLower)
    }

    private static func stripCorrectionMarkers(from text: String) -> String {
        let ns = text as NSString
        var out = correctionMarkerRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " "
        )
        let pronounNoise = try! NSRegularExpression(pattern: #"(?i)\b(?:it\s+was|that\s+was|was)\b"#)
        out = pronounNoise.stringByReplacingMatches(
            in: out,
            range: NSRange(location: 0, length: (out as NSString).length),
            withTemplate: " "
        )
        return out
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!? "))
    }

    private static func meaningfulTopicWords(in semanticLower: String) -> Set<String> {
        let tokens = semanticLower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let blocked: Set<String> = TransactionLanguageLexicon.noiseSingleWords.union([
            "sorry", "actually", "wait", "mean", "matlab", "nahi", "make", "that", "was", "it",
            "hundred", "thousand", "lakh", "crore", "sau", "hazaar", "shambhar", "pannas"
        ])
        return Set(tokens.filter { token in
            guard token.count >= 2 else { return false }
            if Double(token) != nil { return false }
            return !blocked.contains(token)
        })
    }

    private static func matchingPaymentKeyword(in semanticLower: String) -> String? {
        for kw in TransactionLanguageLexicon.upiKeywords where wordExists(kw, in: semanticLower) {
            return kw
        }
        for kw in TransactionLanguageLexicon.cashKeywords where wordExists(kw, in: semanticLower) {
            return kw
        }
        return nil
    }

    private static func matchingSharedDateWord(in semanticLower: String) -> String? {
        for d in ["day before yesterday", "yesterday", "today", "aaj", "tomorrow"] where wordExists(d, in: semanticLower) {
            return d
        }
        return nil
    }

    private static func hasExplicitTransactionVerb(in semanticLower: String) -> Bool {
        let verbs = TransactionLanguageLexicon.allExpenseVerbs
            + TransactionLanguageLexicon.englishIncomePhrases
            + TransactionLanguageLexicon.hindiIncomePhrases
            + TransactionLanguageLexicon.marathiIncomePhrases
            + TransactionLanguageLexicon.friendReceivablePhrases
            + TransactionLanguageLexicon.friendPayablePhrases
            + TransactionLanguageLexicon.friendRepaymentFromFriendPhrases
            + TransactionLanguageLexicon.friendRepaymentToFriendPhrases
        return containsAnyWord(verbs, in: semanticLower)
    }

    private static func hasExpenseItemKeyword(in semanticLower: String) -> Bool {
        let hints = [
            "bill", "lunch", "dinner", "breakfast", "coffee", "tea", "chai", "snacks",
            "petrol", "diesel", "fuel", "groceries", "grocery", "rent", "medicine", "medicines",
            "recharge", "ticket", "cab", "auto", "metro", "sabzi", "bhaji", "jevan", "khana"
        ]
        return containsAnyWord(hints, in: semanticLower)
    }

    private static func firstExplicitVerbLocation(in text: String) -> Int? {
        let lower = SpokenNumberNormalizer.buildSemanticText(from: text).lowercased()
        let verbs = TransactionLanguageLexicon.allExpenseVerbs + TransactionLanguageLexicon.englishIncomePhrases
        var best: Int?
        for verb in verbs {
            let pattern = #"(?i)\b\#(NSRegularExpression.escapedPattern(for: verb))\b"#
            if let rx = try? NSRegularExpression(pattern: pattern),
               let m = rx.firstMatch(in: lower, range: NSRange(location: 0, length: (lower as NSString).length)) {
                if let currentBest = best {
                    best = min(currentBest, m.range.location)
                } else {
                    best = m.range.location
                }
            }
        }
        return best
    }

    private static func containsAnyWord(_ words: [String], in text: String) -> Bool {
        words.contains { wordExists($0, in: text) }
    }

    private static func wordExists(_ phrase: String, in text: String) -> Bool {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let pattern = #"(?i)(?<![\p{L}\p{N}\p{Mn}])\#(NSRegularExpression.escapedPattern(for: trimmed))(?![\p{L}\p{N}\p{Mn}])"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return false }
        return rx.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func containsRegex(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func overlaps(_ range: NSRange, with ranges: [NSRange]) -> Bool {
        for other in ranges where NSIntersectionRange(range, other).length > 0 {
            return true
        }
        return false
    }

    private static func deduplicatePreservingOrder(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }
}

nonisolated private extension NSRange {
    func toOptional() -> NSRange? {
        location == NSNotFound ? nil : self
    }
}
