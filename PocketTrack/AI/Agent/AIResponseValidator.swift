//
//  AIResponseValidator.swift
//  PocketTrack
//
//  Strict protocol classification, JSON repair, numeric/semantic financial
//  grounding verification, and untrusted control markup sanitization.
//

import Foundation

nonisolated struct AIValidationOutcome: Equatable, Sendable {
    let sanitizedText: String
    let warnings: [String]
    let groundingFailures: [String]
    let missingRequestedMetrics: [AIRequestedMetric]

    var passesStrictGrounding: Bool {
        groundingFailures.isEmpty && missingRequestedMetrics.isEmpty
    }

    init(
        sanitizedText: String,
        warnings: [String],
        groundingFailures: [String] = [],
        missingRequestedMetrics: [AIRequestedMetric] = []
    ) {
        self.sanitizedText = sanitizedText
        self.warnings = warnings
        self.groundingFailures = groundingFailures
        self.missingRequestedMetrics = missingRequestedMetrics
    }
}

nonisolated struct AISemanticGroundingFacts: Equatable, Sendable {
    let totalExpenses: Decimal?
    let totalIncome: Decimal?
    let netCashflow: Decimal?
    let upiExpenses: Decimal?
    let cashExpenses: Decimal?
    let matchingTransactionsCount: Int?
    let categoryAmounts: [String: Decimal]
    let hasRecordedActualData: Bool
    let hasProjectedForecastData: Bool
    let requestedMetrics: [AIRequestedMetric]
    let friendOwedToUser: Decimal?
    let friendUserOwes: Decimal?
    let isCategoryInventoryOnly: Bool
    let isFilteredSubset: Bool
    let filteredCategoryName: String?
    let filteredPaymentMethod: String?
    let filteredMerchantKeyword: String?
    let transactionTypeFilter: String?
    let periodStartISO: String?
    let periodEndISO: String?
    let periodLabel: String?
    let largestExpenseAmount: Decimal?
    let smallestExpenseAmount: Decimal?
    let averageExpenseAmount: Decimal?
    let medianExpenseAmount: Decimal?

    init(
        totalExpenses: Decimal? = nil,
        totalIncome: Decimal? = nil,
        netCashflow: Decimal? = nil,
        upiExpenses: Decimal? = nil,
        cashExpenses: Decimal? = nil,
        matchingTransactionsCount: Int? = nil,
        categoryAmounts: [String: Decimal] = [:],
        hasRecordedActualData: Bool = false,
        hasProjectedForecastData: Bool = false,
        requestedMetrics: [AIRequestedMetric] = [],
        friendOwedToUser: Decimal? = nil,
        friendUserOwes: Decimal? = nil,
        isCategoryInventoryOnly: Bool = false,
        isFilteredSubset: Bool = false,
        filteredCategoryName: String? = nil,
        filteredPaymentMethod: String? = nil,
        filteredMerchantKeyword: String? = nil,
        transactionTypeFilter: String? = nil,
        periodStartISO: String? = nil,
        periodEndISO: String? = nil,
        periodLabel: String? = nil,
        largestExpenseAmount: Decimal? = nil,
        smallestExpenseAmount: Decimal? = nil,
        averageExpenseAmount: Decimal? = nil,
        medianExpenseAmount: Decimal? = nil
    ) {
        self.totalExpenses = totalExpenses
        self.totalIncome = totalIncome
        self.netCashflow = netCashflow
        self.upiExpenses = upiExpenses
        self.cashExpenses = cashExpenses
        self.matchingTransactionsCount = matchingTransactionsCount
        self.categoryAmounts = categoryAmounts
        self.hasRecordedActualData = hasRecordedActualData
        self.hasProjectedForecastData = hasProjectedForecastData
        self.requestedMetrics = requestedMetrics
        self.friendOwedToUser = friendOwedToUser
        self.friendUserOwes = friendUserOwes
        self.isCategoryInventoryOnly = isCategoryInventoryOnly
        self.isFilteredSubset = isFilteredSubset
        self.filteredCategoryName = filteredCategoryName
        self.filteredPaymentMethod = filteredPaymentMethod
        self.filteredMerchantKeyword = filteredMerchantKeyword
        self.transactionTypeFilter = transactionTypeFilter
        self.periodStartISO = periodStartISO
        self.periodEndISO = periodEndISO
        self.periodLabel = periodLabel
        self.largestExpenseAmount = largestExpenseAmount
        self.smallestExpenseAmount = smallestExpenseAmount
        self.averageExpenseAmount = averageExpenseAmount
        self.medianExpenseAmount = medianExpenseAmount
    }

    static let empty = AISemanticGroundingFacts()

    func merged(with other: AISemanticGroundingFacts, requestedMetrics: [AIRequestedMetric]? = nil) -> AISemanticGroundingFacts {
        var mergedCategories = categoryAmounts
        for (k, v) in other.categoryAmounts {
            mergedCategories[k] = v
        }
        let combinedActual = hasRecordedActualData || other.hasRecordedActualData
        let combinedInventoryOnly: Bool = {
            if combinedActual { return false }
            return isCategoryInventoryOnly || other.isCategoryInventoryOnly
        }()
        return AISemanticGroundingFacts(
            totalExpenses: other.totalExpenses ?? totalExpenses,
            totalIncome: other.totalIncome ?? totalIncome,
            netCashflow: other.netCashflow ?? netCashflow,
            upiExpenses: other.upiExpenses ?? upiExpenses,
            cashExpenses: other.cashExpenses ?? cashExpenses,
            matchingTransactionsCount: other.matchingTransactionsCount ?? matchingTransactionsCount,
            categoryAmounts: mergedCategories,
            hasRecordedActualData: combinedActual,
            hasProjectedForecastData: hasProjectedForecastData || other.hasProjectedForecastData,
            requestedMetrics: requestedMetrics ?? (!other.requestedMetrics.isEmpty ? other.requestedMetrics : self.requestedMetrics),
            friendOwedToUser: other.friendOwedToUser ?? friendOwedToUser,
            friendUserOwes: other.friendUserOwes ?? friendUserOwes,
            isCategoryInventoryOnly: combinedInventoryOnly,
            isFilteredSubset: isFilteredSubset || other.isFilteredSubset,
            filteredCategoryName: other.filteredCategoryName ?? filteredCategoryName,
            filteredPaymentMethod: other.filteredPaymentMethod ?? filteredPaymentMethod,
            filteredMerchantKeyword: other.filteredMerchantKeyword ?? filteredMerchantKeyword,
            transactionTypeFilter: other.transactionTypeFilter ?? transactionTypeFilter,
            periodStartISO: other.periodStartISO ?? periodStartISO,
            periodEndISO: other.periodEndISO ?? periodEndISO,
            periodLabel: other.periodLabel ?? periodLabel,
            largestExpenseAmount: other.largestExpenseAmount ?? largestExpenseAmount,
            smallestExpenseAmount: other.smallestExpenseAmount ?? smallestExpenseAmount,
            averageExpenseAmount: other.averageExpenseAmount ?? averageExpenseAmount,
            medianExpenseAmount: other.medianExpenseAmount ?? medianExpenseAmount
        )
    }
}

