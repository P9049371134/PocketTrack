//
//  ReceiptParser.swift
//  PocketTrack
//
//  Pure, offline, deterministic financial parser for Indian physical receipts,
//  bills, and UPI payment screenshots. Uses `Decimal` exclusively for amounts.
//

import CoreGraphics
import Foundation

/// Parses Vision OCR text/bounding-box observations into structured financial candidates
/// without ever auto-saving or inventing missing fields.
nonisolated enum ReceiptParser {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let indianLocale = Locale(identifier: "en_IN")

    private struct LineEntry {
        let index: Int
        let text: String
        let lowercased: String
        let boundingBox: CGRect?
    }

    // MARK: - Public API

    static func parse(
        ocrOutput: OCRRecognitionOutput,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> ReceiptParseResult {
        let visualLineTexts = ocrOutput.observations.isEmpty
            ? splitLines(ocrOutput.fullText)
            : reconstructVisualLines(from: ocrOutput.observations)

        return parse(
            lines: visualLineTexts,
            observations: ocrOutput.observations,
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    /// Pure text-based entry point used by both OCR pipeline and deterministic unit tests.
    static func parse(
        text: String,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> ReceiptParseResult {
        parse(
            lines: splitLines(text),
            observations: [],
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    /// Groups same-row Vision bounding boxes (e.g. left label + right-aligned price) into logical lines.
    static func reconstructVisualLines(from observations: [OCRTextObservation]) -> [String] {
        guard !observations.isEmpty else { return [] }

        let sorted = observations.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.008 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        var rows: [[OCRTextObservation]] = []
        for obs in sorted {
            if let lastRowIndex = rows.indices.last,
               let anchor = rows[lastRowIndex].first {
                let tolerance = max(0.015, min(anchor.boundingBox.height, obs.boundingBox.height) * 0.65)
                if abs(anchor.boundingBox.midY - obs.boundingBox.midY) <= tolerance {
                    rows[lastRowIndex].append(obs)
                    continue
                }
            }
            rows.append([obs])
        }

        return rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .map(\.text)
                .joined(separator: "  ")
        }
    }

    // MARK: - Core Parsing Pipeline

    private static func parse(
        lines rawLines: [String],
        observations: [OCRTextObservation],
        referenceDate: Date,
        calendar: Calendar
    ) -> ReceiptParseResult {
        let entries: [LineEntry] = rawLines.enumerated().compactMap { index, raw in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return LineEntry(
                index: index,
                text: cleaned,
                lowercased: cleaned.lowercased(),
                boundingBox: nil
            )
        }

        var warnings: [String] = []

        // 1. UPI Screenshot & Payment Status
        let upiBrand = detectUPIAppBrand(in: entries)
        let paymentStatus = detectPaymentStatus(in: entries, hasUPIBrand: upiBrand != nil)
        let isUPIScreenshot = upiBrand != nil
            || paymentStatus == .upiSuccess
            || entries.contains { containsWholePhrase($0.lowercased, "paid to") && (containsKeyword($0.lowercased, "upi") || containsKeyword($0.lowercased, "transaction id")) }

        switch paymentStatus {
        case .failed:
            warnings.append("This payment appears to have failed or been declined. Do not record it as a completed expense unless you confirm it succeeded.")
        case .pending:
            warnings.append("This payment appears pending or processing. Confirm it actually settled before saving an expense.")
        case .refund:
            warnings.append("This screen appears to be a refund, not a new expense.")
        case .incomingReceived:
            warnings.append("This screen appears to show money received. Phase 2 creates expense drafts only; use Income or Friends for incoming money.")
        case .normal, .upiSuccess:
            break
        }

        // 2. Payment Method
        let paymentIndicator = detectPaymentIndicator(in: entries, isUPIScreenshot: isUPIScreenshot, paymentStatus: paymentStatus)
        if case .unsupported(let label, _) = paymentIndicator {
            warnings.append("\(label) was detected, which PocketTrack does not support yet. Choose UPI or Cash manually, or cancel.")
        }

        // 3. Invoice / Receipt Number (review metadata only, never saved as amount)
        let invoiceNumber = extractInvoiceNumber(from: entries)

        // 4. Amounts
        let amountExtraction = extractAmounts(from: entries, isUPIScreenshot: isUPIScreenshot)
        warnings.append(contentsOf: amountExtraction.warnings)

        // 5. Merchant
        let merchant = extractMerchant(
            from: entries,
            observations: observations,
            isUPIScreenshot: isUPIScreenshot,
            upiAppBrand: upiBrand
        )

        // 6. Date & Time
        let dateExtraction = extractDates(from: entries, referenceDate: referenceDate, calendar: calendar)
        warnings.append(contentsOf: dateExtraction.warnings)

        return ReceiptParseResult(
            amount: amountExtraction.field,
            amountCandidates: amountExtraction.candidates,
            merchant: merchant,
            date: dateExtraction.field,
            hasExplicitTime: dateExtraction.hasExplicitTime,
            dateCandidates: dateExtraction.candidates,
            paymentIndicator: paymentIndicator,
            paymentStatus: paymentStatus,
            isUPIScreenshot: isUPIScreenshot,
            upiAppBrand: upiBrand,
            invoiceNumber: invoiceNumber,
            warnings: deduplicateStrings(warnings)
        )
    }

    // MARK: - UPI Brand & Payment Status

    private static let upiAppBrands: [(needle: String, display: String)] = [
        ("google pay", "Google Pay"),
        ("gpay", "Google Pay"),
        ("phonepe", "PhonePe"),
        ("paytm", "Paytm"),
        ("bhim", "BHIM"),
        ("amazon pay", "Amazon Pay"),
        ("cred pay", "CRED"),
        ("payzapp", "PayZapp"),
        ("imobile", "iMobile"),
        ("yono", "YONO")
    ]

    private static func detectUPIAppBrand(in entries: [LineEntry]) -> String? {
        for entry in entries {
            for brand in upiAppBrands {
                if containsWholePhrase(entry.lowercased, brand.needle) {
                    return brand.display
                }
            }
        }
        return nil
    }

    private static func detectPaymentStatus(in entries: [LineEntry], hasUPIBrand: Bool) -> ReceiptPaymentStatus {
        let joined = entries.map(\.lowercased).joined(separator: "\n")

        let failedPhrases = ["payment failed", "transaction failed", "pay failed", "failed", "declined", "unsuccessful", "not completed"]
        if failedPhrases.contains(where: { containsWholePhrase(joined, $0) }) {
            return .failed
        }

        let pendingPhrases = ["payment pending", "transaction pending", "pending", "processing", "awaiting confirmation", "in progress"]
        if pendingPhrases.contains(where: { containsWholePhrase(joined, $0) }) {
            return .pending
        }

        let refundPhrases = ["refund", "refunded", "reversal", "reversed"]
        if refundPhrases.contains(where: { containsWholePhrase(joined, $0) }) {
            return .refund
        }

        let incomingPhrases = ["money received", "payment received", "received from", "credited to your", "you received", "sent you"]
        if incomingPhrases.contains(where: { containsWholePhrase(joined, $0) }) {
            return .incomingReceived
        }

        let successPhrases = ["payment successful", "paid successfully", "transaction successful", "completed", "paid to"]
        if (hasUPIBrand || containsWholePhrase(joined, "upi")) && successPhrases.contains(where: { containsWholePhrase(joined, $0) }) {
            return .upiSuccess
        }

        return .normal
    }

    // MARK: - Payment Method Extraction

    private static func detectPaymentIndicator(
        in entries: [LineEntry],
        isUPIScreenshot: Bool,
        paymentStatus: ReceiptPaymentStatus
    ) -> DetectedPaymentIndicator {
        let unsupportedPatterns: [(phrase: String, label: String)] = [
            ("credit card", "Credit Card"),
            ("debit card", "Debit Card"),
            ("rupay card", "RuPay Card"),
            ("mastercard", "Card"),
            ("visa", "Card"),
            ("amex", "Card"),
            ("card payment", "Card"),
            ("paid by card", "Card"),
            ("paid via card", "Card"),
            ("net banking", "Net Banking"),
            ("netbanking", "Net Banking"),
            ("cheque", "Cheque"),
            ("meal card", "Meal Card"),
            ("sodexo", "Meal Card")
        ]

        // Look for explicit payment lines first
        let paymentLineKeywords = ["payment", "mode", "paid via", "paid by", "method", "tender"]

        for entry in entries.sorted(by: { linePriority($0, keywords: paymentLineKeywords) > linePriority($1, keywords: paymentLineKeywords) }) {
            let low = entry.lowercased

            // Check explicit UPI
            if containsWholePhrase(low, "upi")
                || containsWholePhrase(low, "paid via upi")
                || containsWholePhrase(low, "upi payment")
                || containsWholePhrase(low, "upi transaction") {
                return .supported(.upi, sourceText: entry.text)
            }

            // Check unsupported cards/netbanking/cheque (avoid matching "card" inside "discard" or "vcard")
            for pattern in unsupportedPatterns where containsWholePhrase(low, pattern.phrase) {
                return .unsupported(label: pattern.label, sourceText: entry.text)
            }
            if containsWholePhrase(low, "card"),
               paymentLineKeywords.contains(where: { containsWholePhrase(low, $0) }) {
                return .unsupported(label: "Card", sourceText: entry.text)
            }

            // Check explicit Cash (avoid matching "cashback" or "cashier")
            if containsWholePhrase(low, "paid in cash")
                || containsWholePhrase(low, "cash payment")
                || containsWholePhrase(low, "cash received")
                || containsWholePhrase(low, "cash tendered")
                || containsWholePhrase(low, "by cash")
                || (containsWholePhrase(low, "cash") && paymentLineKeywords.contains(where: { containsWholePhrase(low, $0) })) {
                return .supported(.cash, sourceText: entry.text)
            }
        }

        if isUPIScreenshot || paymentStatus == .upiSuccess {
            return .supported(.upi, sourceText: "UPI payment confirmation")
        }

        return .unknown
    }

    private static func linePriority(_ entry: LineEntry, keywords: [String]) -> Int {
        keywords.contains(where: { containsWholePhrase(entry.lowercased, $0) }) ? 1 : 0
    }

    // MARK: - Amount Extraction

    private struct AmountExtractionOutput {
        let field: ExtractedField<Decimal>
        let candidates: [AmountCandidate]
        let warnings: [String]
    }

    private struct LineAmountMatch {
        let amount: Decimal
        let hasCurrencyMarker: Bool
        let hasDecimalPoint: Bool
        let rawToken: String
    }

    private static func extractAmounts(from entries: [LineEntry], isUPIScreenshot: Bool) -> AmountExtractionOutput {
        var candidates: [AmountCandidate] = []
        var subtotalValue: Decimal?
        var taxSum: Decimal = .zero
        var discountValue: Decimal = .zero
        var cashReceivedValue: Decimal?
        var changeValue: Decimal?

        for entry in entries {
            let low = entry.lowercased

            // Never extract numbers from reference, ID, phone, or balance-metadata lines
            if isNonAmountMetadataLine(low) {
                continue
            }

            let numbers = extractCurrencyCandidates(in: entry.text)
            guard !numbers.isEmpty else { continue }

            // Track supporting lines for arithmetic consistency verification
            if containsWholePhrase(low, "subtotal") || containsWholePhrase(low, "sub total") || containsWholePhrase(low, "sub-total") || containsWholePhrase(low, "item total") {
                subtotalValue = numbers.last?.amount
                continue
            }
            if containsWholePhrase(low, "cgst") || containsWholePhrase(low, "sgst") || containsWholePhrase(low, "igst") || containsWholePhrase(low, "gst") || containsWholePhrase(low, "vat") || containsWholePhrase(low, "cess"),
               !containsWholePhrase(low, "grand total"),
               !containsWholePhrase(low, "total incl") {
                if let last = numbers.last {
                    taxSum += last.amount
                }
                continue
            }
            if containsWholePhrase(low, "discount") || containsWholePhrase(low, "you saved") || containsWholePhrase(low, "savings") || containsWholePhrase(low, "coupon") {
                if let last = numbers.last {
                    discountValue += last.amount
                }
                continue
            }
            if containsWholePhrase(low, "cash received") || containsWholePhrase(low, "cash tendered") || containsWholePhrase(low, "amount tendered") || containsWholePhrase(low, "tendered") {
                cashReceivedValue = numbers.last?.amount
                continue
            }
            if containsWholePhrase(low, "change") || containsWholePhrase(low, "balance returned") || containsWholePhrase(low, "change due") {
                changeValue = numbers.last?.amount
                continue
            }
            if containsWholePhrase(low, "delivery") || containsWholePhrase(low, "packaging") || containsWholePhrase(low, "convenience fee") || containsWholePhrase(low, "platform fee") {
                continue
            }

            // Score plausible total candidates
            guard let chosenMatch = numbers.last else { continue }
            let (baseScore, matchedLabel) = scoreAmountLine(
                low,
                match: chosenMatch,
                lineIndex: entry.index,
                totalLines: entries.count,
                isUPIScreenshot: isUPIScreenshot
            )

            guard baseScore > 0 else { continue }

            let reliability: ExtractionReliability = baseScore >= 95 ? .high : (baseScore >= 60 ? .medium : .low)
            candidates.append(
                AmountCandidate(
                    amount: chosenMatch.amount,
                    label: matchedLabel,
                    sourceLine: entry.text,
                    score: baseScore,
                    reliability: reliability
                )
            )
        }

        // Apply arithmetic consistency bonus if subtotal/tax/discount or tendered/change validates a candidate
        let arithmeticExpectedFromSubtotal: Decimal? = subtotalValue.map { sub in
            let computed = sub + taxSum - discountValue
            return computed > .zero ? computed : sub
        }
        let arithmeticExpectedFromCash: Decimal? = {
            guard let cash = cashReceivedValue, let change = changeValue, cash > change else { return nil }
            return cash - change
        }()

        candidates = candidates.map { candidate in
            var boostedScore = candidate.score
            var reliability = candidate.reliability

            if let expected = arithmeticExpectedFromSubtotal, absDecimal(candidate.amount - expected) <= Decimal(1) {
                boostedScore += 35
                reliability = .high
            }
            if let expected = arithmeticExpectedFromCash, absDecimal(candidate.amount - expected) <= Decimal(1) {
                boostedScore += 35
                reliability = .high
            }

            return AmountCandidate(
                id: candidate.id,
                amount: candidate.amount,
                label: candidate.label,
                sourceLine: candidate.sourceLine,
                score: boostedScore,
                reliability: reliability
            )
        }

        // Deduplicate by amount keeping highest score per distinct amount
        var bestByAmount: [Decimal: AmountCandidate] = [:]
        for candidate in candidates {
            if let existing = bestByAmount[candidate.amount] {
                if candidate.score > existing.score {
                    bestByAmount[candidate.amount] = candidate
                }
            } else {
                bestByAmount[candidate.amount] = candidate
            }
        }

        let ranked = bestByAmount.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.amount > rhs.amount
        }

        guard let top = ranked.first else {
            return AmountExtractionOutput(
                field: ExtractedField(value: nil, reliability: .missing, sourceText: nil, detail: "No total amount detected"),
                candidates: [],
                warnings: ["Could not reliably detect the total amount. Enter the amount manually."]
            )
        }

        // Detect ambiguity when two plausible distinct amounts compete closely without a decisive Grand Total
        if ranked.count >= 2 {
            let second = ranked[1]
            let isAmbiguous = (top.score - second.score < 20 && top.score < 95)
            if isAmbiguous {
                let topChoices = Array(ranked.prefix(4))
                return AmountExtractionOutput(
                    field: ExtractedField(
                        value: nil,
                        reliability: .ambiguous,
                        sourceText: top.sourceLine,
                        detail: "Multiple plausible amounts detected"
                    ),
                    candidates: topChoices,
                    warnings: ["Multiple possible totals were found. Tap the correct amount candidate or enter it manually."]
                )
            }
        }

        return AmountExtractionOutput(
            field: ExtractedField(
                value: top.amount,
                reliability: top.reliability,
                sourceText: top.sourceLine,
                detail: top.label
            ),
            candidates: Array(ranked.prefix(4)),
            warnings: []
        )
    }

    private static func isNonAmountMetadataLine(_ low: String) -> Bool {
        let excludedPrefixesAndTokens = [
            "invoice no", "invoice #", "inv no", "bill no", "receipt no", "order id", "order no",
            "txn id", "transaction id", "upi ref", "upi transaction", "utr", "rrn", "ref no", "reference",
            "gstin", "tin ", "pan ", "fssai", "hsn", "sac",
            "phone", "ph:", "mob", "tel:", "whatsapp",
            "available balance", "avail bal", "closing balance", "opening balance", "previous balance", "outstanding balance",
            "qty", "quantity", "@"
        ]
        if excludedPrefixesAndTokens.contains(where: { low.contains($0) }) {
            return true
        }
        // Skip UPI handles like merchant@okaxis unless line also starts with currency
        if low.contains("@"), !low.contains("₹"), !low.contains("rs"), !low.contains("inr") {
            return true
        }
        return false
    }

    private static func scoreAmountLine(
        _ low: String,
        match: LineAmountMatch,
        lineIndex: Int,
        totalLines: Int,
        isUPIScreenshot: Bool
    ) -> (score: Int, label: String?) {
        let highTotalLabels: [(phrase: String, label: String)] = [
            ("grand total", "Grand Total"),
            ("net payable", "Net Payable"),
            ("amount payable", "Amount Payable"),
            ("total payable", "Total Payable"),
            ("final amount", "Final Amount"),
            ("net amount", "Net Amount"),
            ("bill total", "Bill Total"),
            ("invoice total", "Invoice Total"),
            ("total paid", "Total Paid"),
            ("amount paid", "Amount Paid"),
            ("you paid", "You Paid"),
            ("total amount", "Total Amount"),
            ("transaction amount", "Transaction Amount")
        ]

        for item in highTotalLabels where containsWholePhrase(low, item.phrase) {
            return (110 + (match.hasCurrencyMarker ? 10 : 0), item.label)
        }

        if containsWholePhrase(low, "total"),
           !containsWholePhrase(low, "total qty"),
           !containsWholePhrase(low, "total items") {
            return (85 + (match.hasCurrencyMarker ? 10 : 0), "Total")
        }

        if containsWholePhrase(low, "paid") || containsWholePhrase(low, "payment") {
            return (55 + (match.hasCurrencyMarker ? 15 : 0), "Payment")
        }

        if containsWholePhrase(low, "amount") {
            return (50 + (match.hasCurrencyMarker ? 15 : 0), "Amount")
        }

        // On UPI screenshots, a standalone ₹ amount line is strongly indicative of the paid amount
        if isUPIScreenshot && match.hasCurrencyMarker {
            return (95, "UPI Amount")
        }

        // Standalone formatted currency near the bottom half of a bill
        if match.hasCurrencyMarker && match.hasDecimalPoint {
            let bottomHalfBonus = lineIndex >= totalLines / 2 ? 15 : 0
            return (30 + bottomHalfBonus, nil)
        }

        // Reject bare unlabelled integers or item lines with quantity * price formatting
        return (0, nil)
    }

    /// Extracts valid positive INR `Decimal` amounts from a single line using `DecimalAmountParser`.
    private static func extractCurrencyCandidates(in line: String) -> [LineAmountMatch] {
        // Skip date-like or time-like fragments before scanning numbers
        let sanitizedForDates = line
            .replacingOccurrences(of: #"\b\d{1,2}[/\-.]\d{1,2}[/\-.]\d{2,4}\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b\d{4}-\d{1,2}-\d{1,2}\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b\d{1,2}:\d{2}(?::\d{2})?\s*(?:am|pm)?\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\b\d+(?:\.\d+)?\s*%"#, with: " ", options: .regularExpression)

        let pattern = #"(?:(₹|rs\.?|inr)\s*)?(\d{1,3}(?:,\d{2,3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let nsLine = sanitizedForDates as NSString
        let matches = regex.matches(in: sanitizedForDates, range: NSRange(location: 0, length: nsLine.length))
        var results: [LineAmountMatch] = []

        for match in matches {
            let fullRange = match.range(at: 0)
            let numberRange = match.range(at: 2)
            guard numberRange.location != NSNotFound else { continue }

            // Reject numbers glued directly to letters or extra digits (e.g., "GST18", "INV2026", "500ml", "2kg")
            if fullRange.location > 0 {
                let prevChar = nsLine.substring(with: NSRange(location: fullRange.location - 1, length: 1))
                if prevChar.rangeOfCharacter(from: .alphanumerics) != nil {
                    continue
                }
            }
            let afterIndex = fullRange.location + fullRange.length
            if afterIndex < nsLine.length {
                let nextChar = nsLine.substring(with: NSRange(location: afterIndex, length: 1))
                if nextChar.rangeOfCharacter(from: .alphanumerics) != nil || nextChar == "." {
                    continue
                }
            }

            let rawNumber = nsLine.substring(with: numberRange)
            let hasMarker = match.range(at: 1).location != NSNotFound
            let hasDecimal = rawNumber.contains(".")

            // Reject 7+ digit bare integers without currency/decimal (likely phone/invoice/order numbers)
            let digitsOnly = rawNumber.replacingOccurrences(of: ",", with: "")
            if !hasMarker && !hasDecimal && digitsOnly.count >= 7 {
                continue
            }

            if case .success(let decimal) = DecimalAmountParser.parse(rawNumber) {
                results.append(
                    LineAmountMatch(
                        amount: decimal,
                        hasCurrencyMarker: hasMarker,
                        hasDecimalPoint: hasDecimal,
                        rawToken: nsLine.substring(with: fullRange)
                    )
                )
            }
        }

        return results
    }

    // MARK: - Merchant Extraction

    private static func extractMerchant(
        from entries: [LineEntry],
        observations: [OCRTextObservation],
        isUPIScreenshot: Bool,
        upiAppBrand: String?
    ) -> ExtractedField<String> {
        // 1. Explicit UPI recipient patterns ("Paid to Test Fuel Station", "To: Swiggy")
        let recipientRegexes = [
            #"(?i)^(?:paid\s+to|paying|to|recipient)\s*[:\-]?\s+(.+)$"#
        ]
        for entry in entries {
            for pattern in recipientRegexes {
                if let match = firstCapture(in: entry.text, pattern: pattern) {
                    let cleaned = cleanMerchantCandidate(match)
                    if isPlausibleMerchantName(cleaned, upiAppBrand: upiAppBrand) {
                        return ExtractedField(
                            value: cleaned,
                            reliability: .high,
                            sourceText: entry.text,
                            detail: "Payment recipient"
                        )
                    }
                }
            }
        }

        // If "Paid to" appears on its own line followed by the merchant name on the next line
        for idx in entries.indices where idx + 1 < entries.count {
            let low = entries[idx].lowercased
            if low == "paid to" || low == "to" || low == "paying" || low == "recipient" {
                let cleaned = cleanMerchantCandidate(entries[idx + 1].text)
                if isPlausibleMerchantName(cleaned, upiAppBrand: upiAppBrand) {
                    return ExtractedField(
                        value: cleaned,
                        reliability: .high,
                        sourceText: entries[idx + 1].text,
                        detail: "Payment recipient"
                    )
                }
            }
        }

        // 2. For physical/photo receipts, inspect header lines (top ~6 lines)
        let headerEntries = entries.prefix(min(entries.count, 7))
        var bestHeader: (text: String, score: Int, source: String)?

        for entry in headerEntries {
            let cleaned = cleanMerchantCandidate(entry.text)
            guard isPlausibleMerchantName(cleaned, upiAppBrand: upiAppBrand) else { continue }

            var score = max(10, 50 - entry.index * 8)

            // Boost larger header text using Vision bounding box height if available
            if let obs = observations.first(where: { $0.text.localizedCaseInsensitiveContains(cleaned) || cleaned.localizedCaseInsensitiveContains($0.text) }) {
                if obs.boundingBox.midY > 0.72 { score += 20 }
                if obs.boundingBox.height > 0.032 { score += 20 }
            }

            if !isUPIScreenshot {
                score += 10
            }

            if bestHeader == nil || score > bestHeader!.score {
                bestHeader = (cleaned, score, entry.text)
            }
        }

        if let bestHeader {
            return ExtractedField(
                value: bestHeader.text,
                reliability: bestHeader.score >= 60 ? .high : .medium,
                sourceText: bestHeader.source,
                detail: "Receipt header"
            )
        }

        return ExtractedField(value: nil, reliability: .missing, sourceText: nil, detail: "Merchant not identified")
    }

    private static func cleanMerchantCandidate(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip inline UPI ID or trailing parenthetical codes
        cleaned = cleaned.replacingOccurrences(of: #"\s*\([^)]*@[^)]*\)"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s+[A-Za-z0-9.\-_]+@[A-Za-z0-9.\-_]+"#, with: "", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ":-•| "))
        return String(cleaned.prefix(80))
    }

    private static func isPlausibleMerchantName(_ candidate: String, upiAppBrand: String?) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        guard trimmed.rangeOfCharacter(from: .letters) != nil else { return false }

        let low = trimmed.lowercased()

        // Exclude UPI app brand names themselves
        for brand in upiAppBrands where low == brand.needle || low == brand.display.lowercased() {
            return false
        }
        if let upiAppBrand, low == upiAppBrand.lowercased() {
            return false
        }

        // Exclude generic receipt titles & status text
        let genericHeaders = [
            "tax invoice", "retail invoice", "invoice", "receipt", "cash memo", "bill",
            "bill of supply", "welcome", "thank you", "payment successful", "payment failed",
            "payment pending", "transaction successful", "original for recipient", "customer copy",
            "merchant copy", "duplicate", "paid", "upi", "order summary", "details"
        ]
        if genericHeaders.contains(low) || genericHeaders.contains(where: { low.hasPrefix($0 + " ") && trimmed.count < 22 }) {
            return false
        }

        // Exclude GSTIN, PAN, phone, URLs, emails, and dates
        if trimmed.range(of: #"\b[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z]Z[0-9A-Z]\b"#, options: .regularExpression) != nil {
            return false
        }
        if low.contains("gstin") || low.contains("invoice no") || low.contains("bill no") || low.contains("receipt no")
            || low.contains("phone") || low.contains("tel:") || low.contains("mob:")
            || low.contains("http") || low.contains("www.") || low.contains("@") {
            return false
        }

        // Exclude pure/mostly address lines
        let addressHints = ["road", "rd,", "street", "st,", "sector", "floor", "plot no", "pin ", "pincode", "near ", "opp.", "opposite ", "cross", "main ", "nagar", "marg"]
        let digitCount = trimmed.filter(\.isNumber).count
        if digitCount >= 6 && addressHints.contains(where: { low.contains($0) }) {
            return false
        }
        if trimmed.range(of: #"\b\d{6}\b"#, options: .regularExpression) != nil { // Indian PIN code in address line
            return false
        }
        if trimmed.range(of: #"^\d{1,2}[/\-.]\d{1,2}[/\-.]\d{2,4}$"#, options: .regularExpression) != nil {
            return false
        }

        return true
    }

    // MARK: - Date & Time Extraction

    private struct DateExtractionOutput {
        let field: ExtractedField<Date>
        let hasExplicitTime: Bool
        let candidates: [DateCandidate]
        let warnings: [String]
    }

    private static func extractDates(
        from entries: [LineEntry],
        referenceDate: Date,
        calendar: Calendar
    ) -> DateExtractionOutput {
        var candidates: [(candidate: DateCandidate, score: Int)] = []
        var warnings: [String] = []

        let ignoredKeywords = ["exp", "expiry", "expires", "mfg", "manufactured", "valid thru", "valid till", "valid upto", "membership", "due date", "previous"]
        let priorityKeywords = ["invoice date", "bill date", "payment date", "transaction date", "txn date", "paid on", "date"]

        for entry in entries {
            let low = entry.lowercased
            if ignoredKeywords.contains(where: { containsWholePhrase(low, $0) }) {
                continue
            }

            let timeComponents = extractTimeComponents(from: entry.text)
            let lineDates = extractDateMatches(from: entry.text, time: timeComponents, calendar: calendar)
            guard !lineDates.isEmpty else { continue }

            let linePriorityBonus = priorityKeywords.contains(where: { containsWholePhrase(low, $0) }) ? 40 : 0

            for parsed in lineDates {
                let isFuture = parsed.date > (calendar.date(byAdding: .day, value: 1, to: referenceDate) ?? referenceDate)
                let futurePenalty = isFuture ? -30 : 0
                let score = 50 + linePriorityBonus + (parsed.hasExplicitTime ? 10 : 0) + futurePenalty

                let candidate = DateCandidate(
                    date: parsed.date,
                    hasExplicitTime: parsed.hasExplicitTime,
                    sourceText: parsed.sourceText,
                    isAmbiguous: parsed.isAmbiguous,
                    isFutureDate: isFuture
                )
                candidates.append((candidate, score))
            }
        }

        // Also inspect adjacent line time if date was on one line and time on next
        let ranked = candidates.sorted { $0.score > $1.score }
        guard let best = ranked.first?.candidate else {
            return DateExtractionOutput(
                field: ExtractedField(value: nil, reliability: .missing, sourceText: nil, detail: "No receipt date detected"),
                hasExplicitTime: false,
                candidates: [],
                warnings: []
            )
        }

        // If best date had no explicit time, look for a standalone time on any line
        var resolvedDate = best.date
        var resolvedHasTime = best.hasExplicitTime
        if !resolvedHasTime {
            for entry in entries {
                if let time = extractTimeComponents(from: entry.text),
                   let combined = combine(date: resolvedDate, time: time, calendar: calendar) {
                    resolvedDate = combined
                    resolvedHasTime = true
                    break
                }
            }
        }

        if best.isFutureDate {
            warnings.append("Detected receipt date is in the future. Verify the transaction date before saving.")
        }
        if best.isAmbiguous {
            warnings.append("Date \"\(best.sourceText)\" was interpreted using DD/MM order. Please verify the day and month.")
        }

        let reliability: ExtractionReliability = (best.isAmbiguous || best.isFutureDate) ? .medium : .high
        let finalCandidate = DateCandidate(
            id: best.id,
            date: resolvedDate,
            hasExplicitTime: resolvedHasTime,
            sourceText: best.sourceText,
            isAmbiguous: best.isAmbiguous,
            isFutureDate: best.isFutureDate
        )

        var allCandidates = [finalCandidate]
        for extra in ranked.dropFirst().map(\.candidate) where !allCandidates.contains(where: { calendar.isDate($0.date, inSameDayAs: extra.date) }) {
            allCandidates.append(extra)
        }

        return DateExtractionOutput(
            field: ExtractedField(value: resolvedDate, reliability: reliability, sourceText: best.sourceText),
            hasExplicitTime: resolvedHasTime,
            candidates: Array(allCandidates.prefix(3)),
            warnings: warnings
        )
    }

    private struct RawDateMatch {
        let date: Date
        let hasExplicitTime: Bool
        let sourceText: String
        let isAmbiguous: Bool
    }

    private static func extractDateMatches(
        from line: String,
        time: (hour: Int, minute: Int)?,
        calendar: Calendar
    ) -> [RawDateMatch] {
        var matches: [RawDateMatch] = []

        // 1. Numeric dd/MM/yyyy, dd-MM-yyyy, dd.MM.yyyy, dd/MM/yy
        let numericPattern = #"\b(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2,4})\b"#
        if let regex = try? NSRegularExpression(pattern: numericPattern) {
            let ns = line as NSString
            for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard let day = Int(ns.substring(with: match.range(at: 1))),
                      let month = Int(ns.substring(with: match.range(at: 2))),
                      var year = Int(ns.substring(with: match.range(at: 3))) else {
                    continue
                }
                if year < 100 { year += 2000 }
                guard (2000...2100).contains(year) else { continue }

                if let date = makeValidatedDate(year: year, month: month, day: day, time: time, calendar: calendar) {
                    let ambiguous = day <= 12 && month <= 12 && day != month
                    matches.append(
                        RawDateMatch(
                            date: date,
                            hasExplicitTime: time != nil,
                            sourceText: ns.substring(with: match.range(at: 0)),
                            isAmbiguous: ambiguous
                        )
                    )
                }
            }
        }

        // 2. ISO yyyy-MM-dd
        let isoPattern = #"\b(\d{4})-(\d{1,2})-(\d{1,2})\b"#
        if let regex = try? NSRegularExpression(pattern: isoPattern) {
            let ns = line as NSString
            for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard let year = Int(ns.substring(with: match.range(at: 1))),
                      let month = Int(ns.substring(with: match.range(at: 2))),
                      let day = Int(ns.substring(with: match.range(at: 3))),
                      (2000...2100).contains(year),
                      let date = makeValidatedDate(year: year, month: month, day: day, time: time, calendar: calendar) else {
                    continue
                }
                matches.append(
                    RawDateMatch(
                        date: date,
                        hasExplicitTime: time != nil,
                        sourceText: ns.substring(with: match.range(at: 0)),
                        isAmbiguous: false
                    )
                )
            }
        }

        // 3. Textual month: 09 Dec 2026 / 9 December 2026 / 09 Dec, 2026
        let monthPattern = #"\b(\d{1,2})\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t|tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?),?\s+(\d{4})\b"#
        if let regex = try? NSRegularExpression(pattern: monthPattern, options: [.caseInsensitive]) {
            let ns = line as NSString
            for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let rawSnippet = ns.substring(with: match.range(at: 0))
                let normalizedSnippet = rawSnippet.replacingOccurrences(of: ",", with: "")
                if let parsedDay = parseTextualDate(normalizedSnippet, calendar: calendar) {
                    let finalDate = time.flatMap { combine(date: parsedDay, time: $0, calendar: calendar) } ?? parsedDay
                    matches.append(
                        RawDateMatch(
                            date: finalDate,
                            hasExplicitTime: time != nil,
                            sourceText: rawSnippet,
                            isAmbiguous: false
                        )
                    )
                }
            }
        }

        return matches
    }

    private static func parseTextualDate(_ snippet: String, calendar: Calendar) -> Date? {
        let formats = ["dd MMM yyyy", "d MMM yyyy", "dd MMMM yyyy", "d MMMM yyyy"]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = posixLocale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = format
            formatter.isLenient = false
            if let date = formatter.date(from: snippet) {
                return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
            }
        }
        return nil
    }

    private static func makeValidatedDate(
        year: Int,
        month: Int,
        day: Int,
        time: (hour: Int, minute: Int)?,
        calendar: Calendar
    ) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = time?.hour ?? 12
        components.minute = time?.minute ?? 0
        components.second = 0

        guard let date = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else {
            return nil
        }
        return date
    }

    private static func combine(date: Date, time: (hour: Int, minute: Int), calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: date)
    }

    private static func extractTimeComponents(from line: String) -> (hour: Int, minute: Int)? {
        let pattern = #"\b(\d{1,2}):(\d{2})(?::\d{2})?\s*(am|pm)?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              var hour = Int(ns.substring(with: match.range(at: 1))),
              let minute = Int(ns.substring(with: match.range(at: 2))),
              (0...59).contains(minute) else {
            return nil
        }

        let meridiemRange = match.range(at: 3)
        if meridiemRange.location != NSNotFound {
            let meridiem = ns.substring(with: meridiemRange).lowercased()
            guard (1...12).contains(hour) else { return nil }
            if meridiem == "pm" && hour < 12 { hour += 12 }
            if meridiem == "am" && hour == 12 { hour = 0 }
        } else {
            guard (0...23).contains(hour) else { return nil }
        }

        return (hour, minute)
    }

    // MARK: - Invoice Number

    private static func extractInvoiceNumber(from entries: [LineEntry]) -> String? {
        let pattern = #"(?i)(?:invoice\s*(?:no\.?|number|#)|bill\s*(?:no\.?|#)|receipt\s*(?:no\.?|#))\s*[:\-]?\s*([A-Z0-9\-/]{3,24})"#
        for entry in entries {
            if let captured = firstCapture(in: entry.text, pattern: pattern) {
                return captured
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func splitLines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func containsKeyword(_ haystack: String, _ needle: String) -> Bool {
        haystack.contains(needle)
    }

    private static func containsWholePhrase(_ haystack: String, _ phrase: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        let pattern = #"(?<![a-z0-9])"# + escaped + #"(?![a-z0-9])"#
        return haystack.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func absDecimal(_ value: Decimal) -> Decimal {
        value < .zero ? -value : value
    }

    private static func deduplicateStrings(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
