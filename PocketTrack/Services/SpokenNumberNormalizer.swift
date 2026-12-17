//
//  SpokenNumberNormalizer.swift
//  PocketTrack
//
//  Deterministic Decimal spoken-number and Indian currency normalizer supporting
//  English, Romanized Hindi (Hinglish), Romanized Marathi, and Devanagari tokens.
//  Preserves the original transcript untouched and maps detected number spans safely
//  without confusing dates, times, phone/invoice IDs, or item quantities with amounts.
//

import Foundation

nonisolated struct NormalizedNumberSpan: Identifiable, Sendable, Equatable {
    let id: UUID
    let originalRange: NSRange
    let originalText: String
    let normalizedText: String
    let amount: Decimal?
    let validationError: DecimalAmountParser.ValidationError?
    let isAmbiguous: Bool
    let uncertaintyReason: String?
    let alternativeAmounts: [Decimal]
    let hasExplicitCurrencyMarker: Bool
    let isUnsupportedForeignCurrency: Bool
    let score: Int

    init(
        id: UUID = UUID(),
        originalRange: NSRange,
        originalText: String,
        normalizedText: String,
        amount: Decimal?,
        validationError: DecimalAmountParser.ValidationError? = nil,
        isAmbiguous: Bool = false,
        uncertaintyReason: String? = nil,
        alternativeAmounts: [Decimal] = [],
        hasExplicitCurrencyMarker: Bool = false,
        isUnsupportedForeignCurrency: Bool = false,
        score: Int = 50
    ) {
        self.id = id
        self.originalRange = originalRange
        self.originalText = originalText
        self.normalizedText = normalizedText
        self.amount = amount
        self.validationError = validationError
        self.isAmbiguous = isAmbiguous
        self.uncertaintyReason = uncertaintyReason
        self.alternativeAmounts = alternativeAmounts
        self.hasExplicitCurrencyMarker = hasExplicitCurrencyMarker
        self.isUnsupportedForeignCurrency = isUnsupportedForeignCurrency
        self.score = score
    }
}

nonisolated struct SpokenNumberNormalizationResult: Sendable, Equatable {
    let originalText: String
    let normalizedText: String
    let semanticText: String
    let spans: [NormalizedNumberSpan]
    let warnings: [String]
}

