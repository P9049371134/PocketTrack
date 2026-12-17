//
//  AISemanticValidationEngine.swift
//  PocketTrack
//
//  Enhanced semantic financial grounding checks preventing cross-turn figure bleed,
//  category-inventory-as-spending hallucinations, filtered-subset false-zero claims,
//  total-spending-as-largest confusion, period misattribution, and general-answer contradictions.
//

import Foundation

nonisolated enum AISemanticValidationEngine {
    /// Rejects non-tool general replies that open with self-contradicting financial inability disclaimers
    /// or falsely pitch chart-creation / financial tools when user sent a simple greeting or general fact question.
    static func validateGeneralConversationReply(
        rawText: String,
        userText: String,
        isPureGreetingOrAck: Bool
    ) -> [String] {
        let lower = rawText.lowercased()
        var issues: [String] = []

        if lower.contains("i cannot provide details about your financial")
            || lower.contains("i cannot access your financial data")
            || lower.contains("i don't have access to your personal financial history") {
            // Self-contradicting financial disclaimer inside an unrelated general question like "What is Enron?"
            issues.append("Avoid stating financial access disclaimers when answering general knowledge questions.")
        }

        if isPureGreetingOrAck {
            let mentionsChartPitch = lower.contains("create a financial chart")
                || lower.contains("visualize your spending")
                || lower.contains("you can ask me to generate a chart")
                || rawText.count > 260
            if mentionsChartPitch {
                issues.append("Keep replies to casual greetings short and natural without unsolicited feature pitches.")
            }
        }

        return issues
    }

    /// Runs semantic cross-dimension checks beyond raw decimal matching.
    static func validateSemanticFinancialClaims(
        in rawText: String,
        facts: AISemanticGroundingFacts,
        requestedOperation: AISemanticOperation? = nil
    ) -> [String] {
        let lower = rawText.lowercased()
        var reasons: [String] = []

        // 1. Category inventory metadata tool MUST NEVER be accepted as spending evidence
        if facts.isCategoryInventoryOnly {
            let citesRupeeOrSpending = lower.contains("₹")
                || lower.range(of: #"\b(?:total(?:ed)?|spent|spending|expenses?)\s+(?:was|were|is|are|of)\s+(?:₹|\d)"#, options: .regularExpression) != nil
            if citesRupeeOrSpending {
                reasons.append("Category inventory only lists stored category definitions and counts; never cite it as period spending.")
            }
        }

        // 2. Filtered subset MUST NEVER claim unqueried categories had ₹0 spending
        if facts.isFilteredSubset, let filteredCat = facts.filteredCategoryName {
            let claimsOtherZeros = lower.range(
                of: #"\b(?:all\s+other\s+categories|other\s+categories|remaining\s+categories)\b.{0,45}(?:₹\s*0\b|\bzero\b|\bno\s+spending\b|\b0\.00\b)"#,
                options: .regularExpression
            ) != nil
            let namesOtherUnqueriedCategoriesZero = lower.range(
                of: #"\b(?:groceries|transport|bills|shopping|health|entertainment)\b\s*[:\-–=]\s*(?:₹\s*0\b|\b0\b)"#,
                options: .regularExpression
            ) != nil && !filteredCat.lowercased().contains("groceries")
            if claimsOtherZeros || namesOtherUnqueriedCategoriesZero {
                reasons.append("Only '\(filteredCat)' was queried by this filter; do not claim other unqueried categories had ₹0 spending.")
            }
        }

        // 3. Largest transaction request MUST NOT confuse total period spending with largest individual expense
        if requestedOperation == .largestExpense,
           let largest = facts.largestExpenseAmount,
           let total = facts.totalExpenses,
           largest > .zero,
           total > largest {
            let totalFormatted = INRFormatter.string(from: total)
            let totalDigits = NSDecimalNumber(decimal: total).stringValue
            let largestFormatted = INRFormatter.string(from: largest)
            let largestDigits = NSDecimalNumber(decimal: largest).stringValue
            let escapedFmt = NSRegularExpression.escapedPattern(for: totalFormatted)
            let escapedDigits = NSRegularExpression.escapedPattern(for: totalDigits)
            let saysTotalIsLargest = lower.range(
                of: #"\b(?:largest|biggest|highest|most\s+expensive)\b.{0,45}(?:"\#(escapedFmt)"|₹?\s*"\#(escapedDigits)")"#.replacingOccurrences(of: "\"", with: ""),
                options: .regularExpression
            ) != nil
            if saysTotalIsLargest && !rawText.contains(largestFormatted) && !rawText.contains(largestDigits) {
                reasons.append("Distinguish the largest single expense (\(largestFormatted)) from total period spending (\(totalFormatted)).")
            }
        }

        // 4. Multi-day / monthly figures MUST NOT be labeled as "today's spending"
        if let startISO = facts.periodStartISO,
           let endISO = facts.periodEndISO,
           startISO != endISO {
            if lower.range(of: #"\b(?:today'?s\s+(?:total\s+)?spending|spent\s+today|today'?s\s+expenses?)\b"#, options: .regularExpression) != nil {
                reasons.append("The verified figures cover \(startISO) to \(endISO), not just today.")
            }
        }

        // 5. Highest category claim must reconcile with category breakdown ranking
        if facts.categoryAmounts.count >= 2,
           let topEntry = facts.categoryAmounts.max(by: { $0.value < $1.value }),
           topEntry.value > .zero {
            for (catName, amount) in facts.categoryAmounts where catName != topEntry.key && amount < topEntry.value {
                let escaped = NSRegularExpression.escapedPattern(for: catName.lowercased())
                if lower.range(of: #"\b"# + escaped + #"\b.{0,30}\b(?:was|is)\s+(?:the\s+)?(?:highest|top|largest)\s+spending\s+category\b"#, options: .regularExpression) != nil {
                    reasons.append("'\(topEntry.key)' is the highest-spending category in this period, not '\(catName)'.")
                    break
                }
            }
        }

        return reasons
    }
}
