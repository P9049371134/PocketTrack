//
//  ReceiptCategorySuggestionService.swift
//  PocketTrack
//
//  Suggests active, expense-compatible categories (including custom & renamed categories)
//  from merchant text, receipt keywords, and bounded local historical associations.
//

import Foundation
import SwiftData

/// Lightweight Sendable snapshot of `Category` for actor-independent suggestion ranking.
nonisolated struct CategorySuggestionSnapshot: Sendable, Equatable {
    let id: UUID
    let name: String
    let iconName: String
    let colorHex: String
    let kind: CategoryKind
    let sortOrder: Int
    let isArchived: Bool
}

/// Lightweight Sendable snapshot of a historical personal transaction note-to-category association.
nonisolated struct HistoricalCategoryHint: Sendable, Equatable {
    let type: TransactionType
    let note: String
    let categoryID: UUID
}

/// Suggests appropriate active categories without creating categories or touching incompatible/archived ones.
@MainActor
enum ReceiptCategorySuggestionService {
    private nonisolated struct KeywordBucket {
        let supportedTypes: Set<TransactionType>
        let categoryTokens: [String]
        let receiptKeywords: [String]
        let reasonLabel: String
    }

    private nonisolated static let semanticBuckets: [KeywordBucket] = [
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["food", "dining", "restaurant", "cafe", "eat", "meal", "coffee", "tiffin"],
            receiptKeywords: [
                "swiggy", "zomato", "restaurant", "cafe", "coffee", "chai", "tea", "bakery", "bistro",
                "mcdonald", "kfc", "domino", "pizza", "burger", "biryani", "dosa", "idli", "samosa",
                "thali", "kitchen", "hotel", "dining", "lunch", "dinner", "breakfast", "snacks",
                "khana", "khane", "jevan", "jevanavar", "cgst", "sgst"
            ],
            reasonLabel: "Dining & food keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["grocer", "supermarket", "kirana", "mart", "produce", "vegetable"],
            receiptKeywords: [
                "dmart", "d-mart", "reliance smart", "bigbasket", "blinkit", "zepto", "instamart",
                "grocer", "groceries", "supermarket", "kirana", "vegetables", "fruits", "milk",
                "bread", "rice", "atta", "dal", "sabzi", "bhaji"
            ],
            reasonLabel: "Grocery keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["fuel", "petrol", "diesel", "gas", "ev"],
            receiptKeywords: [
                "indian oil", "iocl", "hp petrol", "hpcl", "bharat petroleum", "bpcl", "petrol",
                "diesel", "fuel", "cng", "shell", "nayara", "pump", "litre"
            ],
            reasonLabel: "Fuel station keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["transport", "travel", "commute", "cab", "metro", "auto", "flight"],
            receiptKeywords: [
                "uber", "ola", "rapido", "metro", "irctc", "railway", "bus", "airline", "indigo",
                "toll", "fastag", "parking", "cab", "auto", "rickshaw", "fuel", "petrol", "diesel", "travel"
            ],
            reasonLabel: "Transport & travel keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["health", "medical", "pharmacy", "doctor", "clinic", "hospital", "fitness", "gym"],
            receiptKeywords: [
                "apollo", "medplus", "pharmeasy", "1mg", "pharmacy", "chemist", "medical",
                "medicine", "medicines", "tablet", "tablets", "clinic", "hospital", "diagnostic", "lab", "doctor", "gym"
            ],
            reasonLabel: "Healthcare keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["subscription", "ott", "streaming", "software", "cloud"],
            receiptKeywords: [
                "netflix", "spotify", "prime", "hotstar", "youtube", "icloud", "apple",
                "subscription", "renewal", "monthly plan", "annual plan"
            ],
            reasonLabel: "Subscription keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["entertain", "movie", "cinema", "game", "ticket", "event"],
            receiptKeywords: [
                "pvr", "inox", "bookmyshow", "cinema", "movie", "ticket", "show",
                "netflix", "spotify", "playstation", "steam"
            ],
            reasonLabel: "Entertainment keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["college", "tuition", "university", "education", "study", "school", "book"],
            receiptKeywords: [
                "college", "university", "tuition", "semester", "exam fee", "school", "fees",
                "books", "book", "notebook", "notebooks", "bookstore", "stationery", "course", "coaching", "udemy", "coursera"
            ],
            reasonLabel: "Education & college keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["bill", "utilit", "electric", "power", "internet", "wifi", "mobile", "recharge"],
            receiptKeywords: [
                "electricity", "bescom", "msedcl", "tata power", "adani electricity", "water bill",
                "gas bill", "broadband", "wifi", "airtel", "jio", "vi ", "bsnl", "recharge", "postpaid", "bill"
            ],
            reasonLabel: "Bills & utility keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["rent", "hous", "home", "apartment", "maintenance"],
            receiptKeywords: [
                "rent", "lease", "landlord", "society", "maintenance", "nobroker", "housing"
            ],
            reasonLabel: "Housing & rent keywords"
        ),
        KeywordBucket(
            supportedTypes: [.expense],
            categoryTokens: ["shop", "cloth", "fashion", "retail", "store"],
            receiptKeywords: [
                "amazon", "flipkart", "myntra", "ajio", "zudio", "trends", "westside", "mall",
                "retail", "shopping", "clothes", "apparel", "garment", "footwear", "electronics"
            ],
            reasonLabel: "Shopping keywords"
        ),
        KeywordBucket(
            supportedTypes: [.income],
            categoryTokens: ["salary", "payroll", "wages", "paycheck", "pagar", "stipend"],
            receiptKeywords: ["salary", "paycheck", "payroll", "stipend", "bonus", "pagar", "monthly pay"],
            reasonLabel: "Salary & payroll keywords"
        ),
        KeywordBucket(
            supportedTypes: [.income],
            categoryTokens: ["freelanc", "consult", "client", "project", "contract", "gig"],
            receiptKeywords: ["freelance", "client", "project", "consulting", "design", "website", "invoice paid"],
            reasonLabel: "Freelance & project keywords"
        ),
        KeywordBucket(
            supportedTypes: [.income],
            categoryTokens: ["business", "sales", "revenue", "profit"],
            receiptKeywords: ["business", "sale", "sales", "revenue", "commission", "payout"],
            reasonLabel: "Business income keywords"
        ),
        KeywordBucket(
            supportedTypes: [.income],
            categoryTokens: ["invest", "dividend", "interest", "stock", "mutual", "return"],
            receiptKeywords: ["dividend", "interest", "fd interest", "sip", "mutual fund", "stocks", "profit"],
            reasonLabel: "Investment return keywords"
        ),
        KeywordBucket(
            supportedTypes: [.income],
            categoryTokens: ["gift", "cashback", "reward", "refund", "other"],
            receiptKeywords: ["gift", "cashback", "reward", "bonus", "refund", "rebate"],
            reasonLabel: "Bonus, cashback & gift keywords"
        )
    ]

    /// Suggests active expense-compatible categories from `categories` and optional bounded local history.
    static func suggestCategories(
        merchant: String?,
        recognizedText: String,
        categories: [Category],
        recentExpenseHistory: [Transaction] = []
    ) -> CategorySuggestionResult {
        suggestCategories(
            for: .expense,
            purposeOrMerchant: merchant,
            corpusText: recognizedText,
            categories: categories,
            recentTransactions: recentExpenseHistory
        )
    }

    /// Suggests active compatible categories for any personal transaction type (`.expense` or `.income`).
    static func suggestCategories(
        for transactionType: TransactionType,
        purposeOrMerchant: String?,
        corpusText: String,
        categories: [Category],
        recentTransactions: [Transaction] = []
    ) -> CategorySuggestionResult {
        let snapshots = categories.map {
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
        let historyHints: [HistoricalCategoryHint] = recentTransactions.compactMap { tx in
            guard tx.type == transactionType,
                  let cat = tx.category,
                  !cat.isArchived else {
                return nil
            }
            return HistoricalCategoryHint(type: tx.type, note: tx.note, categoryID: cat.id)
        }

        return suggestCategories(
            for: transactionType,
            purposeOrMerchant: purposeOrMerchant,
            corpusText: corpusText,
            categories: snapshots,
            historicalHints: historyHints
        )
    }

    /// Actor-independent category suggestion engine shared by Vision receipt scanning and Smart Add NLP.
    nonisolated static func suggestCategories(
        for transactionType: TransactionType,
        purposeOrMerchant: String?,
        corpusText: String,
        categories: [CategorySuggestionSnapshot],
        historicalHints: [HistoricalCategoryHint] = []
    ) -> CategorySuggestionResult {
        guard transactionType.isPersonalTransaction else {
            return CategorySuggestionResult(primary: nil, alternatives: [])
        }

        let targetKind: CategoryKind = transactionType == .income ? .income : .expense
        let eligible = categories
            .filter { !$0.isArchived && ($0.kind == targetKind || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }

        guard !eligible.isEmpty else {
            return CategorySuggestionResult(primary: nil, alternatives: [])
        }

        let eligibleIDs = Set(eligible.map(\.id))
        let normalizedPurpose = normalize(purposeOrMerchant ?? "")
        let combinedCorpus = normalize([purposeOrMerchant ?? "", corpusText].joined(separator: " "))

        var scored: [UUID: (score: Int, reason: String)] = [:]

        func addScore(_ score: Int, for categoryID: UUID, reason: String) {
            if let existing = scored[categoryID] {
                if score > existing.score {
                    scored[categoryID] = (existing.score + score / 2, reason)
                } else {
                    scored[categoryID] = (existing.score + score / 2, existing.reason)
                }
            } else {
                scored[categoryID] = (score, reason)
            }
        }

        // 1. Local historical note -> active category association
        if !normalizedPurpose.isEmpty {
            let historicalMatches = historicalHints.filter { hint in
                guard hint.type == transactionType, eligibleIDs.contains(hint.categoryID) else {
                    return false
                }
                let txNote = normalize(hint.note)
                guard txNote.count >= 3 else { return false }
                return txNote == normalizedPurpose
                    || txNote.contains(normalizedPurpose)
                    || normalizedPurpose.contains(txNote)
            }

            var countsByCategory: [UUID: Int] = [:]
            for match in historicalMatches {
                countsByCategory[match.categoryID, default: 0] += 1
            }
            for (catID, count) in countsByCategory {
                addScore(min(90, 55 + count * 15), for: catID, reason: "Matches your past transactions")
            }
        }

        // 2. Direct category name / token matching (works for custom & renamed categories!)
        for category in eligible {
            let categoryTokens = meaningfulTokens(from: category.name)
            for token in categoryTokens where token.count >= 3 {
                if containsToken(token, in: normalizedPurpose) {
                    addScore(65, for: category.id, reason: "Matches category \"\(category.name)\"")
                } else if containsToken(token, in: combinedCorpus) {
                    addScore(45, for: category.id, reason: "Found \"\(token)\" in description")
                }
            }
        }

        // 3. Semantic keyword matching mapped dynamically onto active categories
        for bucket in semanticBuckets where bucket.supportedTypes.contains(transactionType) {
            let matchedHits = bucket.receiptKeywords.filter { containsToken($0, in: combinedCorpus) }
            guard !matchedHits.isEmpty else { continue }

            let hitStrength = min(50, 25 + matchedHits.count * 12)
            for category in eligible {
                let lowName = normalize(category.name)
                if bucket.categoryTokens.contains(where: { lowName.contains($0) }) {
                    addScore(hitStrength, for: category.id, reason: bucket.reasonLabel)
                }
            }
        }

        let ranked: [CategorySuggestion] = eligible.compactMap { category in
            guard let entry = scored[category.id], entry.score >= 30 else { return nil }
            return CategorySuggestion(
                categoryID: category.id,
                categoryName: category.name,
                iconName: CategoryCatalog.safeSymbolName(category.iconName),
                colorHex: category.colorHex,
                reason: entry.reason,
                score: entry.score
            )
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.categoryName.localizedCaseInsensitiveCompare(rhs.categoryName) == .orderedAscending
        }

        guard let primary = ranked.first else {
            return CategorySuggestionResult(primary: nil, alternatives: [])
        }

        return CategorySuggestionResult(
            primary: primary,
            alternatives: Array(ranked.dropFirst().prefix(3))
        )
    }

    /// Bounded SwiftData fetch of recent personal expenses used solely for local merchant matching.
    static func fetchRecentPersonalExpenses(in context: ModelContext, limit: Int = 150) -> [Transaction] {
        fetchRecentPersonalTransactions(type: .expense, in: context, limit: limit)
    }

    /// Bounded SwiftData fetch of recent personal transactions used for local category suggestion hints.
    static func fetchRecentPersonalTransactions(
        type: TransactionType? = nil,
        in context: ModelContext,
        limit: Int = 150
    ) -> [Transaction] {
        var descriptor: FetchDescriptor<Transaction>
        if let type, type.isPersonalTransaction {
            let targetRaw = type.rawValue
            descriptor = FetchDescriptor<Transaction>(
                predicate: #Predicate { $0.typeRawValue == targetRaw },
                sortBy: [SortDescriptor(\.date, order: .reverse)]
            )
        } else {
            let expenseRaw = TransactionType.expense.rawValue
            let incomeRaw = TransactionType.income.rawValue
            descriptor = FetchDescriptor<Transaction>(
                predicate: #Predicate {
                    $0.typeRawValue == expenseRaw || $0.typeRawValue == incomeRaw
                },
                sortBy: [SortDescriptor(\.date, order: .reverse)]
            )
        }
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Lightweight non-blocking duplicate detector comparing amount, normalized merchant/note, and ±2 day window.
    static func findPotentialDuplicates(
        amount: Decimal,
        note: String,
        date: Date,
        in context: ModelContext,
        calendar: Calendar = .current
    ) -> [DuplicateExpenseMatch] {
        findPotentialDuplicates(
            amount: amount,
            type: .expense,
            note: note,
            date: date,
            in: context,
            calendar: calendar
        )
    }

    /// Detects potentially duplicate personal transactions (`.expense` or `.income`) within a ±2 day window.
    static func findPotentialDuplicates(
        amount: Decimal,
        type: TransactionType,
        note: String,
        date: Date,
        in context: ModelContext,
        calendar: Calendar = .current
    ) -> [DuplicateExpenseMatch] {
        guard type.isPersonalTransaction else { return [] }

        let targetRaw = type.rawValue
        let startWindow = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: date)) ?? date.addingTimeInterval(-172_800)
        let endWindow = calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: date)) ?? date.addingTimeInterval(259_200)

        var descriptor = FetchDescriptor<Transaction>(
            predicate: #Predicate {
                $0.typeRawValue == targetRaw && $0.date >= startWindow && $0.date < endWindow
            },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        descriptor.fetchLimit = 60

        let candidates = (try? context.fetch(descriptor)) ?? []
        let normalizedTarget = normalize(note)

        return candidates.compactMap { tx in
            guard tx.amount == amount else { return nil }
            let txNote = normalize(tx.note)

            let matchesMerchantOrSameDay: Bool
            if !normalizedTarget.isEmpty && !txNote.isEmpty {
                matchesMerchantOrSameDay = txNote == normalizedTarget
                    || txNote.contains(normalizedTarget)
                    || normalizedTarget.contains(txNote)
            } else {
                matchesMerchantOrSameDay = calendar.isDate(tx.date, inSameDayAs: date)
            }

            guard matchesMerchantOrSameDay else { return nil }
            return DuplicateExpenseMatch(
                id: tx.id,
                amount: tx.amount,
                note: tx.note,
                date: tx.date,
                categoryName: tx.category?.name
            )
        }
    }

    // MARK: - Helpers

    private nonisolated static func normalize(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private nonisolated static func meaningfulTokens(from name: String) -> [String] {
        let stopWords: Set<String> = ["and", "the", "for", "misc", "other", "general"]
        return normalize(name)
            .split(separator: " ")
            .map(String.init)
            .filter { !stopWords.contains($0) }
    }

    private nonisolated static func containsToken(_ token: String, in corpus: String) -> Bool {
        guard !token.isEmpty, !corpus.isEmpty else { return false }
        let paddedCorpus = " \(corpus) "
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return paddedCorpus.contains(" \(trimmedToken) ") || corpus.contains(trimmedToken)
    }
}