nonisolated enum SpokenNumberNormalizer {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let hundred = Decimal(100)
    private static let thousand = Decimal(1_000)
    private static let lakh = Decimal(100_000)
    private static let crore = Decimal(10_000_000)

    // MARK: - Word Dictionaries

    private static let unitValues: [String: Decimal] = [
        // English
        "zero": 0, "oh": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        // Hindi
        "shunya": 0, "ek": 1, "aik": 1, "do": 2, "tin": 3, "teen": 3, "char": 4, "chaar": 4,
        "paanch": 5, "panch": 5, "chhe": 6, "chhah": 6, "saat": 7, "sat": 7, "aath": 8, "ath": 8,
        "nau": 9, "das": 10, "dus": 10, "gyarah": 11, "barah": 12, "baarah": 12,
        "terah": 13, "chaudah": 14, "pandrah": 15, "pandra": 15, "solah": 16, "satrah": 17,
        "atharah": 18, "athrah": 18, "unnis": 19, "ekis": 21, "ikkis": 21, "bais": 22,
        "pachees": 25, "pachchis": 25, "pacchis": 25, "paitis": 35, "paintees": 35,
        "paitalis": 45, "panchpan": 55, "painsath": 65, "pachhattar": 75, "pachaattar": 75,
        // Marathi
        "don": 2, "paach": 5, "pach": 5, "saha": 6, "daha": 10, "akra": 11, "bara": 12,
        "tera": 13, "chauda": 14, "pandhra": 15, "sola": 16, "satra": 17, "athra": 18,
        "ekonis": 19, "panchvis": 25, "pastis": 35, "panchechalis": 45, "panchavan": 55,
        "pachahattar": 75
    ]

    private static let tensValues: [String: Decimal] = [
        // English (including common STT typo "fourty")
        "twenty": 20, "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        // Hindi
        "bees": 20, "bis": 20, "tees": 30, "tis": 30, "chalis": 40, "chaalis": 40,
        "pachaas": 50, "pachas": 50, "saath": 60, "sath": 60, "sattar": 70,
        "assi": 80, "nabbe": 90,
        // Marathi
        "vis": 20, "vees": 20, "pannas": 50, "ayshi": 80, "ainshi": 80, "navvad": 90
    ]

    private static let fusedHundreds: [String: Decimal] = [
        "shambhar": 100, "shambar": 100, "didshe": 150, "deedshe": 150,
        "donshe": 200, "adichshe": 250, "adichshey": 250, "teenshe": 300,
        "charshe": 400, "pachshe": 500, "paachshe": 500, "sahashe": 600,
        "saatshe": 700, "aathshe": 800, "naushe": 900
    ]

    private static let scales: [String: Decimal] = [
        "hundred": 100, "hundreds": 100, "sau": 100, "sou": 100, "shambhar": 100,
        "thousand": 1_000, "thousands": 1_000, "k": 1_000,
        "hazaar": 1_000, "hazar": 1_000, "hajar": 1_000,
        "lakh": 100_000, "lakhs": 100_000, "lac": 100_000, "lacs": 100_000,
        "crore": 10_000_000, "crores": 10_000_000, "cr": 10_000_000, "koti": 10_000_000
    ]

    private static let fractionStandaloneMultipliers: [String: Decimal] = [
        "dedh": Decimal(string: "1.5")!,
        "did": Decimal(string: "1.5")!,
        "diid": Decimal(string: "1.5")!,
        "dhai": Decimal(string: "2.5")!,
        "adich": Decimal(string: "2.5")!
    ]

    private static let prefixModifiers: [String: Decimal] = [
        "sawa": Decimal(string: "0.25")!,
        "sava": Decimal(string: "0.25")!,
        "sadhe": Decimal(string: "0.5")!,
        "sade": Decimal(string: "0.5")!,
        "paune": Decimal(string: "-0.25")!,
        "pavne": Decimal(string: "-0.25")!
    ]

    private static let currencyTokens: Set<String> = [
        "₹", "rs", "inr", "rupee", "rupees", "rupaye", "rupay", "rupaya", "bucks"
    ]

    private static let paiseTokens: Set<String> = [
        "paise", "paisa", "paisas"
    ]

    private static let indicSafeHundredFirstTokens: Set<String> = [
        "don", "did", "adich", "pach", "paach", "saha", "teen", "char", "saat", "aath", "nau"
    ]

    private static let englishVerbsAfterShe: Set<String> = [
        "pay", "paid", "spend", "spent", "give", "gave", "send", "sent",
        "buy", "bought", "take", "took", "say", "said", "ask", "asked", "go", "get", "have", "had"
    ]

    private static let devanagariTokenReplacements: [String: String] = [
        // Numbers
        "शून्य": "zero", "एक": "ek", "दोन": "don", "दो": "do", "तीन": "teen", "चार": "char",
        "पांच": "paanch", "पाँच": "paanch", "पाच": "pach", "छह": "chhe", "सहा": "saha",
        "सात": "saat", "आठ": "aath", "नौ": "nau", "नऊ": "nau",
        "दस": "das", "दहा": "daha", "अकरा": "akra", "बारा": "bara", "पंधरा": "pandhra",
        "बीस": "bees", "वीस": "vis", "पच्चीस": "pachees", "तीस": "tees",
        "चालीस": "chalis", "चाळीस": "chalis", "पचास": "pachaas", "पन्नास": "pannas",
        "साठ": "saath", "सत्तर": "sattar", "अस्सी": "assi", "ऐंशी": "ayshi",
        "नब्बे": "nabbe", "नव्वद": "navvad",
        "सौ": "sau", "शंभर": "shambhar", "दीडशे": "didshe", "दोनशे": "donshe",
        "अडीचशे": "adichshe", "तीनशे": "teenshe", "चारशे": "charshe", "पाचशे": "pachshe",
        "दीड": "dedh", "डेढ़": "dedh", "ढाई": "dhai", "अडीच": "adich",
        "सवा": "sawa", "साढ़े": "sadhe", "साडे": "sade", "पौने": "paune", "पावणे": "pavne",
        "हजार": "hazaar", "हज़ार": "hazaar", "लाख": "lakh", "करोड़": "crore", "कोटी": "koti",
        // Currency & Finance Keywords
        "रुपये": "rupees", "रुपए": "rupees", "रुपया": "rupee", "पैसे": "paise", "पैसा": "paisa",
        "खर्च": "kharch", "केले": "kele", "केला": "kela", "किया": "kiya", "किये": "kiye",
        "दिए": "diye", "दिये": "diye", "दिला": "dila", "दिले": "dile", "घेतले": "ghetle",
        "मिला": "mila", "मिले": "mile", "मिली": "mili", "मिळाले": "milale", "मिळाला": "milala",
        "चाय": "chai", "चाहा": "chai", "पेट्रोल": "petrol", "किराणा": "groceries", "किराना": "groceries",
        "भाडे": "rent", "भाडं": "rent", "किराया": "rent", "जेवण": "dinner", "खाना": "food",
        "नाश्ता": "breakfast", "पगार": "salary", "सॅलरी": "salary", "वेतन": "salary",
        "नगद": "cash", "नकद": "cash", "रोख": "cash", "यूपीआय": "upi", "गूगल": "google",
        "आज": "today", "उद्या": "tomorrow", "कल": "kal", "परसों": "parso", "परवा": "parso",
        "परत": "parat", "वापस": "wapas", "उधार": "udhar", "वर": "var", "पे": "pe",
        "साठी": "sathi", "कडून": "kadun", "ला": "la", "को": "ko", "से": "se", "और": "aur", "आणि": "ani"
    ]

    // MARK: - Token Representation

    private struct Token {
        let raw: String
        let semanticLower: String
        let range: NSRange
        let isNumericLiteral: Bool
        let numericDecimal: Decimal?
        let isWhitespaceOrPunctuation: Bool
        let separatorSincePrev: String
    }

    // MARK: - Public API

    static func normalize(
        _ rawText: String,
        excludedRanges: [NSRange] = []
    ) -> SpokenNumberNormalizationResult {
        guard !rawText.isEmpty else {
            return SpokenNumberNormalizationResult(
                originalText: rawText,
                normalizedText: rawText,
                semanticText: rawText,
                spans: [],
                warnings: []
            )
        }

        let asciiDigitsText = convertDevanagariDigitsToASCII(rawText)

        // Tokenize `rawText` keeping exact UTF-16 NSRanges into `rawText`.
        let wordTokens = tokenizeWords(in: rawText)
        var spans: [NormalizedNumberSpan] = []
        var warnings: [String] = []

        var idx = 0
        while idx < wordTokens.count {
            let token = wordTokens[idx]
            if overlaps(token.range, with: excludedRanges) {
                idx += 1
                continue
            }

            if let match = tryParseMonetaryOrNumberExpression(
                tokens: wordTokens,
                startIndex: idx,
                originalText: rawText,
                excludedRanges: excludedRanges
            ) {
                if let err = match.span.validationError {
                    if let message = err.errorDescription {
                        warnings.append("\(match.span.originalText): \(message)")
                    }
                } else if let reason = match.span.uncertaintyReason {
                    warnings.append(reason)
                }
                spans.append(match.span)
                idx = match.nextIndex
            } else {
                idx += 1
            }
        }

        // Build non-destructive normalizedText by replacing only spans with valid canonical numbers
        // (preserving original substrings when a span failed validation so downstream rejects cleanly).
        let mutableNormalized = NSMutableString(string: asciiDigitsText)
        for span in spans.sorted(by: { $0.originalRange.location > $1.originalRange.location }) {
            if span.validationError == nil, !span.isUnsupportedForeignCurrency {
                mutableNormalized.replaceCharacters(in: span.originalRange, with: span.normalizedText)
            }
        }

        let finalNormalizedText = String(mutableNormalized)
        let finalSemanticText = buildSemanticText(from: finalNormalizedText)

        return SpokenNumberNormalizationResult(
            originalText: rawText,
            normalizedText: finalNormalizedText,
            semanticText: finalSemanticText,
            spans: spans,
            warnings: deduplicatePreservingOrder(warnings)
        )
    }

    static func buildSemanticText(from text: String) -> String {
        let asciiText = convertDevanagariDigitsToASCII(text)
        let tokens = tokenizeWords(in: asciiText)
        guard !tokens.isEmpty else { return asciiText }

        let ns = asciiText as NSString
        var output = ""
        var cursor = 0
        for tok in tokens {
            if tok.range.location > cursor {
                output.append(ns.substring(with: NSRange(location: cursor, length: tok.range.location - cursor)))
            }
            if let mapped = devanagariTokenReplacements[tok.raw] {
                output.append(mapped)
            } else {
                output.append(tok.raw)
            }
            cursor = tok.range.location + tok.range.length
        }
        if cursor < ns.length {
            output.append(ns.substring(from: cursor))
        }
        return output
    }

    private static func convertDevanagariDigitsToASCII(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x0966 && scalar.value <= 0x096F {
                let asciiVal = 0x0030 + (scalar.value - 0x0966)
                if let asciiScalar = UnicodeScalar(asciiVal) {
                    result.append(asciiScalar)
                    continue
                }
            }
            result.append(scalar)
        }
        return String(result)
    }

    // MARK: - Tokenizer

    private static func tokenizeWords(in text: String) -> [Token] {
        // Matches:
        // - Currency symbols like ₹ immediately attached or separated
        // - Numeric literals like 1,25,000.50 or 2.5 or 100
        // - Word tokens across Latin + Devanagari combining marks
        let pattern = #"₹|(?:\d{1,3}(?:,\d{2,3})+(?:\.\d{1,6})?|\d+(?:\.\d{1,6})?)|[\p{L}\p{Mn}]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))

        var tokens: [Token] = []
        var prevEnd = 0
        for m in matches {
            let r = m.range
            let gap: String
            if r.location > prevEnd {
                gap = ns.substring(with: NSRange(location: prevEnd, length: r.location - prevEnd))
            } else {
                gap = ""
            }
            let raw = ns.substring(with: r)
            let asciiRaw = convertDevanagariDigitsToASCII(raw)
            let lowerRaw = asciiRaw.lowercased()
            let semantic = devanagariTokenReplacements[asciiRaw] ?? lowerRaw

            let numericCandidate = asciiRaw.replacingOccurrences(of: ",", with: "")
            let parsedDecimal: Decimal?
            if asciiRaw.first?.isNumber == true,
               let dec = Decimal(string: numericCandidate, locale: posixLocale),
               !dec.isNaN,
               !dec.isInfinite {
                parsedDecimal = dec
            } else {
                parsedDecimal = nil
            }

            tokens.append(Token(
                raw: raw,
                semanticLower: semantic,
                range: r,
                isNumericLiteral: parsedDecimal != nil,
                numericDecimal: parsedDecimal,
                isWhitespaceOrPunctuation: false,
                separatorSincePrev: gap
            ))
            prevEnd = r.location + r.length
        }
        return tokens
    }

    // MARK: - Monetary & Spoken Number Expression Parser

    private struct ExpressionMatch {
        let nextIndex: Int
        let span: NormalizedNumberSpan
    }

    private static func tryParseMonetaryOrNumberExpression(
        tokens: [Token],
        startIndex: Int,
        originalText: String,
        excludedRanges: [NSRange]
    ) -> ExpressionMatch? {
        let count = tokens.count
        guard startIndex < count else { return nil }

        // Check hard boundary: don't fuse across clause delimiters (, ; \n . except decimals inside literal)
        func hasClauseBreakBefore(_ idx: Int) -> Bool {
            guard idx > startIndex else { return false }
            let sep = tokens[idx].separatorSincePrev
            if sep.contains("\n") || sep.contains(";") || sep.contains(",") || sep.contains(".") {
                return true
            }
            return false
        }

        // Skip currency prefix symbol if attached before expression (e.g., "₹" or "Rs" / "Rs." / "INR")
        var cursor = startIndex
        var hasLeadingCurrency = false
        if isCurrencyWord(tokens[cursor]) {
            // Only consume leading currency symbol when followed by number expression
            guard cursor + 1 < count, !hasClauseBreakBetween(tokens[cursor], tokens[cursor + 1]),
                  canStartNumberCore(tokens: tokens, index: cursor + 1) else {
                return nil
            }
            hasLeadingCurrency = true
            cursor += 1
        }

        // Optional spoken minus sign
        var isNegative = false
        if cursor < count && (tokens[cursor].semanticLower == "minus" || tokens[cursor].semanticLower == "negative") {
            if cursor + 1 < count && canStartNumberCore(tokens: tokens, index: cursor + 1) {
                isNegative = true
                cursor += 1
            }
        } else if !hasLeadingCurrency && tokens[cursor].separatorSincePrev.trimmingCharacters(in: .whitespaces).hasSuffix("-") {
            // Preceding literal "-" glued without space between - and number inside separator
            let trimmedSep = tokens[cursor].separatorSincePrev.trimmingCharacters(in: .whitespaces)
            if trimmedSep == "-", startIndex == 0 || tokens[startIndex - 1].separatorSincePrev.isEmpty || tokens[startIndex].separatorSincePrev.contains(" -") {
                isNegative = true
            }
        }

        guard let core = parseNumberCore(
            tokens: tokens,
            startIndex: cursor,
            hasPrefixCurrency: hasLeadingCurrency,
            excludedRanges: excludedRanges
        ) else {
            return nil
        }

        var endIndex = core.nextIndex
        var totalValue = core.value
        let isAmbiguous = core.isAmbiguous
        let uncertaintyReason = core.uncertaintyReason
        let alternatives = core.alternatives
        var hasCurrencyMarker = hasLeadingCurrency
        var rawDecimalString = core.decimalStringOverride

        // Optional trailing currency word (`rupees`, `rupaye`, `rupay`, `rupaya`, `bucks`, `rs`, `inr`)
        if endIndex < count && !hasClauseBreakBetween(tokens[endIndex - 1], tokens[endIndex]),
           isCurrencyWord(tokens[endIndex]) {
            hasCurrencyMarker = true
            endIndex += 1
        }

        // Check for trailing "paise" fraction when the core started as `rupees`: e.g.
        // "five hundred rupees and fifty paise" / "twenty rupees fifty paise" / "one hundred rupees and fifty paise"
        if endIndex < count && !hasClauseBreakBetween(tokens[endIndex - 1], tokens[endIndex]) {
            var paiseStart = endIndex
            var sawAnd = false
            if tokens[paiseStart].semanticLower == "and" {
                sawAnd = true
                paiseStart += 1
            }
            if paiseStart < count,
               let paiseCore = parseNumberCore(
                   tokens: tokens,
                   startIndex: paiseStart,
                   hasPrefixCurrency: true,
                   excludedRanges: excludedRanges,
                   allowStandalonePaiseOnly: true
               ),
               paiseCore.nextIndex < count,
               !hasClauseBreakBetween(tokens[paiseCore.nextIndex - 1], tokens[paiseCore.nextIndex]),
               paiseTokens.contains(tokens[paiseCore.nextIndex].semanticLower),
               paiseCore.value >= 0,
               paiseCore.value < 100,
               (sawAnd || hasCurrencyMarker) {
                let paiseFraction = paiseCore.value / hundred
                totalValue += paiseFraction
                rawDecimalString = nil
                hasCurrencyMarker = true
                endIndex = paiseCore.nextIndex + 1
            }
        }

        // Special standalone paise: e.g. "fifty paise" -> 0.50
        if !hasCurrencyMarker && endIndex < count && !hasClauseBreakBetween(tokens[endIndex - 1], tokens[endIndex]),
           paiseTokens.contains(tokens[endIndex].semanticLower),
           totalValue >= 0 && totalValue < 100 {
            totalValue = totalValue / hundred
            rawDecimalString = nil
            hasCurrencyMarker = true
            endIndex += 1
        }

        // Range in originalText
        let firstRange = tokens[startIndex].range
        let lastRange = tokens[endIndex - 1].range
        var combinedRange = NSRange(location: firstRange.location, length: (lastRange.location + lastRange.length) - firstRange.location)
        if isNegative && !hasLeadingCurrency && tokens[startIndex].separatorSincePrev.trimmingCharacters(in: .whitespaces) == "-" {
            // Expand 1 character left if '-' immediately preceded token
            let ns = originalText as NSString
            if firstRange.location > 0, ns.substring(with: NSRange(location: firstRange.location - 1, length: 1)) == "-" {
                combinedRange = NSRange(location: firstRange.location - 1, length: combinedRange.length + 1)
            }
        }

        guard !overlaps(combinedRange, with: excludedRanges) else {
            return nil
        }

        let nsOriginal = originalText as NSString
        let rawMatchedText = nsOriginal.substring(with: combinedRange)

        // Foreign currency guard (`$25`, `50 EUR`, `20 dollars`, etc.)
        if containsAdjacentForeignCurrency(tokens: tokens, startIndex: startIndex, endIndex: endIndex, originalText: originalText) {
            return ExpressionMatch(
                nextIndex: endIndex,
                span: NormalizedNumberSpan(
                    originalRange: combinedRange,
                    originalText: rawMatchedText,
                    normalizedText: rawMatchedText,
                    amount: nil,
                    hasExplicitCurrencyMarker: false,
                    isUnsupportedForeignCurrency: true,
                    score: 0
                )
            )
        }

        // Reject noise, dates/times (`5 PM`, `two days ago`, `24th Dec`), phone numbers (10-13 digits),
        // invoice/ref numbers (`ref 123`), and quantity nouns (`two coffees`, `2 cups`).
        if shouldIgnoreNonMonetaryExpression(
            tokens: tokens,
            startIndex: startIndex,
            endIndex: endIndex,
            coreHadWords: core.containsSpokenWords,
            isPureNumericLiteralOnly: core.isSingleNumericLiteral,
            hasCurrencyMarker: hasCurrencyMarker,
            originalText: originalText
        ) {
            return nil
        }

        // Apply minus sign if explicit negative
        let finalDecimal = isNegative ? -totalValue : totalValue

        // Validate using DecimalAmountParser invariants
        let canonicalString: String
        if let rawDecimalString {
            canonicalString = isNegative ? "-\(rawDecimalString)" : rawDecimalString
        } else {
            canonicalString = DecimalAmountParser.editableString(from: finalDecimal)
        }

        switch DecimalAmountParser.parse(canonicalString) {
        case .success(let validAmount):
            var formattedOutput = canonicalString
            if hasLeadingCurrency && tokens[startIndex].raw == "₹" {
                formattedOutput = "₹\(canonicalString)"
            } else if hasCurrencyMarker && !hasLeadingCurrency {
                // Keep trailing currency token intact by leaving normalizedRange strictly over the numeric phrase
                // or replacing the whole span including currency word normalized cleanly.
                let lastTok = tokens[endIndex - 1]
                if currencyTokens.contains(lastTok.semanticLower) {
                    let tailWord = lastTok.semanticLower == "bucks" ? "rupees" : lastTok.raw
                    formattedOutput = "\(canonicalString) \(tailWord)"
                }
            }

            var score = 50
            if hasCurrencyMarker { score += 25 }
            if hasAmountPrepositionBefore(startIndex: startIndex, tokens: tokens) { score += 15 }
            if core.containsScaleWord || validAmount >= 50 { score += 5 }

            return ExpressionMatch(
                nextIndex: endIndex,
                span: NormalizedNumberSpan(
                    originalRange: combinedRange,
                    originalText: rawMatchedText,
                    normalizedText: formattedOutput,
                    amount: validAmount,
                    isAmbiguous: isAmbiguous,
                    uncertaintyReason: uncertaintyReason,
                    alternativeAmounts: alternatives,
                    hasExplicitCurrencyMarker: hasCurrencyMarker,
                    score: score
                )
            )
        case .failure(let error):
            return ExpressionMatch(
                nextIndex: endIndex,
                span: NormalizedNumberSpan(
                    originalRange: combinedRange,
                    originalText: rawMatchedText,
                    normalizedText: rawMatchedText,
                    amount: nil,
                    validationError: error,
                    isAmbiguous: false,
                    hasExplicitCurrencyMarker: hasCurrencyMarker,
                    score: 0
                )
            )
        }
    }

    // MARK: - Core Number Word & Scale Assembler

    private struct CoreNumberMatch {
        let nextIndex: Int
        let value: Decimal
        let decimalStringOverride: String?
        let isAmbiguous: Bool
        let uncertaintyReason: String?
        let alternatives: [Decimal]
        let containsSpokenWords: Bool
        let containsScaleWord: Bool
        let isSingleNumericLiteral: Bool
    }

    private static func canStartNumberCore(tokens: [Token], index: Int) -> Bool {
        guard index < tokens.count else { return false }
        let t = tokens[index]
        let w = t.semanticLower
        if t.isNumericLiteral { return true }
        if unitValues[w] != nil || tensValues[w] != nil || fusedHundreds[w] != nil { return true }
        if fractionStandaloneMultipliers[w] != nil || prefixModifiers[w] != nil { return true }
        if w == "hundred" || w == "hundreds" || w == "thousand" || w == "thousands"
            || w == "lakh" || w == "lakhs" || w == "lac" || w == "lacs"
            || w == "crore" || w == "crores"
            || w == "sau" || w == "sou" || w == "shambhar" || w == "hazaar" || w == "hazar" || w == "hajar" {
            return true
        }
        if w == "a" && index + 1 < tokens.count {
            let nextW = tokens[index + 1].semanticLower
            return scales[nextW] != nil && nextW != "k" && nextW != "cr"
        }
        return false
    }

    private static func parseNumberCore(
        tokens: [Token],
        startIndex: Int,
        hasPrefixCurrency: Bool,
        excludedRanges: [NSRange],
        allowStandalonePaiseOnly: Bool = false
    ) -> CoreNumberMatch? {
        let count = tokens.count
        guard startIndex < count else { return nil }

        var idx = startIndex
        var totalAccumulated: Decimal = 0
        var currentChunk: Decimal = 0
        var hasConsumedAny = false
        var containsWords = false
        var containsScale = false
        var isSingleNumericLiteral = false
        var isAmbiguous = false
        var uncertaintyReason: String?
        var alternatives: [Decimal] = []
        var decimalStringOverride: String?
        var lastScaleMultiplier: Decimal?

        func breakBefore(_ index: Int) -> Bool {
            guard index > startIndex else { return true }
            if hasClauseBreakBetween(tokens[index - 1], tokens[index]) { return true }
            if overlaps(tokens[index].range, with: excludedRanges) { return true }
            return false
        }

        // Case 0: Standalone bare "one"/"ek" guard when there's NO scale, NO currency, and NOT paise
        if !hasPrefixCurrency && !allowStandalonePaiseOnly {
            let w0 = tokens[idx].semanticLower
            if (w0 == "one" || w0 == "ek" || w0 == "aik") {
                let nextIdx = idx + 1
                let hasScaleOrCurrencyOrFractionAfter: Bool = {
                    guard nextIdx < count, !hasClauseBreakBetween(tokens[idx], tokens[nextIdx]) else { return false }
                    let nw = tokens[nextIdx].semanticLower
                    if scales[nw] != nil || currencyTokens.contains(nw) || paiseTokens.contains(nw) {
                        return true
                    }
                    if nw == "and" && nextIdx + 2 < count && tokens[nextIdx + 1].semanticLower == "a"
                        && (tokens[nextIdx + 2].semanticLower == "half" || tokens[nextIdx + 2].semanticLower == "quarter") {
                        return true
                    }
                    if nw == "point" { return true }
                    return false
                }()
                if !hasScaleOrCurrencyOrFractionAfter {
                    return nil
                }
            }
        }

        // Case 1: Numeric literal possibly followed by scale word ("1 thousand", "2.5 thousand", "1 lakh twenty thousand", "1.5k")
        if tokens[idx].isNumericLiteral, let num = tokens[idx].numericDecimal {
            // Check raw decimal literal precision preservation (e.g. 12.345 should stay "12.345" for validation)
            let nextIdx = idx + 1
            if nextIdx < count && !hasClauseBreakBetween(tokens[idx], tokens[nextIdx]),
               let scale = scaleValue(tokens: tokens, index: nextIdx) {
                containsWords = !["k", "cr"].contains(tokens[nextIdx].semanticLower)
                containsScale = true
                let scaled = num * scale
                totalAccumulated += scaled
                lastScaleMultiplier = scale
                idx = nextIdx + 1
                hasConsumedAny = true
                // Fall through to optional remainder (e.g., "1 lakh twenty thousand")
            } else {
                // Single numeric literal without trailing scale
                isSingleNumericLiteral = true
                let rawLiteral = convertDevanagariDigitsToASCII(tokens[idx].raw).replacingOccurrences(of: ",", with: "")
                return CoreNumberMatch(
                    nextIndex: idx + 1,
                    value: num,
                    decimalStringOverride: rawLiteral.contains(".") ? rawLiteral : nil,
                    isAmbiguous: false,
                    uncertaintyReason: nil,
                    alternatives: [],
                    containsSpokenWords: false,
                    containsScaleWord: false,
                    isSingleNumericLiteral: true
                )
            }
        }

        // Case 2: Word-based & compound Indian/English expressions
        while idx < count {
            if hasConsumedAny && breakBefore(idx) {
                break
            }

            let tok = tokens[idx]
            let w = tok.semanticLower

            // Handle optional "and" inside a number expression:
            // - "one hundred and twenty-five" (after scale and before smaller number)
            // - "two thousand five hundred and twenty"
            // - "one and a half thousand"
            if w == "and" {
                guard hasConsumedAny, idx + 1 < count, !hasClauseBreakBetween(tok, tokens[idx + 1]) else {
                    break
                }
                // Pattern: "and a half" / "and a quarter" (before optional scale)
                if idx + 2 < count,
                   tokens[idx + 1].semanticLower == "a",
                   (tokens[idx + 2].semanticLower == "half" || tokens[idx + 2].semanticLower == "quarter") {
                    let frac = tokens[idx + 2].semanticLower == "half"
                        ? Decimal(string: "0.5")!
                        : Decimal(string: "0.25")!
                    currentChunk += frac
                    containsWords = true
                    idx += 3
                    // Optional scale right after ("one and a half thousand" -> 1.5 * 1000)
                    if idx < count && !breakBefore(idx), let scale = scaleValue(tokens: tokens, index: idx) {
                        totalAccumulated += currentChunk * scale
                        currentChunk = 0
                        containsScale = true
                        lastScaleMultiplier = scale
                        idx += 1
                    }
                    continue
                }

                // Pattern: "<scale> and <smaller number>" (e.g. "one hundred and fifty", "five hundred and five")
                // Never cross into paise ("rupees and fifty paise" is handled after rupees).
                if lastScaleMultiplier != nil,
                   canStartNumberCore(tokens: tokens, index: idx + 1),
                   !isFollowedDirectlyByPaise(tokens: tokens, from: idx + 1) {
                    // Also make sure next number < lastScaleMultiplier (so we don't swallow a separate clause if same/larger scale unless descending)
                    if let peek = peekFirstSmallMagnitude(tokens: tokens, index: idx + 1),
                       let lastScale = lastScaleMultiplier,
                       peek < lastScale {
                        idx += 1
                        continue
                    }
                }
                break
            }

            // Handle spoken decimal point: "twelve point five zero"
            if w == "point" {
                guard hasConsumedAny else { break }
                let wholeValue = totalAccumulated + currentChunk
                var fracDigits = ""
                var pIdx = idx + 1
                var consumedDecimalWord = false
                while pIdx < count && !hasClauseBreakBetween(tokens[pIdx - 1], tokens[pIdx]) {
                    let pw = tokens[pIdx].semanticLower
                    if let uv = unitValues[pw], uv >= 0 && uv <= 9 {
                        fracDigits.append(DecimalAmountParser.editableString(from: uv))
                        consumedDecimalWord = true
                        pIdx += 1
                    } else if let tv = tensValues[pw], fracDigits.isEmpty {
                        fracDigits.append(DecimalAmountParser.editableString(from: tv))
                        consumedDecimalWord = true
                        pIdx += 1
                        if pIdx < count, let nextU = unitValues[tokens[pIdx].semanticLower], nextU >= 1 && nextU <= 9 {
                            // e.g. "point twenty five" -> .25
                            let combined = tv + nextU
                            fracDigits = DecimalAmountParser.editableString(from: combined)
                            pIdx += 1
                        }
                        break
                    } else if let uv = unitValues[pw], uv >= 10 && uv <= 99, fracDigits.isEmpty {
                        fracDigits.append(DecimalAmountParser.editableString(from: uv))
                        consumedDecimalWord = true
                        pIdx += 1
                        break
                    } else if tokens[pIdx].isNumericLiteral {
                        let rawDig = convertDevanagariDigitsToASCII(tokens[pIdx].raw).filter { $0.isASCII && $0.isNumber }
                        if !rawDig.isEmpty {
                            fracDigits.append(rawDig)
                            consumedDecimalWord = true
                            pIdx += 1
                            continue
                        }
                        break
                    } else {
                        break
                    }
                }

                guard consumedDecimalWord else { break }
                let wholeString = DecimalAmountParser.editableString(from: wholeValue)
                let composedString = "\(wholeString).\(fracDigits)"
                decimalStringOverride = composedString
                let decValue = Decimal(string: composedString, locale: posixLocale) ?? wholeValue
                totalAccumulated = decValue
                currentChunk = 0
                containsWords = true
                idx = pIdx
                break
            }

            // "a hundred", "a thousand", "a lakh", "a crore" (only at start or after higher scale)
            if w == "a" && !hasConsumedAny && idx + 1 < count && !hasClauseBreakBetween(tok, tokens[idx + 1]) {
                let nextW = tokens[idx + 1].semanticLower
                if let scale = scaleValue(tokens: tokens, index: idx + 1),
                   nextW != "k" && nextW != "cr" {
                    currentChunk = 1
                    hasConsumedAny = true
                    containsWords = true
                    containsScale = true
                    totalAccumulated += scale
                    currentChunk = 0
                    lastScaleMultiplier = scale
                    idx += 2
                    continue
                }
                break
            }

            // Bare leading scale: "hundred", "shambhar", "sau", "thousand"
            if !hasConsumedAny, let scale = scaleValue(tokens: tokens, index: idx) {
                if tok.semanticLower == "k" || tok.semanticLower == "cr" || tok.semanticLower == "so" {
                    break
                }
                totalAccumulated += scale
                hasConsumedAny = true
                containsWords = true
                containsScale = true
                lastScaleMultiplier = scale
                idx += 1
                continue
            }

            // Hindi/Marathi fused hundreds: "didshe", "donshe", "adichshe", "pachshe", "shambhar"
            if let fused = fusedHundreds[w] {
                if hasConsumedAny && currentChunk > 0 { break }
                if let last = lastScaleMultiplier, last <= hundred { break }
                currentChunk += fused
                hasConsumedAny = true
                containsWords = true
                containsScale = true
                lastScaleMultiplier = hundred
                idx += 1
                continue
            }

            // Two-word Marathi hundreds: "don she", "pach she", "adich she", "did she"
            if idx + 1 < count,
               !hasClauseBreakBetween(tok, tokens[idx + 1]),
               tokens[idx + 1].semanticLower == "she",
               isValidMarathiSheSequence(tokens: tokens, unitIndex: idx) {
                if let base = fractionStandaloneMultipliers[w] ?? unitValues[w] {
                    currentChunk += base * hundred
                    hasConsumedAny = true
                    containsWords = true
                    containsScale = true
                    lastScaleMultiplier = hundred
                    idx += 2
                    continue
                }
            }

            // Fractional prefix modifiers: "sadhe", "sade", "sawa", "sava", "paune", "pavne"
            if let delta = prefixModifiers[w] {
                guard idx + 1 < count && !hasClauseBreakBetween(tok, tokens[idx + 1]) else { break }
                let nextW = tokens[idx + 1].semanticLower
                if let directScale = scaleValue(tokens: tokens, index: idx + 1) {
                    // e.g. "sawa sau" (1.25*100 = 125), "paune sau" (0.75*100 = 75)
                    let base = Decimal(1) + delta
                    totalAccumulated += base * directScale
                    hasConsumedAny = true
                    containsWords = true
                    containsScale = true
                    lastScaleMultiplier = directScale
                    idx += 2
                    continue
                } else if let nextUnit = fractionStandaloneMultipliers[nextW] ?? unitValues[nextW] {
                    let combined = nextUnit + delta
                    if idx + 2 < count && !hasClauseBreakBetween(tokens[idx + 1], tokens[idx + 2]),
                       let afterScale = scaleValue(tokens: tokens, index: idx + 2) {
                        totalAccumulated += combined * afterScale
                        hasConsumedAny = true
                        containsWords = true
                        containsScale = true
                        lastScaleMultiplier = afterScale
                        idx += 3
                        continue
                    }
                    // Without scale (e.g. "sadhe teen" = 3.5 — unusual for INR without sau/hazaar, handle accurately)
                    currentChunk += combined
                    hasConsumedAny = true
                    containsWords = true
                    idx += 2
                    continue
                }
                break
            }

            // Standalone 1.5 / 2.5 multipliers: "dedh", "dhai", "adich", "did" (requires trailing scale word)
            if let mult = fractionStandaloneMultipliers[w] {
                if hasConsumedAny && currentChunk > 0 { break }
                guard idx + 1 < count,
                      !hasClauseBreakBetween(tok, tokens[idx + 1]),
                      let scale = scaleValue(tokens: tokens, index: idx + 1) else {
                    break
                }
                totalAccumulated += mult * scale
                currentChunk = 0
                hasConsumedAny = true
                containsWords = true
                containsScale = true
                lastScaleMultiplier = scale
                idx += 2
                continue
            }

            // Two-word "ek"/"do" + "so" ("do so rupaye")
            if hasConsumedAny, let scale = scaleValue(tokens: tokens, index: idx) {
                if scale == hundred {
                    if currentChunk == 0 || currentChunk >= 100 { break }
                    totalAccumulated += currentChunk * hundred
                    currentChunk = 0
                    containsWords = true
                    containsScale = true
                    lastScaleMultiplier = hundred
                    idx += 1
                    continue
                } else {
                    // thousand, lakh, crore: scale all pending chunk (and any smaller prior hundreds like "one thousand..." vs "two lakh...")
                    let factor = currentChunk > 0 ? currentChunk : Decimal(1)
                    if currentChunk == 0 && totalAccumulated == 0 {
                        totalAccumulated += scale
                    } else if currentChunk == 0 && totalAccumulated > 0 && lastScaleMultiplier ?? crore < scale {
                        // Rare like "two hundred thousand" -> 200 * 1000
                        totalAccumulated = totalAccumulated * scale
                    } else {
                        totalAccumulated += factor * scale
                        currentChunk = 0
                    }
                    hasConsumedAny = true
                    containsWords = true
                    containsScale = true
                    lastScaleMultiplier = scale
                    idx += 1
                    continue
                }
            }

            // Colloquial shortcut: single digit (1...9) + round tens (10..90) or teen ("two fifty", "three fifty")
            if !hasConsumedAny || (totalAccumulated >= thousand && currentChunk == 0),
               let leadUnit = unitValues[w], leadUnit >= 1 && leadUnit <= 9,
               idx + 1 < count, !hasClauseBreakBetween(tok, tokens[idx + 1]) {
                let nextW = tokens[idx + 1].semanticLower
                if let nextTens = tensValues[nextW], nextTens >= 20 && nextTens <= 90 {
                    // Wait! Only merge `"two fifty"` if NOT followed immediately by `"thousand"` / `"lakh"` / `"crore"`
                    // e.g., `"twenty five thousand"` is 25*1000, not collinear shortcut;
                    // What about `"two fifty thousand"`? Still avoid misinterpreting.
                    let afterNextIdx = idx + 2
                    let nextIsLargeScale = afterNextIdx < count && scaleValue(tokens: tokens, index: afterNextIdx).map { $0 >= thousand } ?? false
                    if !nextIsLargeScale {
                        let colloquialAmount = leadUnit * hundred + nextTens
                        let decimalInterpretation = Decimal(
                            string: "\(DecimalAmountParser.editableString(from: leadUnit)).\(DecimalAmountParser.editableString(from: nextTens))",
                            locale: posixLocale
                        )
                        currentChunk += colloquialAmount
                        hasConsumedAny = true
                        containsWords = true
                        isAmbiguous = true
                        uncertaintyReason = "Interpreted \"\(tok.raw) \(tokens[idx + 1].raw)\" as ₹\(DecimalAmountParser.editableString(from: colloquialAmount)) — confirm amount."
                        if let decimalInterpretation {
                            alternatives = [colloquialAmount, decimalInterpretation]
                        } else {
                            alternatives = [colloquialAmount]
                        }
                        idx += 2
                        continue
                    }
                }
            }

            // Tens word ("twenty", "fifty", "pachaas", "pannas")
            if let tv = tensValues[w] {
                // Only add if currentChunk < 100 and has no tens yet
                let currentInt = NSDecimalNumber(decimal: currentChunk).intValue
                if currentChunk > 0 && currentInt % 100 != 0 {
                    break
                }
                currentChunk += tv
                hasConsumedAny = true
                containsWords = true
                idx += 1
                continue
            }

            // Unit / teen word ("one".."nineteen", "das", "pachees", etc.)
            if let uv = unitValues[w] {
                if currentChunk == 0 {
                    currentChunk = uv
                    hasConsumedAny = true
                    containsWords = true
                    idx += 1
                    continue
                }
                let currentInt = NSDecimalNumber(decimal: currentChunk).intValue
                // Allow tens (20,30..90) + 1..9 (e.g., "twenty five")
                if (currentInt % 10 == 0 && currentInt >= 20 && currentInt <= 90) && uv >= 1 && uv <= 9 {
                    currentChunk += uv
                    hasConsumedAny = true
                    containsWords = true
                    idx += 1
                    continue
                }
                break
            }

            // Numeric literal inside mixed multi-part scale expression (e.g. "2 thousand 500")
            if tok.isNumericLiteral, let numVal = tok.numericDecimal, hasConsumedAny {
                if lastScaleMultiplier != nil && currentChunk == 0 {
                    // e.g., "one lakh 20 thousand" or "2 thousand 500"
                    currentChunk = numVal
                    hasConsumedAny = true
                    idx += 1
                    if idx < count && !breakBefore(idx), let sc = scaleValue(tokens: tokens, index: idx) {
                        totalAccumulated += currentChunk * sc
                        currentChunk = 0
                        containsScale = true
                        lastScaleMultiplier = sc
                        idx += 1
                    }
                    continue
                }
                break
            }

            break
        }

        guard hasConsumedAny else { return nil }
        let combinedValue = totalAccumulated + currentChunk
        return CoreNumberMatch(
            nextIndex: idx,
            value: combinedValue,
            decimalStringOverride: decimalStringOverride,
            isAmbiguous: isAmbiguous,
            uncertaintyReason: uncertaintyReason,
            alternatives: alternatives,
            containsSpokenWords: containsWords,
            containsScaleWord: containsScale,
            isSingleNumericLiteral: isSingleNumericLiteral
        )
    }

    // MARK: - Contextual Guard Helpers

    private static func isCurrencyWord(_ token: Token) -> Bool {
        currencyTokens.contains(token.semanticLower)
    }

    private static func hasClauseBreakBetween(_ lhs: Token, _ rhs: Token) -> Bool {
        let sep = rhs.separatorSincePrev
        return sep.contains("\n") || sep.contains(";") || sep.contains(",") || sep.contains(".") || sep.contains("?") || sep.contains("!")
    }

    private static func scaleValue(tokens: [Token], index: Int) -> Decimal? {
        guard index < tokens.count else { return nil }
        let w = tokens[index].semanticLower
        if w == "so" {
            // Only accept Hinglish typo "so" for "sau" when preceded by small Hindi unit and followed by currency/spend postposition.
            guard index > 0, let prevU = unitValues[tokens[index - 1].semanticLower] ?? fractionStandaloneMultipliers[tokens[index - 1].semanticLower],
                  prevU >= 1 && prevU <= 9,
                  index + 1 < tokens.count,
                  currencyTokens.contains(tokens[index + 1].semanticLower)
                    || paiseTokens.contains(tokens[index + 1].semanticLower)
                    || ["ke", "pe", "var", "ka", "sathi", "kharch", "diye", "dile"].contains(tokens[index + 1].semanticLower) else {
                return nil
            }
            return hundred
        }
        return scales[w]
    }

    private static func isValidMarathiSheSequence(tokens: [Token], unitIndex: Int) -> Bool {
        guard unitIndex + 1 < tokens.count else { return false }
        let unitWord = tokens[unitIndex].semanticLower
        guard indicSafeHundredFirstTokens.contains(unitWord) else { return false }

        // Prevent misreading English questions like "Did she pay 500?"
        if unitWord == "did" {
            let afterIdx = unitIndex + 2
            if afterIdx < tokens.count {
                let nextWord = tokens[afterIdx].semanticLower
                if englishVerbsAfterShe.contains(nextWord) {
                    return false
                }
            }
        }
        return true
    }

    private static func isFollowedDirectlyByPaise(tokens: [Token], from index: Int) -> Bool {
        var i = index
        while i < tokens.count && i < index + 4 {
            let w = tokens[i].semanticLower
            if paiseTokens.contains(w) { return true }
            if unitValues[w] != nil || tensValues[w] != nil || tokens[i].isNumericLiteral {
                i += 1
                continue
            }
            break
        }
        return false
    }

    private static func peekFirstSmallMagnitude(tokens: [Token], index: Int) -> Decimal? {
        guard index < tokens.count else { return nil }
        let w = tokens[index].semanticLower
        if let u = unitValues[w] { return u }
        if let t = tensValues[w] { return t }
        if tokens[index].isNumericLiteral { return tokens[index].numericDecimal }
        return nil
    }

    private static func containsAdjacentForeignCurrency(
        tokens: [Token],
        startIndex: Int,
        endIndex: Int,
        originalText: String
    ) -> Bool {
        let foreignWords: Set<String> = ["usd", "dollar", "dollars", "eur", "euro", "euros", "gbp", "pound", "pounds", "aed", "dirham", "dirhams", "sgd", "aud", "cad", "jpy", "yen"]
        if startIndex > 0 {
            let prev = tokens[startIndex - 1]
            if foreignWords.contains(prev.semanticLower) { return true }
        }
        let ns = originalText as NSString
        let sepBefore = tokens[startIndex].separatorSincePrev
        if sepBefore.contains("$") || sepBefore.contains("€") || sepBefore.contains("£") {
            return true
        }
        let firstLoc = tokens[startIndex].range.location
        if firstLoc > 0 {
            let ch = ns.substring(with: NSRange(location: firstLoc - 1, length: 1))
            if ch == "$" || ch == "€" || ch == "£" { return true }
        }
        if endIndex < tokens.count {
            let next = tokens[endIndex]
            if !hasClauseBreakBetween(tokens[endIndex - 1], next), foreignWords.contains(next.semanticLower) {
                return true
            }
        }
        return false
    }

    private static func shouldIgnoreNonMonetaryExpression(
        tokens: [Token],
        startIndex: Int,
        endIndex: Int,
        coreHadWords: Bool,
        isPureNumericLiteralOnly: Bool,
        hasCurrencyMarker: Bool,
        originalText: String
    ) -> Bool {
        let firstTok = tokens[startIndex]
        let lastTok = tokens[endIndex - 1]

        // 1. Alphanumeric ID / scientific notation glued to digits (e.g., "1e5", "A120", "TXN884")
        let ns = originalText as NSString
        if isPureNumericLiteralOnly {
            if firstTok.range.location > 0 {
                let prevChar = ns.substring(with: NSRange(location: firstTok.range.location - 1, length: 1))
                if let scalar = prevChar.unicodeScalars.first, CharacterSet.letters.contains(scalar) {
                    return true
                }
            }
            let afterPos = lastTok.range.location + lastTok.range.length
            if afterPos < ns.length {
                let afterChar = ns.substring(with: NSRange(location: afterPos, length: 1))
                if let scalar = afterChar.unicodeScalars.first, CharacterSet.letters.contains(scalar) {
                    return true
                }
            }
        }

        // 2. Phone / reference IDs (10-13+ contiguous digits or preceded by invoice/ref/txn/order no)
        let digitsOnly = firstTok.raw.filter(\.isNumber)
        if isPureNumericLiteralOnly && digitsOnly.count >= 10 {
            return true
        }
        if startIndex > 0 && !hasCurrencyMarker {
            let prevLower = tokens[startIndex - 1].semanticLower
            if ["invoice", "inv", "ref", "reference", "txn", "tx", "order", "id", "otp", "pin", "code", "number", "no"].contains(prevLower) {
                return true
            }
        }

        // 3. Date or time expressions not already excluded
        if !hasCurrencyMarker && isPureNumericLiteralOnly {
            let afterPos = lastTok.range.location + lastTok.range.length
            if afterPos < ns.length {
                let tail = ns.substring(from: afterPos)
                if tail.hasPrefix(":") || tail.hasPrefix("/") {
                    return true
                }
            }
            if firstTok.range.location > 0 {
                let head = ns.substring(to: firstTok.range.location)
                if head.hasSuffix(":") || head.hasSuffix("/") {
                    return true
                }
            }
        }
        if !hasCurrencyMarker && endIndex < tokens.count && !hasClauseBreakBetween(lastTok, tokens[endIndex]) {
            let nextLower = tokens[endIndex].semanticLower
            if (nextLower == "p" || nextLower == "a"),
               endIndex + 1 < tokens.count,
               tokens[endIndex + 1].semanticLower == "m" {
                return true
            }
            let timeOrDateNext: Set<String> = [
                "am", "pm", "oclock", "o", "days", "day", "weeks", "week", "months", "month", "years", "year",
                "january", "jan", "february", "feb", "march", "mar", "april", "apr", "may",
                "june", "jun", "july", "jul", "august", "aug", "september", "sep", "sept",
                "october", "oct", "november", "nov", "december", "dec", "din"
            ]
            if timeOrDateNext.contains(nextLower) {
                return true
            }
        }
        if !hasCurrencyMarker && startIndex > 0 && !hasClauseBreakBetween(tokens[startIndex - 1], firstTok) {
            let prevLower = tokens[startIndex - 1].semanticLower
            if ["at", "on", "december", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "last", "next"].contains(prevLower) {
                // Only skip if followed by am/pm/time punctuation or if prevLower is a month name or "at" (and not "at tea")
                let months: Set<String> = ["january", "jan", "february", "feb", "march", "mar", "april", "apr", "may", "june", "jun", "july", "jul", "august", "aug", "september", "sep", "sept", "october", "oct", "november", "nov", "december", "dec"]
                if months.contains(prevLower) { return true }
                if prevLower == "at" && tokens[startIndex].range.location + tokens[startIndex].range.length < ns.length {
                    let tail = ns.substring(from: tokens[startIndex].range.location + tokens[startIndex].range.length)
                    if tail.hasPrefix(":") { return true }
                }
            }
        }

        // 4. Item quantities (e.g., "two coffees", "2 cups of tea", "5 samosas")
        // Note: Only check what immediately FOLLOWS the number without currency marker!
        // ("Tea twenty" has Tea BEFORE twenty, so Tea 20 is valid INR 20; "two coffees" has coffees AFTER two -> ignored.)
        if !hasCurrencyMarker && endIndex < tokens.count && !hasClauseBreakBetween(lastTok, tokens[endIndex]) {
            var nextWord = tokens[endIndex].semanticLower
            if nextWord == "of" && endIndex + 1 < tokens.count && !hasClauseBreakBetween(tokens[endIndex], tokens[endIndex + 1]) {
                nextWord = tokens[endIndex + 1].semanticLower
            }
            if TransactionLanguageLexicon.countableItemNouns.contains(nextWord) {
                return true
            }
        }

        return false
    }

    private static func hasAmountPrepositionBefore(startIndex: Int, tokens: [Token]) -> Bool {
        guard startIndex > 0 else { return false }
        let prev = tokens[startIndex - 1].semanticLower
        return ["for", "spent", "paid", "of", "received", "earned", "borrowed", "lent", "pe", "var", "liye", "sathi"].contains(prev)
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
