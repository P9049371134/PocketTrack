//
//  AINaturalLanguageNormalizer.swift
//  PocketTrack
//
//  Lightweight, context-sensitive normalization for casual input, spelling mistakes,
//  repeated words, incomplete fragments, Indian English financial idioms, and supported
//  Romanized Hindi/Marathi phrases without corrupting proper nouns.
//

import Foundation

nonisolated enum AINaturalLanguageNormalizer {
    struct NormalizedQuery: Equatable, Sendable {
        let original: String
        let normalized: String
        let lowercase: String
        let isPureGreeting: Bool
        let isBriefAcknowledgement: Bool
        let isGoalRelated: Bool
        let isIncompleteFragment: Bool
        let hasFuzzyCorrections: Bool
    }

    static func normalize(_ rawInput: String) -> NormalizedQuery {
        let collapsedWhitespace = rawInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsedWhitespace.isEmpty else {
            return NormalizedQuery(
                original: rawInput,
                normalized: "",
                lowercase: "",
                isPureGreeting: false,
                isBriefAcknowledgement: false,
                isGoalRelated: false,
                isIncompleteFragment: false,
                hasFuzzyCorrections: false
            )
        }

        // Collapse immediate accidental word duplicates ("suggestion suggestions", "my my", "show show")
        let tokens = collapsedWhitespace.split(separator: " ").map(String.init)
        var deduped: [String] = []
        deduped.reserveCapacity(tokens.count)
        for token in tokens {
            if let prev = deduped.last {
                let prevClean = stripPunctuation(prev).lowercased()
                let curClean = stripPunctuation(token).lowercased()
                if !curClean.isEmpty && (prevClean == curClean || prevClean + "s" == curClean || curClean + "s" == prevClean) {
                    // Prefer plural/later token when it adds plural morphology cleanly
                    if prevClean + "s" == curClean {
                        deduped[deduped.count - 1] = token
                    }
                    continue
                }
            }
            deduped.append(token)
        }

        let joinedPreRepair = deduped.joined(separator: " ")
        let lowerPreRepair = joinedPreRepair.lowercased()

        // Context-sensitive spelling repair inside financial / planning utterances
        let financialOrPlanningContext = hasPlanningOrFinanceCues(lowerPreRepair)
        var fuzzyApplied = false
        var repairedTokens: [String] = []
        repairedTokens.reserveCapacity(deduped.count)

        let financeSpellingMap: [String: String] = [
            "expenes": "expenses",
            "expences": "expenses",
            "expanse": "expense",
            "expanses": "expenses",
            "expnses": "expenses",
            "spnd": "spend",
            "spndng": "spending",
            "spendng": "spending",
            "budjet": "budget",
            "buget": "budget",
            "budgt": "budget",
            "categry": "category",
            "catgory": "category",
            "catagories": "categories",
            "categries": "categories",
            "catgories": "categories",
            "transction": "transaction",
            "transation": "transaction",
            "transctions": "transactions",
            "trnsactions": "transactions",
            "sugestion": "suggestion",
            "sugestions": "suggestions",
            "sujestion": "suggestion",
            "sujestions": "suggestions",
            "suggestn": "suggestion",
            "anlyze": "analyze",
            "analyz": "analyze",
            "analise": "analyze",
            "bigest": "biggest",
            "biggset": "biggest",
            "largst": "largest",
            "lrgst": "largest",
            "higst": "highest",
            "highst": "highest",
            "smalest": "smallest",
            "smallst": "smallest",
            "avrage": "average",
            "averge": "average",
            "medain": "median",
            "sumary": "summary",
            "summery": "summary",
            "balnce": "balance",
            "balnces": "balances",
            "savng": "saving",
            "savngs": "savings",
            "reciept": "receipt",
            "reciepts": "receipts",
            "mnth": "month",
            "moth": "month",
            "totl": "total",
            "amout": "amount",
            "amnt": "amount"
        ]

        for (index, token) in deduped.enumerated() {
            let (prefix, core, suffix) = splitAffixes(token)
            let lowerCore = core.lowercased()

            if let fixed = financeSpellingMap[lowerCore] {
                repairedTokens.append("\(prefix)\(preserveCase(fixed, template: core))\(suffix)")
                fuzzyApplied = true
                continue
            }

            // Contextual "gol" / "gaol" / "gole" -> "goal" (e.g. "Can you plan a gol for me")
            if (lowerCore == "gol" || lowerCore == "gaol" || lowerCore == "gole") && financialOrPlanningContext {
                let prevLower = index > 0 ? stripPunctuation(deduped[index - 1]).lowercased() : ""
                if prevLower == "a" || prevLower == "my" || prevLower == "financial" || prevLower == "savings" || prevLower == "saving" || lowerPreRepair.contains("plan") {
                    repairedTokens.append("\(prefix)\(preserveCase("goal", template: core))\(suffix)")
                    fuzzyApplied = true
                    continue
                }
            }

            repairedTokens.append(token)
        }

        let normalized = repairedTokens.joined(separator: " ")
        let lower = normalized.lowercased()

        let pureGreeting = matchesExactGreeting(lower)
        let briefAck = !pureGreeting && matchesBriefAcknowledgement(lower)
        let goalRelated = lower.range(
            of: #"\b(?:goal|save\s+for|saving\s+plan|financial\s+plan|target\s+savings|plan\s+(?:a|my)\s+(?:goal|savings|budget|future))\b"#,
            options: .regularExpression
        ) != nil
        let incomplete = looksLikeIncompleteUtterance(normalized, lower: lower)

        return NormalizedQuery(
            original: rawInput,
            normalized: normalized,
            lowercase: lower,
            isPureGreeting: pureGreeting,
            isBriefAcknowledgement: briefAck,
            isGoalRelated: goalRelated,
            isIncompleteFragment: incomplete,
            hasFuzzyCorrections: fuzzyApplied
        )
    }

    static func containsRomanizedIndicFinanceTerms(_ lower: String) -> Bool {
        lower.range(
            of: #"\b(?:kharch|kharcha|kitna|kitne|udhari|udhar|hisaab|hisab|bachat|mahina|mahine|aaj|kal|paisa|paise|kitne\s+rupaye|kitti|karch|madhe)\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func hasPlanningOrFinanceCues(_ lower: String) -> Bool {
        lower.range(
            of: #"\b(?:plan|save|saving|savings|budget|spend|spending|expense|expenses|money|finance|financial|goal|target|income|upi|cash|category|month|rupee|rupees|inr|for\s+me)\b|₹"#,
            options: .regularExpression
        ) != nil || containsRomanizedIndicFinanceTerms(lower)
    }

    private static func matchesExactGreeting(_ lower: String) -> Bool {
        let trimmed = lower.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let candidates: Set<String> = [
            "hi", "hey", "hello", "hii", "heyy", "heyyy", "yo", "sup", "namaste", "namaskar",
            "good morning", "good afternoon", "good evening",
            "hi there", "hey there", "hello there", "hey pockettrack", "hi pockettrack", "hello pockettrack",
            "hey ai", "hi ai", "hello ai"
        ]
        return candidates.contains(trimmed)
    }

    private static func matchesBriefAcknowledgement(_ lower: String) -> Bool {
        let trimmed = lower.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let candidates: Set<String> = [
            "ok", "okay", "k", "kk", "cool", "nice", "great", "awesome", "alright",
            "thanks", "thank you", "thank u", "thx", "ty", "got it", "noted",
            "sounds good", "perfect", "bye", "goodbye", "see you"
        ]
        return candidates.contains(trimmed)
    }

    private static func looksLikeIncompleteUtterance(_ trimmed: String, lower: String) -> Bool {
        if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") {
            return true
        }
        let fragments: Set<String> = [
            "what is", "what is your", "how much", "show", "analyze", "compare", "tell me", "what about"
        ]
        let cleaned = lower.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        return fragments.contains(cleaned)
    }

    private static func stripPunctuation(_ token: String) -> String {
        token.trimmingCharacters(in: .punctuationCharacters)
    }

    private static func splitAffixes(_ token: String) -> (String, String, String) {
        var chars = Array(token)
        var prefix = ""
        var suffix = ""
        while let first = chars.first, first.isPunctuation {
            prefix.append(first)
            chars.removeFirst()
        }
        while let last = chars.last, last.isPunctuation {
            suffix.insert(last, at: suffix.startIndex)
            chars.removeLast()
        }
        return (prefix, String(chars), suffix)
    }

    private static func preserveCase(_ replacement: String, template: String) -> String {
        guard let first = template.first, first.isUppercase else {
            return replacement
        }
        return replacement.prefix(1).uppercased() + replacement.dropFirst()
    }
}
