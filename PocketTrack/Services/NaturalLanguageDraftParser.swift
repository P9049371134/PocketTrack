//
//  NaturalLanguageDraftParser.swift
//  PocketTrack
//
//  Offline, deterministic natural-language transaction parser supporting English,
//  Romanized Hindi, and Romanized Marathi expressions, Indian INR abbreviations,
//  relative dates, friend-ledger detection, and shared active-category ranking.
//

import Foundation
import NaturalLanguage
import SwiftData

/// Parses everyday transaction descriptions into editable, non-persistent `SmartParseResult` drafts.
/// Never auto-saves and never calls external network or cloud AI APIs.
nonisolated enum NaturalLanguageDraftParser {
    static let maxInputLength = 500
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxAllowedAmount = Decimal(string: "999999999.99", locale: posixLocale) ?? Decimal(999_999_999)
    private static let regexCache: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 256
        return cache
    }()

    private static func compiledRegex(
        _ pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression? {
        let key = "\(options.rawValue)::\(pattern)" as NSString
        if let cached = regexCache.object(forKey: key) {
            return cached
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        regexCache.setObject(regex, forKey: key)
        return regex
    }

    // MARK: - Input Sanitization

    static func sanitizeInputText(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar == " " || scalar == "\n"
        }
        let collapsed = String(String.UnicodeScalarView(filtered))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(maxInputLength))
    }

    // MARK: - SwiftData Convenience Entry Point

    @MainActor
    static func parse(
        _ rawText: String,
        in context: ModelContext,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> SmartParseResult {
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

        return parse(
            rawText,
            categories: categorySnapshots,
            friends: friendSnapshots,
            historicalHints: historicalHints,
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    // MARK: - Pure Core Entry Point

    static func parse(
        _ rawText: String,
        categories: [CategorySuggestionSnapshot] = [],
        friends: [SmartFriendCandidateInput] = [],
        historicalHints: [HistoricalCategoryHint] = [],
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> SmartParseResult {
        let sanitized = sanitizeInputText(rawText)
        guard !sanitized.isEmpty else {
            return emptyParseResult(originalInput: sanitized, referenceDate: referenceDate)
        }

        let lowercased = sanitized.lowercased()
        var warnings: [String] = []
        var consumedRanges: [NSRange] = []

        // 1. Date & Time Extraction (also records ranges so dates/times aren't misread as amounts)
        let dateOutput = extractDateAndTime(
            in: sanitized,
            lowercased: lowercased,
            referenceDate: referenceDate,
            calendar: calendar
        )
        consumedRanges.append(contentsOf: dateOutput.consumedRanges)
        warnings.append(contentsOf: dateOutput.warnings)

        // 2. Payment Method Detection
        let paymentOutput = extractPaymentMethod(in: sanitized, lowercased: lowercased)
        consumedRanges.append(contentsOf: paymentOutput.consumedRanges)
        if let paymentWarning = paymentOutput.warning {
            warnings.append(paymentWarning)
        }

        // 3. Friend Resolution & Name Detection
        let friendOutput = resolveFriends(
            in: sanitized,
            lowercased: lowercased,
            friends: friends,
            excludedRanges: consumedRanges
        )

        // 4. Operation / Transaction Type Detection
        let operationOutput = detectOperation(
            in: sanitized,
            lowercased: lowercased,
            friendOutput: friendOutput
        )
        warnings.append(contentsOf: operationOutput.warnings)

        // Keep friend resolution consistent with operation kind
        let effectiveFriendResolution: SmartFriendResolution
        if let op = operationOutput.operation.value, op.isPersonalTransaction, operationOutput.operation.status != .ambiguous {
            effectiveFriendResolution = SmartFriendResolution(
                status: .detected,
                matchedFriend: nil,
                candidates: [],
                rawExtractedName: nil
            )
        } else {
            effectiveFriendResolution = friendOutput.resolution
            if let friendWarning = friendOutput.warning {
                warnings.append(friendWarning)
            }
            if let op = operationOutput.operation.value, !op.isPersonalTransaction {
                consumedRanges.append(contentsOf: friendOutput.consumedRanges)
            } else if operationOutput.operation.status == .ambiguous {
                consumedRanges.append(contentsOf: friendOutput.consumedRanges)
            }
        }

        // 5. Monetary Amount Extraction & Multiple-Transaction / Foreign Currency Safeguards
        let amountOutput = extractAmounts(
            in: sanitized,
            lowercased: lowercased,
            excludedRanges: consumedRanges
        )
        consumedRanges.append(contentsOf: amountOutput.consumedRanges)
        warnings.append(contentsOf: amountOutput.warnings)

        // 6. Purpose / Note Extraction
        let noteOutput = extractPurposeNote(
            from: sanitized,
            consumedRanges: consumedRanges,
            operation: operationOutput.operation.value,
            matchedFriendName: effectiveFriendResolution.matchedFriend?.name ?? effectiveFriendResolution.rawExtractedName
        )

        // 7. Category Suggestions (personal transactions only)
        let categorySuggestions: CategorySuggestionResult
        let categoryStatus: SmartFieldStatus
        if let op = operationOutput.operation.value,
           let personalType = op.personalTransactionType {
            categorySuggestions = ReceiptCategorySuggestionService.suggestCategories(
                for: personalType,
                purposeOrMerchant: noteOutput.value,
                corpusText: sanitized,
                categories: categories,
                historicalHints: historicalHints
            )
            if categorySuggestions.primary != nil {
                categoryStatus = .suggested
            } else {
                categoryStatus = .missing
            }
        } else {
            categorySuggestions = CategorySuggestionResult(primary: nil, alternatives: [])
            categoryStatus = .missing
        }

        // 8. Missing Required Fields Summary
        var missingFields: [String] = []
        if operationOutput.operation.value == nil || operationOutput.operation.status == .ambiguous {
            missingFields.append("Transaction Type")
        }
        if amountOutput.amount.value == nil {
            missingFields.append("Amount")
        }
        if let op = operationOutput.operation.value, !op.isPersonalTransaction {
            if effectiveFriendResolution.matchedFriend == nil {
                missingFields.append("Friend")
            }
        } else if operationOutput.operation.status == .ambiguous && !operationOutput.ambiguousOptions.allSatisfy({ $0.isPersonalTransaction }) {
            if effectiveFriendResolution.matchedFriend == nil {
                missingFields.append("Friend")
            }
        }
        if paymentOutput.resolution.method == nil {
            missingFields.append("Payment Method")
        }
        if dateOutput.dateField.value == nil {
            missingFields.append("Date")
        }

        // Deduplicate warnings cleanly preserving order
        var seenWarnings = Set<String>()
        let uniqueWarnings = warnings.filter { seenWarnings.insert($0).inserted }

        return SmartParseResult(
            originalInput: sanitized,
            operation: operationOutput.operation,
            ambiguousOperationOptions: operationOutput.ambiguousOptions,
            amount: amountOutput.amount,
            amountCandidates: amountOutput.candidates,
            purposeNote: noteOutput,
            categorySuggestions: categorySuggestions,
            categoryStatus: categoryStatus,
            payment: paymentOutput.resolution,
            date: dateOutput.dateField,
            hasExplicitTime: dateOutput.hasExplicitTime,
            dateCandidates: dateOutput.candidates,
            friendResolution: effectiveFriendResolution,
            warnings: uniqueWarnings,
            missingRequiredFields: missingFields,
            hasMultipleTransactionsSignal: amountOutput.hasMultipleTransactions,
            isFutureDate: dateOutput.isFutureDate
        )
    }

    private static func emptyParseResult(originalInput: String, referenceDate: Date) -> SmartParseResult {
        SmartParseResult(
            originalInput: originalInput,
            operation: SmartField(value: nil, status: .missing, reason: "Describe the transaction"),
            ambiguousOperationOptions: [],
            amount: SmartField(value: nil, status: .missing, reason: "Enter an amount"),
            amountCandidates: [],
            purposeNote: SmartField(value: nil, status: .missing),
            categorySuggestions: CategorySuggestionResult(primary: nil, alternatives: []),
            categoryStatus: .missing,
            payment: SmartPaymentResolution(method: nil, status: .missing, detectedLabel: nil, unsupportedMethodName: nil),
            date: SmartField(value: referenceDate, status: .defaulted, reason: "Defaulted to today"),
            hasExplicitTime: false,
            dateCandidates: [],
            friendResolution: SmartFriendResolution(status: .detected, matchedFriend: nil, candidates: [], rawExtractedName: nil),
            warnings: [],
            missingRequiredFields: ["Transaction Type", "Amount", "Payment Method"],
            hasMultipleTransactionsSignal: false,
            isFutureDate: false
        )
    }

    // MARK: - Date & Time Extraction

    private struct DateExtractionOutput {
        let dateField: SmartField<Date>
        let hasExplicitTime: Bool
        let candidates: [SmartDateCandidate]
        let warnings: [String]
        let isFutureDate: Bool
        let consumedRanges: [NSRange]
    }

    private static func extractDateAndTime(
        in original: String,
        lowercased: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> DateExtractionOutput {
        var warnings: [String] = []
        var consumedRanges: [NSRange] = []
        var baseDate: Date?
        var dateStatus: SmartFieldStatus = .defaulted
        var dateSource: String?
        var dateReason: String? = "Defaulted to today"
        var dateCandidates: [SmartDateCandidate] = []
        var isFutureDate = false
        var hasTime = false
        var timeHour: Int?
        var timeMinute: Int = 0

        // A. Time extraction (e.g., "at 5:30 PM", "5 PM", "17:30")
        let timePatterns: [(pattern: String, is12Hour: Bool)] = [
            (#"(?i)\b(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#, true),
            (#"(?i)\bat\s+(\d{1,2}):(\d{2})\b"#, false),
            (#"(?i)\b([01]?\d|2[0-3]):([0-5]\d)\b"#, false)
        ]

        for (pattern, is12Hour) in timePatterns {
            if let regex = compiledRegex(pattern),
               let match = regex.firstMatch(in: original, range: fullRange(of: original)),
               let nsText = original as NSString? {
                let rawMatch = nsText.substring(with: match.range)
                let hStr = match.range(at: 1).location != NSNotFound ? nsText.substring(with: match.range(at: 1)) : ""
                let mStr = match.range(at: 2).location != NSNotFound ? nsText.substring(with: match.range(at: 2)) : "0"
                if var hour = Int(hStr), let minute = Int(mStr), minute >= 0, minute <= 59 {
                    if is12Hour, match.range(at: 3).location != NSNotFound {
                        let meridiem = nsText.substring(with: match.range(at: 3)).lowercased()
                        if hour >= 1 && hour <= 12 {
                            if meridiem == "pm" && hour < 12 { hour += 12 }
                            if meridiem == "am" && hour == 12 { hour = 0 }
                            timeHour = hour
                            timeMinute = minute
                            hasTime = true
                            consumedRanges.append(match.range)
                            _ = rawMatch
                            break
                        }
                    } else if !is12Hour && hour >= 0 && hour <= 23 {
                        timeHour = hour
                        timeMinute = minute
                        hasTime = true
                        consumedRanges.append(match.range)
                        break
                    }
                }
            }
        }

        // Time-of-day hints without numeric clock
        if !hasTime {
            if let r = firstWordRange(of: "this morning", in: lowercased) {
                timeHour = 9; timeMinute = 0; hasTime = true
                baseDate = referenceDate; dateStatus = .detected; dateSource = "this morning"; dateReason = nil
                consumedRanges.append(r)
            } else if let r = firstWordRange(of: "yesterday evening", in: lowercased) {
                timeHour = 18; timeMinute = 0; hasTime = true
                baseDate = calendar.date(byAdding: .day, value: -1, to: referenceDate)
                dateStatus = .detected; dateSource = "yesterday evening"; dateReason = nil
                consumedRanges.append(r)
            } else if let r = firstWordRange(of: "sakali", in: lowercased) {
                timeHour = 9; timeMinute = 0; hasTime = true
                consumedRanges.append(r)
            } else if let r = firstWordRange(of: "sandhyakali", in: lowercased) {
                timeHour = 18; timeMinute = 0; hasTime = true
                consumedRanges.append(r)
            }
        }

        // B. Explicit numeric dates: dd/MM/yyyy, dd-MM-yyyy, dd.MM.yyyy, dd/MM/yy, yyyy-MM-dd
        if baseDate == nil {
            let isoPattern = #"\b(20\d{2})[-/](\d{1,2})[-/](\d{1,2})\b"#
            if let regex = compiledRegex(isoPattern),
               let match = regex.firstMatch(in: original, range: fullRange(of: original)),
               let ns = original as NSString? {
                consumedRanges.append(match.range)
                let y = Int(ns.substring(with: match.range(at: 1))) ?? 0
                let m = Int(ns.substring(with: match.range(at: 2))) ?? 0
                let d = Int(ns.substring(with: match.range(at: 3))) ?? 0
                if let valid = validatedDate(year: y, month: m, day: d, calendar: calendar) {
                    baseDate = valid
                    dateStatus = .detected
                    dateSource = ns.substring(with: match.range)
                    dateReason = nil
                } else {
                    dateStatus = .missing
                    dateReason = "Invalid calendar date"
                    warnings.append("Invalid calendar date \"\(ns.substring(with: match.range))\" was ignored.")
                }
            }
        }

        if baseDate == nil && dateStatus != .missing {
            let dmyPattern = #"\b(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2,4})\b"#
            if let regex = compiledRegex(dmyPattern),
               let match = regex.firstMatch(in: original, range: fullRange(of: original)),
               let ns = original as NSString? {
                consumedRanges.append(match.range)
                let d = Int(ns.substring(with: match.range(at: 1))) ?? 0
                let m = Int(ns.substring(with: match.range(at: 2))) ?? 0
                var y = Int(ns.substring(with: match.range(at: 3))) ?? 0
                if y < 100 { y += 2000 }
                if let valid = validatedDate(year: y, month: m, day: d, calendar: calendar) {
                    baseDate = valid
                    dateStatus = .detected
                    dateSource = ns.substring(with: match.range)
                    dateReason = nil
                } else {
                    dateStatus = .missing
                    dateReason = "Invalid calendar date"
                    warnings.append("Invalid calendar date \"\(ns.substring(with: match.range))\" was ignored.")
                }
            }
        }

        // C. Written month dates ("5 December", "5th Dec 2026", "December 5")
        if baseDate == nil && dateStatus != .missing {
            let monthRegexPart = "january|jan|february|feb|march|mar|april|apr|may|june|jun|july|jul|august|aug|september|sep|sept|october|oct|november|nov|december|dec"
            let dayFirstPattern = #"(?i)\b(?:on\s+)?(\d{1,2})(?:st|nd|rd|th)?\s+("# + monthRegexPart + #")(?:\s*,?\s*(20\d{2}))?\b"#
            let monthFirstPattern = #"(?i)\b(?:on\s+)?("# + monthRegexPart + #")\s+(\d{1,2})(?:st|nd|rd|th)?(?:\s*,?\s*(20\d{2}))?\b"#

            if let parsed = matchWrittenDate(
                pattern: dayFirstPattern,
                dayGroup: 1,
                monthGroup: 2,
                yearGroup: 3,
                in: original,
                referenceDate: referenceDate,
                calendar: calendar
            ) {
                consumedRanges.append(parsed.range)
                if let resolved = parsed.date {
                    baseDate = resolved
                    dateStatus = parsed.inferredYear ? .suggested : .detected
                    dateSource = parsed.rawText
                    dateReason = parsed.inferredYear ? "Inferred year \(calendar.component(.year, from: resolved)) — confirm date" : nil
                    if parsed.inferredYear {
                        warnings.append("Year inferred as \(calendar.component(.year, from: resolved)) for \"\(parsed.rawText)\". Please confirm the date.")
                    }
                } else {
                    dateStatus = .missing
                    dateReason = "Invalid calendar date"
                    warnings.append("Invalid date \"\(parsed.rawText)\" was ignored.")
                }
            } else if let parsed = matchWrittenDate(
                pattern: monthFirstPattern,
                dayGroup: 2,
                monthGroup: 1,
                yearGroup: 3,
                in: original,
                referenceDate: referenceDate,
                calendar: calendar
            ) {
                consumedRanges.append(parsed.range)
                if let resolved = parsed.date {
                    baseDate = resolved
                    dateStatus = parsed.inferredYear ? .suggested : .detected
                    dateSource = parsed.rawText
                    dateReason = parsed.inferredYear ? "Inferred year \(calendar.component(.year, from: resolved)) — confirm date" : nil
                    if parsed.inferredYear {
                        warnings.append("Year inferred as \(calendar.component(.year, from: resolved)) for \"\(parsed.rawText)\". Please confirm the date.")
                    }
                } else {
                    dateStatus = .missing
                    dateReason = "Invalid calendar date"
                    warnings.append("Invalid date \"\(parsed.rawText)\" was ignored.")
                }
            }
        }

        // D. Relative English, Hindi & Marathi Date Expressions
        if baseDate == nil && dateStatus != .missing {
            if let r = firstWordRange(of: "day before yesterday", in: lowercased) {
                consumedRanges.append(r)
                baseDate = calendar.date(byAdding: .day, value: -2, to: referenceDate)
                dateStatus = .detected; dateSource = "day before yesterday"; dateReason = nil
            } else if let r = firstWordRange(of: "yesterday", in: lowercased) {
                consumedRanges.append(r)
                baseDate = calendar.date(byAdding: .day, value: -1, to: referenceDate)
                dateStatus = .detected; dateSource = "yesterday"; dateReason = nil
            } else if let r = firstWordRange(of: "today", in: lowercased) ?? firstWordRange(of: "aaj", in: lowercased) ?? firstWordRange(of: "tonight", in: lowercased) {
                consumedRanges.append(r)
                baseDate = referenceDate
                dateStatus = .detected
                dateSource = (lowercased as NSString).substring(with: r)
                dateReason = nil
            } else if let r = firstWordRange(of: "tomorrow", in: lowercased) ?? firstWordRange(of: "udya", in: lowercased) {
                consumedRanges.append(r)
                baseDate = calendar.date(byAdding: .day, value: 1, to: referenceDate)
                dateStatus = .detected
                dateSource = (lowercased as NSString).substring(with: r)
                dateReason = "Future / planned date"
                isFutureDate = true
                warnings.append("This describes a future or planned date. PocketTrack records completed transactions—confirm the date before saving.")
            } else if let daysAgo = matchDaysAgo(in: lowercased) {
                consumedRanges.append(daysAgo.range)
                baseDate = calendar.date(byAdding: .day, value: -daysAgo.days, to: referenceDate)
                dateStatus = .detected; dateSource = daysAgo.rawText; dateReason = nil
            } else if let lastWeekday = matchLastWeekday(in: lowercased, referenceDate: referenceDate, calendar: calendar) {
                consumedRanges.append(lastWeekday.range)
                baseDate = lastWeekday.date
                dateStatus = .detected; dateSource = lastWeekday.rawText; dateReason = nil
            } else if let r = firstWordRange(of: "parso", in: lowercased) {
                consumedRanges.append(r)
                let hasFutureCue = containsAnyHint(TransactionLanguageLexicon.futureTenseHints, in: lowercased)
                if hasFutureCue {
                    let target = calendar.date(byAdding: .day, value: 2, to: referenceDate)
                    baseDate = target
                    dateStatus = .ambiguous
                    dateSource = "parso"
                    dateReason = "Ambiguous (2 days ahead vs 2 days ago)"
                    isFutureDate = true
                    if let past = calendar.date(byAdding: .day, value: -2, to: referenceDate),
                       let future = target {
                        dateCandidates = [
                            SmartDateCandidate(date: future, label: "Day after tomorrow"),
                            SmartDateCandidate(date: past, label: "Day before yesterday")
                        ]
                    }
                    warnings.append("\"parso\" can mean 2 days ago or 2 days ahead. Verify whether this is past or future.")
                } else {
                    baseDate = calendar.date(byAdding: .day, value: -2, to: referenceDate)
                    dateStatus = .suggested
                    dateSource = "parso"
                    dateReason = "Interpreted as 2 days ago"
                    if let past = baseDate,
                       let future = calendar.date(byAdding: .day, value: 2, to: referenceDate) {
                        dateCandidates = [
                            SmartDateCandidate(date: past, label: "2 days ago"),
                            SmartDateCandidate(date: future, label: "2 days from now")
                        ]
                    }
                }
            } else if let r = firstWordRange(of: "kal", in: lowercased) {
                consumedRanges.append(r)
                let tokens = Set(tokenizeWords(lowercased))
                let hasPast = !tokens.isDisjoint(with: TransactionLanguageLexicon.pastTenseHints)
                let hasFuture = containsAnyHint(TransactionLanguageLexicon.futureTenseHints, in: lowercased)

                let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: referenceDate)
                let tomorrowDate = calendar.date(byAdding: .day, value: 1, to: referenceDate)

                if let yesterdayDate, let tomorrowDate {
                    dateCandidates = [
                        SmartDateCandidate(date: yesterdayDate, label: "Yesterday"),
                        SmartDateCandidate(date: tomorrowDate, label: "Tomorrow")
                    ]
                }

                if hasFuture && !hasPast {
                    baseDate = tomorrowDate
                    dateStatus = .ambiguous
                    dateSource = "kal"
                    dateReason = "\"kal\" looks future/planned"
                    isFutureDate = true
                    warnings.append("\"kal\" appears future-looking (tomorrow). Confirm the date before recording a completed transaction.")
                } else if hasPast && !hasFuture {
                    baseDate = yesterdayDate
                    dateStatus = .suggested
                    dateSource = "kal"
                    dateReason = "Interpreted as yesterday from past tense"
                } else {
                    baseDate = nil
                    dateStatus = .ambiguous
                    dateSource = "kal"
                    dateReason = "\"kal\" can mean yesterday or tomorrow"
                    warnings.append("\"kal\" can mean yesterday or tomorrow depending on context. Please choose the intended date.")
                }
            }
        }

        // Check if an explicit future date was parsed (beyond end of reference day)
        if let resolved = baseDate {
            let resolvedDay = calendar.startOfDay(for: resolved)
            let todayStart = calendar.startOfDay(for: referenceDate)
            if resolvedDay > todayStart {
                isFutureDate = true
                if !warnings.contains(where: { $0.localizedCaseInsensitiveContains("future") }) {
                    warnings.append("Selected date is in the future. Confirm this is intentional.")
                }
            }
        }

        // Apply extracted time onto baseDate (preserving referenceDate time when defaulting to today without time)
        let finalDate: Date?
        if let resolved = baseDate {
            if let hour = timeHour {
                finalDate = combine(date: resolved, hour: hour, minute: timeMinute, calendar: calendar) ?? resolved
            } else {
                finalDate = resolved
            }
        } else if dateStatus == .defaulted {
            if let hour = timeHour {
                finalDate = combine(date: referenceDate, hour: hour, minute: timeMinute, calendar: calendar) ?? referenceDate
            } else {
                finalDate = referenceDate
            }
        } else {
            finalDate = nil
        }

        let updatedCandidates: [SmartDateCandidate]
        if let hour = timeHour {
            updatedCandidates = dateCandidates.map { candidate in
                SmartDateCandidate(
                    date: combine(date: candidate.date, hour: hour, minute: timeMinute, calendar: calendar) ?? candidate.date,
                    label: candidate.label
                )
            }
        } else {
            updatedCandidates = dateCandidates
        }

        return DateExtractionOutput(
            dateField: SmartField(value: finalDate, status: dateStatus, sourceText: dateSource, reason: dateReason),
            hasExplicitTime: hasTime,
            candidates: updatedCandidates,
            warnings: warnings,
            isFutureDate: isFutureDate,
            consumedRanges: consumedRanges
        )
    }

    // MARK: - Payment Method Extraction

    private struct PaymentExtractionOutput {
        let resolution: SmartPaymentResolution
        let warning: String?
        let consumedRanges: [NSRange]
    }

    private static func extractPaymentMethod(in original: String, lowercased: String) -> PaymentExtractionOutput {
        var consumedRanges: [NSRange] = []

        // Check unsupported payment methods first
        for marker in TransactionLanguageLexicon.unsupportedPaymentMarkers {
            if let range = firstWordRange(of: marker.phrase, in: lowercased) {
                consumedRanges.append(range)
                return PaymentExtractionOutput(
                    resolution: SmartPaymentResolution(
                        method: nil,
                        status: .unsupported,
                        detectedLabel: marker.label,
                        unsupportedMethodName: marker.label
                    ),
                    warning: "\(marker.label) is not currently supported in PocketTrack. Select UPI or Cash instead.",
                    consumedRanges: consumedRanges
                )
            }
        }

        for keyword in TransactionLanguageLexicon.upiKeywords {
            if let range = firstWordRange(of: keyword, in: lowercased) {
                consumedRanges.append(range)
                return PaymentExtractionOutput(
                    resolution: SmartPaymentResolution(
                        method: .upi,
                        status: .detected,
                        detectedLabel: (original as NSString).substring(with: range),
                        unsupportedMethodName: nil
                    ),
                    warning: nil,
                    consumedRanges: consumedRanges
                )
            }
        }

        for keyword in TransactionLanguageLexicon.cashKeywords {
            if let range = firstWordRange(of: keyword, in: lowercased) {
                consumedRanges.append(range)
                return PaymentExtractionOutput(
                    resolution: SmartPaymentResolution(
                        method: .cash,
                        status: .detected,
                        detectedLabel: (original as NSString).substring(with: range),
                        unsupportedMethodName: nil
                    ),
                    warning: nil,
                    consumedRanges: consumedRanges
                )
            }
        }

        return PaymentExtractionOutput(
            resolution: SmartPaymentResolution(
                method: nil,
                status: .missing,
                detectedLabel: nil,
                unsupportedMethodName: nil
            ),
            warning: nil,
            consumedRanges: consumedRanges
        )
    }

    // MARK: - Friend Resolution

    private struct FriendOutput {
        let resolution: SmartFriendResolution
        let warning: String?
        let consumedRanges: [NSRange]
        let hasFriendSyntaxCue: Bool
    }

    private static func resolveFriends(
        in original: String,
        lowercased: String,
        friends: [SmartFriendCandidateInput],
        excludedRanges: [NSRange]
    ) -> FriendOutput {
        var matchedRanges: [NSRange] = []

        // 1. Try matching full normalized friend names present in text
        let sortedFriends = friends.sorted { $0.name.count > $1.name.count }
        var fullNameMatches: [SmartFriendCandidateInput] = []

        for friend in sortedFriends {
            let cleanFriendName = normalizeTokenText(friend.name)
            guard cleanFriendName.count >= 2 else { continue }
            if let range = firstWordRange(of: friend.name.lowercased(), in: lowercased),
               !overlaps(range, with: excludedRanges) {
                fullNameMatches.append(friend)
                matchedRanges.append(range)
            } else if cleanFriendName != friend.name.lowercased(),
                      let range = firstWordRange(of: cleanFriendName, in: lowercased),
                      !overlaps(range, with: excludedRanges) {
                fullNameMatches.append(friend)
                matchedRanges.append(range)
            }
        }

        if fullNameMatches.count == 1, let match = fullNameMatches.first {
            return FriendOutput(
                resolution: SmartFriendResolution(
                    status: .detected,
                    matchedFriend: match,
                    candidates: [match],
                    rawExtractedName: match.name
                ),
                warning: nil,
                consumedRanges: matchedRanges,
                hasFriendSyntaxCue: true
            )
        } else if fullNameMatches.count > 1 {
            return FriendOutput(
                resolution: SmartFriendResolution(
                    status: .ambiguous,
                    matchedFriend: nil,
                    candidates: fullNameMatches,
                    rawExtractedName: fullNameMatches.first?.name
                ),
                warning: "Multiple friends match your description. Select the intended friend before continuing.",
                consumedRanges: matchedRanges,
                hasFriendSyntaxCue: true
            )
        }

        // 2. Try first-name match against persisted friends
        var firstNameMatches: [(friend: SmartFriendCandidateInput, range: NSRange, token: String)] = []
        for friend in sortedFriends {
            let parts = normalizeTokenText(friend.name).split(separator: " ").map(String.init)
            guard let firstName = parts.first, firstName.count >= 2 else { continue }
            if let range = firstWordRange(of: firstName, in: lowercased),
               !overlaps(range, with: excludedRanges) {
                firstNameMatches.append((friend, range, firstName))
            }
        }

        if !firstNameMatches.isEmpty {
            let grouped = Dictionary(grouping: firstNameMatches, by: { $0.token })
            if let strongestGroup = grouped.values.max(by: { $0.count < $1.count }) {
                if strongestGroup.count == 1, let only = strongestGroup.first {
                    return FriendOutput(
                        resolution: SmartFriendResolution(
                            status: .detected,
                            matchedFriend: only.friend,
                            candidates: [only.friend],
                            rawExtractedName: only.token.capitalized
                        ),
                        warning: nil,
                        consumedRanges: [only.range],
                        hasFriendSyntaxCue: true
                    )
                } else {
                    let candidates = strongestGroup.map(\.friend)
                    let displayToken = strongestGroup.first?.token.capitalized ?? "Friend"
                    return FriendOutput(
                        resolution: SmartFriendResolution(
                            status: .ambiguous,
                            matchedFriend: nil,
                            candidates: candidates,
                            rawExtractedName: displayToken
                        ),
                        warning: "Multiple friends match \"\(displayToken)\". Select which friend you meant.",
                        consumedRanges: strongestGroup.map(\.range),
                        hasFriendSyntaxCue: true
                    )
                }
            }
        }

        // 3. No saved friend matched — extract potential unlinked friend name if friend grammar exists
        if let rawName = extractUnmatchedPersonName(in: original, lowercased: lowercased, excludedRanges: excludedRanges) {
            return FriendOutput(
                resolution: SmartFriendResolution(
                    status: .missing,
                    matchedFriend: nil,
                    candidates: [],
                    rawExtractedName: rawName.name
                ),
                warning: "Friend \"\(rawName.name)\" was not found in your saved Friends. Select an existing friend or add them first.",
                consumedRanges: [rawName.range],
                hasFriendSyntaxCue: true
            )
        }

        return FriendOutput(
            resolution: SmartFriendResolution(
                status: .missing,
                matchedFriend: nil,
                candidates: [],
                rawExtractedName: nil
            ),
            warning: nil,
            consumedRanges: [],
            hasFriendSyntaxCue: false
        )
    }

    private static func extractUnmatchedPersonName(
        in original: String,
        lowercased: String,
        excludedRanges: [NSRange]
    ) -> (name: String, range: NSRange)? {
        let candidatePatterns = [
            #"(?:\b(?:[Bb]orrowed|[Ll]oan|[Rr]eturned|[Rr]epaid|[Ll]ent|[Gg]ave|[Pp]aid|[Ss]ent|[Bb]ack)\b(?:\s+\S+){0,3}?\s+\b(?:to|from)\s+|(?:\b(?:[Ff]rom|[Tt]o)\s+))([A-Z][a-z]{1,24})\b"#,
            #"\b(?:[Gg]ave|[Pp]aid|[Ll]ent|[Ll]oaned|[Rr]epaid)\s+([A-Z][a-z]{1,24})\b"#,
            #"\b([A-Za-z]{2,24})\s+(?:ko|la|kadun|ne)\b"#,
            #"\b([A-Z][a-z]{1,24})\s+(?:[Rr]eturned|[Rr]epaid|[Pp]aid\s+[Bb]ack|[Oo]wes)\b"#
        ]

        let blockedWords: Set<String> = [
            "upi", "cash", "bank", "card", "paytm", "phonepe", "gpay", "google", "bhim", "salary",
            "lunch", "dinner", "breakfast", "petrol", "diesel", "groceries", "grocery", "coffee",
            "rent", "food", "travel", "loan", "today", "yesterday", "tomorrow", "january", "february",
            "march", "april", "may", "june", "july", "august", "september", "october", "november",
            "december", "rupees", "rupaye", "inr", "rs", "me", "him", "her", "them", "friend", "store",
            "shop", "mall", "amazon", "flipkart", "swiggy", "zomato", "uber", "ola", "netflix", "spotify",
            "freelance", "website", "work", "project", "bonus", "college", "school", "fees", "bill",
            "electricity", "water", "wifi", "internet", "recharge", "taxi", "cab", "auto", "bus",
            "train", "flight", "hotel", "movie", "shopping", "medicine", "medicines", "pharmacy",
            "hospital", "gym", "maintenance"
        ]

        let nsOriginal = original as NSString
        for pattern in candidatePatterns {
            if let regex = compiledRegex(pattern) {
                for match in regex.matches(in: original, range: fullRange(of: original)) {
                    let groupRange = match.range(at: 1)
                    guard groupRange.location != NSNotFound,
                          !overlaps(groupRange, with: excludedRanges) else { continue }
                    let rawWord = nsOriginal.substring(with: groupRange)
                    let lowerWord = rawWord.lowercased()
                    if !blockedWords.contains(lowerWord),
                       !TransactionLanguageLexicon.noiseSingleWords.contains(lowerWord) {
                        return (rawWord.capitalized, groupRange)
                    }
                }
            }
        }

        // Secondary signal using Apple NaturalLanguage NLTagger `.personalName` when friend phrases exist
        let hasFriendCue = containsAnyHint(
            TransactionLanguageLexicon.friendReceivablePhrases
                + TransactionLanguageLexicon.friendPayablePhrases
                + TransactionLanguageLexicon.friendRepaymentFromFriendPhrases
                + TransactionLanguageLexicon.friendRepaymentToFriendPhrases,
            in: lowercased
        )
        if hasFriendCue {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = original
            var detectedName: (String, NSRange)?
            tagger.enumerateTags(in: original.startIndex..<original.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation]) { tag, tokenRange in
                if tag == .personalName {
                    let nsRange = NSRange(tokenRange, in: original)
                    let word = String(original[tokenRange])
                    if word.count >= 2, !blockedWords.contains(word.lowercased()), !overlaps(nsRange, with: excludedRanges) {
                        detectedName = (word, nsRange)
                        return false
                    }
                }
                return true
            }
            if let detectedName {
                return (detectedName.0.capitalized, detectedName.1)
            }
        }

        return nil
    }

    // MARK: - Operation / Transaction Type Detection

    private struct OperationOutput {
        let operation: SmartField<SmartTransactionOperation>
        let ambiguousOptions: [SmartTransactionOperation]
        let warnings: [String]
    }

    private static func detectOperation(
        in original: String,
        lowercased: String,
        friendOutput: FriendOutput
    ) -> OperationOutput {
        let hasMatchedFriend = friendOutput.resolution.matchedFriend != nil
            || !friendOutput.resolution.candidates.isEmpty
            || friendOutput.resolution.rawExtractedName != nil

        // 1. Unambiguous repayment TO friend ("Returned 400 to Rahul", "Paid back 200 to Rahul", "Rahul ko wapas kiye", "Rahul la parat dile")
        let repaymentToRegex = #"(?i)\b(?:returned|repaid|paid\s+back|gave\s+back|sent\s+back|parat|wapas)\b.*?\b(?:to|ko|la)\b|\b(?:ko|la)\b.*?\b(?:wapas|parat)\b"#
        if containsAnyHint(TransactionLanguageLexicon.friendRepaymentToFriendPhrases, in: lowercased)
            || (compiledRegex(repaymentToRegex)?.firstMatch(in: lowercased, range: fullRange(of: lowercased)) != nil) {
            return OperationOutput(
                operation: SmartField(value: .friendRepaymentToFriend, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // 2. Unambiguous repayment FROM friend ("Received 300 back from Rahul", "Rahul returned 300", "Rahul kadun 300 parat milale")
        if containsAnyHint(TransactionLanguageLexicon.friendRepaymentFromFriendPhrases, in: lowercased) {
            return OperationOutput(
                operation: SmartField(value: .friendRepaymentFromFriend, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // 3. Unambiguous borrowing FROM friend ("Borrowed 1000 from Amit", "Rahul se udhar liya")
        if containsAnyHint(TransactionLanguageLexicon.friendPayablePhrases, in: lowercased) {
            return OperationOutput(
                operation: SmartField(value: .friendPayable, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // 4. Unambiguous lending TO friend ("Gave Rahul 500 as a loan", "Rahul ko 500 udhar diye", "Lent 500 to Rahul")
        if containsAnyHint(TransactionLanguageLexicon.friendReceivablePhrases, in: lowercased) {
            return OperationOutput(
                operation: SmartField(value: .friendReceivable, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        let hasStrongIncome = containsAnyHint(TransactionLanguageLexicon.strongIncomeKeywords, in: lowercased)

        // 5. Personal strong income takes precedence if no persisted friend matched
        if hasStrongIncome && friendOutput.resolution.matchedFriend == nil {
            return OperationOutput(
                operation: SmartField(value: .income, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // 6. Friend present without explicit loan/repayment qualifier -> Ambiguity safeguard!
        if hasMatchedFriend {
            let tokens = tokenizeWords(lowercased)
            let hasGiveCue = tokens.contains(where: { TransactionLanguageLexicon.ambiguousGiveVerbs.contains($0) })
                || firstWordRange(of: " ko ", in: " \(lowercased) ") != nil
                || firstWordRange(of: " la ", in: " \(lowercased) ") != nil
            let hasReceiveCue = tokens.contains(where: { TransactionLanguageLexicon.ambiguousReceiveVerbs.contains($0) })
                || firstWordRange(of: "from", in: lowercased) != nil
                || firstWordRange(of: "kadun", in: lowercased) != nil

            let nameLabel = friendOutput.resolution.matchedFriend?.name
                ?? friendOutput.resolution.rawExtractedName
                ?? "a friend"

            if hasReceiveCue {
                return OperationOutput(
                    operation: SmartField(value: nil, status: .ambiguous, reason: "Clarify payment from \(nameLabel)"),
                    ambiguousOptions: [.friendRepaymentFromFriend, .friendPayable, .income],
                    warnings: ["Received money mentioning \(nameLabel) could be a repayment, borrowed money, or personal income. Choose the intended operation."]
                )
            } else if hasGiveCue {
                return OperationOutput(
                    operation: SmartField(value: nil, status: .ambiguous, reason: "Clarify payment to \(nameLabel)"),
                    ambiguousOptions: [.friendReceivable, .friendRepaymentToFriend, .expense],
                    warnings: ["Paying \(nameLabel) could be a loan, a debt repayment, or a personal expense. Choose the intended operation."]
                )
            }
        }

        // 7. Personal Income Detection (remaining income cues)
        let hasGenericIncome = containsAnyHint(TransactionLanguageLexicon.englishIncomePhrases, in: lowercased)
            || containsAnyHint(TransactionLanguageLexicon.hindiIncomePhrases, in: lowercased)
            || containsAnyHint(TransactionLanguageLexicon.marathiIncomePhrases, in: lowercased)
        if hasStrongIncome {
            return OperationOutput(
                operation: SmartField(value: .income, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // 7. Personal Expense Detection
        let hasExplicitExpense = containsAnyHint(TransactionLanguageLexicon.allExpenseVerbs, in: lowercased)
        if hasGenericIncome && !hasExplicitExpense {
            return OperationOutput(
                operation: SmartField(value: .income, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        if hasExplicitExpense {
            return OperationOutput(
                operation: SmartField(value: .expense, status: .detected),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // Implicit bill/item phrasing like "Electricity bill 1200 UPI" or "Petrol 500"
        let expenseNounHints = [
            "bill", "lunch", "dinner", "breakfast", "coffee", "tea", "chai", "petrol", "diesel",
            "fuel", "groceries", "grocery", "rent", "medicine", "medicines", "recharge", "ticket", "cab", "auto"
        ]
        if containsAnyHint(expenseNounHints, in: lowercased) {
            return OperationOutput(
                operation: SmartField(value: .expense, status: .suggested, reason: "Inferred expense from item keywords"),
                ambiguousOptions: [],
                warnings: []
            )
        }

        // Unfamiliar / ambiguous input with no recognizable transaction verb
        return OperationOutput(
            operation: SmartField(value: nil, status: .missing, reason: "Select transaction type"),
            ambiguousOptions: [.expense, .income],
            warnings: ["Could not determine whether this is an expense, income, or friend transaction. Please select the type."]
        )
    }

    // MARK: - Amount Extraction

    private struct AmountExtractionOutput {
        let amount: SmartField<Decimal>
        let candidates: [SmartAmountCandidate]
        let warnings: [String]
        let hasMultipleTransactions: Bool
        let consumedRanges: [NSRange]
    }

    private static func extractAmounts(
        in original: String,
        lowercased: String,
        excludedRanges: [NSRange]
    ) -> AmountExtractionOutput {
        var warnings: [String] = []
        var consumedRanges: [NSRange] = []

        // Check unsupported foreign currencies
        let hasINRMarker = containsAnyHint(["₹", "rs", "inr", "rupee", "rupees", "rupaye", "rupaya"], in: lowercased)
            || original.contains("₹")
        for marker in TransactionLanguageLexicon.unsupportedCurrencyMarkers {
            if let regex = compiledRegex(marker.pattern),
               regex.firstMatch(in: original, range: fullRange(of: original)) != nil {
                if !hasINRMarker {
                    return AmountExtractionOutput(
                        amount: SmartField(value: nil, status: .unsupported, reason: "Unsupported currency (\(marker.label))"),
                        candidates: [],
                        warnings: ["PocketTrack tracks INR (₹) only. \(marker.label) cannot be recorded or converted automatically."],
                        hasMultipleTransactions: false,
                        consumedRanges: []
                    )
                }
            }
        }

        // Check explicit zero / negative invalid inputs
        let negativePattern = #"(?:^|\s)(-\s*\d+(?:\.\d+)?)\b"#
        if let regex = compiledRegex(negativePattern),
           let match = regex.firstMatch(in: original, range: fullRange(of: original)),
           !overlaps(match.range(at: 1), with: excludedRanges) {
            let raw = (original as NSString).substring(with: match.range(at: 1))
            warnings.append("Negative amount \"\(raw)\" is invalid. Enter an amount greater than ₹0.")
        }

        // Mask phone numbers (10+ contiguous digits) & invoice/ref IDs from amount detection
        var workingExcluded = excludedRanges
        let noiseNumberPatterns = [
            #"(?:\+91[\-\s]?)?\b\d{10,13}\b"#,
            #"(?i)\b(?:inv|invoice|ref|txn|tx|id|order|bill\s*no\.?)[\s#:.\-]*\d+\b"#
        ]
        for pattern in noiseNumberPatterns {
            if let regex = compiledRegex(pattern) {
                for match in regex.matches(in: original, range: fullRange(of: original)) {
                    workingExcluded.append(match.range)
                }
            }
        }

        // Extract candidates (multiplier-scaled first, then plain currency/numbers)
        struct ScoredCandidate {
            let range: NSRange
            let candidate: SmartAmountCandidate
        }

        var found: [ScoredCandidate] = []
        let nsOriginal = original as NSString

        // Pattern A: Scaled abbreviations ("1.5k", "2k", "1 lakh", "1.5 lakhs", "1 lac", "2 crore")
        let scaledPattern = #"(?i)(?:₹|rs\.?|inr)?\s*(\d{1,3}(?:,\d{2,3})+|\d+(?:\.\d+)?)\s*(k|thousand|thousands|lakh|lakhs|lac|lacs|crore|crores|cr)\b"#
        if let regex = compiledRegex(scaledPattern) {
            for match in regex.matches(in: original, range: fullRange(of: original)) {
                guard !overlaps(match.range, with: workingExcluded) else { continue }
                let numString = nsOriginal.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")
                let unitString = nsOriginal.substring(with: match.range(at: 2)).lowercased()
                let rawMatched = nsOriginal.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)

                if let base = Decimal(string: numString, locale: posixLocale), !base.isNaN {
                    let multiplier: Decimal
                    switch unitString {
                    case "k", "thousand", "thousands": multiplier = Decimal(1_000)
                    case "lakh", "lakhs", "lac", "lacs": multiplier = Decimal(100_000)
                    case "crore", "crores", "cr": multiplier = Decimal(10_000_000)
                    default: multiplier = 1
                    }
                    let scaled = base * multiplier
                    if let validated = validateDecimalAmount(scaled, rawText: rawMatched, warnings: &warnings) {
                        found.append(ScoredCandidate(
                            range: match.range,
                            candidate: SmartAmountCandidate(amount: validated, rawText: rawMatched, score: 65)
                        ))
                        workingExcluded.append(match.range)
                    }
                }
            }
        }

        // Pattern B: Plain INR numbers ("₹1,25,000.50", "Rs. 250", "250", "500 rupees", "500 rupaye")
        // Reject scientific notation fragments like "1e5" by checking boundary letters cleanly.
        let plainPattern = #"(?:(₹|rs\.?|inr)\s*)?(\d{1,3}(?:,\d{2,3})+(?:\.\d{1,4})?|\d+(?:\.\d{1,4})?)(?:\s*(rupees|rupaye|rupaya|rs\.?|inr))?"#
        if let regex = compiledRegex(plainPattern, options: [.caseInsensitive]) {
            for match in regex.matches(in: original, range: fullRange(of: original)) {
                let numRange = match.range(at: 2)
                guard numRange.location != NSNotFound,
                      !overlaps(match.range, with: workingExcluded),
                      !overlaps(numRange, with: workingExcluded) else { continue }

                // Reject scientific notation / alphanumeric IDs glued to digits (e.g., "1e5", "A120")
                if hasGluedLetters(around: numRange, in: nsOriginal, matchRange: match.range) {
                    continue
                }

                let rawNum = nsOriginal.substring(with: numRange).replacingOccurrences(of: ",", with: "")
                let rawMatched = nsOriginal.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
                let hasPrefixCurrency = match.range(at: 1).location != NSNotFound
                let hasSuffixCurrency = match.range(at: 3).location != NSNotFound

                // Skip standalone quantity numbers immediately followed by countable nouns unless currency marker is present
                if !hasPrefixCurrency && !hasSuffixCurrency && isFollowedByQuantityNoun(after: match.range, in: original) {
                    continue
                }

                // Skip numbers immediately preceded by decimal dot (invalid partial parse)
                if numRange.location > 0 {
                    let prevScalar = nsOriginal.substring(with: NSRange(location: numRange.location - 1, length: 1))
                    if prevScalar == "." || prevScalar == "-" { continue }
                }

                if let value = Decimal(string: rawNum, locale: posixLocale), !value.isNaN {
                    if let validated = validateDecimalAmount(value, rawText: rawMatched, warnings: &warnings) {
                        var score = 45
                        if hasPrefixCurrency || hasSuffixCurrency { score += 25 }
                        if hasAmountPrepositionBefore(range: match.range, in: lowercased) { score += 15 }
                        found.append(ScoredCandidate(
                            range: match.range,
                            candidate: SmartAmountCandidate(amount: validated, rawText: rawMatched, score: score)
                        ))
                    }
                }
            }
        }

        // Evaluate multiple clauses / multiple amounts
        let candidates = found.map(\.candidate).sorted { $0.score > $1.score }
        let distinctAmounts = Array(Set(candidates.map(\.amount)))
        let multiClauseCount = countMultiTransactionClauses(in: lowercased, candidatesCount: found.count)

        if found.isEmpty {
            return AmountExtractionOutput(
                amount: SmartField(value: nil, status: .missing, reason: "No valid INR amount found"),
                candidates: [],
                warnings: warnings,
                hasMultipleTransactions: false,
                consumedRanges: consumedRanges
            )
        }

        if multiClauseCount >= 2 || (distinctAmounts.count >= 2 && found.count >= 2) {
            consumedRanges.append(contentsOf: found.map(\.range))
            let message = multiClauseCount >= 2
                ? "Multiple transactions or amounts detected. Smart Add saves one transaction at a time—select which amount to keep."
                : "Multiple amounts detected in your text. Select the intended amount before confirming."
            warnings.append(message)
            return AmountExtractionOutput(
                amount: SmartField(value: nil, status: .ambiguous, reason: "Choose the intended amount"),
                candidates: candidates,
                warnings: warnings,
                hasMultipleTransactions: multiClauseCount >= 2,
                consumedRanges: consumedRanges
            )
        }

        let best = found[0]
        consumedRanges.append(best.range)
        return AmountExtractionOutput(
            amount: SmartField(
                value: best.candidate.amount,
                status: .detected,
                sourceText: best.candidate.rawText
            ),
            candidates: candidates,
            warnings: warnings,
            hasMultipleTransactions: false,
            consumedRanges: consumedRanges
        )
    }

    private static func validateDecimalAmount(
        _ value: Decimal,
        rawText: String,
        warnings: inout [String]
    ) -> Decimal? {
        guard value > .zero else {
            warnings.append("Zero or non-positive amount \"\(rawText)\" was ignored. Amount must be greater than ₹0.")
            return nil
        }
        guard value <= maxAllowedAmount else {
            warnings.append("Amount \"\(rawText)\" exceeds PocketTrack's supported maximum.")
            return nil
        }
        let plain = DecimalAmountParser.editableString(from: value)
        if case .success(let checked) = DecimalAmountParser.parse(plain) {
            return checked
        } else {
            warnings.append("Amount \"\(rawText)\" could not be normalized to valid 2-decimal INR.")
            return nil
        }
    }

    private static func hasGluedLetters(around numRange: NSRange, in nsString: NSString, matchRange: NSRange) -> Bool {
        if numRange.location > 0 {
            let beforeChar = nsString.substring(with: NSRange(location: numRange.location - 1, length: 1))
            if let scalar = beforeChar.unicodeScalars.first, CharacterSet.letters.contains(scalar) {
                // Allow prefix symbols like ₹, but reject glued letters like "v2" or "id50"
                let prefixText = nsString.substring(with: NSRange(location: matchRange.location, length: numRange.location - matchRange.location)).trimmingCharacters(in: .whitespaces)
                if prefixText.isEmpty { return true }
            }
        }
        let endIdx = numRange.location + numRange.length
        if endIdx < nsString.length {
            let afterChar = nsString.substring(with: NSRange(location: endIdx, length: 1))
            if let scalar = afterChar.unicodeScalars.first, CharacterSet.letters.contains(scalar) {
                return true
            }
        }
        return false
    }

    private static func isFollowedByQuantityNoun(after range: NSRange, in original: String) -> Bool {
        let start = range.location + range.length
        let ns = original as NSString
        guard start < ns.length else { return false }
        let tail = ns.substring(from: start)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let firstWord = tail.split(whereSeparator: { !$0.isLetter }).first.map(String.init) else {
            return false
        }
        return TransactionLanguageLexicon.countableItemNouns.contains(firstWord)
    }

    private static func hasAmountPrepositionBefore(range: NSRange, in lowercased: String) -> Bool {
        let ns = lowercased as NSString
        let prefixStart = max(0, range.location - 16)
        let prefix = ns.substring(with: NSRange(location: prefixStart, length: range.location - prefixStart))
        return ["for ", "spent ", "paid ", "of ", "received ", "borrowed ", "lent ", "pe ", "ke liye ", "sathi "]
            .contains(where: { prefix.hasSuffix($0) || prefix.contains($0) })
    }

    private static func countMultiTransactionClauses(in lowercased: String, candidatesCount: Int) -> Int {
        guard candidatesCount >= 2 else { return 1 }
        let separators = [" and ", " aur ", " ani ", ";", "\n"]
        var clauses: [String] = [lowercased]
        for sep in separators {
            clauses = clauses.flatMap { $0.components(separatedBy: sep) }
        }
        let clausesWithNumbers = clauses.filter { clause in
            clause.range(of: #"\d"#, options: .regularExpression) != nil
                && clause.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4
        }
        return clausesWithNumbers.count
    }

    // MARK: - Purpose / Note Extraction

    private static func extractPurposeNote(
        from original: String,
        consumedRanges: [NSRange],
        operation: SmartTransactionOperation?,
        matchedFriendName: String?
    ) -> SmartField<String> {
        let merged = mergeRanges(consumedRanges)
        var stripped = ""
        var cursor = 0
        let ns = original as NSString
        let totalLength = ns.length

        for range in merged {
            if range.location > cursor && range.location <= totalLength {
                let len = range.location - cursor
                if len > 0 {
                    stripped.append(ns.substring(with: NSRange(location: cursor, length: len)))
                    stripped.append(" ")
                }
            }
            cursor = max(cursor, min(totalLength, range.location + range.length))
        }
        if cursor < totalLength {
            stripped.append(ns.substring(from: cursor))
        }

        // Remove multi-word grammar noise phrases
        var cleaned = " \(stripped) "
        for phrase in TransactionLanguageLexicon.noiseGrammarPhrases {
            if let regex = compiledRegex(#"(?i)\b\#(NSRegularExpression.escapedPattern(for: phrase))\b"#) {
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: fullRange(of: cleaned), withTemplate: " ")
            }
        }

        // Remove friend name if still echoed inside personal/friend note fragment
        if let matchedFriendName, !matchedFriendName.isEmpty {
            let escapedFriend = NSRegularExpression.escapedPattern(for: matchedFriendName)
            if let regex = compiledRegex(#"(?i)\b\#(escapedFriend)\b"#) {
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: fullRange(of: cleaned), withTemplate: " ")
            }
        }

        // Remove single noise words cleanly while keeping descriptive nouns & domain words
        let rawWords = cleaned
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        let keptWords = rawWords.filter { word in
            let bare = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased()
            guard !bare.isEmpty else { return false }
            if bare == "₹" { return false }
            if TransactionLanguageLexicon.noiseSingleWords.contains(bare) { return false }
            return true
        }

        // Strip stray leading/trailing prepositions if any remain
        var joined = keptWords.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,:-;!? "))

        // Fallback short descriptive note for loan/repayment if nothing descriptive remained
        if joined.isEmpty, let op = operation, !op.isPersonalTransaction {
            let fallback: String
            switch op {
            case .friendReceivable: fallback = "Loan"
            case .friendPayable: fallback = "Borrowed"
            case .friendRepaymentFromFriend: fallback = "Repayment received"
            case .friendRepaymentToFriend: fallback = "Repayment"
            case .expense, .income: fallback = ""
            }
            let sanitized = QuickAddURLParser.sanitizeNote(fallback)
            return SmartField(value: sanitized.isEmpty ? nil : sanitized, status: .defaulted, reason: "Default description for friend ledger")
        }

        guard !joined.isEmpty else {
            return SmartField(value: nil, status: .missing)
        }

        // Sentence-case the first character when extracted lowercase
        if let first = joined.first, first.isLowercase {
            joined = first.uppercased() + joined.dropFirst()
        }

        let sanitizedNote = QuickAddURLParser.sanitizeNote(joined)
        return SmartField(
            value: sanitizedNote.isEmpty ? nil : sanitizedNote,
            status: sanitizedNote.isEmpty ? .missing : .detected
        )
    }

    // MARK: - Helpers

    private static func fullRange(of string: String) -> NSRange {
        NSRange(location: 0, length: (string as NSString).length)
    }

    private static func firstWordRange(of phrase: String, in text: String) -> NSRange? {
        let escaped = NSRegularExpression.escapedPattern(for: phrase.trimmingCharacters(in: .whitespaces))
        guard !escaped.isEmpty,
              let regex = compiledRegex(#"(?i)\b\#(escaped)\b"#) else {
            return nil
        }
        return regex.firstMatch(in: text, range: fullRange(of: text))?.range
    }

    private static func containsAnyHint(_ hints: [String], in text: String) -> Bool {
        hints.contains { hint in
            if hint == "₹" { return text.contains("₹") }
            return firstWordRange(of: hint, in: text) != nil
        }
    }

    private static func containsAnyHint(_ hints: Set<String>, in text: String) -> Bool {
        hints.contains { firstWordRange(of: $0, in: text) != nil }
    }

    private static func tokenizeWords(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func normalizeTokenText(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func overlaps(_ range: NSRange, with existing: [NSRange]) -> Bool {
        for other in existing where NSIntersectionRange(range, other).length > 0 {
            return true
        }
        return false
    }

    private static func mergeRanges(_ ranges: [NSRange]) -> [NSRange] {
        let valid = ranges.filter { $0.location != NSNotFound && $0.length > 0 }
            .sorted { $0.location < $1.location }
        var merged: [NSRange] = []
        for r in valid {
            if let last = merged.last, r.location <= last.location + last.length {
                let end = max(last.location + last.length, r.location + r.length)
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    private static func validatedDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        guard (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        comps.minute = 0
        guard let date = calendar.date(from: comps) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else {
            return nil
        }
        return date
    }

    private static func combine(date: Date, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        var comps = calendar.dateComponents([.year, .month, .day], from: date)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        return calendar.date(from: comps)
    }

    private static func matchWrittenDate(
        pattern: String,
        dayGroup: Int,
        monthGroup: Int,
        yearGroup: Int,
        in original: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> (range: NSRange, date: Date?, inferredYear: Bool, rawText: String)? {
        guard let regex = compiledRegex(pattern),
              let match = regex.firstMatch(in: original, range: fullRange(of: original)),
              let ns = original as NSString? else {
            return nil
        }
        let day = Int(ns.substring(with: match.range(at: dayGroup))) ?? 0
        let monthStr = ns.substring(with: match.range(at: monthGroup)).lowercased()
        guard let month = monthNumber(from: monthStr) else { return nil }

        let yearRange = match.range(at: yearGroup)
        let inferredYear = yearRange.location == NSNotFound
        let year = inferredYear
            ? calendar.component(.year, from: referenceDate)
            : (Int(ns.substring(with: yearRange)) ?? calendar.component(.year, from: referenceDate))

        let resolved = validatedDate(year: year, month: month, day: day, calendar: calendar)
        return (match.range, resolved, inferredYear, ns.substring(with: match.range))
    }

    private static func monthNumber(from token: String) -> Int? {
        switch token {
        case "january", "jan": return 1
        case "february", "feb": return 2
        case "march", "mar": return 3
        case "april", "apr": return 4
        case "may": return 5
        case "june", "jun": return 6
        case "july", "jul": return 7
        case "august", "aug": return 8
        case "september", "sep", "sept": return 9
        case "october", "oct": return 10
        case "november", "nov": return 11
        case "december", "dec": return 12
        default: return nil
        }
    }

    private static func matchDaysAgo(in lowercased: String) -> (range: NSRange, days: Int, rawText: String)? {
        let pattern = #"(?i)\b(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten)\s+days?\s+ago\b"#
        guard let regex = compiledRegex(pattern),
              let match = regex.firstMatch(in: lowercased, range: fullRange(of: lowercased)),
              let ns = lowercased as NSString? else {
            return nil
        }
        let token = ns.substring(with: match.range(at: 1)).lowercased()
        let wordMap: [String: Int] = [
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
            "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10
        ]
        guard let days = Int(token) ?? wordMap[token], (1...31).contains(days) else { return nil }
        return (match.range, days, ns.substring(with: match.range))
    }

    private static func matchLastWeekday(
        in lowercased: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> (range: NSRange, date: Date, rawText: String)? {
        let pattern = #"(?i)\blast\s+(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#
        guard let regex = compiledRegex(pattern),
              let match = regex.firstMatch(in: lowercased, range: fullRange(of: lowercased)),
              let ns = lowercased as NSString? else {
            return nil
        }
        let weekdayMap: [String: Int] = [
            "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4,
            "thursday": 5, "friday": 6, "saturday": 7
        ]
        let dayName = ns.substring(with: match.range(at: 1)).lowercased()
        guard let targetWeekday = weekdayMap[dayName] else { return nil }
        let currentWeekday = calendar.component(.weekday, from: referenceDate)
        var diff = currentWeekday - targetWeekday
        if diff <= 0 { diff += 7 }
        guard let resolved = calendar.date(byAdding: .day, value: -diff, to: referenceDate) else {
            return nil
        }
        return (match.range, resolved, ns.substring(with: match.range))
    }
}