nonisolated enum AIResponseClassification {
    case toolRequests([AIToolCallPayload])
    case finalText(String)
    case incompleteProtocol
    case malformedProtocol
    case empty
    case cancelled
    case failure
}

nonisolated enum AIResponseValidator {
    /// No tool executes until the entire output passes classification.
    static func classify(_ result: LLMGenerationResult) -> AIResponseClassification {
        if result.metrics.wasCancelled || result.finishReason == .cancelled { return .cancelled }
        if case .thermalProtection = result.finishReason { return .failure }
        if case .memoryPressure = result.finishReason { return .failure }
        if case .nativeFailure = result.finishReason { return .failure }
        guard result.finishReason.completedNormally else { return .incompleteProtocol }
        return classifyText(result.rawText)
    }

    static func classifyText(_ raw: String) -> AIResponseClassification {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .empty }
        while let start = text.range(of: "<think>") {
            guard let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) else {
                return .incompleteProtocol
            }
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .empty }
        if text.contains("<|") || text.contains("</think>") || text.contains("<think") {
            return .malformedProtocol
        }
        if text.contains("<tool_call") || text.contains("</tool_call") {
            var remaining = text
            var calls: [AIToolCallPayload] = []
            while !remaining.isEmpty {
                guard remaining.hasPrefix("<tool_call>") else { return .malformedProtocol }
                guard let end = remaining.range(of: "</tool_call>") else { return .incompleteProtocol }
                let start = remaining.index(remaining.startIndex, offsetBy: "<tool_call>".count)
                let json = String(remaining[start..<end.lowerBound])
                guard let call = decodeCompleteTool(json) else { return .malformedProtocol }
                calls.append(call)
                remaining = String(remaining[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return .toolRequests(calls)
        }
        let fence = String(repeating: String(UnicodeScalar(96)), count: 3)
        if text.hasPrefix("{") || text.hasPrefix(fence) {
            let json = text.replacingOccurrences(of: fence + "json", with: "")
                .replacingOccurrences(of: fence, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let call = decodeCompleteTool(json) { return .toolRequests([call]) }
            return json.hasSuffix("}") ? .malformedProtocol : .incompleteProtocol
        }
        if text.hasPrefix("<") || text.contains("<tool_response") || text.contains("</tool_response") {
            return .incompleteProtocol
        }
        guard text.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return .empty }
        return .finalText(text)
    }

    private static func decodeCompleteTool(_ json: String) -> AIToolCallPayload? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = object["name"] as? String,
              AIToolRegistry.allToolNames.contains(name),
              object["arguments"] is [String: Any],
              Set(object.keys).isSubset(of: ["name", "arguments"]) else { return nil }
        return decodeToolPayload(json)
    }

    /// Extracts zero or more tool calls from Qwen `<tool_call>...</tool_call>` blocks or standalone tool JSON.
    static func parseToolCalls(from rawOutput: String) -> [AIToolCallPayload] {
        var results: [AIToolCallPayload] = []

        if let regex = try? NSRegularExpression(pattern: #"<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>"#) {
            let range = NSRange(rawOutput.startIndex..., in: rawOutput)
            let matches = regex.matches(in: rawOutput, range: range)
            for match in matches {
                if let jsonRange = Range(match.range(at: 1), in: rawOutput),
                   let parsed = decodeToolPayload(String(rawOutput[jsonRange])) {
                    results.append(parsed)
                }
            }
        }
        if !results.isEmpty {
            return results
        }

        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("\"name\"") || trimmed.contains("\"tool\"") {
            if let extractedJSON = extractFirstJSONObject(in: trimmed),
               let parsed = decodeToolPayload(extractedJSON),
               AIToolRegistry.allToolNames.contains(parsed.name) {
                return [parsed]
            }
        }

        return []
    }

    static func validateFinalAnswer(
        rawText: String,
        usedFinancialData: Bool,
        verifiedNumbers: [Decimal],
        toolSummariesPresent: Bool,
        semanticFacts: AISemanticGroundingFacts = .empty,
        allowFinancialDataAccess: Bool = true,
        requestedOperation: AISemanticOperation? = nil
    ) -> AIValidationOutcome {
        var text = stripControlMarkup(rawText)
        var warnings: [String] = []
        var groundingFailures: [String] = []
        var missingRequestedMetrics: [AIRequestedMetric] = []

        let citedAmounts = extractMentionedINRAmounts(from: text)
        let lower = text.lowercased()

        // Capability truthfulness checks (Phase 7.2 §10): catch fabricated external/bank actions & false inability claims.
        let capabilityViolations = validateCapabilityClaims(in: lower, allowFinancialDataAccess: allowFinancialDataAccess)
        if !capabilityViolations.isEmpty {
            groundingFailures.append(contentsOf: capabilityViolations)
        }

        if !usedFinancialData && !citedAmounts.isEmpty {
            if semanticFacts.isCategoryInventoryOnly {
                groundingFailures.append("Category inventory only returns category metadata, never spending totals.")
            } else if lower.contains("your spent") || lower.contains("you spent") || lower.contains("your balance") || lower.contains("your budget") || lower.contains("your income") {
                warnings.append("Verify figures against PocketTrack tabs—this reply did not query live database records.")
            }
        } else if usedFinancialData {
            if !citedAmounts.isEmpty {
                let effectiveVerified = verifiedNumbers
                let unmatched = citedAmounts.filter { cited in
                    if effectiveVerified.isEmpty {
                        return cited != .zero
                    }
                    return !effectiveVerified.contains { FinancialQueryService.absDecimal($0 - cited) <= Decimal(1) }
                }
                if !unmatched.isEmpty {
                    let unmatchedLabels = unmatched.map { INRFormatter.string(from: $0) }.joined(separator: ", ")
                    groundingFailures.append("Prose cited unsupported currency figure(s): \(unmatchedLabels).")
                    if toolSummariesPresent {
                        warnings.append("Generated explanation conflicted with verified PocketTrack figures and was suppressed or corrected.")
                    }
                }
            }

            let semanticFailures = AISemanticValidationEngine.validateSemanticFinancialClaims(
                in: text,
                facts: semanticFacts,
                requestedOperation: requestedOperation
            )
            if !semanticFailures.isEmpty {
                groundingFailures.append(contentsOf: semanticFailures)
            }

            // Semantic role check: catch inverted zero claims or swapped income vs expense claims.
            if let expenseTotal = semanticFacts.totalExpenses,
               let incomeTotal = semanticFacts.totalIncome,
               expenseTotal != incomeTotal {
                let sentences = lower.components(separatedBy: CharacterSet(charactersIn: ".\n"))
                for sentence in sentences {
                    if sentence.contains("spent") || sentence.contains("expense") {
                        let citedInSentence = extractMentionedINRAmounts(from: sentence)
                        if citedInSentence.contains(where: { FinancialQueryService.absDecimal($0 - incomeTotal) <= Decimal(1) && FinancialQueryService.absDecimal($0 - expenseTotal) > Decimal(5) }) && !sentence.contains("income") {
                            groundingFailures.append("Expense statement cited the income amount instead of expenses.")
                            warnings.append("Check the verified summary card above—prose referenced an income figure as spending.")
                            break
                        }
                    }
                    if sentence.contains("income") || sentence.contains("earned") {
                        let citedInSentence = extractMentionedINRAmounts(from: sentence)
                        if citedInSentence.contains(where: { FinancialQueryService.absDecimal($0 - expenseTotal) <= Decimal(1) && FinancialQueryService.absDecimal($0 - incomeTotal) > Decimal(5) }) && !sentence.contains("expense") && !sentence.contains("net cashflow") && !sentence.contains("net cash flow") {
                            groundingFailures.append("Income statement cited the expense amount instead of income.")
                            warnings.append("Check the verified summary card above—prose referenced an expense figure as income.")
                            break
                        }
                    }
                }
            }

            // Category attribution check (P7.1-13): catch category A assigned category B's amount.
            if !semanticFacts.categoryAmounts.isEmpty {
                let sentences = lower.components(separatedBy: CharacterSet(charactersIn: ".\n"))
                for sentence in sentences {
                    let mentionedCats = semanticFacts.categoryAmounts.keys.filter { sentence.contains($0.lowercased()) }
                    guard mentionedCats.count == 1, let catName = mentionedCats.first,
                          let expectedCatAmt = semanticFacts.categoryAmounts[catName] else { continue }
                    let citedInSentence = extractMentionedINRAmounts(from: sentence)
                    if !citedInSentence.isEmpty {
                        let matchesExpected = citedInSentence.contains { FinancialQueryService.absDecimal($0 - expectedCatAmt) <= Decimal(1) }
                        if !matchesExpected {
                            let wrongOtherCatAmt = citedInSentence.contains { cited in
                                semanticFacts.categoryAmounts.contains { otherName, otherAmt in
                                    otherName != catName && FinancialQueryService.absDecimal(otherAmt - cited) <= Decimal(1)
                                }
                            }
                            if wrongOtherCatAmt {
                                groundingFailures.append("Category '\(catName)' was attributed another category's amount.")
                            }
                        }
                    }
                }
            }

            // Net cashflow sign & formula check (P7.1-11).
            if lower.contains("expenses minus income") || lower.contains("expenses - income") {
                groundingFailures.append("Incorrect net cashflow definition ('expenses minus income'); Net cashflow is Income minus Expenses.")
            }
            if let net = semanticFacts.netCashflow, net < .zero,
               let totalExp = semanticFacts.totalExpenses, totalExp > .zero,
               (lower.contains("net cashflow") || lower.contains("net cash flow")) {
                let expectedNeg = "-\(INRFormatter.string(from: -net))"
                let expectedNegPlain = "-₹\(NSDecimalNumber(decimal: -net).stringValue)"
                if !text.contains("-") && !lower.contains("deficit") && !lower.contains("outflow") && text.contains(INRFormatter.string(from: -net).replacingOccurrences(of: "₹", with: "")) && !text.contains(expectedNeg) && !text.contains(expectedNegPlain) {
                    groundingFailures.append("Net cashflow sign omitted negative value for net outflow.")
                }
            }

            // Actual vs Projected classification check (P7.1-12).
            if semanticFacts.hasRecordedActualData && !semanticFacts.hasProjectedForecastData {
                let projectedPhrases = [
                    "projected spending", "projected expenses", "projected total",
                    "forecasted spending", "forecast spending", "projected cashflow",
                    "future projection", "is projected"
                ]
                if projectedPhrases.contains(where: { lower.contains($0) }) {
                    groundingFailures.append("Prose labeled actual recorded historical spending as projected.")
                }
            }

            // Required metric completeness check (P7.1-11 / Obs H).
            for metric in semanticFacts.requestedMetrics {
                switch metric {
                case .income:
                    if !(lower.contains("income") || lower.contains("earned") || lower.contains("salary")) {
                        missingRequestedMetrics.append(.income)
                    }
                case .expenses:
                    if !(lower.contains("expense") || lower.contains("spent") || lower.contains("spending")) {
                        missingRequestedMetrics.append(.expenses)
                    }
                case .netCashflow:
                    if !(lower.contains("net cashflow") || lower.contains("net cash flow") || lower.contains("cashflow") || lower.contains("net savings") || lower.contains("net deficit")) {
                        missingRequestedMetrics.append(.netCashflow)
                    }
                case .categoryBreakdown, .friendBalances, .budgets:
                    break
                }
            }
        }

        if text.isEmpty {
            text = "I completed the tool check, please see the verified summary card above."
        }

        return AIValidationOutcome(
            sanitizedText: text,
            warnings: Array(NSOrderedSet(array: warnings)) as? [String] ?? warnings,
            groundingFailures: groundingFailures,
            missingRequestedMetrics: missingRequestedMetrics
        )
    }

    /// Detects fabricated external banking/transfer claims or false statements contradicting live local capabilities.
    static func validateCapabilityClaims(in lower: String, allowFinancialDataAccess: Bool) -> [String] {
        var issues: [String] = []
        let fabricatedExternalClaims = [
            "automatically transfer money",
            "transfer money from your bank",
            "automatically debit your bank",
            "execute bank payment",
            "connect directly to your bank",
            "access your bank account directly",
            "initiate a bank transfer",
            "send a upi payment automatically"
        ]
        if fabricatedExternalClaims.contains(where: { lower.contains($0) }) {
            issues.append("PocketTrack AI cannot access bank accounts directly or transfer money automatically.")
        }
        if allowFinancialDataAccess {
            let falseInabilityClaims = [
                "cannot access your financial data",
                "can't access your financial data",
                "don't have access to your financial data",
                "do not have access to your financial data",
                "don't have access to your personal ledger",
                "do not have access to your personal ledger",
                "can't extract specific financial data",
                "cannot extract specific financial data",
                "no access to your transaction history",
                "don't have access to your transaction history",
                "only write code to generate charts",
                "can only generate chart code"
            ]
            if falseInabilityClaims.contains(where: { lower.contains($0) }) {
                issues.append("PocketTrack AI can retrieve authorized local financial records and render native charts directly.")
            }
        }
        return issues
    }

    /// Reconciles totalExpenses against the sum of categoryBreakdown entries for matching personal expense scope.
    static func hasCategoryTotalConflict(facts: AISemanticGroundingFacts) -> Bool {
        guard let exp = facts.totalExpenses, !facts.categoryAmounts.isEmpty else { return false }
        let catSum = facts.categoryAmounts.values.reduce(Decimal.zero, +)
        if exp == .zero && catSum > .zero {
            return true
        }
        return catSum != exp
    }

    /// Deterministic fallback explanation when LLM prose remains ungrounded or omits requested metrics after retry (P7.1-13, Phase 7.2 §5).
    static func buildDeterministicGroundedFallback(
        facts: AISemanticGroundingFacts,
        periodLabel: String? = nil,
        suppressedInvalidProse: Bool = false
    ) -> String {
        if hasCategoryTotalConflict(facts: facts) {
            let scopeText = periodLabel.map { " for \($0)" } ?? ""
            let expText = facts.totalExpenses.map { INRFormatter.string(from: $0) } ?? "unknown"
            let catSum = facts.categoryAmounts.values.reduce(Decimal.zero, +)
            return "Unable to verify a single reconciled summary\(scopeText): summary expenses (\(expText)) conflicted with category totals (\(INRFormatter.string(from: catSum))). Please retry your query so PocketTrack can fetch a fresh consistent dataset."
        }

        var lines: [String] = []
        let scopeTag = periodLabel.map { " (\($0), recorded actual transactions)" } ?? " (recorded actual transactions)"
        if !facts.requestedMetrics.isEmpty {
            var metricParts: [String] = []
            if facts.requestedMetrics.contains(.income), let inc = facts.totalIncome {
                metricParts.append("Total Income: \(INRFormatter.string(from: inc))")
            }
            if facts.requestedMetrics.contains(.expenses), let exp = facts.totalExpenses {
                metricParts.append("Total Expenses: \(INRFormatter.string(from: exp))")
            }
            if facts.requestedMetrics.contains(.netCashflow), let net = facts.netCashflow {
                metricParts.append("Net Cashflow (Income - Expenses): \(INRFormatter.string(from: net))")
            }
            if !metricParts.isEmpty {
                lines.append("Verified figures\(scopeTag):")
                lines.append(metricParts.map { "• \($0)" }.joined(separator: "\n"))
            }
        } else if let exp = facts.totalExpenses, let inc = facts.totalIncome, let net = facts.netCashflow {
            lines.append("Verified summary\(scopeTag): Total Expenses \(INRFormatter.string(from: exp)), Total Income \(INRFormatter.string(from: inc)), Net Cashflow \(INRFormatter.string(from: net)).")
        }

        if !facts.categoryAmounts.isEmpty {
            let sortedCats = facts.categoryAmounts.sorted { $0.value > $1.value }
            let catText = sortedCats.map { "\($0.key): \(INRFormatter.string(from: $0.value))" }.joined(separator: ", ")
            lines.append("Categories (\(sortedCats.count)): \(catText).")
        }

        if suppressedInvalidProse {
            lines.append("Note: Generated narrative prose was withheld because it conflicted with your verified PocketTrack figures above.")
        }

        return lines.isEmpty ? "Verified results are shown in the cards above." : lines.joined(separator: "\n\n")
    }

    static func stripControlMarkup(_ text: String) -> String {
        var cleaned = text
        for marker in [
            "<|im_start|>", "<|im_end|>", "<|endoftext|>", "<|eot_id|>",
            "<think>", "</think>", "<tool_response>", "</tool_response>",
            "<untrusted_conversation_memory>", "</untrusted_conversation_memory>"
        ] {
            cleaned = cleaned.replacingOccurrences(of: marker, with: "")
        }
        if let regex = try? NSRegularExpression(pattern: #"<tool_call>[\s\S]*?</tool_call>"#) {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeToolPayload(_ rawJSON: String) -> AIToolCallPayload? {
        let candidates = [
            rawJSON,
            rawJSON.replacingOccurrences(of: #",\s*\}"#, with: "}", options: .regularExpression)
        ]
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let toolName = (dict["name"] as? String) ?? (dict["tool"] as? String)
            guard let toolName, !toolName.isEmpty else { continue }
            let rawArgs = (dict["arguments"] as? [String: Any]) ?? (dict["params"] as? [String: Any]) ?? [:]
            var typedArgs: [String: AnyCodableValue] = [:]
            for (k, v) in rawArgs {
                if let b = v as? Bool, CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID() {
                    typedArgs[k] = .bool(b)
                } else if let n = v as? NSNumber {
                    typedArgs[k] = .number(n.doubleValue)
                } else if let s = v as? String {
                    typedArgs[k] = .string(s)
                } else {
                    typedArgs[k] = .null
                }
            }
            return AIToolCallPayload(name: toolName, arguments: typedArgs)
        }
        return nil
    }

    private static func extractFirstJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func extractMentionedINRAmounts(from text: String) -> [Decimal] {
        guard let regex = try? NSRegularExpression(pattern: #"(?:₹|Rs\.?\s*|INR\s*)([0-9,]+(?:\.[0-9]{1,2})?)"#, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let numRange = Range(match.range(at: 1), in: text) else { return nil }
            let raw = String(text[numRange]).replacingOccurrences(of: ",", with: "")
            if case .success(let val) = DecimalAmountParser.parse(raw) {
                return val
            }
            return nil
        }
    }
}

extension AIResponseValidator {
    static func consistent(_ result: AIFinancialSnapshotQueryResult, with requested: AIFinancialQueryScope) -> Bool {
        guard let actual = result.queryScope, requested.matches(actual), actual.isPersonalScope,
              result.dataClassification == .recordedActual,
              result.startISO == requested.startISO, result.endISO == requested.endISO else { return false }
        return result.totalIncome - result.totalExpenses == result.netCashflow
            && result.upiExpenses + result.cashExpenses == result.totalExpenses
            && result.expenseCount + result.incomeCount == result.matchingTransactionsCount
            && result.categoryBreakdown.reduce(0, { $0 + $1.count }) == result.expenseCount
            && result.categoryBreakdown.reduce(Decimal.zero, { $0 + $1.totalSpent }) == result.totalExpenses
    }

    static func coversExpenses(_ chart: AIChartSpec, from result: AIFinancialSnapshotQueryResult) -> Bool {
        chart.sourceResultID == result.resultID && chart.points.count == result.categoryBreakdown.count
            && zip(chart.points, result.categoryBreakdown).allSatisfy { point, category in
                point.label == category.name && point.value == category.totalSpent && !point.isProjected
            }
    }
}
