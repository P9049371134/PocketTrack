//
//  TransactionLanguageLexicon.swift
//  PocketTrack
//
//  Maintainable, language-separated phrase dictionaries for offline natural-language
//  financial parsing across English, Romanized Hindi, and Romanized Marathi.
//

import Foundation

/// Curated offline lexicon for supported transaction phrasing patterns.
nonisolated enum TransactionLanguageLexicon {
    struct UnsupportedCurrencyMarker {
        let pattern: String
        let label: String
    }

    struct UnsupportedPaymentMarker {
        let phrase: String
        let label: String
    }

    // MARK: - Personal Expense Triggers

    static let englishExpenseVerbs: [String] = [
        "spent", "spend", "spending", "paid", "pay", "payment", "purchased", "purchase",
        "bought", "buy", "ordered", "order", "cost me", "cost", "expense", "recharged", "recharge", "billed"
    ]

    static let hindiExpenseVerbs: [String] = [
        "payment kiya", "pay kiya", "kharch kiye", "kharch kiya", "kharch", "kharcha", "diye", "diya", "bheje", "bheja"
    ]

    static let marathiExpenseVerbs: [String] = [
        "kharch kele", "kharch kela", "dile", "dila", "bharle", "bharla", "ghatle", "ghatla", "lagle", "kele", "kela"
    ]

    static let allExpenseVerbs: [String] = englishExpenseVerbs + hindiExpenseVerbs + marathiExpenseVerbs

    // MARK: - Personal Income Triggers

    static let englishIncomePhrases: [String] = [
        "received salary", "got salary", "salary credited", "freelance payment received",
        "payment received", "refund received", "got refund", "got paid", "earned", "earn",
        "salary", "stipend", "bonus", "dividend", "cashback", "refund", "reimbursement", "income", "received"
    ]

    static let hindiIncomePhrases: [String] = [
        "salary mili", "paisa mila", "paise mile", "refund mila", "mili", "mila", "mile", "aaya", "aaye"
    ]

    static let marathiIncomePhrases: [String] = [
        "pagar milala", "paise milale", "milale", "milala", "milali", "aale"
    ]

    static let strongIncomeKeywords: [String] = [
        "salary", "salary credited", "pagar", "stipend", "bonus", "earned", "earn", "got paid",
        "dividend", "refund received", "got refund", "refund", "reimbursement",
        "income", "freelance payment", "salary mili", "pagar milala"
    ]

    // MARK: - Spoken Self-Correction & Multi-Clause Markers

    static let spokenCorrectionMarkers: [String] = [
        "wait no", "no wait", "sorry", "actually", "i mean", "make that", "change to", "not that", "nahi", "matlab"
    ]

    static let sharedScopeQuantifiers: [String] = [
        "both", "all", "donhi", "sagle", "sab", "sabhi"
    ]

    // MARK: - Friend Ledger Triggers

    static let friendReceivablePhrases: [String] = [
        "as a loan", "as loan", "loaned", "lent to", "lent", "udhar diye", "udhar diya",
        "udhaar diye", "udhaar diya", "usane dile", "usne dile", "paid for", "owes me", "advance to"
    ]

    static let friendPayablePhrases: [String] = [
        "borrowed from", "borrowed", "took loan from", "loan from", "udhar liya",
        "udhar liye", "udhaar liya", "usane ghetle", "usne ghetle", "paid for me", "i owe", "owe to"
    ]

    static let friendRepaymentFromFriendPhrases: [String] = [
        "returned", "repaid me", "repaid", "paid back", "sent back", "gave back",
        "received back", "got back", "back from", "parat milale", "parat milala", "parat dile", "wapas kiye",
        "wapas kiya", "wapas diye", "wapas mila", "wapas mile"
    ]

    static let friendRepaymentToFriendPhrases: [String] = [
        "returned to", "repaid to", "paid back to", "gave back to", "sent back to",
        "ko wapas kiye", "ko wapas kiya", "ko wapas diye", "la parat dile", "la parat dila"
    ]

    static let ambiguousGiveVerbs: [String] = [
        "paid", "pay", "gave", "give", "sent", "send", "transferred", "transfer",
        "diye", "diya", "dile", "dila", "bheje", "bheja", "pathavle"
    ]

    static let ambiguousReceiveVerbs: [String] = [
        "received", "got", "mila", "mile", "mili", "milale", "milala"
    ]

    // MARK: - Payment Methods

    static let upiKeywords: [String] = [
        "paid via upi", "via upi", "using upi", "by upi", "through upi", "on upi", "upi",
        "google pay", "gpay", "g pay", "phonepe", "phone pe", "paytm", "bhim", "cred upi"
    ]

    static let cashKeywords: [String] = [
        "in cash", "by cash", "via cash", "using cash", "cash payment", "cash",
        "rokad", "rokh", "nakad"
    ]

    static let unsupportedPaymentMarkers: [UnsupportedPaymentMarker] = [
        UnsupportedPaymentMarker(phrase: "credit card", label: "Credit Card"),
        UnsupportedPaymentMarker(phrase: "debit card", label: "Debit Card"),
        UnsupportedPaymentMarker(phrase: "rupay card", label: "RuPay Card"),
        UnsupportedPaymentMarker(phrase: "visa card", label: "Visa Card"),
        UnsupportedPaymentMarker(phrase: "mastercard", label: "Mastercard"),
        UnsupportedPaymentMarker(phrase: "atm card", label: "Card"),
        UnsupportedPaymentMarker(phrase: "by card", label: "Card"),
        UnsupportedPaymentMarker(phrase: "using card", label: "Card"),
        UnsupportedPaymentMarker(phrase: "net banking", label: "Net Banking"),
        UnsupportedPaymentMarker(phrase: "netbanking", label: "Net Banking"),
        UnsupportedPaymentMarker(phrase: "cheque", label: "Cheque"),
        UnsupportedPaymentMarker(phrase: "neft", label: "NEFT"),
        UnsupportedPaymentMarker(phrase: "rtgs", label: "RTGS"),
        UnsupportedPaymentMarker(phrase: "imps", label: "IMPS")
    ]

    // MARK: - Currency & Unsupported Foreign Currency

    static let unsupportedCurrencyMarkers: [UnsupportedCurrencyMarker] = [
        UnsupportedCurrencyMarker(pattern: #"\$\s*\d"#, label: "USD ($)"),
        UnsupportedCurrencyMarker(pattern: #"(?i)\b(?:usd|us\s*dollars?|dollars?)\b"#, label: "USD"),
        UnsupportedCurrencyMarker(pattern: #"€\s*\d|\b(?i:eur|euros?)\b"#, label: "EUR (€)"),
        UnsupportedCurrencyMarker(pattern: #"£\s*\d|\b(?i:gbp|pounds?)\b"#, label: "GBP (£)"),
        UnsupportedCurrencyMarker(pattern: #"(?i)\b(?:aed|dirhams?|sgd|aud|cad|jpy|yen)\b"#, label: "foreign currency")
    ]

    // MARK: - Informal Date Tokens

    static let pastTenseHints: Set<String> = [
        "spent", "paid", "bought", "purchased", "ordered", "received", "got", "earned",
        "gave", "borrowed", "returned", "repaid", "lent", "kiye", "kiya", "diye", "diya",
        "liya", "liye", "mila", "mile", "mili", "kele", "kela", "dile", "dila", "ghetle", "milale"
    ]

    static let futureTenseHints: Set<String> = [
        "will", "tomorrow", "upcoming", "plan", "planned", "schedule", "scheduled", "remind",
        "dena hai", "dene hai", "karna hai", "bharna hai", "udya", "denar", "bharayche"
    ]

    // MARK: - Quantity Nouns (to avoid confusing quantities like "2 coffees" with ₹2)

    static let countableItemNouns: Set<String> = [
        "coffee", "coffees", "tea", "chai", "chais", "cup", "cups", "glass", "glasses",
        "plate", "plates", "burger", "burgers", "pizza", "pizzas", "sandwich", "sandwiches",
        "samosa", "samosas", "roti", "rotis", "dosa", "dosas", "idli", "idlis",
        "bottle", "bottles", "ticket", "tickets", "item", "items", "pcs", "piece", "pieces",
        "packet", "packets", "pack", "packs", "kg", "kgs", "litre", "litres", "liter", "liters",
        "dozen", "km", "kms", "ride", "rides", "book", "books", "notebook", "notebooks",
        "pen", "pens", "apple", "apples", "egg", "eggs", "banana", "bananas"
    ]

    // MARK: - Grammar Cleanup Tokens for Note Extraction

    static let noiseGrammarPhrases: [String] = [
        "freelance payment received", "payment received", "received back", "paid back to",
        "paid back", "sent back", "gave back", "got back", "as a loan", "as loan",
        "paid via upi", "via upi", "using upi", "by upi", "through upi", "on upi",
        "in cash", "by cash", "via cash", "using cash", "cash payment",
        "day before yesterday", "two days ago", "three days ago", "yesterday evening", "this morning",
        "kharch kiye", "kharch kiya", "kharch kele", "kharch kela", "payment kiya", "pay kiya", "cost me",
        "udhar diye", "udhar diya", "udhar liya", "udhar liye", "parat milale", "parat milala", "parat dile", "wapas kiye",
        "wapas kiya", "ke liye", "sathi", "kadun", "rupees", "rupaye", "rupay", "rupaya", "bucks", "paise", "paisa",
        "rokh", "rokad", "sorry", "actually", "both", "yesterday", "today", "tomorrow",
        "sandhyakali", "sakali", "parso", "udya", "aaj", "kal"
    ]

    static let noiseSingleWords: Set<String> = [
        "spent", "spend", "spending", "paid", "pay", "payment", "purchased", "purchase", "bought", "buy",
        "ordered", "order", "received", "receive", "got", "earned", "earn", "gave", "give",
        "sent", "send", "borrowed", "borrow", "lent", "lend", "returned", "return", "repaid", "repay",
        "cost", "credited", "expense", "income", "upi", "cash", "on", "for", "from", "to", "in", "by", "via", "using",
        "through", "at", "the", "a", "an", "my", "me", "i", "rs", "inr", "bucks", "rupee", "rupees",
        "rupaye", "rupay", "rupaya", "paise", "paisa", "pe", "par", "var", "ko", "la", "ne", "se", "ke",
        "aur", "ani", "maine", "mi", "kiya", "kiye", "kele", "kela",
        "kharch", "kharcha", "diye", "diya", "dile", "dila", "liya", "liye", "ghetle", "mili", "mila",
        "mile", "milale", "milala", "udhar", "udhaar", "wapas", "parat", "loan", "back",
        "sorry", "actually", "both", "it", "was"
    ]

    // MARK: - Quick Examples for Smart Add UI

    struct QuickExample: Identifiable, Sendable {
        let id = UUID()
        let label: String
        let prompt: String
    }

    static let quickExamples: [QuickExample] = [
        QuickExample(label: "Add expense", prompt: "Spent 250 on lunch using UPI"),
        QuickExample(label: "Add income", prompt: "Received 15000 salary today"),
        QuickExample(label: "Fuel payment", prompt: "Paid 500 for petrol in cash yesterday"),
        QuickExample(label: "Grocery shopping", prompt: "Bought groceries for ₹1,250"),
        QuickExample(label: "Lend money", prompt: "Gave Rahul 500 as a loan"),
        QuickExample(label: "Friend repayment", prompt: "Received 300 back from Rahul")
    ]
}
